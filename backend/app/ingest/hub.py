"""Central async Ingestion, Recording, Broadcast & Command Routing Hub."""

from __future__ import annotations

import asyncio
import logging
import time
from collections import deque
from dataclasses import dataclass, field
from typing import Any

from fastapi import WebSocket
from pydantic import ValidationError

from ..calibration import convert_thrust_unit, downsample_series, grams_to_kgf
from ..config import Settings
from ..db import ThrustDatabase
from ..protocol import (
    CalibrationProfile,
    DeviceAckMsg,
    DeviceCommandResponse,
    DeviceSampleMsg,
    DeviceState,
    DeviceStatusMsg,
    EspApStatusResponse,
    HttpIngestBatchRequest,
    HttpIngestBatchResponse,
    LiveGraphPoint,
    LiveRecentResponse,
    RunSummary,
    SerialPortInfo,
    SerialStatusResponse,
    SimulatorStartRequest,
    SimulatorStatusResponse,
    SourcesStatusResponse,
    SystemStatusResponse,
)
from .esp_ws_worker import DEFAULT_ESP_AP_URL, EspWsWorker
from .serial_worker import SerialWorker, list_serial_ports
from .simulator import ThrustSimulator

logger = logging.getLogger(__name__)


@dataclass
class _PendingAck:
    cmd: str
    targets: set[str]
    acks: list[DeviceAckMsg] = field(default_factory=list)
    event: asyncio.Event = field(default_factory=asyncio.Event)

    def matches(self, ack: DeviceAckMsg) -> bool:
        if ack.cmd != self.cmd:
            return False
        if not self.targets:
            return True
        if ack.device_id in self.targets:
            return True
        # Allow matching an unidentified WS slot, serial port, or ESP SoftAP target when device_id wasn't known at send time.
        return any(
            t.startswith("ws-pending-") or t.startswith("serial:") or t.startswith("esp-ap:")
            for t in self.targets
        )

    def record(self, ack: DeviceAckMsg) -> None:
        self.acks.append(ack)
        if len(self.acks) >= max(1, len(self.targets)):
            self.event.set()


class ThrustHub:
    """Coordinates device transports, live ring buffer, SQLite recording, and WS fanout."""

    def __init__(self, db: ThrustDatabase, settings: Settings) -> None:
        self.db = db
        self.settings = settings
        self._loop: asyncio.AbstractEventLoop | None = None

        self._live_origin_monotonic = time.monotonic()
        self._live_buffer: deque[dict[str, Any]] = deque(maxlen=settings.live_buffer_max_samples)
        self._live_clients: set[WebSocket] = set()

        # Device WebSocket connections
        self._ws_by_device: dict[str, WebSocket] = {}
        self._ws_to_key: dict[WebSocket, str] = {}
        self._pending_ws_counter = 0

        # Tracked device metadata & latest telemetry
        self._devices: dict[str, DeviceState] = {}

        # Command ack waiters
        self._pending_acks: list[_PendingAck] = []

        # Serial, ESP SoftAP & Simulator sources
        self._serial_worker: SerialWorker | None = None
        self._serial_device_id: str | None = None
        self._esp_ap_worker: EspWsWorker | None = None
        self._esp_ap_device_id: str | None = None
        self.simulator = ThrustSimulator(
            on_sample=lambda msg: self.ingest_device_message(msg, transport="simulator"),
            on_status=lambda msg: self.ingest_device_message(msg, transport="simulator"),
            on_ack=lambda msg: self.ingest_device_message(msg, transport="simulator"),
        )

    async def startup(self) -> None:
        self._loop = asyncio.get_running_loop()
        if self.settings.serial_port:
            try:
                await self.connect_serial(self.settings.serial_port, self.settings.serial_baud)
            except Exception as exc:
                logger.warning("Autoconnect serial %s failed: %s", self.settings.serial_port, exc)
        if self.settings.simulator_autostart:
            await self.simulator.start()

    async def shutdown(self) -> None:
        await self.simulator.stop()
        await self.disconnect_serial()
        await self.disconnect_esp_ap()
        for ws in list(self._live_clients):
            try:
                await ws.close()
            except Exception:
                pass
        self._live_clients.clear()
        for ws in list(self._ws_to_key.keys()):
            try:
                await ws.close()
            except Exception:
                pass
        self._ws_by_device.clear()
        self._ws_to_key.clear()

    # ------------------------------------------------------------------
    # State / Snapshot helpers
    # ------------------------------------------------------------------

    @property
    def active_run_id(self) -> int | None:
        return self.db.get_active_run_id()

    def connected_device_count(self) -> int:
        ids = {d.device_id for d in self._devices.values() if d.connected}
        # Include any connected WS or serial slot not yet identified by device_id
        for key in self._ws_by_device:
            if key.startswith("ws-pending-"):
                ids.add(key)
        if self._serial_worker is not None and self._serial_worker.is_connected and not self._serial_device_id:
            ids.add(f"serial:{self._serial_worker.port}")
        if self._esp_ap_worker is not None and self._esp_ap_worker.is_connected and not self._esp_ap_device_id:
            ids.add(f"esp-ap:{self._esp_ap_worker.url}")
        return len(ids)

    def sources_status(self) -> SourcesStatusResponse:
        serial_status = (
            self._serial_worker.status()
            if self._serial_worker is not None
            else SerialStatusResponse(connected=False)
        )
        esp_ap_status = (
            self._esp_ap_worker.status()
            if self._esp_ap_worker is not None
            else EspApStatusResponse(connected=False)
        )
        return SourcesStatusResponse(
            ws_devices=sorted(self._ws_by_device.keys()),
            serial=serial_status,
            simulator=self.simulator.status(),
            esp_ap=esp_ap_status,
        )

    def system_status(self) -> SystemStatusResponse:
        active_id = self.db.get_active_run_id()
        active_run = self.db.get_run(active_id) if active_id is not None else None
        active_cal = self.db.get_active_calibration_profile()
        return SystemStatusResponse(
            active_run=RunSummary(**active_run) if active_run is not None else None,
            devices=sorted(self._devices.values(), key=lambda d: d.device_id),
            sources=self.sources_status(),
            active_calibration=CalibrationProfile(**active_cal) if active_cal is not None else None,
            live_buffer_count=len(self._live_buffer),
            live_clients=len(self._live_clients),
        )

    def build_snapshot(self, max_recent: int = 200) -> dict[str, Any]:
        status = self.system_status()
        recent = list(self._live_buffer)[-max_recent:] if max_recent > 0 else []
        return {
            "type": "snapshot",
            "active_run": status.active_run.model_dump() if status.active_run is not None else None,
            "devices": [d.model_dump() for d in status.devices],
            "sources": status.sources.model_dump(),
            "active_calibration": (
                status.active_calibration.model_dump() if status.active_calibration is not None else None
            ),
            "recent_samples": recent,
        }

    def get_live_recent(self, seconds: float = 30.0, max_points: int = 1000, unit: str = "g") -> LiveRecentResponse:
        now_mono = time.monotonic() - self._live_origin_monotonic
        cutoff = now_mono - seconds
        filtered = [s for s in self._live_buffer if s["live_elapsed_s"] >= cutoff]
        downsampled_flag = len(filtered) > max_points
        selected = (
            downsample_series(filtered, max_points=max_points, value_key="thrust_g", time_key="live_elapsed_s")
            if downsampled_flag
            else filtered
        )
        points = [
            LiveGraphPoint(
                live_elapsed_s=s["live_elapsed_s"],
                elapsed_s=s["elapsed_s"],
                server_ts=s["server_ts"],
                device_id=s["device_id"],
                seq=s["seq"],
                device_ms=s["device_ms"],
                raw=s["raw"],
                thrust=convert_thrust_unit(s["thrust_g"], unit),
                thrust_g=s["thrust_g"],
                thrust_n=s["thrust_n"],
                thrust_kgf=s["thrust_kgf"],
                rate_hz=s["rate_hz"],
                tared=s["tared"],
            )
            for s in selected
        ]
        normalized_unit = unit.lower()
        return LiveRecentResponse(
            unit=normalized_unit,  # type: ignore[arg-type]
            seconds=seconds,
            total_buffered=len(self._live_buffer),
            returned_points=len(points),
            downsampled=downsampled_flag,
            points=points,
        )

    # ------------------------------------------------------------------
    # WebSocket client management
    # ------------------------------------------------------------------

    async def register_live_client(self, ws: WebSocket) -> None:
        self._live_clients.add(ws)
        try:
            await ws.send_json(self.build_snapshot())
        except Exception:
            self._live_clients.discard(ws)
            raise

    def unregister_live_client(self, ws: WebSocket) -> None:
        self._live_clients.discard(ws)

    async def broadcast(self, event: dict[str, Any]) -> None:
        if not self._live_clients:
            return
        dead: list[WebSocket] = []
        for ws in list(self._live_clients):
            try:
                await ws.send_json(event)
            except Exception:
                dead.append(ws)
        for ws in dead:
            self._live_clients.discard(ws)

    async def register_device_ws(self, ws: WebSocket) -> str:
        self._pending_ws_counter += 1
        key = f"ws-pending-{self._pending_ws_counter}"
        self._ws_by_device[key] = ws
        self._ws_to_key[ws] = key
        return key

    def _identify_device_ws(self, ws: WebSocket, device_id: str) -> None:
        old_key = self._ws_to_key.get(ws)
        if old_key == device_id:
            return
        if old_key is not None and self._ws_by_device.get(old_key) is ws:
            self._ws_by_device.pop(old_key, None)
        previous_ws = self._ws_by_device.get(device_id)
        if previous_ws is not None and previous_ws is not ws:
            self._ws_to_key.pop(previous_ws, None)
        self._ws_by_device[device_id] = ws
        self._ws_to_key[ws] = device_id
        # Update any in-flight command target waiting on the temporary pending key.
        if old_key is not None and old_key.startswith("ws-pending-"):
            for waiter in self._pending_acks:
                if old_key in waiter.targets:
                    waiter.targets.discard(old_key)
                    waiter.targets.add(device_id)

    async def unregister_device_ws(self, ws: WebSocket) -> None:
        key = self._ws_to_key.pop(ws, None)
        if key is None:
            return
        if self._ws_by_device.get(key) is ws:
            self._ws_by_device.pop(key, None)
        if key in self._devices:
            self._devices[key].connected = False
            await self.broadcast(
                {
                    "type": "device_event",
                    "event": "disconnected",
                    "device_id": key,
                    "payload": self._devices[key].model_dump(),
                }
            )

    # ------------------------------------------------------------------
    # Message ingestion
    # ------------------------------------------------------------------

    def _upsert_device(self, device_id: str, transport: str, connected: bool = True) -> tuple[DeviceState, bool]:
        now_ts = time.time()
        existing = self._devices.get(device_id)
        was_new_or_reconnected = existing is None or not existing.connected
        if existing is None:
            state = DeviceState(
                device_id=device_id,
                transport=transport,
                connected=connected,
                last_seen_ts=now_ts,
            )
            self._devices[device_id] = state
            return state, True
        existing.transport = transport
        existing.connected = connected
        existing.last_seen_ts = now_ts
        return existing, was_new_or_reconnected

    def _identify_serial_device(self, device_id: str) -> None:
        if self._serial_worker is None:
            return
        placeholder = f"serial:{self._serial_worker.port}"
        if self._serial_device_id != device_id:
            self._serial_device_id = device_id
            for waiter in self._pending_acks:
                if placeholder in waiter.targets:
                    waiter.targets.discard(placeholder)
                    waiter.targets.add(device_id)

    def _identify_esp_ap_device(self, device_id: str) -> None:
        if self._esp_ap_worker is None:
            return
        placeholder = f"esp-ap:{self._esp_ap_worker.url}"
        if self._esp_ap_device_id != device_id:
            self._esp_ap_device_id = device_id
            for waiter in self._pending_acks:
                if placeholder in waiter.targets:
                    waiter.targets.discard(placeholder)
                    waiter.targets.add(device_id)

    async def ingest_device_message(
        self,
        raw_msg: dict[str, Any],
        transport: str,
        ws: WebSocket | None = None,
    ) -> None:
        msg_type = raw_msg.get("type")
        if msg_type == "sample":
            try:
                sample = DeviceSampleMsg.model_validate(raw_msg)
            except ValidationError as exc:
                logger.warning("Invalid sample message (%s): %s", transport, exc)
                return
            if ws is not None:
                self._identify_device_ws(ws, sample.device_id)
            if transport == "serial":
                self._identify_serial_device(sample.device_id)
            elif transport == "wifi_ap":
                self._identify_esp_ap_device(sample.device_id)
            await self._handle_sample(sample, transport=transport)
            return

        if msg_type == "status":
            try:
                status = DeviceStatusMsg.model_validate(raw_msg)
            except ValidationError as exc:
                logger.warning("Invalid status message (%s): %s", transport, exc)
                return
            if ws is not None:
                self._identify_device_ws(ws, status.device_id)
            if transport == "serial":
                self._identify_serial_device(status.device_id)
            elif transport == "wifi_ap":
                self._identify_esp_ap_device(status.device_id)
            await self._handle_status(status, transport=transport)
            return

        if msg_type == "ack":
            try:
                ack = DeviceAckMsg.model_validate(raw_msg)
            except ValidationError as exc:
                logger.warning("Invalid ack message (%s): %s", transport, exc)
                return
            if ws is not None:
                self._identify_device_ws(ws, ack.device_id)
            if transport == "serial":
                self._identify_serial_device(ack.device_id)
            elif transport == "wifi_ap":
                self._identify_esp_ap_device(ack.device_id)
            await self._handle_ack(ack, transport=transport)
            return

        logger.debug("Ignoring unknown device message type %r from %s", msg_type, transport)

    async def _handle_sample(self, sample: DeviceSampleMsg, transport: str) -> None:
        server_ts = time.time()
        live_elapsed_s = time.monotonic() - self._live_origin_monotonic
        thrust_kgf = grams_to_kgf(sample.thrust_g)

        state, announced = self._upsert_device(sample.device_id, transport=transport, connected=True)
        state.last_seq = sample.seq
        state.last_rate_hz = sample.rate_hz
        state.last_thrust_g = sample.thrust_g
        state.last_thrust_n = sample.thrust_n
        state.tared = sample.tared
        if announced:
            await self.broadcast(
                {
                    "type": "device_event",
                    "event": "connected",
                    "device_id": sample.device_id,
                    "payload": state.model_dump(),
                }
            )

        run_id = self.db.get_active_run_id()
        elapsed_s: float | None = None
        if run_id is not None:
            try:
                elapsed_list = self.db.insert_samples_batch(
                    run_id,
                    [
                        {
                            "seq": sample.seq,
                            "device_id": sample.device_id,
                            "device_ms": sample.device_ms,
                            "server_ts": server_ts,
                            "raw": sample.raw,
                            "thrust_g": sample.thrust_g,
                            "thrust_n": sample.thrust_n,
                            "thrust_kgf": thrust_kgf,
                        }
                    ],
                )
                elapsed_s = elapsed_list[0]
            except ValueError:
                run_id = None

        entry = {
            "device_id": sample.device_id,
            "seq": sample.seq,
            "device_ms": sample.device_ms,
            "live_elapsed_s": live_elapsed_s,
            "elapsed_s": elapsed_s,
            "server_ts": server_ts,
            "raw": sample.raw,
            "thrust_g": sample.thrust_g,
            "thrust_n": sample.thrust_n,
            "thrust_kgf": thrust_kgf,
            "rate_hz": sample.rate_hz,
            "tared": sample.tared,
            "transport": transport,
        }
        self._live_buffer.append(entry)
        await self.broadcast({"type": "sample", "run_id": run_id, "sample": entry})

    async def ingest_http_batch(self, batch: HttpIngestBatchRequest) -> HttpIngestBatchResponse:
        if not batch.samples:
            return HttpIngestBatchResponse(accepted=0, active_run_id=self.db.get_active_run_id())

        now_ts = time.time()
        base_mono = time.monotonic() - self._live_origin_monotonic
        device_id = batch.device_id
        state, announced = self._upsert_device(device_id, transport="http", connected=True)

        db_items: list[dict[str, Any]] = []
        entries: list[dict[str, Any]] = []
        for idx, item in enumerate(batch.samples):
            thrust_kgf = grams_to_kgf(item.thrust_g)
            # Spread mono slightly if multiple samples arrive in same HTTP batch so ordering is strictly monotonic.
            live_elapsed_s = base_mono + idx * 1e-6
            db_items.append(
                {
                    "seq": item.seq,
                    "device_id": device_id,
                    "device_ms": item.device_ms,
                    "server_ts": now_ts,
                    "raw": item.raw,
                    "thrust_g": item.thrust_g,
                    "thrust_n": item.thrust_n,
                    "thrust_kgf": thrust_kgf,
                }
            )
            entries.append(
                {
                    "device_id": device_id,
                    "seq": item.seq,
                    "device_ms": item.device_ms,
                    "live_elapsed_s": live_elapsed_s,
                    "elapsed_s": None,
                    "server_ts": now_ts,
                    "raw": item.raw,
                    "thrust_g": item.thrust_g,
                    "thrust_n": item.thrust_n,
                    "thrust_kgf": thrust_kgf,
                    "rate_hz": item.rate_hz,
                    "tared": item.tared,
                    "transport": "http",
                }
            )

        last = batch.samples[-1]
        state.last_seq = last.seq
        state.last_rate_hz = last.rate_hz
        state.last_thrust_g = last.thrust_g
        state.last_thrust_n = last.thrust_n
        state.tared = last.tared
        if announced:
            await self.broadcast(
                {
                    "type": "device_event",
                    "event": "connected",
                    "device_id": device_id,
                    "payload": state.model_dump(),
                }
            )

        run_id = self.db.get_active_run_id()
        if run_id is not None:
            try:
                elapsed_list = self.db.insert_samples_batch(run_id, db_items)
                for entry, elapsed_s in zip(entries, elapsed_list):
                    entry["elapsed_s"] = elapsed_s
            except ValueError:
                run_id = None

        for entry in entries:
            self._live_buffer.append(entry)
            await self.broadcast({"type": "sample", "run_id": run_id, "sample": entry})

        return HttpIngestBatchResponse(accepted=len(entries), active_run_id=run_id)

    async def _handle_status(self, status: DeviceStatusMsg, transport: str) -> None:
        state, _ = self._upsert_device(
            status.device_id,
            transport=status.transport or transport,
            connected=True,
        )
        state.fw_version = status.fw_version
        state.offset = status.offset
        state.scale_factor = status.scale_factor
        state.tared = status.tared
        state.hx711_ready = status.hx711_ready
        state.rssi = status.rssi
        await self.broadcast(
            {
                "type": "device_event",
                "event": "status",
                "device_id": status.device_id,
                "payload": status.model_dump(),
            }
        )

    async def _handle_ack(self, ack: DeviceAckMsg, transport: str) -> None:
        state, _ = self._upsert_device(ack.device_id, transport=transport, connected=True)
        if ack.ok:
            if ack.offset is not None:
                state.offset = ack.offset
            if ack.scale_factor is not None:
                state.scale_factor = ack.scale_factor
            if ack.cmd in ("tare", "calibrate", "set_calibration"):
                state.tared = True

        for waiter in list(self._pending_acks):
            if waiter.matches(ack):
                waiter.record(ack)

        await self.broadcast(
            {
                "type": "device_event",
                "event": "ack",
                "device_id": ack.device_id,
                "payload": ack.model_dump(),
            }
        )

    # ------------------------------------------------------------------
    # Command routing
    # ------------------------------------------------------------------

    async def send_command(
        self,
        command: dict[str, Any],
        device_id: str | None = None,
        wait_ack: bool = True,
        timeout_s: float | None = None,
    ) -> DeviceCommandResponse:
        cmd = str(command.get("cmd", ""))
        timeout = timeout_s if timeout_s is not None else self.settings.command_ack_timeout_s

        ws_targets: list[tuple[str, WebSocket]] = []
        for key, ws in list(self._ws_by_device.items()):
            if device_id is None or key == device_id:
                ws_targets.append((key, ws))

        send_serial = False
        serial_target_id: str | None = None
        if self._serial_worker is not None and self._serial_worker.is_connected:
            serial_id = self._serial_device_id or f"serial:{self._serial_worker.port}"
            if device_id is None or device_id == serial_id:
                send_serial = True
                serial_target_id = serial_id

        send_sim = False
        if self.simulator.is_running:
            if device_id is None or device_id == self.simulator.device_id:
                send_sim = True

        send_esp_ap = False
        esp_ap_target_id: str | None = None
        if self._esp_ap_worker is not None and self._esp_ap_worker.is_connected:
            esp_ap_id = self._esp_ap_device_id or f"esp-ap:{self._esp_ap_worker.url}"
            if device_id is None or device_id == esp_ap_id:
                send_esp_ap = True
                esp_ap_target_id = esp_ap_id

        sent_to: list[str] = [k for k, _ in ws_targets]
        if send_serial and serial_target_id is not None:
            sent_to.append(serial_target_id)
        if send_esp_ap and esp_ap_target_id is not None:
            sent_to.append(esp_ap_target_id)
        if send_sim:
            sent_to.append(self.simulator.device_id)

        if not sent_to:
            return DeviceCommandResponse(
                ok=False,
                cmd=cmd,
                sent_to=[],
                acks=[],
                message="No connected device matches target",
            )

        should_wait = wait_ack and cmd != "get_status"
        waiter: _PendingAck | None = None
        if should_wait:
            waiter = _PendingAck(cmd=cmd, targets=set(sent_to))
            self._pending_acks.append(waiter)

        failed_targets: list[str] = []
        try:
            for key, ws in ws_targets:
                try:
                    await ws.send_json(command)
                except Exception as exc:
                    logger.warning("Failed to send %s to WS device %s: %s", cmd, key, exc)
                    failed_targets.append(key)
                    if waiter is not None:
                        waiter.targets.discard(key)

            if send_serial and self._serial_worker is not None and serial_target_id is not None:
                if not self._serial_worker.send_command(command):
                    failed_targets.append(serial_target_id)
                    if waiter is not None:
                        waiter.targets.discard(serial_target_id)

            if send_esp_ap and self._esp_ap_worker is not None and esp_ap_target_id is not None:
                if not await self._esp_ap_worker.send_json(command):
                    failed_targets.append(esp_ap_target_id)
                    if waiter is not None:
                        waiter.targets.discard(esp_ap_target_id)

            if send_sim:
                await self.simulator.handle_command(command)

            actual_sent = [t for t in sent_to if t not in failed_targets]
            if not actual_sent:
                return DeviceCommandResponse(
                    ok=False,
                    cmd=cmd,
                    sent_to=[],
                    acks=[],
                    message="Failed to deliver command to target device(s)",
                )

            if not should_wait or waiter is None:
                return DeviceCommandResponse(
                    ok=True,
                    cmd=cmd,
                    sent_to=actual_sent,
                    acks=[],
                    message="Command dispatched",
                )

            if len(waiter.acks) < len(waiter.targets):
                try:
                    await asyncio.wait_for(waiter.event.wait(), timeout=timeout)
                except asyncio.TimeoutError:
                    return DeviceCommandResponse(
                        ok=False,
                        cmd=cmd,
                        sent_to=actual_sent,
                        acks=waiter.acks,
                        message=f"Timed out waiting for ack after {timeout:.1f}s",
                    )

            all_ok = bool(waiter.acks) and all(a.ok for a in waiter.acks)
            message = waiter.acks[0].message if waiter.acks else "No ack received"
            return DeviceCommandResponse(
                ok=all_ok,
                cmd=cmd,
                sent_to=actual_sent,
                acks=waiter.acks,
                message=message,
            )
        finally:
            if waiter is not None and waiter in self._pending_acks:
                self._pending_acks.remove(waiter)

    # ------------------------------------------------------------------
    # Serial & Simulator source management
    # ------------------------------------------------------------------

    def list_ports(self) -> list[SerialPortInfo]:
        return list_serial_ports()

    async def connect_serial(
        self,
        port: str,
        baud: int = 115200,
        serial_instance: Any | None = None,
    ) -> SerialStatusResponse:
        await self.disconnect_serial()
        loop = self._loop or asyncio.get_running_loop()
        worker = SerialWorker(
            port=port,
            baud=baud,
            on_message=lambda msg: self.ingest_device_message(msg, transport="serial"),
            on_disconnect=self._on_serial_disconnect,
            loop=loop,
            serial_instance=serial_instance,
        )
        worker.start()
        self._serial_worker = worker
        self._serial_device_id = None
        worker.send_command({"cmd": "get_status"})
        status = worker.status()
        await self.broadcast(
            {
                "type": "device_event",
                "event": "source_changed",
                "device_id": None,
                "payload": {"serial": status.model_dump()},
            }
        )
        return status

    async def _on_serial_disconnect(self, reason: str) -> None:
        logger.info("Serial disconnected: %s", reason)
        if self._serial_device_id and self._serial_device_id in self._devices:
            self._devices[self._serial_device_id].connected = False
            await self.broadcast(
                {
                    "type": "device_event",
                    "event": "disconnected",
                    "device_id": self._serial_device_id,
                    "payload": self._devices[self._serial_device_id].model_dump(),
                }
            )
        self._serial_device_id = None

    async def disconnect_serial(self) -> SerialStatusResponse:
        worker = self._serial_worker
        self._serial_worker = None
        if worker is not None:
            worker.stop()
        if self._serial_device_id and self._serial_device_id in self._devices:
            self._devices[self._serial_device_id].connected = False
            await self.broadcast(
                {
                    "type": "device_event",
                    "event": "disconnected",
                    "device_id": self._serial_device_id,
                    "payload": self._devices[self._serial_device_id].model_dump(),
                }
            )
        self._serial_device_id = None
        status = SerialStatusResponse(connected=False)
        await self.broadcast(
            {
                "type": "device_event",
                "event": "source_changed",
                "device_id": None,
                "payload": {"serial": status.model_dump()},
            }
        )
        return status

    async def connect_esp_ap(self, url: str = DEFAULT_ESP_AP_URL) -> EspApStatusResponse:
        await self.disconnect_esp_ap()
        worker = EspWsWorker(
            url=url,
            on_message=lambda msg: self.ingest_device_message(msg, transport="wifi_ap"),
            on_disconnect=self._on_esp_ap_disconnect,
        )
        await worker.start()
        self._esp_ap_worker = worker
        self._esp_ap_device_id = None
        status = worker.status()
        await self.broadcast(
            {
                "type": "device_event",
                "event": "source_changed",
                "device_id": None,
                "payload": {"esp_ap": status.model_dump()},
            }
        )
        return status

    async def _on_esp_ap_disconnect(self, reason: str) -> None:
        logger.info("ESP SoftAP WS disconnected: %s", reason)
        if self._esp_ap_device_id and self._esp_ap_device_id in self._devices:
            self._devices[self._esp_ap_device_id].connected = False
            await self.broadcast(
                {
                    "type": "device_event",
                    "event": "disconnected",
                    "device_id": self._esp_ap_device_id,
                    "payload": self._devices[self._esp_ap_device_id].model_dump(),
                }
            )
        self._esp_ap_device_id = None

    async def disconnect_esp_ap(self) -> EspApStatusResponse:
        worker = self._esp_ap_worker
        prev_url = worker.url if worker is not None else DEFAULT_ESP_AP_URL
        self._esp_ap_worker = None
        if worker is not None:
            await worker.stop()
        if self._esp_ap_device_id and self._esp_ap_device_id in self._devices:
            self._devices[self._esp_ap_device_id].connected = False
            await self.broadcast(
                {
                    "type": "device_event",
                    "event": "disconnected",
                    "device_id": self._esp_ap_device_id,
                    "payload": self._devices[self._esp_ap_device_id].model_dump(),
                }
            )
        self._esp_ap_device_id = None
        status = EspApStatusResponse(connected=False, url=prev_url)
        await self.broadcast(
            {
                "type": "device_event",
                "event": "source_changed",
                "device_id": None,
                "payload": {"esp_ap": status.model_dump()},
            }
        )
        return status

    async def start_simulator(self, req: SimulatorStartRequest) -> SimulatorStatusResponse:
        status = await self.simulator.start(
            profile=req.profile,
            rate_hz=req.rate_hz,
            peak_thrust_g=req.peak_thrust_g,
            noise_g=req.noise_g,
            initial_throttle=req.initial_throttle,
            device_id=req.device_id,
            offset=req.offset,
            scale_factor=req.scale_factor,
        )
        await self.broadcast(
            {
                "type": "device_event",
                "event": "source_changed",
                "device_id": self.simulator.device_id,
                "payload": {"simulator": status.model_dump()},
            }
        )
        return status

    async def stop_simulator(self) -> SimulatorStatusResponse:
        dev_id = self.simulator.device_id
        status = await self.simulator.stop()
        if dev_id in self._devices:
            self._devices[dev_id].connected = False
            await self.broadcast(
                {
                    "type": "device_event",
                    "event": "disconnected",
                    "device_id": dev_id,
                    "payload": self._devices[dev_id].model_dump(),
                }
            )
        await self.broadcast(
            {
                "type": "device_event",
                "event": "source_changed",
                "device_id": dev_id,
                "payload": {"simulator": status.model_dump()},
            }
        )
        return status

    async def set_simulator_throttle(self, throttle: float) -> SimulatorStatusResponse:
        status = self.simulator.set_throttle(throttle)
        await self.broadcast(
            {
                "type": "device_event",
                "event": "source_changed",
                "device_id": self.simulator.device_id,
                "payload": {"simulator": status.model_dump()},
            }
        )
        return status

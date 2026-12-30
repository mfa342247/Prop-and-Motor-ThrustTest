"""Built-in async Motor/Propeller Thrust Stand Simulator."""

from __future__ import annotations

import asyncio
import logging
import math
import random
import time
from collections.abc import Awaitable, Callable
from typing import Any, Literal

from ..calibration import grams_to_newtons, raw_to_grams
from ..protocol import DeviceAckMsg, DeviceStatusMsg, SimulatorStatusResponse

logger = logging.getLogger(__name__)

SimProfile = Literal["step_sweep", "ramp_hold", "manual_throttle"]
EmitSampleFn = Callable[[dict[str, Any]], Awaitable[None]]
EmitStatusFn = Callable[[dict[str, Any]], Awaitable[None]]
EmitAckFn = Callable[[dict[str, Any]], Awaitable[None]]


class ThrustSimulator:
    """Simulates an ESP8266 + HX711 thrust stand with first-order motor spool dynamics."""

    def __init__(
        self,
        on_sample: EmitSampleFn,
        on_status: EmitStatusFn,
        on_ack: EmitAckFn,
    ) -> None:
        self._on_sample = on_sample
        self._on_status = on_status
        self._on_ack = on_ack

        self._task: asyncio.Task[None] | None = None
        self._running = False
        self._seq = 0
        self._start_monotonic = 0.0
        self._last_step_monotonic = 0.0

        self.device_id = "sim-thrust-01"
        self.fw_version = "sim-1.0.0"
        self.profile: SimProfile = "step_sweep"
        self.rate_hz = 50.0
        self.peak_thrust_g = 1200.0
        self.noise_g = 1.5
        self.tau_s = 0.22

        self.offset = 838860
        self.scale_factor = 420.5
        self._true_scale_factor = 420.5
        self._tare_bias_g = 0.0
        self.tared = True

        self.target_throttle = 0.0
        self.actual_throttle = 0.0
        self._manual_throttle = 0.0

    @property
    def is_running(self) -> bool:
        return self._running and self._task is not None and not self._task.done()

    def status(self) -> SimulatorStatusResponse:
        return SimulatorStatusResponse(
            running=self.is_running,
            device_id=self.device_id,
            profile=self.profile,
            rate_hz=self.rate_hz,
            peak_thrust_g=self.peak_thrust_g,
            noise_g=self.noise_g,
            target_throttle=round(self.target_throttle, 4),
            actual_throttle=round(self.actual_throttle, 4),
            offset=self.offset,
            scale_factor=self.scale_factor,
            tared=self.tared,
        )

    def build_status_msg(self) -> DeviceStatusMsg:
        return DeviceStatusMsg(
            type="status",
            device_id=self.device_id,
            fw_version=self.fw_version,
            offset=self.offset,
            scale_factor=self.scale_factor,
            tared=self.tared,
            hx711_ready=True,
            transport="simulator",
            rssi=None,
        )

    async def start(
        self,
        profile: SimProfile = "step_sweep",
        rate_hz: float = 50.0,
        peak_thrust_g: float = 1200.0,
        noise_g: float = 1.5,
        initial_throttle: float = 0.0,
        device_id: str = "sim-thrust-01",
        offset: int = 838860,
        scale_factor: float = 420.5,
    ) -> SimulatorStatusResponse:
        if scale_factor == 0.0 or not math.isfinite(scale_factor):
            raise ValueError("scale_factor must be finite and non-zero")
        if rate_hz < 1.0 or rate_hz > 100.0:
            raise ValueError("rate_hz must be between 1.0 and 100.0")
        if peak_thrust_g <= 0.0:
            raise ValueError("peak_thrust_g must be > 0")

        await self.stop()

        self.device_id = device_id
        self.profile = profile
        self.rate_hz = float(rate_hz)
        self.peak_thrust_g = float(peak_thrust_g)
        self.noise_g = float(noise_g)
        self.offset = int(offset)
        self.scale_factor = float(scale_factor)
        self._true_scale_factor = float(scale_factor)
        self._tare_bias_g = 0.0
        self.tared = True
        self._manual_throttle = max(0.0, min(1.0, float(initial_throttle)))
        self.target_throttle = self._manual_throttle if profile == "manual_throttle" else 0.0
        self.actual_throttle = self.target_throttle
        self._seq = 0
        self._start_monotonic = time.monotonic()
        self._last_step_monotonic = self._start_monotonic
        self._running = True

        await self._on_status(self.build_status_msg().model_dump())
        self._task = asyncio.create_task(self._run_loop(), name="thrust-simulator")
        return self.status()

    async def stop(self) -> SimulatorStatusResponse:
        self._running = False
        task = self._task
        self._task = None
        if task is not None:
            task.cancel()
            try:
                await task
            except asyncio.CancelledError:
                pass
        return self.status()

    def set_throttle(self, throttle: float) -> SimulatorStatusResponse:
        clamped = max(0.0, min(1.0, float(throttle)))
        self._manual_throttle = clamped
        self.profile = "manual_throttle"
        self.target_throttle = clamped
        return self.status()

    def _profile_target(self, elapsed_s: float) -> float:
        if self.profile == "manual_throttle":
            return self._manual_throttle
        if self.profile == "ramp_hold":
            phase = elapsed_s % 10.0
            if phase < 4.0:
                return phase / 4.0
            if phase < 6.0:
                return 1.0
            if phase < 9.0:
                return max(0.0, 1.0 - (phase - 6.0) / 3.0)
            return 0.0
        # Default: step_sweep (idle -> 25% -> 50% -> 75% -> 100% -> spin-down)
        phase = elapsed_s % 11.5
        if phase < 1.5:
            return 0.0
        if phase < 3.5:
            return 0.25
        if phase < 5.5:
            return 0.50
        if phase < 7.5:
            return 0.75
        if phase < 9.5:
            return 1.00
        return 0.0

    def _device_ms(self) -> int:
        if self._start_monotonic == 0.0:
            return int(time.monotonic() * 1000.0) & 0xFFFFFFFF
        return int((time.monotonic() - self._start_monotonic) * 1000.0) & 0xFFFFFFFF

    def _sample_raw_and_thrust(self) -> tuple[int, float, float]:
        aero_g = self.peak_thrust_g * (self.actual_throttle ** 1.85)
        noise = random.gauss(0.0, self.noise_g) if self.noise_g > 0.0 else 0.0
        physical_g = aero_g + self._tare_bias_g + noise
        raw = int(round(self.offset + physical_g * self._true_scale_factor))
        thrust_g = raw_to_grams(raw, self.offset, self.scale_factor)
        thrust_n = grams_to_newtons(thrust_g)
        return raw, round(thrust_g, 4), round(thrust_n, 6)

    async def _run_loop(self) -> None:
        period = 1.0 / self.rate_hz
        next_tick = time.monotonic()
        try:
            while self._running:
                now = time.monotonic()
                dt = max(0.0, now - self._last_step_monotonic)
                self._last_step_monotonic = now
                elapsed = now - self._start_monotonic

                self.target_throttle = self._profile_target(elapsed)
                alpha = 1.0 - math.exp(-dt / self.tau_s) if dt > 0.0 else 0.0
                self.actual_throttle += (self.target_throttle - self.actual_throttle) * alpha

                raw, thrust_g, thrust_n = self._sample_raw_and_thrust()
                sample = {
                    "type": "sample",
                    "device_id": self.device_id,
                    "seq": self._seq,
                    "device_ms": self._device_ms(),
                    "raw": raw,
                    "thrust_g": thrust_g,
                    "thrust_n": thrust_n,
                    "rate_hz": round(self.rate_hz, 2),
                    "tared": self.tared,
                }
                self._seq += 1
                await self._on_sample(sample)

                next_tick += period
                sleep_s = next_tick - time.monotonic()
                if sleep_s > 0.0:
                    await asyncio.sleep(sleep_s)
                else:
                    # Resync if event loop stalled briefly.
                    next_tick = time.monotonic()
                    await asyncio.sleep(0)
        except asyncio.CancelledError:
            raise
        except Exception:
            logger.exception("ThrustSimulator loop crashed")
            self._running = False

    async def handle_command(self, command: dict[str, Any]) -> None:
        """Process a backend -> device command and emit matching ack/status."""
        cmd = str(command.get("cmd", ""))
        if cmd == "tare":
            aero_g = self.peak_thrust_g * (self.actual_throttle ** 1.85)
            new_offset = int(round(self.offset + (aero_g + self._tare_bias_g) * self._true_scale_factor))
            self.offset = new_offset
            self._tare_bias_g = -aero_g
            self.tared = True
            ack = DeviceAckMsg(
                type="ack",
                device_id=self.device_id,
                cmd="tare",
                ok=True,
                offset=self.offset,
                scale_factor=self.scale_factor,
                device_ms=self._device_ms(),
                message="Tare completed",
            )
            await self._on_ack(ack.model_dump())
            return

        if cmd == "calibrate":
            known_weight_g = float(command.get("known_weight_g", 0.0))
            if known_weight_g <= 0.0 or not math.isfinite(known_weight_g):
                ack = DeviceAckMsg(
                    type="ack",
                    device_id=self.device_id,
                    cmd="calibrate",
                    ok=False,
                    offset=self.offset,
                    scale_factor=self.scale_factor,
                    device_ms=self._device_ms(),
                    message="known_weight_g must be > 0",
                )
            else:
                # Simulate known calibration weight placed on the load cell.
                mean_raw = self.offset + known_weight_g * self._true_scale_factor
                new_scale = (mean_raw - self.offset) / known_weight_g
                if new_scale == 0.0:
                    ack = DeviceAckMsg(
                        type="ack",
                        device_id=self.device_id,
                        cmd="calibrate",
                        ok=False,
                        offset=self.offset,
                        scale_factor=self.scale_factor,
                        device_ms=self._device_ms(),
                        message="Calibration failed: zero delta",
                    )
                else:
                    self.scale_factor = float(new_scale)
                    self.tared = True
                    ack = DeviceAckMsg(
                        type="ack",
                        device_id=self.device_id,
                        cmd="calibrate",
                        ok=True,
                        offset=self.offset,
                        scale_factor=self.scale_factor,
                        device_ms=self._device_ms(),
                        message="Calibration completed",
                    )
            await self._on_ack(ack.model_dump())
            return

        if cmd == "set_calibration":
            scale_factor = float(command.get("scale_factor", 0.0))
            offset = int(command.get("offset", self.offset))
            if scale_factor == 0.0 or not math.isfinite(scale_factor):
                ack = DeviceAckMsg(
                    type="ack",
                    device_id=self.device_id,
                    cmd="set_calibration",
                    ok=False,
                    offset=self.offset,
                    scale_factor=self.scale_factor,
                    device_ms=self._device_ms(),
                    message="scale_factor must be non-zero",
                )
            else:
                self.offset = offset
                self.scale_factor = scale_factor
                self._true_scale_factor = scale_factor
                self._tare_bias_g = 0.0
                self.tared = True
                ack = DeviceAckMsg(
                    type="ack",
                    device_id=self.device_id,
                    cmd="set_calibration",
                    ok=True,
                    offset=self.offset,
                    scale_factor=self.scale_factor,
                    device_ms=self._device_ms(),
                    message="Calibration updated",
                )
            await self._on_ack(ack.model_dump())
            return

        if cmd == "get_status":
            await self._on_status(self.build_status_msg().model_dump())
            return

        if cmd == "ping":
            ack = DeviceAckMsg(
                type="ack",
                device_id=self.device_id,
                cmd="ping",
                ok=True,
                device_ms=self._device_ms(),
                message="pong",
            )
            await self._on_ack(ack.model_dump())
            return

        ack = DeviceAckMsg(
            type="ack",
            device_id=self.device_id,
            cmd=cmd or "unknown",
            ok=False,
            device_ms=self._device_ms(),
            message=f"Unknown command: {cmd}",
        )
        await self._on_ack(ack.model_dump())

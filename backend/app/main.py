"""FastAPI application factory and REST/WebSocket routes."""

from __future__ import annotations

import csv
import io
import json
import logging
from contextlib import asynccontextmanager
from typing import Any

from fastapi import Body, FastAPI, HTTPException, Query, Request, WebSocket, WebSocketDisconnect
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse, Response

from .calibration import ThrustUnit, convert_thrust_unit, downsample_series
from .config import Settings
from .db import ThrustDatabase
from .ingest.hub import ThrustHub
from .protocol import (
    CalibrationProfile,
    CalibrationProfileActivateRequest,
    CalibrationProfileActivateResponse,
    CalibrationProfileCreate,
    DeviceCalibrateRequest,
    DeviceCommandResponse,
    DevicePingRequest,
    DeviceSetCalibrationRequest,
    DeviceTareRequest,
    EspApConnectRequest,
    EspApStatusResponse,
    GraphPoint,
    HealthResponse,
    HttpIngestBatchRequest,
    HttpIngestBatchResponse,
    LiveRecentResponse,
    RunExportJsonResponse,
    RunGraphResponse,
    RunStartRequest,
    RunSummary,
    SerialConnectRequest,
    SerialPortInfo,
    SerialStatusResponse,
    SimulatorStartRequest,
    SimulatorStatusResponse,
    SimulatorThrottleRequest,
    SystemStatusResponse,
)

logger = logging.getLogger(__name__)


def _get_hub(request: Request) -> ThrustHub:
    return request.app.state.hub


def create_app(settings: Settings | None = None) -> FastAPI:
    """Create and configure a FastAPI instance for the Thrust Test backend."""
    cfg = settings or Settings()

    @asynccontextmanager
    async def lifespan(app: FastAPI):
        db = ThrustDatabase(cfg.resolved_db_path())
        hub = ThrustHub(db=db, settings=cfg)
        app.state.settings = cfg
        app.state.db = db
        app.state.hub = hub
        await hub.startup()
        try:
            yield
        finally:
            await hub.shutdown()
            db.close()

    app = FastAPI(
        title="Prop & Motor Thrust Test API",
        version="1.0.0",
        description="ESP8266 + HX711 propeller/motor thrust measurement backend",
        lifespan=lifespan,
    )

    app.add_middleware(
        CORSMiddleware,
        allow_origins=cfg.cors_origins,
        allow_credentials=True,
        allow_methods=["*"],
        allow_headers=["*"],
    )

    # ------------------------------------------------------------------
    # Health & Status
    # ------------------------------------------------------------------

    @app.get("/api/v1/health", response_model=HealthResponse, tags=["system"])
    async def health(request: Request) -> HealthResponse:
        hub = _get_hub(request)
        sources = hub.sources_status()
        return HealthResponse(
            status="ok",
            active_run_id=hub.active_run_id,
            connected_devices=hub.connected_device_count(),
            serial_connected=sources.serial.connected,
            simulator_running=sources.simulator.running,
            esp_ap_connected=sources.esp_ap.connected,
        )

    @app.get("/api/v1/status", response_model=SystemStatusResponse, tags=["system"])
    async def status(request: Request) -> SystemStatusResponse:
        return _get_hub(request).system_status()

    # ------------------------------------------------------------------
    # Device WebSocket & HTTP Batch Ingest
    # ------------------------------------------------------------------

    @app.websocket("/ws/device")
    async def ws_device(websocket: WebSocket) -> None:
        hub: ThrustHub = websocket.app.state.hub
        await websocket.accept()
        await hub.register_device_ws(websocket)
        try:
            # Request initial device status on connect.
            try:
                await websocket.send_json({"cmd": "get_status"})
            except Exception:
                pass
            while True:
                raw_text = await websocket.receive_text()
                try:
                    msg = json.loads(raw_text)
                except json.JSONDecodeError:
                    logger.debug("Ignoring malformed JSON on /ws/device: %r", raw_text[:120])
                    continue
                if isinstance(msg, dict):
                    await hub.ingest_device_message(msg, transport="wifi", ws=websocket)
        except WebSocketDisconnect:
            pass
        except Exception as exc:
            logger.debug("Device WS closed with error: %s", exc)
        finally:
            await hub.unregister_device_ws(websocket)

    @app.post("/api/v1/ingest", response_model=HttpIngestBatchResponse, tags=["ingest"])
    async def http_ingest(payload: HttpIngestBatchRequest, request: Request) -> HttpIngestBatchResponse:
        return await _get_hub(request).ingest_http_batch(payload)

    # ------------------------------------------------------------------
    # Live Frontend WebSocket & Ring Buffer Query
    # ------------------------------------------------------------------

    @app.websocket("/ws/live")
    async def ws_live(websocket: WebSocket) -> None:
        hub: ThrustHub = websocket.app.state.hub
        await websocket.accept()
        try:
            await hub.register_live_client(websocket)
            while True:
                # Keep socket alive; ignore optional client keepalive messages.
                await websocket.receive_text()
        except WebSocketDisconnect:
            pass
        except Exception:
            pass
        finally:
            hub.unregister_live_client(websocket)

    @app.get("/api/v1/live/recent", response_model=LiveRecentResponse, tags=["live"])
    async def live_recent(
        request: Request,
        seconds: float = Query(default=30.0, gt=0.0, le=3600.0),
        max_points: int = Query(default=1000, ge=1, le=50000),
        unit: ThrustUnit = Query(default="g"),
    ) -> LiveRecentResponse:
        return _get_hub(request).get_live_recent(seconds=seconds, max_points=max_points, unit=unit)

    # ------------------------------------------------------------------
    # Device Commands
    # ------------------------------------------------------------------

    async def _dispatch_command_or_503(
        hub: ThrustHub,
        command: dict[str, Any],
        device_id: str | None,
        wait_ack: bool,
        timeout_s: float,
    ) -> DeviceCommandResponse:
        result = await hub.send_command(
            command=command,
            device_id=device_id,
            wait_ack=wait_ack,
            timeout_s=timeout_s,
        )
        if not result.sent_to:
            raise HTTPException(status_code=503, detail=result.message or "No connected device")
        return result

    @app.post("/api/v1/device/tare", response_model=DeviceCommandResponse, tags=["device"])
    async def device_tare(
        request: Request,
        payload: DeviceTareRequest = Body(default_factory=DeviceTareRequest),
    ) -> DeviceCommandResponse:
        hub = _get_hub(request)
        return await _dispatch_command_or_503(
            hub=hub,
            command={"cmd": "tare", "samples": payload.samples},
            device_id=payload.device_id,
            wait_ack=payload.wait_ack,
            timeout_s=payload.timeout_s,
        )

    @app.post("/api/v1/device/calibrate", response_model=DeviceCommandResponse, tags=["device"])
    async def device_calibrate(
        request: Request,
        payload: DeviceCalibrateRequest,
    ) -> DeviceCommandResponse:
        hub = _get_hub(request)
        return await _dispatch_command_or_503(
            hub=hub,
            command={
                "cmd": "calibrate",
                "known_weight_g": payload.known_weight_g,
                "samples": payload.samples,
            },
            device_id=payload.device_id,
            wait_ack=payload.wait_ack,
            timeout_s=payload.timeout_s,
        )

    @app.post("/api/v1/device/set_calibration", response_model=DeviceCommandResponse, tags=["device"])
    async def device_set_calibration(
        request: Request,
        payload: DeviceSetCalibrationRequest,
    ) -> DeviceCommandResponse:
        hub = _get_hub(request)
        return await _dispatch_command_or_503(
            hub=hub,
            command={
                "cmd": "set_calibration",
                "offset": payload.offset,
                "scale_factor": payload.scale_factor,
                "save": payload.save,
            },
            device_id=payload.device_id,
            wait_ack=payload.wait_ack,
            timeout_s=payload.timeout_s,
        )

    @app.post("/api/v1/device/ping", response_model=DeviceCommandResponse, tags=["device"])
    async def device_ping(
        request: Request,
        payload: DevicePingRequest = Body(default_factory=DevicePingRequest),
    ) -> DeviceCommandResponse:
        hub = _get_hub(request)
        return await _dispatch_command_or_503(
            hub=hub,
            command={"cmd": "ping"},
            device_id=payload.device_id,
            wait_ack=payload.wait_ack,
            timeout_s=payload.timeout_s,
        )

    # ------------------------------------------------------------------
    # Calibration Profiles
    # ------------------------------------------------------------------

    @app.get("/api/v1/calibration/profiles", response_model=list[CalibrationProfile], tags=["calibration"])
    async def list_calibration_profiles(request: Request) -> list[CalibrationProfile]:
        rows = _get_hub(request).db.list_calibration_profiles()
        return [CalibrationProfile(**r) for r in rows]

    @app.post(
        "/api/v1/calibration/profiles",
        response_model=CalibrationProfile,
        status_code=201,
        tags=["calibration"],
    )
    async def create_calibration_profile(
        request: Request,
        payload: CalibrationProfileCreate,
    ) -> CalibrationProfile:
        hub = _get_hub(request)
        try:
            row = hub.db.create_calibration_profile(
                name=payload.name,
                offset=payload.offset,
                scale_factor=payload.scale_factor,
                activate=payload.activate,
            )
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
        if payload.activate and hub.connected_device_count() > 0:
            await hub.send_command(
                command={
                    "cmd": "set_calibration",
                    "offset": row["offset"],
                    "scale_factor": row["scale_factor"],
                    "save": True,
                },
                wait_ack=False,
            )
        return CalibrationProfile(**row)

    @app.post(
        "/api/v1/calibration/profiles/{profile_id}/activate",
        response_model=CalibrationProfileActivateResponse,
        tags=["calibration"],
    )
    async def activate_calibration_profile(
        profile_id: int,
        request: Request,
        payload: CalibrationProfileActivateRequest = Body(default_factory=CalibrationProfileActivateRequest),
    ) -> CalibrationProfileActivateResponse:
        hub = _get_hub(request)
        row = hub.db.activate_calibration_profile(profile_id)
        if row is None:
            raise HTTPException(status_code=404, detail=f"Calibration profile {profile_id} not found")
        cmd_result: DeviceCommandResponse | None = None
        if payload.push_to_device and hub.connected_device_count() > 0:
            cmd_result = await hub.send_command(
                command={
                    "cmd": "set_calibration",
                    "offset": row["offset"],
                    "scale_factor": row["scale_factor"],
                    "save": payload.save,
                },
                device_id=payload.device_id,
                wait_ack=True,
                timeout_s=hub.settings.command_ack_timeout_s,
            )
        return CalibrationProfileActivateResponse(
            profile=CalibrationProfile(**row),
            command_result=cmd_result,
        )

    # ------------------------------------------------------------------
    # Test Runs & Analytics
    # ------------------------------------------------------------------

    @app.post("/api/v1/runs/start", response_model=RunSummary, status_code=201, tags=["runs"])
    async def start_run(
        request: Request,
        payload: RunStartRequest = Body(default_factory=RunStartRequest),
    ) -> RunSummary:
        hub = _get_hub(request)
        try:
            run = hub.db.start_run(
                name=payload.name,
                motor_name=payload.motor_name,
                prop_name=payload.prop_name,
                battery_info=payload.battery_info,
                notes=payload.notes,
            )
        except RuntimeError as exc:
            raise HTTPException(status_code=409, detail=str(exc)) from exc
        summary = RunSummary(**run)
        await hub.broadcast({"type": "run_event", "event": "started", "run": summary.model_dump()})
        return summary

    @app.post("/api/v1/runs/stop", response_model=RunSummary, tags=["runs"])
    async def stop_active_run(request: Request) -> RunSummary:
        hub = _get_hub(request)
        run = hub.db.stop_run()
        if run is None:
            raise HTTPException(status_code=409, detail="No active recording run")
        summary = RunSummary(**run)
        await hub.broadcast({"type": "run_event", "event": "stopped", "run": summary.model_dump()})
        return summary

    @app.post("/api/v1/runs/{run_id}/stop", response_model=RunSummary, tags=["runs"])
    async def stop_run_by_id(run_id: int, request: Request) -> RunSummary:
        hub = _get_hub(request)
        existing = hub.db.get_run(run_id)
        if existing is None:
            raise HTTPException(status_code=404, detail=f"Run {run_id} not found")
        if existing["status"] == "completed":
            return RunSummary(**existing)
        run = hub.db.stop_run(run_id=run_id)
        assert run is not None
        summary = RunSummary(**run)
        await hub.broadcast({"type": "run_event", "event": "stopped", "run": summary.model_dump()})
        return summary

    @app.get("/api/v1/runs", response_model=list[RunSummary], tags=["runs"])
    async def list_runs(
        request: Request,
        limit: int = Query(default=200, ge=1, le=1000),
        offset: int = Query(default=0, ge=0),
    ) -> list[RunSummary]:
        rows = _get_hub(request).db.list_runs(limit=limit, offset=offset)
        return [RunSummary(**r) for r in rows]

    @app.get("/api/v1/runs/{run_id}", response_model=RunSummary, tags=["runs"])
    async def get_run(run_id: int, request: Request) -> RunSummary:
        row = _get_hub(request).db.get_run(run_id)
        if row is None:
            raise HTTPException(status_code=404, detail=f"Run {run_id} not found")
        return RunSummary(**row)

    @app.delete("/api/v1/runs/{run_id}", tags=["runs"])
    async def delete_run(run_id: int, request: Request) -> dict[str, Any]:
        hub = _get_hub(request)
        existing = hub.db.get_run(run_id)
        if existing is None:
            raise HTTPException(status_code=404, detail=f"Run {run_id} not found")
        hub.db.delete_run(run_id)
        await hub.broadcast({"type": "run_event", "event": "deleted", "run": existing})
        return {"deleted": True, "id": run_id}

    @app.get("/api/v1/runs/{run_id}/graph", response_model=RunGraphResponse, tags=["runs"])
    async def run_graph(
        run_id: int,
        request: Request,
        unit: ThrustUnit = Query(default="g"),
        max_points: int = Query(default=2000, ge=1, le=50000),
    ) -> RunGraphResponse:
        hub = _get_hub(request)
        run = hub.db.get_run(run_id)
        if run is None:
            raise HTTPException(status_code=404, detail=f"Run {run_id} not found")
        samples = hub.db.get_run_samples(run_id)
        total = len(samples)
        downsampled_flag = total > max_points
        selected = (
            downsample_series(samples, max_points=max_points, value_key="thrust_g", time_key="elapsed_s")
            if downsampled_flag
            else samples
        )
        points = [
            GraphPoint(
                elapsed_s=s["elapsed_s"],
                thrust=convert_thrust_unit(s["thrust_g"], unit),
                thrust_g=s["thrust_g"],
                thrust_n=s["thrust_n"],
                thrust_kgf=s["thrust_kgf"],
                raw=s["raw"],
                seq=s["seq"],
                device_ms=s["device_ms"],
            )
            for s in selected
        ]
        return RunGraphResponse(
            run=RunSummary(**run),
            unit=unit,
            total_samples=total,
            returned_points=len(points),
            downsampled=downsampled_flag,
            points=points,
        )

    @app.get("/api/v1/runs/{run_id}/export.csv", tags=["runs"])
    async def export_run_csv(run_id: int, request: Request) -> Response:
        hub = _get_hub(request)
        run = hub.db.get_run(run_id)
        if run is None:
            raise HTTPException(status_code=404, detail=f"Run {run_id} not found")
        samples = hub.db.get_run_samples(run_id)
        buf = io.StringIO()
        writer = csv.writer(buf)
        writer.writerow(
            [
                "elapsed_s",
                "device_ms",
                "seq",
                "device_id",
                "server_ts",
                "raw",
                "thrust_g",
                "thrust_n",
                "thrust_kgf",
            ]
        )
        for s in samples:
            writer.writerow(
                [
                    s["elapsed_s"],
                    s["device_ms"],
                    s["seq"],
                    s["device_id"],
                    s["server_ts"],
                    s["raw"],
                    s["thrust_g"],
                    s["thrust_n"],
                    s["thrust_kgf"],
                ]
            )
        return Response(
            content=buf.getvalue(),
            media_type="text/csv; charset=utf-8",
            headers={"Content-Disposition": f'attachment; filename="thrust_run_{run_id}.csv"'},
        )

    @app.get("/api/v1/runs/{run_id}/export.json", response_model=RunExportJsonResponse, tags=["runs"])
    async def export_run_json(run_id: int, request: Request) -> JSONResponse:
        hub = _get_hub(request)
        run = hub.db.get_run(run_id)
        if run is None:
            raise HTTPException(status_code=404, detail=f"Run {run_id} not found")
        samples = hub.db.get_run_samples(run_id)
        payload = RunExportJsonResponse(run=RunSummary(**run), samples=samples)
        return JSONResponse(
            content=payload.model_dump(),
            headers={"Content-Disposition": f'attachment; filename="thrust_run_{run_id}.json"'},
        )

    # ------------------------------------------------------------------
    # Sources: USB Serial & Built-in Simulator
    # ------------------------------------------------------------------

    @app.get("/api/v1/sources/serial/ports", response_model=list[SerialPortInfo], tags=["sources"])
    async def serial_ports(request: Request) -> list[SerialPortInfo]:
        return _get_hub(request).list_ports()

    @app.post("/api/v1/sources/serial/connect", response_model=SerialStatusResponse, tags=["sources"])
    async def serial_connect(request: Request, payload: SerialConnectRequest) -> SerialStatusResponse:
        hub = _get_hub(request)
        try:
            return await hub.connect_serial(port=payload.port, baud=payload.baud)
        except Exception as exc:
            raise HTTPException(status_code=400, detail=f"Failed to open serial port {payload.port}: {exc}") from exc

    @app.post("/api/v1/sources/serial/disconnect", response_model=SerialStatusResponse, tags=["sources"])
    async def serial_disconnect(request: Request) -> SerialStatusResponse:
        return await _get_hub(request).disconnect_serial()

    @app.post("/api/v1/sources/esp-ap/connect", response_model=EspApStatusResponse, tags=["sources"])
    async def esp_ap_connect(
        request: Request,
        payload: EspApConnectRequest = Body(default_factory=EspApConnectRequest),
    ) -> EspApStatusResponse:
        hub = _get_hub(request)
        try:
            return await hub.connect_esp_ap(url=payload.url)
        except Exception as exc:
            raise HTTPException(status_code=400, detail=f"Failed to connect to ESP SoftAP {payload.url}: {exc}") from exc

    @app.post("/api/v1/sources/esp-ap/disconnect", response_model=EspApStatusResponse, tags=["sources"])
    async def esp_ap_disconnect(request: Request) -> EspApStatusResponse:
        return await _get_hub(request).disconnect_esp_ap()

    @app.post("/api/v1/sources/simulator/start", response_model=SimulatorStatusResponse, tags=["sources"])
    async def simulator_start(
        request: Request,
        payload: SimulatorStartRequest = Body(default_factory=SimulatorStartRequest),
    ) -> SimulatorStatusResponse:
        try:
            return await _get_hub(request).start_simulator(payload)
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc

    @app.post("/api/v1/sources/simulator/stop", response_model=SimulatorStatusResponse, tags=["sources"])
    async def simulator_stop(request: Request) -> SimulatorStatusResponse:
        return await _get_hub(request).stop_simulator()

    @app.post("/api/v1/sources/simulator/throttle", response_model=SimulatorStatusResponse, tags=["sources"])
    async def simulator_throttle(
        request: Request,
        payload: SimulatorThrottleRequest,
    ) -> SimulatorStatusResponse:
        return await _get_hub(request).set_simulator_throttle(payload.throttle)

    return app


app = create_app()

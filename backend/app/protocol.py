"""Unified wire protocol models and REST/WebSocket API schemas."""

from __future__ import annotations

import math
from typing import Annotated, Any, Literal

from pydantic import BaseModel, ConfigDict, Field, field_validator

from .calibration import ThrustUnit


def _check_nonzero_finite(value: float) -> float:
    if not math.isfinite(value) or value == 0.0:
        raise ValueError("scale_factor must be finite and non-zero")
    return float(value)


# ---------------------------------------------------------------------------
# Device -> Backend Unified Wire Protocol (Serial JSONL / WS /ws/device)
# ---------------------------------------------------------------------------


class DeviceSampleMsg(BaseModel):
    """Telemetry sample emitted by ESP8266 or simulator."""

    model_config = ConfigDict(extra="ignore")

    type: Literal["sample"] = "sample"
    device_id: str = Field(min_length=1, max_length=128)
    seq: int = Field(ge=0)
    device_ms: int = Field(ge=0)
    raw: int
    thrust_g: float
    thrust_n: float
    rate_hz: float = Field(default=0.0, ge=0.0)
    tared: bool = False


class DeviceStatusMsg(BaseModel):
    """Device health and calibration status message."""

    model_config = ConfigDict(extra="ignore")

    type: Literal["status"] = "status"
    device_id: str = Field(min_length=1, max_length=128)
    fw_version: str = "unknown"
    offset: int = 0
    scale_factor: float = 1.0
    tared: bool = False
    hx711_ready: bool = True
    transport: Literal["wifi", "serial", "http", "simulator"] | str = "wifi"
    rssi: int | None = None


class DeviceAckMsg(BaseModel):
    """Command acknowledgment emitted by device."""

    model_config = ConfigDict(extra="ignore")

    type: Literal["ack"] = "ack"
    device_id: str = Field(min_length=1, max_length=128)
    cmd: str = Field(min_length=1)
    ok: bool
    offset: int | None = None
    scale_factor: float | None = None
    device_ms: int | None = None
    message: str = ""


class HttpIngestSampleItem(BaseModel):
    """Single sample inside POST /api/v1/ingest batch payload."""

    model_config = ConfigDict(extra="ignore")

    seq: int = Field(ge=0)
    device_ms: int = Field(ge=0)
    raw: int
    thrust_g: float
    thrust_n: float
    rate_hz: float = Field(default=0.0, ge=0.0)
    tared: bool = False


class HttpIngestBatchRequest(BaseModel):
    """HTTP batch ingest fallback payload."""

    model_config = ConfigDict(extra="ignore")

    device_id: str = Field(min_length=1, max_length=128)
    samples: list[HttpIngestSampleItem] = Field(default_factory=list, max_length=5000)


class HttpIngestBatchResponse(BaseModel):
    """Response for POST /api/v1/ingest."""

    accepted: int
    active_run_id: int | None = None


# ---------------------------------------------------------------------------
# Backend -> Device Commands
# ---------------------------------------------------------------------------


class TareCommand(BaseModel):
    cmd: Literal["tare"] = "tare"
    samples: int = Field(default=20, ge=1, le=500)


class CalibrateCommand(BaseModel):
    cmd: Literal["calibrate"] = "calibrate"
    known_weight_g: float = Field(gt=0.0)
    samples: int = Field(default=20, ge=1, le=500)


class SetCalibrationCommand(BaseModel):
    cmd: Literal["set_calibration"] = "set_calibration"
    offset: int
    scale_factor: float
    save: bool = True

    @field_validator("scale_factor")
    @classmethod
    def validate_scale_factor(cls, value: float) -> float:
        return _check_nonzero_finite(value)


class GetStatusCommand(BaseModel):
    cmd: Literal["get_status"] = "get_status"


class PingCommand(BaseModel):
    cmd: Literal["ping"] = "ping"


DeviceCommand = Annotated[
    TareCommand | CalibrateCommand | SetCalibrationCommand | GetStatusCommand | PingCommand,
    Field(discriminator="cmd"),
]


# ---------------------------------------------------------------------------
# REST Request / Response Models
# ---------------------------------------------------------------------------


class HealthResponse(BaseModel):
    status: Literal["ok"] = "ok"
    active_run_id: int | None = None
    connected_devices: int
    serial_connected: bool
    simulator_running: bool
    esp_ap_connected: bool = False


class DeviceState(BaseModel):
    device_id: str
    transport: str
    connected: bool
    fw_version: str | None = None
    offset: int | None = None
    scale_factor: float | None = None
    tared: bool | None = None
    hx711_ready: bool | None = None
    rssi: int | None = None
    last_seen_ts: float
    last_seq: int | None = None
    last_rate_hz: float | None = None
    last_thrust_g: float | None = None
    last_thrust_n: float | None = None


class CalibrationProfile(BaseModel):
    id: int
    name: str
    offset: int
    scale_factor: float
    is_active: bool
    created_at: str


class CalibrationProfileCreate(BaseModel):
    name: str = Field(min_length=1, max_length=128)
    offset: int
    scale_factor: float
    activate: bool = False

    @field_validator("scale_factor")
    @classmethod
    def validate_scale_factor(cls, value: float) -> float:
        return _check_nonzero_finite(value)


class CalibrationProfileActivateRequest(BaseModel):
    push_to_device: bool = True
    save: bool = True
    device_id: str | None = None


class CalibrationProfileActivateResponse(BaseModel):
    profile: CalibrationProfile
    command_result: DeviceCommandResponse | None = None


class DeviceTareRequest(BaseModel):
    samples: int = Field(default=20, ge=1, le=500)
    device_id: str | None = None
    wait_ack: bool = True
    timeout_s: float = Field(default=5.0, gt=0.1, le=30.0)


class DeviceCalibrateRequest(BaseModel):
    known_weight_g: float = Field(gt=0.0)
    samples: int = Field(default=20, ge=1, le=500)
    device_id: str | None = None
    wait_ack: bool = True
    timeout_s: float = Field(default=5.0, gt=0.1, le=30.0)


class DeviceSetCalibrationRequest(BaseModel):
    offset: int
    scale_factor: float
    save: bool = True
    device_id: str | None = None
    wait_ack: bool = True
    timeout_s: float = Field(default=5.0, gt=0.1, le=30.0)

    @field_validator("scale_factor")
    @classmethod
    def validate_scale_factor(cls, value: float) -> float:
        return _check_nonzero_finite(value)


class DevicePingRequest(BaseModel):
    device_id: str | None = None
    wait_ack: bool = True
    timeout_s: float = Field(default=5.0, gt=0.1, le=30.0)


class DeviceCommandResponse(BaseModel):
    ok: bool
    cmd: str
    sent_to: list[str]
    acks: list[DeviceAckMsg]
    message: str = ""


class RunStartRequest(BaseModel):
    name: str = Field(default="", max_length=200)
    motor_name: str = Field(default="", max_length=200)
    prop_name: str = Field(default="", max_length=200)
    battery_info: str = Field(default="", max_length=200)
    notes: str = Field(default="", max_length=2000)


class RunSummary(BaseModel):
    id: int
    name: str
    motor_name: str
    prop_name: str
    battery_info: str
    notes: str
    status: Literal["recording", "completed"]
    started_at: str
    ended_at: str | None = None
    t0_device_ms: int | None = None
    t0_server_ts: float | None = None
    sample_count: int
    duration_s: float
    peak_thrust_g: float
    peak_thrust_n: float
    peak_thrust_kgf: float
    avg_thrust_g: float
    avg_thrust_n: float
    avg_thrust_kgf: float
    total_impulse_ns: float


class GraphPoint(BaseModel):
    elapsed_s: float
    thrust: float
    thrust_g: float
    thrust_n: float
    thrust_kgf: float
    raw: int
    seq: int
    device_ms: int


class RunGraphResponse(BaseModel):
    run: RunSummary
    unit: ThrustUnit
    total_samples: int
    returned_points: int
    downsampled: bool
    points: list[GraphPoint]


class RunExportJsonResponse(BaseModel):
    run: RunSummary
    samples: list[dict[str, Any]]


class LiveGraphPoint(BaseModel):
    live_elapsed_s: float
    elapsed_s: float | None = None
    server_ts: float
    device_id: str
    seq: int
    device_ms: int
    raw: int
    thrust: float
    thrust_g: float
    thrust_n: float
    thrust_kgf: float
    rate_hz: float
    tared: bool


class LiveRecentResponse(BaseModel):
    unit: ThrustUnit
    seconds: float
    total_buffered: int
    returned_points: int
    downsampled: bool
    points: list[LiveGraphPoint]


class SerialPortInfo(BaseModel):
    device: str
    description: str
    hwid: str


class SerialConnectRequest(BaseModel):
    port: str = Field(min_length=1)
    baud: int = Field(default=115200, ge=1200, le=2000000)


class SerialStatusResponse(BaseModel):
    connected: bool
    port: str | None = None
    baud: int | None = None
    lines_received: int = 0
    lines_sent: int = 0
    parse_errors: int = 0
    last_error: str | None = None


class SimulatorStartRequest(BaseModel):
    profile: Literal["step_sweep", "ramp_hold", "manual_throttle"] = "step_sweep"
    rate_hz: float = Field(default=50.0, ge=1.0, le=100.0)
    peak_thrust_g: float = Field(default=1200.0, gt=0.0, le=50000.0)
    noise_g: float = Field(default=1.5, ge=0.0, le=500.0)
    initial_throttle: float = Field(default=0.0, ge=0.0, le=1.0)
    device_id: str = Field(default="sim-thrust-01", min_length=1, max_length=128)
    offset: int = 838860
    scale_factor: float = 420.5

    @field_validator("scale_factor")
    @classmethod
    def validate_scale_factor(cls, value: float) -> float:
        return _check_nonzero_finite(value)


class SimulatorThrottleRequest(BaseModel):
    throttle: float = Field(ge=0.0, le=1.0)


class SimulatorStatusResponse(BaseModel):
    running: bool
    device_id: str
    profile: str
    rate_hz: float
    peak_thrust_g: float
    noise_g: float
    target_throttle: float
    actual_throttle: float
    offset: int
    scale_factor: float
    tared: bool


class EspApConnectRequest(BaseModel):
    url: str = Field(default="ws://192.168.4.1:81/ws/device", min_length=1)


class EspApStatusResponse(BaseModel):
    connected: bool = False
    url: str = "ws://192.168.4.1:81/ws/device"
    device_id: str | None = None
    last_error: str | None = None


class SourcesStatusResponse(BaseModel):
    ws_devices: list[str]
    serial: SerialStatusResponse
    simulator: SimulatorStatusResponse
    esp_ap: EspApStatusResponse = Field(default_factory=EspApStatusResponse)


class SystemStatusResponse(BaseModel):
    active_run: RunSummary | None = None
    devices: list[DeviceState]
    sources: SourcesStatusResponse
    active_calibration: CalibrationProfile | None = None
    live_buffer_count: int
    live_clients: int


CalibrationProfileActivateResponse.model_rebuild()

"""End-to-end API and WebSocket integration tests for the thrust test backend."""

from __future__ import annotations

import asyncio
import csv
import io
import json
import math
import threading
import time

import pytest
from fastapi.testclient import TestClient

from app.calibration import G_TO_N
from app.config import Settings
from app.main import create_app


def test_health_and_initial_status(client: TestClient) -> None:
    res = client.get("/api/v1/health")
    assert res.status_code == 200
    assert res.json() == {
        "status": "ok",
        "active_run_id": None,
        "connected_devices": 0,
        "serial_connected": False,
        "simulator_running": False,
        "esp_ap_connected": False,
    }

    st = client.get("/api/v1/status")
    assert st.status_code == 200
    body = st.json()
    assert body["active_run"] is None
    assert body["devices"] == []
    assert body["live_buffer_count"] == 0
    assert body["sources"]["simulator"]["running"] is False

    # No connected device -> 503 on device commands
    tare_res = client.post("/api/v1/device/tare", json={"samples": 10})
    assert tare_res.status_code == 503


def test_ws_device_stream_and_live_snapshot_fanout(client: TestClient) -> None:
    with client.websocket_connect("/ws/device") as dev_ws:
        # Server requests initial status on device connect
        init_cmd = dev_ws.receive_json()
        assert init_cmd == {"cmd": "get_status"}

        dev_ws.send_json(
            {
                "type": "status",
                "device_id": "esp8266-thrust-01",
                "fw_version": "1.0.0",
                "offset": 838860,
                "scale_factor": 420.5,
                "tared": True,
                "hx711_ready": True,
                "transport": "wifi",
                "rssi": -58,
            }
        )
        dev_ws.send_json(
            {
                "type": "sample",
                "device_id": "esp8266-thrust-01",
                "seq": 101,
                "device_ms": 1000,
                "raw": 842150,
                "thrust_g": 412.35,
                "thrust_n": round(412.35 * G_TO_N, 6),
                "rate_hz": 80.0,
                "tared": True,
            }
        )
        # Ensure device message has been processed before connecting live client
        recent = client.get("/api/v1/live/recent?seconds=30&max_points=100&unit=g")
        assert recent.status_code == 200
        assert recent.json()["returned_points"] == 1
        assert math.isclose(recent.json()["points"][0]["thrust"], 412.35)

        with client.websocket_connect("/ws/live") as live_ws:
            snapshot = live_ws.receive_json()
            assert snapshot["type"] == "snapshot"
            assert len(snapshot["devices"]) == 1
            assert snapshot["devices"][0]["device_id"] == "esp8266-thrust-01"
            assert snapshot["devices"][0]["rssi"] == -58
            assert len(snapshot["recent_samples"]) == 1

            # Stream another live sample and confirm real-time delivery
            dev_ws.send_json(
                {
                    "type": "sample",
                    "device_id": "esp8266-thrust-01",
                    "seq": 102,
                    "device_ms": 1012,
                    "raw": 850000,
                    "thrust_g": 500.0,
                    "thrust_n": round(500.0 * G_TO_N, 6),
                    "rate_hz": 80.0,
                    "tared": True,
                }
            )
            msg = live_ws.receive_json()
            assert msg["type"] == "sample"
            assert msg["run_id"] is None
            assert msg["sample"]["seq"] == 102
            assert math.isclose(msg["sample"]["thrust_g"], 500.0)
            assert math.isclose(msg["sample"]["thrust_kgf"], 0.5)

    # Check live recent unit conversion
    recent_n = client.get("/api/v1/live/recent?seconds=30&max_points=100&unit=n").json()
    assert recent_n["unit"] == "n"
    assert recent_n["returned_points"] == 2
    assert math.isclose(recent_n["points"][1]["thrust"], 500.0 * G_TO_N, rel_tol=1e-6)


def test_device_command_round_trip_tare_calibrate_and_profiles(client: TestClient) -> None:
    received_cmds: list[dict] = []

    with client.websocket_connect("/ws/device") as dev_ws:
        init_cmd = dev_ws.receive_json()
        assert init_cmd == {"cmd": "get_status"}
        dev_ws.send_json(
            {
                "type": "status",
                "device_id": "esp8266-thrust-01",
                "fw_version": "1.0.0",
                "offset": 838860,
                "scale_factor": 420.5,
                "tared": False,
                "hx711_ready": True,
                "transport": "wifi",
                "rssi": -61,
            }
        )

        stop_responder = threading.Event()

        def responder() -> None:
            while not stop_responder.is_set():
                try:
                    cmd_msg = dev_ws.receive_json()
                except Exception:
                    break
                received_cmds.append(cmd_msg)
                cmd = cmd_msg.get("cmd")
                if cmd == "tare":
                    dev_ws.send_json(
                        {
                            "type": "ack",
                            "device_id": "esp8266-thrust-01",
                            "cmd": "tare",
                            "ok": True,
                            "offset": 840000,
                            "scale_factor": 420.5,
                            "message": "Tare completed",
                        }
                    )
                elif cmd == "calibrate":
                    dev_ws.send_json(
                        {
                            "type": "ack",
                            "device_id": "esp8266-thrust-01",
                            "cmd": "calibrate",
                            "ok": True,
                            "offset": 840000,
                            "scale_factor": 421.2,
                            "message": "Calibration completed",
                        }
                    )
                elif cmd == "set_calibration":
                    dev_ws.send_json(
                        {
                            "type": "ack",
                            "device_id": "esp8266-thrust-01",
                            "cmd": "set_calibration",
                            "ok": True,
                            "offset": cmd_msg["offset"],
                            "scale_factor": cmd_msg["scale_factor"],
                            "message": "Calibration updated",
                        }
                    )
                elif cmd == "ping":
                    dev_ws.send_json(
                        {
                            "type": "ack",
                            "device_id": "esp8266-thrust-01",
                            "cmd": "ping",
                            "ok": True,
                            "device_ms": 48300,
                            "message": "pong",
                        }
                    )
                if len(received_cmds) >= 4:
                    break

        t = threading.Thread(target=responder, daemon=True)
        t.start()

        # 1. Tare
        tare_res = client.post("/api/v1/device/tare", json={"samples": 20})
        assert tare_res.status_code == 200
        tare_body = tare_res.json()
        assert tare_body["ok"] is True
        assert tare_body["cmd"] == "tare"
        assert tare_body["acks"][0]["offset"] == 840000

        # 2. Calibrate
        cal_res = client.post("/api/v1/device/calibrate", json={"known_weight_g": 500.0, "samples": 25})
        assert cal_res.status_code == 200
        cal_body = cal_res.json()
        assert cal_body["ok"] is True
        assert math.isclose(cal_body["acks"][0]["scale_factor"], 421.2)

        # 3. Calibration profiles create & activate (pushes set_calibration)
        prof_res = client.post(
            "/api/v1/calibration/profiles",
            json={"name": "5kg Load Cell", "offset": 839100, "scale_factor": 419.8, "activate": False},
        )
        assert prof_res.status_code == 201
        prof_id = prof_res.json()["id"]

        act_res = client.post(f"/api/v1/calibration/profiles/{prof_id}/activate")
        assert act_res.status_code == 200
        assert act_res.json()["profile"]["is_active"] is True
        assert act_res.json()["command_result"]["ok"] is True

        profiles = client.get("/api/v1/calibration/profiles").json()
        assert len(profiles) == 1
        assert profiles[0]["name"] == "5kg Load Cell"

        # 4. Ping
        ping_res = client.post("/api/v1/device/ping")
        assert ping_res.status_code == 200
        assert ping_res.json()["acks"][0]["message"] == "pong"
        assert ping_res.json()["acks"][0]["device_ms"] == 48300

        stop_responder.set()
        t.join(timeout=2.0)

    assert [c["cmd"] for c in received_cmds] == ["tare", "calibrate", "set_calibration", "ping"]
    assert received_cmds[0]["samples"] == 20
    assert received_cmds[1]["known_weight_g"] == 500.0
    assert received_cmds[1]["samples"] == 25
    assert received_cmds[2]["offset"] == 839100
    assert received_cmds[2]["save"] is True


def test_http_ingest_and_full_run_lifecycle_graph_and_exports(client: TestClient) -> None:
    # Ingest while idle
    idle_res = client.post(
        "/api/v1/ingest",
        json={
            "device_id": "esp8266-http-01",
            "samples": [
                {
                    "seq": 1,
                    "device_ms": 1000,
                    "raw": 838860,
                    "thrust_g": 0.0,
                    "thrust_n": 0.0,
                    "rate_hz": 50.0,
                    "tared": True,
                }
            ],
        },
    )
    assert idle_res.status_code == 200
    assert idle_res.json() == {"accepted": 1, "active_run_id": None}

    # Start recording
    start_res = client.post(
        "/api/v1/runs/start",
        json={
            "name": "Prop 5x4.5 Sweep",
            "motor_name": "2207 1950KV",
            "prop_name": "5045 Tri-Blade",
            "battery_info": "6S 1300mAh",
            "notes": "Indoor rig test",
        },
    )
    assert start_res.status_code == 201
    run_id = start_res.json()["id"]
    assert start_res.json()["status"] == "recording"

    # Starting a second run while one is active -> 409
    dup_res = client.post("/api/v1/runs/start", json={"name": "Conflict"})
    assert dup_res.status_code == 409

    # Build 101 samples over 10.0 seconds with a sharp peak at index 42 (2000 g)
    batch_samples = []
    thrust_values_g = []
    for i in range(101):
        t_ms = 5000 + i * 100
        g = 1000.0 if 10 <= i <= 90 else 0.0
        if i == 42:
            g = 2000.0
        thrust_values_g.append(g)
        batch_samples.append(
            {
                "seq": 10 + i,
                "device_ms": t_ms,
                "raw": int(838860 + g * 420.5),
                "thrust_g": g,
                "thrust_n": g * G_TO_N,
                "rate_hz": 10.0,
                "tared": True,
            }
        )

    ingest_res = client.post(
        "/api/v1/ingest",
        json={"device_id": "esp8266-http-01", "samples": batch_samples},
    )
    assert ingest_res.status_code == 200
    assert ingest_res.json() == {"accepted": 101, "active_run_id": run_id}

    # Stop recording
    stop_res = client.post("/api/v1/runs/stop")
    assert stop_res.status_code == 200
    stopped = stop_res.json()
    assert stopped["id"] == run_id
    assert stopped["status"] == "completed"
    assert stopped["sample_count"] == 101
    assert math.isclose(stopped["duration_s"], 10.0, abs_tol=1e-6)
    assert math.isclose(stopped["peak_thrust_g"], 2000.0, abs_tol=1e-6)
    assert math.isclose(stopped["peak_thrust_n"], 2000.0 * G_TO_N, rel_tol=1e-6)
    assert math.isclose(stopped["peak_thrust_kgf"], 2.0, abs_tol=1e-6)

    expected_avg_g = sum(thrust_values_g) / len(thrust_values_g)
    assert math.isclose(stopped["avg_thrust_g"], expected_avg_g, rel_tol=1e-6)

    expected_impulse_ns = sum(
        0.5 * (thrust_values_g[i - 1] + thrust_values_g[i]) * G_TO_N * 0.1 for i in range(1, len(thrust_values_g))
    )
    assert math.isclose(stopped["total_impulse_ns"], expected_impulse_ns, rel_tol=1e-6)

    # Stopping when nothing is active -> 409
    assert client.post("/api/v1/runs/stop").status_code == 409

    # Stop by ID is idempotent
    assert client.post(f"/api/v1/runs/{run_id}/stop").status_code == 200

    # Graph endpoint in g, n, kgf with peak-preserving downsampling
    graph_g = client.get(f"/api/v1/runs/{run_id}/graph?unit=g&max_points=20").json()
    assert graph_g["unit"] == "g"
    assert graph_g["total_samples"] == 101
    assert graph_g["downsampled"] is True
    assert graph_g["returned_points"] <= 20
    assert max(p["thrust"] for p in graph_g["points"]) == 2000.0

    graph_n = client.get(f"/api/v1/runs/{run_id}/graph?unit=n&max_points=20").json()
    assert graph_n["unit"] == "n"
    assert math.isclose(max(p["thrust"] for p in graph_n["points"]), 2000.0 * G_TO_N, rel_tol=1e-6)

    graph_kgf = client.get(f"/api/v1/runs/{run_id}/graph?unit=kgf&max_points=20").json()
    assert graph_kgf["unit"] == "kgf"
    assert math.isclose(max(p["thrust"] for p in graph_kgf["points"]), 2.0, abs_tol=1e-6)

    # CSV export
    csv_res = client.get(f"/api/v1/runs/{run_id}/export.csv")
    assert csv_res.status_code == 200
    assert "text/csv" in csv_res.headers["content-type"]
    rows = list(csv.DictReader(io.StringIO(csv_res.text)))
    assert len(rows) == 101
    assert set(rows[0].keys()) == {
        "elapsed_s",
        "device_ms",
        "seq",
        "device_id",
        "server_ts",
        "raw",
        "thrust_g",
        "thrust_n",
        "thrust_kgf",
    }
    assert math.isclose(float(rows[42]["thrust_g"]), 2000.0)
    assert math.isclose(float(rows[42]["thrust_kgf"]), 2.0)

    # JSON export
    json_res = client.get(f"/api/v1/runs/{run_id}/export.json")
    assert json_res.status_code == 200
    exported = json_res.json()
    assert exported["run"]["id"] == run_id
    assert len(exported["samples"]) == 101
    assert math.isclose(exported["samples"][42]["thrust_n"], 2000.0 * G_TO_N, rel_tol=1e-6)

    # List / get / delete
    runs_list = client.get("/api/v1/runs").json()
    assert len(runs_list) == 1
    assert client.get(f"/api/v1/runs/{run_id}").status_code == 200
    assert client.delete(f"/api/v1/runs/{run_id}").json() == {"deleted": True, "id": run_id}
    assert client.get(f"/api/v1/runs/{run_id}").status_code == 404


def test_simulator_start_throttle_commands_and_recorded_run(client: TestClient) -> None:
    start_run = client.post("/api/v1/runs/start", json={"name": "Simulator Test"})
    assert start_run.status_code == 201
    run_id = start_run.json()["id"]

    sim_res = client.post(
        "/api/v1/sources/simulator/start",
        json={
            "profile": "manual_throttle",
            "rate_hz": 50.0,
            "peak_thrust_g": 1000.0,
            "noise_g": 0.5,
            "initial_throttle": 0.0,
        },
    )
    assert sim_res.status_code == 200
    assert sim_res.json()["running"] is True

    # Set throttle to 80% and let simulator spool up and emit samples
    thr_res = client.post("/api/v1/sources/simulator/throttle", json={"throttle": 0.8})
    assert thr_res.status_code == 200
    assert math.isclose(thr_res.json()["target_throttle"], 0.8)

    time.sleep(0.6)

    # Exercise simulator device commands
    assert client.post("/api/v1/device/ping").json()["ok"] is True
    assert client.post("/api/v1/device/calibrate", json={"known_weight_g": 500.0, "samples": 10}).json()["ok"] is True
    assert client.post("/api/v1/device/tare", json={"samples": 10}).json()["ok"] is True

    stop_sim = client.post("/api/v1/sources/simulator/stop")
    assert stop_sim.status_code == 200
    assert stop_sim.json()["running"] is False

    stopped_run = client.post(f"/api/v1/runs/{run_id}/stop").json()
    assert stopped_run["status"] == "completed"
    assert stopped_run["sample_count"] >= 10
    assert stopped_run["peak_thrust_g"] > 200.0
    assert stopped_run["duration_s"] > 0.2
    assert stopped_run["total_impulse_ns"] > 0.0


def test_serial_source_routes_with_loopback(client: TestClient) -> None:
    ports_res = client.get("/api/v1/sources/serial/ports")
    assert ports_res.status_code == 200
    assert isinstance(ports_res.json(), list)

    conn_res = client.post("/api/v1/sources/serial/connect", json={"port": "loop://", "baud": 115200})
    assert conn_res.status_code == 200
    assert conn_res.json()["connected"] is True
    assert conn_res.json()["port"] == "loop://"

    disc_res = client.post("/api/v1/sources/serial/disconnect")
    assert disc_res.status_code == 200
    assert disc_res.json()["connected"] is False


@pytest.mark.asyncio
async def test_dead_live_ws_client_is_dropped_cleanly(tmp_path) -> None:
    settings = Settings(db_path=tmp_path / "dead_ws.db")
    app = create_app(settings)
    async with app.router.lifespan_context(app):
        hub = app.state.hub

        class DeadSocket:
            async def send_json(self, payload):
                raise RuntimeError("socket closed")

        class GoodSocket:
            def __init__(self) -> None:
                self.events: list[dict] = []

            async def send_json(self, payload):
                self.events.append(payload)

        dead = DeadSocket()
        good = GoodSocket()
        hub._live_clients.add(dead)
        hub._live_clients.add(good)

        await hub.ingest_device_message(
            {
                "type": "sample",
                "device_id": "esp-clean",
                "seq": 1,
                "device_ms": 100,
                "raw": 1000,
                "thrust_g": 10.0,
                "thrust_n": 10.0 * G_TO_N,
                "rate_hz": 10.0,
                "tared": True,
            },
            transport="wifi",
        )
        await asyncio.sleep(0)
        assert dead not in hub._live_clients
        assert good in hub._live_clients
        assert any(e["type"] == "sample" for e in good.events)

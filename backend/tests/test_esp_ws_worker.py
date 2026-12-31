"""Tests for ESP8266 SoftAP outbound WebSocket client (EspWsWorker) and API routes."""

from __future__ import annotations

import asyncio
import json
import threading
import time
from collections.abc import Iterator
from contextlib import contextmanager

import websockets
from fastapi.testclient import TestClient


@contextmanager
def mock_esp_ap_server() -> Iterator[tuple[str, list[dict]]]:
    """Run an ephemeral local WebSocket server mimicking the ESP8266 SoftAP."""
    received_commands: list[dict] = []
    ready_event = threading.Event()
    stop_holder: dict[str, object] = {}
    port_holder: list[int] = []

    async def handler(ws) -> None:
        try:
            async for raw in ws:
                cmd_obj = json.loads(raw)
                received_commands.append(cmd_obj)
                cmd = cmd_obj.get("cmd")
                if cmd == "get_status":
                    await ws.send(
                        json.dumps(
                            {
                                "type": "status",
                                "device_id": "esp-ap-01",
                                "fw_version": "1.1.0",
                                "offset": 838860,
                                "scale_factor": 420.5,
                                "tared": True,
                                "hx711_ready": True,
                                "transport": "wifi_ap",
                                "rssi": None,
                            }
                        )
                    )
                    await ws.send(
                        json.dumps(
                            {
                                "type": "sample",
                                "device_id": "esp-ap-01",
                                "seq": 1,
                                "device_ms": 1000,
                                "raw": 842150,
                                "thrust_g": 7.824,
                                "thrust_n": 0.0767,
                                "rate_hz": 80.0,
                                "tared": True,
                            }
                        )
                    )
                elif cmd in ("tare", "ping"):
                    ack: dict[str, object] = {
                        "type": "ack",
                        "device_id": "esp-ap-01",
                        "cmd": cmd,
                        "ok": True,
                        "message": f"{cmd} ok",
                    }
                    if cmd == "tare":
                        ack["offset"] = 840000
                    await ws.send(json.dumps(ack))
        except websockets.ConnectionClosed:
            pass

    async def serve() -> None:
        stop_future: asyncio.Future[None] = asyncio.get_running_loop().create_future()
        stop_holder["loop"] = asyncio.get_running_loop()
        stop_holder["future"] = stop_future
        async with websockets.serve(handler, "127.0.0.1", 0) as server:
            sock = server.sockets[0]
            port_holder.append(sock.getsockname()[1])
            ready_event.set()
            await stop_future

    thread = threading.Thread(target=lambda: asyncio.run(serve()), daemon=True)
    thread.start()
    assert ready_event.wait(timeout=3.0), "Mock ESP AP server failed to start"
    try:
        yield f"ws://127.0.0.1:{port_holder[0]}/ws/device", received_commands
    finally:
        loop = stop_holder.get("loop")
        future = stop_holder.get("future")
        if isinstance(loop, asyncio.AbstractEventLoop) and isinstance(future, asyncio.Future):
            loop.call_soon_threadsafe(lambda: None if future.done() else future.set_result(None))
        thread.join(timeout=3.0)


def test_esp_ap_connect_stream_commands_and_disconnect(client: TestClient) -> None:
    with mock_esp_ap_server() as (ws_url, received_commands):
        res = client.post("/api/v1/sources/esp-ap/connect", json={"url": ws_url})
        assert res.status_code == 200
        body = res.json()
        assert body["connected"] is True
        assert body["url"] == ws_url

        # Wait for get_status, status, and sample ingestion
        deadline = time.monotonic() + 3.0
        status_body: dict = {}
        while time.monotonic() < deadline:
            status_body = client.get("/api/v1/status").json()
            if status_body["sources"]["esp_ap"]["device_id"] == "esp-ap-01" and status_body["live_buffer_count"] >= 1:
                break
            time.sleep(0.05)

        assert status_body["sources"]["esp_ap"]["connected"] is True
        assert status_body["sources"]["esp_ap"]["url"] == ws_url
        assert status_body["sources"]["esp_ap"]["device_id"] == "esp-ap-01"
        assert any(d["device_id"] == "esp-ap-01" and d["connected"] is True for d in status_body["devices"])
        assert any(c.get("cmd") == "get_status" for c in received_commands)

        health_body = client.get("/api/v1/health").json()
        assert health_body["esp_ap_connected"] is True
        assert health_body["connected_devices"] == 1

        # Dispatch tare & ping over esp_ap
        tare_res = client.post("/api/v1/device/tare", json={"samples": 10, "wait_ack": True, "timeout_s": 3.0})
        assert tare_res.status_code == 200
        tare_body = tare_res.json()
        assert tare_body["ok"] is True
        assert tare_body["cmd"] == "tare"
        assert tare_body["acks"][0]["device_id"] == "esp-ap-01"

        ping_res = client.post("/api/v1/device/ping", json={"wait_ack": True, "timeout_s": 3.0})
        assert ping_res.status_code == 200
        ping_body = ping_res.json()
        assert ping_body["ok"] is True
        assert ping_body["cmd"] == "ping"

        # Disconnect
        disc_res = client.post("/api/v1/sources/esp-ap/disconnect")
        assert disc_res.status_code == 200
        assert disc_res.json()["connected"] is False

        after_status = client.get("/api/v1/status").json()
        assert after_status["sources"]["esp_ap"]["connected"] is False
        dev = next(d for d in after_status["devices"] if d["device_id"] == "esp-ap-01")
        assert dev["connected"] is False

        after_health = client.get("/api/v1/health").json()
        assert after_health["esp_ap_connected"] is False
        assert after_health["connected_devices"] == 0

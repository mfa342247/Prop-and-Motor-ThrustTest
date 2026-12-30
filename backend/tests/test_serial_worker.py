"""Serial worker tests using pyserial's virtual loop:// port."""

from __future__ import annotations

import json
import threading
import time

import serial

from app.ingest.serial_worker import SerialWorker


def test_serial_worker_loopback_jsonl_and_commands() -> None:
    received: list[dict] = []
    event = threading.Event()

    def on_message(msg: dict) -> None:
        received.append(msg)
        if len(received) >= 3:
            event.set()

    ser = serial.serial_for_url("loop://", baudrate=115200, timeout=0.05)
    worker = SerialWorker(
        port="loop://",
        baud=115200,
        on_message=on_message,
        serial_instance=ser,
    )
    worker.start()
    try:
        # Inject non-JSON boot noise + valid JSONL status, sample, and command echo
        ser.write(b"ets Jan  8 2013,rst cause:2\n")
        ser.write(
            b'{"type":"status","device_id":"esp-serial-01","fw_version":"1.0.0",'
            b'"offset":838860,"scale_factor":420.5,"tared":true,"hx711_ready":true,"transport":"serial","rssi":null}\n'
        )
        ser.write(
            b'{"type":"sample","device_id":"esp-serial-01","seq":1,"device_ms":1000,'
            b'"raw":842150,"thrust_g":7.824,"thrust_n":0.0767,"rate_hz":80.0,"tared":true}\n'
        )
        # Command write loops back into reader on loop://
        assert worker.send_command({"cmd": "tare", "samples": 20}) is True
        assert event.wait(timeout=2.0), f"Only received {len(received)} messages: {received}"

        assert received[0]["type"] == "status"
        assert received[0]["device_id"] == "esp-serial-01"
        assert received[0]["rssi"] is None
        assert received[1]["type"] == "sample"
        assert received[1]["raw"] == 842150
        assert received[2] == {"cmd": "tare", "samples": 20}
        assert worker.parse_errors == 1
        assert worker.lines_sent == 1
        assert worker.status().connected is True
    finally:
        worker.stop()
        ser.close()

    assert worker.is_connected is False


def test_serial_worker_partial_line_chunking() -> None:
    received: list[dict] = []
    event = threading.Event()

    def on_message(msg: dict) -> None:
        received.append(msg)
        event.set()

    ser = serial.serial_for_url("loop://", baudrate=115200, timeout=0.05)
    worker = SerialWorker(port="loop://", baud=115200, on_message=on_message, serial_instance=ser)
    worker.start()
    try:
        payload = json.dumps({"type": "ack", "device_id": "esp-1", "cmd": "ping", "ok": True, "message": "pong"})
        half = len(payload) // 2
        ser.write(payload[:half].encode("utf-8"))
        time.sleep(0.05)
        assert len(received) == 0
        ser.write((payload[half:] + "\n").encode("utf-8"))
        assert event.wait(timeout=2.0)
        assert received[0]["cmd"] == "ping"
        assert received[0]["ok"] is True
    finally:
        worker.stop()
        ser.close()

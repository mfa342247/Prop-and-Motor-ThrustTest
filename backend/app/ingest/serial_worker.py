"""USB Serial JSONL reader/writer worker built on pyserial."""

from __future__ import annotations

import asyncio
import json
import logging
import threading
from collections.abc import Awaitable, Callable
from typing import Any

import serial
import serial.tools.list_ports

from ..protocol import SerialPortInfo, SerialStatusResponse

logger = logging.getLogger(__name__)

MessageCallback = Callable[[dict[str, Any]], Awaitable[None] | None]
ErrorCallback = Callable[[str], Awaitable[None] | None]


def list_serial_ports() -> list[SerialPortInfo]:
    """Enumerate available host serial ports."""
    ports: list[SerialPortInfo] = []
    for info in serial.tools.list_ports.comports():
        ports.append(
            SerialPortInfo(
                device=info.device,
                description=info.description or "",
                hwid=info.hwid or "",
            )
        )
    return ports


class SerialWorker:
    """Background thread reader + thread-safe JSONL writer for ESP8266 USB Serial.

    Uses `serial.serial_for_url` so real serial devices (e.g. `/dev/ttyUSB0`)
    and virtual loopback ports (`loop://`) work identically.
    """

    def __init__(
        self,
        port: str,
        baud: int = 115200,
        on_message: MessageCallback | None = None,
        on_raw_line: Callable[[str], None] | None = None,
        on_disconnect: ErrorCallback | None = None,
        loop: asyncio.AbstractEventLoop | None = None,
        serial_instance: Any | None = None,
    ) -> None:
        self.port = port
        self.baud = baud
        self._on_message = on_message
        self._on_raw_line = on_raw_line
        self._on_disconnect = on_disconnect
        self._loop = loop
        self._serial: Any | None = serial_instance
        self._owns_serial = serial_instance is None
        self._write_lock = threading.Lock()
        self._stop_event = threading.Event()
        self._thread: threading.Thread | None = None
        self._connected = False

        self.lines_received: int = 0
        self.lines_sent: int = 0
        self.parse_errors: int = 0
        self.last_error: str | None = None

    @property
    def is_connected(self) -> bool:
        return self._connected and self._serial is not None and bool(getattr(self._serial, "is_open", False))

    def status(self) -> SerialStatusResponse:
        return SerialStatusResponse(
            connected=self.is_connected,
            port=self.port if self.is_connected else None,
            baud=self.baud if self.is_connected else None,
            lines_received=self.lines_received,
            lines_sent=self.lines_sent,
            parse_errors=self.parse_errors,
            last_error=self.last_error,
        )

    def start(self) -> None:
        """Open the serial port (unless injected) and start the reader thread."""
        if self._thread is not None and self._thread.is_alive():
            return

        if self._loop is None:
            try:
                self._loop = asyncio.get_running_loop()
            except RuntimeError:
                self._loop = None

        if self._serial is None:
            self._serial = serial.serial_for_url(
                self.port,
                baudrate=self.baud,
                bytesize=serial.EIGHTBITS,
                parity=serial.PARITY_NONE,
                stopbits=serial.STOPBITS_ONE,
                timeout=0.1,
                write_timeout=1.0,
            )
        self._connected = True
        self._stop_event.clear()
        self._thread = threading.Thread(
            target=self._read_loop,
            name=f"serial-worker-{self.port}",
            daemon=True,
        )
        self._thread.start()

    def stop(self) -> None:
        """Stop the reader thread and close the underlying serial port."""
        self._stop_event.set()
        self._connected = False
        ser = self._serial
        if ser is not None:
            try:
                if hasattr(ser, "cancel_read"):
                    ser.cancel_read()
            except Exception:
                pass
            if self._owns_serial:
                try:
                    ser.close()
                except Exception:
                    pass
        if self._thread is not None and self._thread.is_alive():
            if threading.current_thread() is not self._thread:
                self._thread.join(timeout=2.0)
        self._thread = None

    def send_command(self, payload: dict[str, Any]) -> bool:
        """Serialize `payload` as a single newline-terminated JSON line."""
        if not self.is_connected or self._serial is None:
            return False
        line = (json.dumps(payload, separators=(",", ":")) + "\n").encode("utf-8")
        try:
            with self._write_lock:
                self._serial.write(line)
                if hasattr(self._serial, "flush"):
                    self._serial.flush()
            self.lines_sent += 1
            return True
        except Exception as exc:
            self.last_error = str(exc)
            logger.warning("Serial write failed on %s: %s", self.port, exc)
            return False

    def _dispatch_async(self, coro_or_val: Any) -> None:
        if coro_or_val is None:
            return
        if asyncio.iscoroutine(coro_or_val):
            if self._loop is not None and self._loop.is_running():
                asyncio.run_coroutine_threadsafe(coro_or_val, self._loop)
            else:
                coro_or_val.close()

    def _handle_line(self, raw_line: str) -> None:
        line = raw_line.strip()
        if not line:
            return
        self.lines_received += 1
        if self._on_raw_line is not None:
            try:
                self._on_raw_line(line)
            except Exception:
                logger.exception("Serial raw line callback failed")

        try:
            msg = json.loads(line)
        except json.JSONDecodeError:
            self.parse_errors += 1
            logger.debug("Ignoring non-JSON serial line on %s: %r", self.port, line[:120])
            return

        if not isinstance(msg, dict):
            self.parse_errors += 1
            return

        if self._on_message is not None:
            try:
                result = self._on_message(msg)
                self._dispatch_async(result)
            except Exception:
                logger.exception("Serial message callback failed")

    def _read_loop(self) -> None:
        buffer = b""
        disconnect_reason: str | None = None
        try:
            while not self._stop_event.is_set():
                ser = self._serial
                if ser is None or not getattr(ser, "is_open", False):
                    break
                try:
                    chunk = ser.readline()
                except Exception as exc:
                    if not self._stop_event.is_set():
                        disconnect_reason = str(exc)
                        self.last_error = disconnect_reason
                        logger.warning("Serial read error on %s: %s", self.port, exc)
                    break

                if not chunk:
                    continue

                if isinstance(chunk, str):
                    chunk = chunk.encode("utf-8", errors="ignore")

                buffer += chunk
                while b"\n" in buffer:
                    line_bytes, buffer = buffer.split(b"\n", 1)
                    self._handle_line(line_bytes.decode("utf-8", errors="ignore"))
        finally:
            self._connected = False
            if disconnect_reason and self._on_disconnect is not None:
                try:
                    self._dispatch_async(self._on_disconnect(disconnect_reason))
                except Exception:
                    logger.exception("Serial disconnect callback failed")

"""Outbound WebSocket client worker for ESP8266 SoftAP mode."""

from __future__ import annotations

import asyncio
import json
import logging
from collections.abc import Awaitable, Callable
from typing import Any

import websockets

from ..protocol import EspApStatusResponse

logger = logging.getLogger(__name__)

DEFAULT_ESP_AP_URL = "ws://192.168.4.1:81/ws/device"

MessageCallback = Callable[[dict[str, Any]], Awaitable[None] | None]
ErrorCallback = Callable[[str], Awaitable[None] | None]


class EspWsWorker:
    """Async outbound WebSocket client connecting to an ESP8266 SoftAP endpoint."""

    def __init__(
        self,
        url: str = DEFAULT_ESP_AP_URL,
        on_message: MessageCallback | None = None,
        on_disconnect: ErrorCallback | None = None,
    ) -> None:
        self.url = url.strip() or DEFAULT_ESP_AP_URL
        self._on_message = on_message
        self._on_disconnect = on_disconnect
        self._ws: Any | None = None
        self._task: asyncio.Task[None] | None = None
        self._connected = False
        self._stopping = False
        self.device_id: str | None = None
        self.last_error: str | None = None

    @property
    def is_connected(self) -> bool:
        return self._connected and self._ws is not None

    def status(self) -> EspApStatusResponse:
        return EspApStatusResponse(
            connected=self.is_connected,
            url=self.url,
            device_id=self.device_id,
            last_error=self.last_error,
        )

    async def start(self) -> None:
        """Connect to the ESP8266 SoftAP WebSocket, request status, and begin reading."""
        if self._task is not None and not self._task.done():
            return

        self._stopping = False
        self.last_error = None
        self._ws = await websockets.connect(
            self.url,
            open_timeout=5.0,
            ping_interval=10.0,
            ping_timeout=10.0,
        )
        self._connected = True
        await self.send_json({"cmd": "get_status"})
        self._task = asyncio.create_task(self._read_loop(), name=f"esp-ws-worker-{self.url}")

    async def stop(self) -> None:
        """Cleanly close the WebSocket connection and stop the reader task."""
        self._stopping = True
        self._connected = False
        task = self._task
        self._task = None
        ws = self._ws
        self._ws = None
        if ws is not None:
            try:
                await ws.close()
            except Exception:
                pass
        if task is not None and not task.done():
            task.cancel()
            try:
                await task
            except asyncio.CancelledError:
                pass
            except Exception:
                pass

    async def send_json(self, command: dict[str, Any]) -> bool:
        """Send a JSON command object to the ESP8266 SoftAP WebSocket."""
        ws = self._ws
        if not self._connected or ws is None:
            return False
        try:
            await ws.send(json.dumps(command, separators=(",", ":")))
            return True
        except Exception as exc:
            self.last_error = str(exc)
            logger.warning("ESP SoftAP WS send failed (%s): %s", self.url, exc)
            return False

    async def _read_loop(self) -> None:
        disconnect_reason: str | None = None
        ws = self._ws
        try:
            if ws is None:
                return
            async for raw in ws:
                if self._stopping:
                    break
                if not isinstance(raw, str):
                    try:
                        raw = raw.decode("utf-8", errors="ignore")
                    except Exception:
                        continue
                try:
                    msg = json.loads(raw)
                except json.JSONDecodeError:
                    logger.debug("Ignoring malformed JSON from ESP SoftAP %s: %r", self.url, raw[:120])
                    continue
                if not isinstance(msg, dict):
                    continue
                dev_id = msg.get("device_id")
                if isinstance(dev_id, str) and dev_id:
                    self.device_id = dev_id
                if self._on_message is not None:
                    try:
                        res = self._on_message(msg)
                        if asyncio.iscoroutine(res):
                            await res
                    except Exception:
                        logger.exception("ESP SoftAP message callback failed")
        except asyncio.CancelledError:
            raise
        except Exception as exc:
            if not self._stopping:
                disconnect_reason = str(exc)
                self.last_error = disconnect_reason
                logger.warning("ESP SoftAP WS closed (%s): %s", self.url, exc)
        finally:
            self._connected = False
            if not self._stopping and disconnect_reason is None:
                disconnect_reason = "Connection closed by ESP8266"
            if not self._stopping and disconnect_reason and self._on_disconnect is not None:
                try:
                    res = self._on_disconnect(disconnect_reason)
                    if asyncio.iscoroutine(res):
                        await res
                except Exception:
                    logger.exception("ESP SoftAP disconnect callback failed")

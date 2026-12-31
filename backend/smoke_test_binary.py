"""Cross-platform smoke test for the compiled PyInstaller thrust-backend binary."""

from __future__ import annotations

import json
import os
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

BACKEND_DIR = Path(__file__).resolve().parent


def _find_free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def _http_json(url: str, method: str = "GET", body: dict | None = None) -> dict:
    data = json.dumps(body).encode("utf-8") if body is not None else None
    headers = {"Content-Type": "application/json"} if data is not None else {}
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=2.0) as resp:
        return json.loads(resp.read().decode("utf-8"))


def main() -> None:
    exe_name = "thrust-backend.exe" if sys.platform == "win32" else "thrust-backend"
    bin_path = BACKEND_DIR / "dist" / "thrust-backend" / exe_name
    if not bin_path.exists():
        raise FileNotFoundError(f"Compiled binary not found: {bin_path}")

    port = _find_free_port()
    base_url = f"http://127.0.0.1:{port}"

    with tempfile.TemporaryDirectory(prefix="thrust_smoke_") as tmpdir:
        db_path = Path(tmpdir) / "smoke.db"
        env = {
            **os.environ,
            "THRUST_HOST": "127.0.0.1",
            "THRUST_PORT": str(port),
            "THRUST_DB_PATH": str(db_path),
        }
        proc = subprocess.Popen(
            [str(bin_path)],
            cwd=tmpdir,
            env=env,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        try:
            health: dict | None = None
            for _ in range(40):
                if proc.poll() is not None:
                    raise RuntimeError(f"thrust-backend exited prematurely with code {proc.returncode}")
                try:
                    health = _http_json(f"{base_url}/api/v1/health")
                    break
                except (urllib.error.URLError, ConnectionError, TimeoutError):
                    time.sleep(0.25)

            assert health is not None, "Timed out waiting for /api/v1/health"
            assert health.get("status") == "ok", f"Unexpected health payload: {health}"
            assert isinstance(health.get("connected_devices"), int), f"Missing connected_devices: {health}"

            sim = _http_json(
                f"{base_url}/api/v1/sources/simulator/start",
                method="POST",
                body={"profile": "step_sweep", "rate_hz": 50.0, "peak_thrust_g": 1200.0, "noise_g": 1.0},
            )
            assert sim.get("running") is True, f"Simulator failed to start: {sim}"
            print(f"Smoke test passed on {sys.platform} ({base_url})")
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=5)


if __name__ == "__main__":
    main()

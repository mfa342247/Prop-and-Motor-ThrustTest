"""Cross-platform PyInstaller build script for thrust-backend."""

from __future__ import annotations

from pathlib import Path
import PyInstaller.__main__

BACKEND_DIR = Path(__file__).resolve().parent


def main() -> None:
    PyInstaller.__main__.run(
        [
            "--noconfirm",
            "--clean",
            "--onedir",
            "--name=thrust-backend",
            "--distpath",
            str(BACKEND_DIR / "dist"),
            "--workpath",
            str(BACKEND_DIR / "build"),
            "--specpath",
            str(BACKEND_DIR / "build"),
            "--paths",
            str(BACKEND_DIR),
            "--collect-submodules=serial",
            "--collect-submodules=uvicorn",
            "--collect-submodules=websockets",
            str(BACKEND_DIR / "run_server.py"),
        ]
    )


if __name__ == "__main__":
    main()

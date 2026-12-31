"""Cross-platform PyInstaller build script for thrust-backend."""

from __future__ import annotations

import sys
from pathlib import Path
import PyInstaller.__main__

BACKEND_DIR = Path(__file__).resolve().parent


def main() -> None:
    args = [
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
    ]
    if sys.platform == "win32":
        args.append("--noconsole")
    args.append(str(BACKEND_DIR / "run_server.py"))
    PyInstaller.__main__.run(args)


if __name__ == "__main__":
    main()

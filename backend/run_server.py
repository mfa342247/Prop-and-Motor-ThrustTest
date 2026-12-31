"""Standalone PyInstaller entrypoint for the Thrust Bench FastAPI backend."""

from __future__ import annotations

import multiprocessing
import os
import sys
import uvicorn

from app.config import Settings
from app.main import create_app


def main() -> None:
    multiprocessing.freeze_support()
    # PyInstaller --noconsole on Windows leaves stdout/stderr as None,
    # which crashes logging/uvicorn stream handlers if not guarded.
    if sys.stdout is None:
        sys.stdout = open(os.devnull, "w", encoding="utf-8")
    if sys.stderr is None:
        sys.stderr = open(os.devnull, "w", encoding="utf-8")

    settings = Settings()
    app = create_app(settings)
    uvicorn.run(
        app,
        host=settings.host,
        port=settings.port,
        log_level="warning",
        log_config=None,
    )


if __name__ == "__main__":
    main()

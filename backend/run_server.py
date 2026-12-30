"""Standalone PyInstaller entrypoint for the Thrust Bench FastAPI backend."""

from __future__ import annotations

import multiprocessing
import uvicorn

from app.config import Settings
from app.main import create_app


def main() -> None:
    multiprocessing.freeze_support()
    settings = Settings()
    app = create_app(settings)
    uvicorn.run(
        app,
        host=settings.host,
        port=settings.port,
        log_level="warning",
    )


if __name__ == "__main__":
    main()

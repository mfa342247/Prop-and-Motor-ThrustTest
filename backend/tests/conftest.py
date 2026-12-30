"""Shared pytest fixtures using isolated temporary SQLite databases."""

from __future__ import annotations

from collections.abc import Iterator
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from app.config import Settings
from app.main import create_app


@pytest.fixture
def temp_settings(tmp_path: Path) -> Settings:
    return Settings(
        db_path=tmp_path / "test_thrust.db",
        live_buffer_max_samples=2000,
        simulator_autostart=False,
        command_ack_timeout_s=2.0,
    )


@pytest.fixture
def client(temp_settings: Settings) -> Iterator[TestClient]:
    app = create_app(temp_settings)
    with TestClient(app) as tc:
        yield tc

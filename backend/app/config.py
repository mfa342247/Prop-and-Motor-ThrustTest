"""Application configuration via environment variables (THRUST_ prefix)."""

from __future__ import annotations

from pathlib import Path
from pydantic import Field
from pydantic_settings import BaseSettings, SettingsConfigDict

BACKEND_DIR = Path(__file__).resolve().parent.parent
DEFAULT_DB_PATH = BACKEND_DIR / "data" / "thrust_test.db"


class Settings(BaseSettings):
    """Runtime settings for the thrust test backend."""

    model_config = SettingsConfigDict(
        env_prefix="THRUST_",
        env_file=".env",
        env_file_encoding="utf-8",
        extra="ignore",
    )

    db_path: Path = Field(default=DEFAULT_DB_PATH)
    host: str = Field(default="0.0.0.0")
    port: int = Field(default=8000, ge=1, le=65535)
    serial_port: str | None = Field(default=None)
    serial_baud: int = Field(default=115200, ge=1200, le=2000000)
    live_buffer_max_samples: int = Field(default=5000, ge=10, le=200000)
    cors_origins: list[str] = Field(default_factory=lambda: ["*"])
    simulator_autostart: bool = Field(default=False)
    command_ack_timeout_s: float = Field(default=5.0, gt=0.1, le=60.0)
    default_tare_samples: int = Field(default=20, ge=1, le=500)
    default_calibrate_samples: int = Field(default=20, ge=1, le=500)

    def resolved_db_path(self) -> Path | str:
        """Return a safe resolved filesystem path (or ':memory:' verbatim)."""
        raw = str(self.db_path)
        if raw == ":memory:":
            return raw
        path = Path(raw).expanduser()
        if not path.is_absolute():
            path = (Path.cwd() / path).resolve()
        return path

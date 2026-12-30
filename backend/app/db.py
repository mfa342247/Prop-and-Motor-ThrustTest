"""Thread-safe SQLite storage (WAL mode) for thrust runs, samples, and calibration profiles."""

from __future__ import annotations

import sqlite3
import threading
import time
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from .calibration import compute_impulse_ns, grams_to_kgf

UINT32_MASK = 0xFFFFFFFF
UINT32_HALF = 0x80000000
WRAP_HIGH_THRESHOLD = 0xF0000000
WRAP_LOW_THRESHOLD = 0x10000000


def utc_now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


@dataclass
class _ActiveRunState:
    run_id: int
    t0_device_id: str | None = None
    t0_device_ms: int | None = None
    t0_server_ts: float | None = None
    prev_device_ms: int | None = None
    unwrapped_ms: int = 0
    use_server_fallback: bool = False
    sample_count: int = 0
    last_elapsed_s: float = 0.0
    last_thrust_n: float = 0.0
    sum_thrust_g: float = 0.0
    sum_thrust_n: float = 0.0
    peak_thrust_g: float = 0.0
    peak_thrust_n: float = 0.0
    total_impulse_ns: float = 0.0


def _row_to_run_dict(row: sqlite3.Row) -> dict[str, Any]:
    peak_g = float(row["peak_thrust_g"])
    avg_g = float(row["avg_thrust_g"])
    return {
        "id": int(row["id"]),
        "name": row["name"],
        "motor_name": row["motor_name"],
        "prop_name": row["prop_name"],
        "battery_info": row["battery_info"],
        "notes": row["notes"],
        "status": row["status"],
        "started_at": row["started_at"],
        "ended_at": row["ended_at"],
        "t0_device_ms": int(row["t0_device_ms"]) if row["t0_device_ms"] is not None else None,
        "t0_server_ts": float(row["t0_server_ts"]) if row["t0_server_ts"] is not None else None,
        "sample_count": int(row["sample_count"]),
        "duration_s": float(row["duration_s"]),
        "peak_thrust_g": peak_g,
        "peak_thrust_n": float(row["peak_thrust_n"]),
        "peak_thrust_kgf": grams_to_kgf(peak_g),
        "avg_thrust_g": avg_g,
        "avg_thrust_n": float(row["avg_thrust_n"]),
        "avg_thrust_kgf": grams_to_kgf(avg_g),
        "total_impulse_ns": float(row["total_impulse_ns"]),
    }


def _row_to_profile_dict(row: sqlite3.Row) -> dict[str, Any]:
    return {
        "id": int(row["id"]),
        "name": row["name"],
        "offset": int(row["offset"]),
        "scale_factor": float(row["scale_factor"]),
        "is_active": bool(row["is_active"]),
        "created_at": row["created_at"],
    }


class ThrustDatabase:
    """SQLite persistence layer protected by a reentrant lock."""

    def __init__(self, db_path: Path | str, auto_close_orphaned_runs: bool = True) -> None:
        self._db_path = str(db_path)
        if self._db_path != ":memory:":
            Path(self._db_path).parent.mkdir(parents=True, exist_ok=True)
        self._lock = threading.RLock()
        self._conn = sqlite3.connect(self._db_path, check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        self._active_state: _ActiveRunState | None = None
        self._init_schema()
        if auto_close_orphaned_runs:
            self._close_orphaned_runs()

    def _init_schema(self) -> None:
        with self._lock:
            cur = self._conn.cursor()
            cur.execute("PRAGMA journal_mode=WAL;")
            cur.execute("PRAGMA synchronous=NORMAL;")
            cur.execute("PRAGMA foreign_keys=ON;")
            cur.execute("PRAGMA busy_timeout=5000;")
            cur.executescript(
                """
                CREATE TABLE IF NOT EXISTS test_runs (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    name TEXT NOT NULL DEFAULT '',
                    motor_name TEXT NOT NULL DEFAULT '',
                    prop_name TEXT NOT NULL DEFAULT '',
                    battery_info TEXT NOT NULL DEFAULT '',
                    notes TEXT NOT NULL DEFAULT '',
                    status TEXT NOT NULL CHECK(status IN ('recording', 'completed')),
                    started_at TEXT NOT NULL,
                    ended_at TEXT,
                    t0_device_ms INTEGER,
                    t0_server_ts REAL,
                    sample_count INTEGER NOT NULL DEFAULT 0,
                    duration_s REAL NOT NULL DEFAULT 0.0,
                    peak_thrust_g REAL NOT NULL DEFAULT 0.0,
                    peak_thrust_n REAL NOT NULL DEFAULT 0.0,
                    avg_thrust_g REAL NOT NULL DEFAULT 0.0,
                    avg_thrust_n REAL NOT NULL DEFAULT 0.0,
                    total_impulse_ns REAL NOT NULL DEFAULT 0.0
                );

                CREATE TABLE IF NOT EXISTS thrust_samples (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    run_id INTEGER NOT NULL,
                    seq INTEGER NOT NULL,
                    device_id TEXT NOT NULL,
                    device_ms INTEGER NOT NULL,
                    elapsed_s REAL NOT NULL,
                    server_ts REAL NOT NULL,
                    raw INTEGER NOT NULL,
                    thrust_g REAL NOT NULL,
                    thrust_n REAL NOT NULL,
                    thrust_kgf REAL NOT NULL,
                    FOREIGN KEY (run_id) REFERENCES test_runs(id) ON DELETE CASCADE
                );

                CREATE INDEX IF NOT EXISTS idx_thrust_samples_run_elapsed
                    ON thrust_samples(run_id, elapsed_s);

                CREATE TABLE IF NOT EXISTS calibration_profiles (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    name TEXT NOT NULL,
                    offset INTEGER NOT NULL,
                    scale_factor REAL NOT NULL,
                    is_active INTEGER NOT NULL DEFAULT 0,
                    created_at TEXT NOT NULL
                );
                """
            )
            self._conn.commit()

    def _close_orphaned_runs(self) -> None:
        with self._lock:
            rows = self._conn.execute(
                "SELECT id FROM test_runs WHERE status = 'recording'"
            ).fetchall()
            for row in rows:
                self._finalize_run_locked(int(row["id"]))

    def close(self) -> None:
        with self._lock:
            self._active_state = None
            self._conn.close()

    # ------------------------------------------------------------------
    # Test runs
    # ------------------------------------------------------------------

    def get_active_run_id(self) -> int | None:
        with self._lock:
            if self._active_state is not None:
                return self._active_state.run_id
            row = self._conn.execute(
                "SELECT id FROM test_runs WHERE status = 'recording' ORDER BY id DESC LIMIT 1"
            ).fetchone()
            return int(row["id"]) if row is not None else None

    def start_run(
        self,
        name: str = "",
        motor_name: str = "",
        prop_name: str = "",
        battery_info: str = "",
        notes: str = "",
    ) -> dict[str, Any]:
        with self._lock:
            existing = self.get_active_run_id()
            if existing is not None:
                raise RuntimeError(f"Run {existing} is already recording")

            started_at = utc_now_iso()
            run_name = name.strip() or f"Run {started_at[:19].replace('T', ' ')} UTC"
            cur = self._conn.execute(
                """
                INSERT INTO test_runs (
                    name, motor_name, prop_name, battery_info, notes,
                    status, started_at
                ) VALUES (?, ?, ?, ?, ?, 'recording', ?)
                """,
                (run_name, motor_name, prop_name, battery_info, notes, started_at),
            )
            run_id = int(cur.lastrowid)
            self._conn.commit()
            self._active_state = _ActiveRunState(run_id=run_id)
            row = self._conn.execute("SELECT * FROM test_runs WHERE id = ?", (run_id,)).fetchone()
            return _row_to_run_dict(row)

    def _compute_elapsed_s(
        self,
        state: _ActiveRunState,
        device_id: str,
        device_ms: int,
        server_ts: float,
    ) -> float:
        curr_ms = int(device_ms) & UINT32_MASK
        if state.sample_count == 0:
            state.t0_device_id = device_id
            state.t0_device_ms = curr_ms
            state.t0_server_ts = server_ts
            state.prev_device_ms = curr_ms
            state.unwrapped_ms = 0
            return 0.0

        assert state.t0_server_ts is not None
        if (
            not state.use_server_fallback
            and device_id == state.t0_device_id
            and state.prev_device_ms is not None
        ):
            prev_ms = state.prev_device_ms
            if curr_ms >= prev_ms and (curr_ms - prev_ms) < UINT32_HALF:
                state.unwrapped_ms += curr_ms - prev_ms
                state.prev_device_ms = curr_ms
                return state.unwrapped_ms / 1000.0
            if prev_ms >= WRAP_HIGH_THRESHOLD and curr_ms < WRAP_LOW_THRESHOLD:
                delta_ms = (curr_ms - prev_ms) & UINT32_MASK
                state.unwrapped_ms += delta_ms
                state.prev_device_ms = curr_ms
                return state.unwrapped_ms / 1000.0
            # Device rebooted or clock jumped backwards: fall back to server timestamps.
            state.use_server_fallback = True
        elif device_id != state.t0_device_id:
            # Multi-device stream in one run: keep monotonic elapsed_s on server clock.
            state.use_server_fallback = True

        return max(state.last_elapsed_s, server_ts - state.t0_server_ts)

    def insert_samples_batch(
        self,
        run_id: int,
        items: list[dict[str, Any]],
    ) -> list[float]:
        """Insert one or more samples for the active recording run in one transaction.

        Returns the computed `elapsed_s` for each inserted sample.
        """
        if not items:
            return []

        with self._lock:
            if self._active_state is None or self._active_state.run_id != run_id:
                row = self._conn.execute(
                    "SELECT status, t0_device_ms, t0_server_ts, sample_count, duration_s, "
                    "peak_thrust_g, peak_thrust_n, avg_thrust_g, avg_thrust_n, total_impulse_ns "
                    "FROM test_runs WHERE id = ?",
                    (run_id,),
                ).fetchone()
                if row is None or row["status"] != "recording":
                    raise ValueError(f"Run {run_id} is not actively recording")
                # Rebuild minimal state from DB if ever missing.
                last_sample = self._conn.execute(
                    "SELECT device_id, device_ms, elapsed_s, thrust_n FROM thrust_samples "
                    "WHERE run_id = ? ORDER BY id DESC LIMIT 1",
                    (run_id,),
                ).fetchone()
                count = int(row["sample_count"])
                state = _ActiveRunState(
                    run_id=run_id,
                    t0_device_ms=row["t0_device_ms"],
                    t0_server_ts=row["t0_server_ts"],
                    sample_count=count,
                    last_elapsed_s=float(row["duration_s"]),
                    sum_thrust_g=float(row["avg_thrust_g"]) * count,
                    sum_thrust_n=float(row["avg_thrust_n"]) * count,
                    peak_thrust_g=float(row["peak_thrust_g"]),
                    peak_thrust_n=float(row["peak_thrust_n"]),
                    total_impulse_ns=float(row["total_impulse_ns"]),
                )
                if last_sample is not None:
                    state.t0_device_id = last_sample["device_id"]
                    state.prev_device_ms = int(last_sample["device_ms"]) & UINT32_MASK
                    state.unwrapped_ms = round(float(last_sample["elapsed_s"]) * 1000.0)
                    state.last_elapsed_s = float(last_sample["elapsed_s"])
                    state.last_thrust_n = float(last_sample["thrust_n"])
                self._active_state = state

            state = self._active_state
            elapsed_list: list[float] = []
            rows_to_insert: list[tuple[Any, ...]] = []

            for item in items:
                server_ts = float(item.get("server_ts") if item.get("server_ts") is not None else time.time())
                device_id = str(item["device_id"])
                device_ms = int(item["device_ms"])
                thrust_g = float(item["thrust_g"])
                thrust_n = float(item["thrust_n"])
                thrust_kgf = float(item.get("thrust_kgf", thrust_g / 1000.0))

                elapsed_s = self._compute_elapsed_s(state, device_id, device_ms, server_ts)
                if state.sample_count == 0:
                    state.peak_thrust_g = thrust_g
                    state.peak_thrust_n = thrust_n
                else:
                    dt = max(0.0, elapsed_s - state.last_elapsed_s)
                    state.total_impulse_ns += 0.5 * (state.last_thrust_n + thrust_n) * dt
                    if thrust_g > state.peak_thrust_g:
                        state.peak_thrust_g = thrust_g
                    if thrust_n > state.peak_thrust_n:
                        state.peak_thrust_n = thrust_n

                state.sample_count += 1
                state.sum_thrust_g += thrust_g
                state.sum_thrust_n += thrust_n
                state.last_elapsed_s = elapsed_s
                state.last_thrust_n = thrust_n

                elapsed_list.append(elapsed_s)
                rows_to_insert.append(
                    (
                        run_id,
                        int(item["seq"]),
                        device_id,
                        device_ms,
                        elapsed_s,
                        server_ts,
                        int(item["raw"]),
                        thrust_g,
                        thrust_n,
                        thrust_kgf,
                    )
                )

            self._conn.executemany(
                """
                INSERT INTO thrust_samples (
                    run_id, seq, device_id, device_ms, elapsed_s, server_ts,
                    raw, thrust_g, thrust_n, thrust_kgf
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                rows_to_insert,
            )

            avg_g = state.sum_thrust_g / state.sample_count
            avg_n = state.sum_thrust_n / state.sample_count
            self._conn.execute(
                """
                UPDATE test_runs
                SET t0_device_ms = ?,
                    t0_server_ts = ?,
                    sample_count = ?,
                    duration_s = ?,
                    peak_thrust_g = ?,
                    peak_thrust_n = ?,
                    avg_thrust_g = ?,
                    avg_thrust_n = ?,
                    total_impulse_ns = ?
                WHERE id = ?
                """,
                (
                    state.t0_device_ms,
                    state.t0_server_ts,
                    state.sample_count,
                    state.last_elapsed_s,
                    state.peak_thrust_g,
                    state.peak_thrust_n,
                    avg_g,
                    avg_n,
                    state.total_impulse_ns,
                    run_id,
                ),
            )
            self._conn.commit()
            return elapsed_list

    def _finalize_run_locked(self, run_id: int) -> dict[str, Any] | None:
        row = self._conn.execute("SELECT * FROM test_runs WHERE id = ?", (run_id,)).fetchone()
        if row is None:
            return None

        sample_rows = self._conn.execute(
            "SELECT elapsed_s, thrust_g, thrust_n FROM thrust_samples "
            "WHERE run_id = ? ORDER BY elapsed_s ASC, id ASC",
            (run_id,),
        ).fetchall()

        sample_count = len(sample_rows)
        if sample_count == 0:
            duration_s = 0.0
            peak_g = 0.0
            peak_n = 0.0
            avg_g = 0.0
            avg_n = 0.0
            impulse_ns = 0.0
        else:
            duration_s = max(0.0, float(sample_rows[-1]["elapsed_s"]) - float(sample_rows[0]["elapsed_s"]))
            thrust_gs = [float(r["thrust_g"]) for r in sample_rows]
            thrust_ns = [float(r["thrust_n"]) for r in sample_rows]
            peak_g = max(thrust_gs)
            peak_n = max(thrust_ns)
            avg_g = sum(thrust_gs) / sample_count
            avg_n = sum(thrust_ns) / sample_count
            impulse_ns = compute_impulse_ns(sample_rows, time_key="elapsed_s", force_key="thrust_n")

        ended_at = row["ended_at"] or utc_now_iso()
        self._conn.execute(
            """
            UPDATE test_runs
            SET status = 'completed',
                ended_at = ?,
                sample_count = ?,
                duration_s = ?,
                peak_thrust_g = ?,
                peak_thrust_n = ?,
                avg_thrust_g = ?,
                avg_thrust_n = ?,
                total_impulse_ns = ?
            WHERE id = ?
            """,
            (ended_at, sample_count, duration_s, peak_g, peak_n, avg_g, avg_n, impulse_ns, run_id),
        )
        self._conn.commit()
        if self._active_state is not None and self._active_state.run_id == run_id:
            self._active_state = None
        updated = self._conn.execute("SELECT * FROM test_runs WHERE id = ?", (run_id,)).fetchone()
        return _row_to_run_dict(updated)

    def stop_run(self, run_id: int | None = None) -> dict[str, Any] | None:
        with self._lock:
            target_id = run_id if run_id is not None else self.get_active_run_id()
            if target_id is None:
                return None
            return self._finalize_run_locked(target_id)

    def list_runs(self, limit: int = 200, offset: int = 0) -> list[dict[str, Any]]:
        with self._lock:
            rows = self._conn.execute(
                "SELECT * FROM test_runs ORDER BY id DESC LIMIT ? OFFSET ?",
                (limit, offset),
            ).fetchall()
            return [_row_to_run_dict(r) for r in rows]

    def get_run(self, run_id: int) -> dict[str, Any] | None:
        with self._lock:
            row = self._conn.execute("SELECT * FROM test_runs WHERE id = ?", (run_id,)).fetchone()
            return _row_to_run_dict(row) if row is not None else None

    def delete_run(self, run_id: int) -> bool:
        with self._lock:
            cur = self._conn.execute("DELETE FROM test_runs WHERE id = ?", (run_id,))
            self._conn.commit()
            if self._active_state is not None and self._active_state.run_id == run_id:
                self._active_state = None
            return cur.rowcount > 0

    def get_run_samples(self, run_id: int) -> list[dict[str, Any]]:
        with self._lock:
            rows = self._conn.execute(
                """
                SELECT id, run_id, seq, device_id, device_ms, elapsed_s, server_ts,
                       raw, thrust_g, thrust_n, thrust_kgf
                FROM thrust_samples
                WHERE run_id = ?
                ORDER BY elapsed_s ASC, id ASC
                """,
                (run_id,),
            ).fetchall()
            return [
                {
                    "id": int(r["id"]),
                    "run_id": int(r["run_id"]),
                    "seq": int(r["seq"]),
                    "device_id": r["device_id"],
                    "device_ms": int(r["device_ms"]),
                    "elapsed_s": float(r["elapsed_s"]),
                    "server_ts": float(r["server_ts"]),
                    "raw": int(r["raw"]),
                    "thrust_g": float(r["thrust_g"]),
                    "thrust_n": float(r["thrust_n"]),
                    "thrust_kgf": float(r["thrust_kgf"]),
                }
                for r in rows
            ]

    # ------------------------------------------------------------------
    # Calibration profiles
    # ------------------------------------------------------------------

    def list_calibration_profiles(self) -> list[dict[str, Any]]:
        with self._lock:
            rows = self._conn.execute(
                "SELECT * FROM calibration_profiles ORDER BY is_active DESC, id DESC"
            ).fetchall()
            return [_row_to_profile_dict(r) for r in rows]

    def get_active_calibration_profile(self) -> dict[str, Any] | None:
        with self._lock:
            row = self._conn.execute(
                "SELECT * FROM calibration_profiles WHERE is_active = 1 ORDER BY id DESC LIMIT 1"
            ).fetchone()
            return _row_to_profile_dict(row) if row is not None else None

    def create_calibration_profile(
        self,
        name: str,
        offset: int,
        scale_factor: float,
        activate: bool = False,
    ) -> dict[str, Any]:
        if scale_factor == 0.0:
            raise ValueError("scale_factor must not be zero")
        with self._lock:
            if activate:
                self._conn.execute("UPDATE calibration_profiles SET is_active = 0")
            cur = self._conn.execute(
                """
                INSERT INTO calibration_profiles (name, offset, scale_factor, is_active, created_at)
                VALUES (?, ?, ?, ?, ?)
                """,
                (name.strip(), int(offset), float(scale_factor), 1 if activate else 0, utc_now_iso()),
            )
            profile_id = int(cur.lastrowid)
            self._conn.commit()
            row = self._conn.execute(
                "SELECT * FROM calibration_profiles WHERE id = ?",
                (profile_id,),
            ).fetchone()
            return _row_to_profile_dict(row)

    def activate_calibration_profile(self, profile_id: int) -> dict[str, Any] | None:
        with self._lock:
            existing = self._conn.execute(
                "SELECT id FROM calibration_profiles WHERE id = ?",
                (profile_id,),
            ).fetchone()
            if existing is None:
                return None
            self._conn.execute("UPDATE calibration_profiles SET is_active = 0")
            self._conn.execute(
                "UPDATE calibration_profiles SET is_active = 1 WHERE id = ?",
                (profile_id,),
            )
            self._conn.commit()
            row = self._conn.execute(
                "SELECT * FROM calibration_profiles WHERE id = ?",
                (profile_id,),
            ).fetchone()
            return _row_to_profile_dict(row)

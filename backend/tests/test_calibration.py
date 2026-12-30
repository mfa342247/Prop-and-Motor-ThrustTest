"""Unit tests for calibration formulas, impulse integration, and downsampling."""

from __future__ import annotations

import math

import pytest

from app.calibration import (
    G0,
    G_TO_N,
    apply_calibration,
    compute_impulse_ns,
    compute_scale_factor,
    convert_thrust_unit,
    downsample_series,
    grams_to_kgf,
    grams_to_newtons,
    raw_to_grams,
)
from app.db import ThrustDatabase


def test_gravity_constants_and_conversions() -> None:
    assert math.isclose(G0, 9.80665, rel_tol=1e-12)
    assert math.isclose(G_TO_N, 0.00980665, rel_tol=1e-12)

    g = raw_to_grams(raw=842150, offset=838860, scale_factor=420.5)
    assert math.isclose(g, (842150 - 838860) / 420.5, rel_tol=1e-12)

    n = grams_to_newtons(g)
    kgf = grams_to_kgf(g)
    assert math.isclose(n, g * 0.00980665, rel_tol=1e-12)
    assert math.isclose(kgf, g / 1000.0, rel_tol=1e-12)

    g2, n2, kgf2 = apply_calibration(842150, 838860, 420.5)
    assert (g2, n2, kgf2) == (g, n, kgf)

    assert math.isclose(convert_thrust_unit(500.0, "g"), 500.0)
    assert math.isclose(convert_thrust_unit(500.0, "gf"), 500.0)
    assert math.isclose(convert_thrust_unit(500.0, "n"), 500.0 * 0.00980665)
    assert math.isclose(convert_thrust_unit(500.0, "kgf"), 0.5)
    assert math.isclose(convert_thrust_unit(453.59237, "lbf"), 1.0, rel_tol=1e-12)
    assert math.isclose(convert_thrust_unit(453.59237, "ozf"), 16.0, rel_tol=1e-12)
    assert math.isclose(convert_thrust_unit(100.0, "mn"), 100.0 * 9.80665, rel_tol=1e-12)


def test_calibration_guards() -> None:
    with pytest.raises(ValueError, match="scale_factor"):
        raw_to_grams(1000, 500, 0.0)
    with pytest.raises(ValueError, match="scale_factor"):
        raw_to_grams(1000, 500, float("nan"))
    with pytest.raises(ValueError, match="known_weight_g"):
        compute_scale_factor(1000, 500, 0.0)
    with pytest.raises(ValueError, match="known_weight_g"):
        compute_scale_factor(1000, 500, -100.0)
    with pytest.raises(ValueError, match="mean_raw"):
        compute_scale_factor(500, 500, 100.0)
    with pytest.raises(ValueError, match="Unsupported thrust unit"):
        convert_thrust_unit(10.0, "tonf")

    sf = compute_scale_factor(mean_raw=1049110, offset=838860, known_weight_g=500.0)
    assert math.isclose(sf, 420.5, rel_tol=1e-12)


def test_trapezoidal_impulse_integration() -> None:
    assert compute_impulse_ns([]) == 0.0
    assert compute_impulse_ns([{"elapsed_s": 0.0, "thrust_n": 5.0}]) == 0.0

    # Triangle from (0,0) -> (2,4) -> (4,0): area = 0.5 * 4 * 4 = 8.0 N*s
    samples = [
        {"elapsed_s": 0.0, "thrust_n": 0.0},
        {"elapsed_s": 2.0, "thrust_n": 4.0},
        {"elapsed_s": 4.0, "thrust_n": 0.0},
    ]
    assert math.isclose(compute_impulse_ns(samples), 8.0, rel_tol=1e-12)

    # Backwards timestamp clamped to dt=0
    tuples = [(0.0, 10.0), (1.0, 10.0), (0.5, 20.0), (2.5, 20.0)]
    # 0->1: 10.0, 1->0.5: 0.0, 0.5->2.5: 40.0
    assert math.isclose(compute_impulse_ns(tuples), 50.0, rel_tol=1e-12)


def test_downsample_preserves_global_peak_and_endpoints() -> None:
    n = 1000
    series = [{"elapsed_s": i * 0.0125, "thrust_g": 100.0 + math.sin(i / 15.0) * 50.0} for i in range(n)]
    # Inject sharp single-sample spike and trough
    series[371]["thrust_g"] = 1850.25
    series[742]["thrust_g"] = -42.75

    reduced = downsample_series(series, max_points=50, value_key="thrust_g", time_key="elapsed_s")
    assert len(reduced) <= 50
    assert reduced[0] is series[0]
    assert reduced[-1] is series[-1]
    assert max(p["thrust_g"] for p in reduced) == 1850.25
    assert min(p["thrust_g"] for p in reduced) == -42.75
    # Verify chronological order
    elapsed = [p["elapsed_s"] for p in reduced]
    assert elapsed == sorted(elapsed)

    # Edge cases for small max_points
    assert len(downsample_series(series, max_points=1)) == 1
    assert downsample_series(series, max_points=1)[0]["thrust_g"] == 1850.25
    assert len(downsample_series(series, max_points=2)) == 2
    assert len(downsample_series(series, max_points=3)) == 3
    assert max(p["thrust_g"] for p in downsample_series(series, max_points=3)) == 1850.25
    assert downsample_series(series[:10], max_points=20) == series[:10]

    with pytest.raises(ValueError, match="max_points"):
        downsample_series(series, max_points=0)


def test_db_device_ms_wraparound_and_reboot_fallback(tmp_path) -> None:
    db = ThrustDatabase(tmp_path / "wrap.db")
    try:
        run = db.start_run(name="wrap-test")
        # Near uint32 wraparound: 0xFFFFFF9C = 4294967196 -> +100ms -> 0x00000000 -> +100ms -> 100
        db.insert_samples_batch(
            run["id"],
            [
                {"seq": 1, "device_id": "esp-1", "device_ms": 0xFFFFFF9C, "server_ts": 100.0, "raw": 1, "thrust_g": 100.0, "thrust_n": 1.0},
                {"seq": 2, "device_id": "esp-1", "device_ms": 0x00000000, "server_ts": 100.1, "raw": 2, "thrust_g": 100.0, "thrust_n": 1.0},
                {"seq": 3, "device_id": "esp-1", "device_ms": 100, "server_ts": 100.2, "raw": 3, "thrust_g": 100.0, "thrust_n": 1.0},
                # Simulate unexpected ESP8266 reboot resetting device_ms to 50
                {"seq": 4, "device_id": "esp-1", "device_ms": 50, "server_ts": 100.35, "raw": 4, "thrust_g": 100.0, "thrust_n": 1.0},
                {"seq": 5, "device_id": "esp-1", "device_ms": 150, "server_ts": 100.45, "raw": 5, "thrust_g": 100.0, "thrust_n": 1.0},
            ],
        )
        stopped = db.stop_run(run["id"])
        assert stopped is not None
        assert stopped["sample_count"] == 5
        assert math.isclose(stopped["duration_s"], 0.45, rel_tol=1e-6)
        assert math.isclose(stopped["total_impulse_ns"], 0.45, rel_tol=1e-6)

        samples = db.get_run_samples(run["id"])
        elapsed = [s["elapsed_s"] for s in samples]
        assert elapsed == sorted(elapsed)
        assert math.isclose(elapsed[1], 0.1, abs_tol=1e-6)
        assert math.isclose(elapsed[2], 0.2, abs_tol=1e-6)
    finally:
        db.close()

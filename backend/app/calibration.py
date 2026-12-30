"""Physics conversions, calibration math, impulse integration, and downsampling."""

from __future__ import annotations

import math
from collections.abc import Callable, Mapping, Sequence
from typing import Any, Literal, TypeVar

G0 = 9.80665
G_TO_N = 0.00980665
LBF_TO_G = 453.59237
OZF_TO_G = 28.349523125
ThrustUnit = Literal["g", "gf", "n", "kgf", "lbf", "ozf", "mn"]
ALLOWED_UNITS: tuple[ThrustUnit, ...] = ("g", "gf", "n", "kgf", "lbf", "ozf", "mn")

T = TypeVar("T")


def _validate_finite(name: str, value: float) -> float:
    if not math.isfinite(value):
        raise ValueError(f"{name} must be finite, got {value!r}")
    return float(value)


def raw_to_grams(raw: int | float, offset: int | float, scale_factor: float) -> float:
    """Convert raw HX711 reading to grams-force."""
    scale = _validate_finite("scale_factor", scale_factor)
    if scale == 0.0:
        raise ValueError("scale_factor must not be zero")
    raw_f = _validate_finite("raw", raw)
    offset_f = _validate_finite("offset", offset)
    return (raw_f - offset_f) / scale


def grams_to_newtons(thrust_g: float) -> float:
    """Convert grams-force to Newtons using standard gravity G0 = 9.80665."""
    return _validate_finite("thrust_g", thrust_g) * G_TO_N


def grams_to_kgf(thrust_g: float) -> float:
    """Convert grams-force to kilograms-force."""
    return _validate_finite("thrust_g", thrust_g) / 1000.0


def compute_scale_factor(mean_raw: float, offset: float, known_weight_g: float) -> float:
    """Compute HX711 scale_factor from a known calibration weight in grams."""
    weight = _validate_finite("known_weight_g", known_weight_g)
    if weight <= 0.0:
        raise ValueError("known_weight_g must be greater than zero")
    raw_f = _validate_finite("mean_raw", mean_raw)
    offset_f = _validate_finite("offset", offset)
    delta = raw_f - offset_f
    if delta == 0.0:
        raise ValueError("mean_raw must differ from offset for calibration")
    return delta / weight


def apply_calibration(raw: int | float, offset: int | float, scale_factor: float) -> tuple[float, float, float]:
    """Return (thrust_g, thrust_n, thrust_kgf) from raw ADC reading and calibration."""
    thrust_g = raw_to_grams(raw, offset, scale_factor)
    return thrust_g, grams_to_newtons(thrust_g), grams_to_kgf(thrust_g)


def convert_thrust_unit(thrust_g: float, unit: str) -> float:
    """Convert grams-force to the requested unit ('g', 'gf', 'n', 'kgf', 'lbf', 'ozf', or 'mn')."""
    normalized = unit.lower()
    if normalized in ("g", "gf"):
        return float(thrust_g)
    if normalized == "n":
        return grams_to_newtons(thrust_g)
    if normalized == "kgf":
        return grams_to_kgf(thrust_g)
    if normalized == "lbf":
        return _validate_finite("thrust_g", thrust_g) / LBF_TO_G
    if normalized == "ozf":
        return _validate_finite("thrust_g", thrust_g) / OZF_TO_G
    if normalized == "mn":
        return grams_to_newtons(thrust_g) * 1000.0
    raise ValueError(f"Unsupported thrust unit {unit!r}; expected one of {ALLOWED_UNITS}")


def _extract_value(item: Any, key: str | Callable[[Any], float]) -> float:
    if callable(key):
        return float(key(item))
    if isinstance(item, Mapping):
        return float(item[key])
    try:
        return float(getattr(item, key))
    except AttributeError:
        return float(item[key])


def compute_impulse_ns(
    samples: Sequence[Any],
    time_key: str | Callable[[Any], float] = "elapsed_s",
    force_key: str | Callable[[Any], float] = "thrust_n",
) -> float:
    """Compute total impulse (Newton-seconds) via trapezoidal integration.

    Accepts either sequences of dicts/objects exposing `time_key` and `force_key`,
    or sequences of `(elapsed_s, thrust_n)` 2-tuples.
    """
    n = len(samples)
    if n < 2:
        return 0.0

    is_tuple_pairs = isinstance(samples[0], tuple) and len(samples[0]) == 2
    total = 0.0
    if is_tuple_pairs:
        prev_t, prev_f = float(samples[0][0]), float(samples[0][1])
        for i in range(1, n):
            curr_t, curr_f = float(samples[i][0]), float(samples[i][1])
            dt = max(0.0, curr_t - prev_t)
            total += 0.5 * (prev_f + curr_f) * dt
            prev_t, prev_f = curr_t, curr_f
    else:
        prev_t = _extract_value(samples[0], time_key)
        prev_f = _extract_value(samples[0], force_key)
        for i in range(1, n):
            curr_t = _extract_value(samples[i], time_key)
            curr_f = _extract_value(samples[i], force_key)
            dt = max(0.0, curr_t - prev_t)
            total += 0.5 * (prev_f + curr_f) * dt
            prev_t, prev_f = curr_t, curr_f
    return total


def downsample_series(
    samples: Sequence[T],
    max_points: int,
    value_key: str | Callable[[T], float] = "thrust_g",
    time_key: str | Callable[[T], float] = "elapsed_s",
) -> list[T]:
    """Peak-preserving min-max bucket downsampling keeping chronological order.

    Guarantees:
    - If `len(samples) <= max_points`, returns all samples unchanged.
    - Returned length is always `<= max_points`.
    - For `max_points >= 4`, strictly preserves first point, last point,
      global minimum, and global maximum.
    - For `max_points == 3`, preserves first, last, and global maximum (plus
      global minimum if the global maximum coincides with an endpoint).
    - For `max_points == 2`, preserves global maximum and last (or first if max is last).
    - For `max_points == 1`, preserves the global maximum.
    """
    if max_points < 1:
        raise ValueError("max_points must be >= 1")

    n = len(samples)
    if n <= max_points:
        return list(samples)

    values = [_extract_value(item, value_key) for item in samples]
    # Use time_key validation/sorting check only lazily; assume caller provides ordered series,
    # and break index ties deterministically by earliest index.
    _ = time_key

    global_min_idx = 0
    global_max_idx = 0
    global_min_val = values[0]
    global_max_val = values[0]
    for idx in range(1, n):
        v = values[idx]
        if v < global_min_val:
            global_min_val = v
            global_min_idx = idx
        if v > global_max_val:
            global_max_val = v
            global_max_idx = idx

    if max_points == 1:
        return [samples[global_max_idx]]

    if max_points == 2:
        selected = {global_max_idx}
        selected.add(0 if global_max_idx != 0 else n - 1)
        return [samples[i] for i in sorted(selected)]

    if max_points == 3:
        selected = {0, n - 1, global_max_idx}
        if len(selected) < 3:
            selected.add(global_min_idx)
        return [samples[i] for i in sorted(selected)]

    # max_points >= 4: pin endpoints, partition interior into min/max buckets.
    # Every interior index belongs to a bucket whose min and max are emitted,
    # so global_min_idx and global_max_idx are mathematically guaranteed to be included.
    selected: set[int] = {0, n - 1}
    interior_count = n - 2
    bucket_count = (max_points - 2) // 2

    for b in range(bucket_count):
        start = 1 + (b * interior_count) // bucket_count
        end = 1 + ((b + 1) * interior_count) // bucket_count
        if start >= end:
            continue
        min_idx = start
        max_idx = start
        min_val = values[start]
        max_val = values[start]
        for idx in range(start + 1, end):
            v = values[idx]
            if v < min_val:
                min_val = v
                min_idx = idx
            if v > max_val:
                max_val = v
                max_idx = idx
        selected.add(min_idx)
        selected.add(max_idx)

    # Extra safeguard: guarantee global extrema presence regardless of edge rounding.
    if global_max_idx not in selected or global_min_idx not in selected:
        selected.add(global_max_idx)
        selected.add(global_min_idx)

    # If odd max_points left one spare slot (never required for extrema), keep sorted subset.
    return [samples[i] for i in sorted(selected)]

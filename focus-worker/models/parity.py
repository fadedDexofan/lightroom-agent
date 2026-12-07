import math

TOLERANCE = 1e-5


def mismatch(actual, expected):
    if len(actual) != len(expected):
        raise ValueError(f"{len(actual)} samples against {len(expected)} expected")
    difference = max(
        abs(a - e) / max(1.0, abs(e)) if math.isfinite(a) else math.inf for a, e in zip(actual, expected)
    )
    return difference if difference > TOLERANCE else None

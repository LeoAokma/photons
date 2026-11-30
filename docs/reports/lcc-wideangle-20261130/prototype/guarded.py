"""Research entry point for the flat-robust and flat-blend comparisons."""
import numpy as np
from math_methods import predict


def nearly_uniform_after_correction(observed, current_gain):
    """Inputs are log2 camera RGB. Thresholds were inspected on the Nov 28 plates."""
    raw = np.exp2(observed[2:-2, 2:-2])
    valid = (raw.min(axis=2) > 0.001) & (raw.max(axis=2) < 0.97)
    if valid.sum() < 100:
        return False
    corrected = (observed + current_gain)[2:-2, 2:-2][valid]
    low, high = np.quantile(corrected, [0.15, 0.85], axis=0)
    return (high - low).mean() <= 0.50


def automatic(lens, observed, current_position, current_gain, *, conservative=True):
    """Return effective log gain and a representative position in right/up mm."""
    if nearly_uniform_after_correction(observed, current_gain):
        return {"position": current_position, "map": current_gain, "source": "current"}
    method = "robust_blend" if conservative else "robust"
    result = predict(lens, observed)[method]
    return {**result, "source": method}

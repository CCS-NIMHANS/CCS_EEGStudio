"""Generate SciPy resample_poly reference fixtures for ccs_ica::resample tests.

Source: SciPy (BSD-3-Clause), https://github.com/scipy/scipy
"""

import json
import math
from pathlib import Path

import numpy as np
from scipy.signal import resample_poly


def main() -> None:
    rng = np.random.default_rng(2026)
    target = 100.0

    # Standard rates -> 100 Hz with realistic autocorrelation-like signals of length srate + 1.
    standard_rates = []
    for srate in [250, 256, 500, 512, 1000, 1024]:
        n = srate + 1
        t = np.arange(n, dtype=np.float64) / float(srate)
        sig = (
            np.exp(-1.5 * t) * np.cos(2.0 * math.pi * 10.0 * t)
            + 0.4 * np.exp(-0.8 * t) * np.sin(2.0 * math.pi * 23.0 * t + 0.3)
            + 0.15 * rng.standard_normal(n)
        )
        g = math.gcd(int(target), srate)
        up = int(target) // g
        down = srate // g
        expected = resample_poly(
            sig, up, down, axis=0, window=("kaiser", 5.0), padtype="constant"
        )
        standard_rates.append(
            {
                "srate": float(srate),
                "target": target,
                "up": up,
                "down": down,
                "input": sig.tolist(),
                "expected": expected.tolist(),
            }
        )

    # 101 rows x 3 distinct columns to verify column-wise resampling along axis 0 (rows = time).
    rows = 101
    idx = np.arange(rows, dtype=np.float64)
    col0 = np.exp(-0.025 * idx) * np.cos(2.0 * math.pi * idx / 17.0)
    col1 = 0.01 * idx + np.exp(-0.01 * idx) * np.sin(2.0 * math.pi * idx / 9.5 + 0.4)
    col2 = rng.standard_normal(rows)
    mat = np.column_stack([col0, col1, col2])
    assert mat.shape == (101, 3)

    matrix_cases = []
    for srate in [250, 256, 500]:
        g = math.gcd(int(target), srate)
        up = int(target) // g
        down = srate // g
        expected_mat = resample_poly(
            mat, up, down, axis=0, window=("kaiser", 5.0), padtype="constant"
        )
        matrix_cases.append(
            {
                "srate": float(srate),
                "target": target,
                "expected_rows": int(expected_mat.shape[0]),
                "expected_columns": [expected_mat[:, c].tolist() for c in range(3)],
            }
        )

    # Non-integer sampling rate: 250.5 -> 100 Hz (exact reduced rational 200 / 501).
    frac_srate = 250.5
    frac_up = 200
    frac_down = 501
    frac_n = 251
    frac_t = np.arange(frac_n, dtype=np.float64) / frac_srate
    frac_sig = (
        np.exp(-1.2 * frac_t) * np.cos(2.0 * math.pi * 8.5 * frac_t)
        + 0.2 * rng.standard_normal(frac_n)
    )
    frac_expected = resample_poly(
        frac_sig,
        frac_up,
        frac_down,
        axis=0,
        window=("kaiser", 5.0),
        padtype="constant",
    )

    payload = {
        "standard_rates": standard_rates,
        "matrix_101x3": {
            "rows": rows,
            "cols": 3,
            "columns": [mat[:, c].tolist() for c in range(3)],
            "cases": matrix_cases,
        },
        "fractional_rate": {
            "srate": frac_srate,
            "target": target,
            "up": frac_up,
            "down": frac_down,
            "input": frac_sig.tolist(),
            "expected": frac_expected.tolist(),
        },
    }

    out_path = Path(__file__).resolve().parent / "resample_reference.json"
    out_path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
    print(f"Wrote {out_path}")


if __name__ == "__main__":
    main()

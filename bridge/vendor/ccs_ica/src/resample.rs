// Source: SciPy (BSD-3-Clause), https://github.com/scipy/scipy
//! Clean-room polyphase resampling matching `scipy.signal.resample_poly` defaults:
//! GCD-reduced rational `up`/`down` factors, Kaiser(beta = 5.0) windowed-sinc low-pass FIR
//! filter with `half_len = 10 * max(up, down)`, and zero boundary padding (`padtype = 'constant'`).

use std::f64::consts::PI;

use crate::linalg::Mat;

const MAX_FACTOR: u64 = 10_000;
const RATIONAL_REL_TOL: f64 = 1e-6;
const KAISER_BETA: f64 = 5.0;

fn gcd_u64(mut a: u64, mut b: u64) -> u64 {
    while b != 0 {
        let r = a % b;
        a = b;
        b = r;
    }
    a
}

/// Modified Bessel function of the first kind of order 0, `I_0(x)`.
fn bessel_i0(x: f64) -> f64 {
    let half = 0.5 * x;
    let half2 = half * half;
    let mut term = 1.0_f64;
    let mut total = 1.0_f64;
    for k in 1..100 {
        let kf = k as f64;
        term *= half2 / (kf * kf);
        total += term;
        if term <= total * 1e-17 {
            break;
        }
    }
    total
}

/// Compute GCD-reduced `(up, down)` approximating `target / srate`.
fn rational_approx(target: f64, srate: f64) -> (usize, usize) {
    // Fast path for exact or near-exact positive integer rates.
    let t_round = target.round();
    let s_round = srate.round();
    if (target - t_round).abs() < 1e-9
        && (srate - s_round).abs() < 1e-9
        && t_round >= 1.0
        && s_round >= 1.0
        && t_round <= u64::MAX as f64
        && s_round <= u64::MAX as f64
    {
        let up = t_round as u64;
        let down = s_round as u64;
        let g = gcd_u64(up, down);
        return ((up / g) as usize, (down / g) as usize);
    }

    let ratio = target / srate;
    if ratio <= 1.0 / (MAX_FACTOR as f64) {
        return (1, MAX_FACTOR as usize);
    }
    if ratio >= MAX_FACTOR as f64 {
        return (MAX_FACTOR as usize, 1);
    }

    let mut best_p: u64 = if ratio < 1.0 {
        1
    } else {
        ratio.round().clamp(1.0, MAX_FACTOR as f64) as u64
    };
    let mut best_q: u64 = if ratio < 1.0 {
        (1.0 / ratio).round().clamp(1.0, MAX_FACTOR as f64) as u64
    } else {
        1
    };

    // Continued-fraction convergents bounded by MAX_FACTOR.
    let mut p0: u64 = 0;
    let mut q0: u64 = 1;
    let mut p1: u64 = 1;
    let mut q1: u64 = 0;
    let mut x = ratio;
    let max_u128 = MAX_FACTOR as u128;

    for _ in 0..64 {
        let a_f = x.floor();
        if !a_f.is_finite() || a_f < 0.0 {
            break;
        }
        let a = if a_f > MAX_FACTOR as f64 {
            MAX_FACTOR + 1
        } else {
            a_f as u64
        };
        let p2 = (a as u128) * (p1 as u128) + (p0 as u128);
        let q2 = (a as u128) * (q1 as u128) + (q0 as u128);

        if p2 > max_u128 || q2 > max_u128 {
            // Check the largest valid semiconvergent within MAX_FACTOR.
            let k_p = if p1 > 0 {
                (MAX_FACTOR - p0) / p1
            } else {
                MAX_FACTOR
            };
            let k_q = if q1 > 0 {
                (MAX_FACTOR - q0) / q1
            } else {
                MAX_FACTOR
            };
            let k = k_p.min(k_q);
            if k >= 1 {
                let ps = k * p1 + p0;
                let qs = k * q1 + q0;
                if ps > 0 && qs > 0 {
                    let err_s = ((ps as f64 / qs as f64) - ratio).abs();
                    let err_b = ((best_p as f64 / best_q as f64) - ratio).abs();
                    if err_s < err_b {
                        best_p = ps;
                        best_q = qs;
                    }
                }
            }
            break;
        }

        p0 = p1;
        q0 = q1;
        p1 = p2 as u64;
        q1 = q2 as u64;

        if p1 > 0 && q1 > 0 {
            best_p = p1;
            best_q = q1;
            if ((p1 as f64 / q1 as f64) - ratio).abs() <= RATIONAL_REL_TOL * ratio {
                break;
            }
        }

        let rem = x - a_f;
        if rem < 1e-12 {
            break;
        }
        x = 1.0 / rem;
    }

    let g = gcd_u64(best_p, best_q);
    ((best_p / g) as usize, (best_q / g) as usize)
}

/// Design the Kaiser(5.0)-windowed low-pass FIR filter used by `scipy.signal.resample_poly`.
fn design_lowpass_fir(up: usize, down: usize) -> Vec<f64> {
    let max_rate = up.max(down);
    let half_len = 10 * max_rate;
    let numtaps = 2 * half_len + 1;
    let fc = 1.0 / (max_rate as f64);
    let alpha = half_len as f64;
    let i0_beta = bessel_i0(KAISER_BETA);

    let mut h = Vec::with_capacity(numtaps);
    let mut sum = 0.0_f64;
    for i in 0..numtaps {
        let m = (i as f64) - alpha;
        let z = fc * m;
        let sinc = if z == 0.0 {
            1.0
        } else {
            let pz = PI * z;
            pz.sin() / pz
        };
        let r = m / alpha;
        let w = bessel_i0(KAISER_BETA * (1.0 - r * r).max(0.0).sqrt()) / i0_beta;
        let v = fc * sinc * w;
        h.push(v);
        sum += v;
    }

    let scale = (up as f64) / sum;
    for v in &mut h {
        *v *= scale;
    }
    h
}

/// Resample each column of `x` from `srate` Hz to `target` Hz using polyphase FIR filtering.
///
/// Rows are time samples and columns are independent series.
/// Output has `ceil(x.nrows() * up / down)` rows and `x.ncols()` columns.
pub fn resample_to(x: &Mat, target: f64, srate: f64) -> Mat {
    let n_in = x.nrows();
    let ncols = x.ncols();
    if n_in == 0
        || ncols == 0
        || !target.is_finite()
        || !srate.is_finite()
        || target <= 0.0
        || srate <= 0.0
    {
        return x.clone();
    }
    if (target - srate).abs() <= 1e-12 * srate.abs().max(1.0) {
        return x.clone();
    }

    let (up, down) = rational_approx(target, srate);
    if up == down {
        return x.clone();
    }

    let n_out = ((n_in as u128 * up as u128 + down as u128 - 1) / down as u128) as usize;
    let h = design_lowpass_fir(up, down);
    let numtaps = h.len();
    let half_len = (numtaps - 1) / 2;
    let up_u = up as u128;
    let down_u = down as u128;
    let half_u = half_len as u128;
    let numtaps_u = numtaps as u128;

    let mut out = Mat::zeros(n_out, ncols);
    for c in 0..ncols {
        let col = x.column(c);
        for out_i in 0..n_out {
            // Algebraically equivalent to SciPy's pre-padded `upfirdn(..., mode='constant', cval=0)`
            // sliced at `[n_pre_remove .. n_pre_remove + n_out]`, since
            // `n_pre_remove * down - n_pre_pad == half_len`.
            let center = (out_i as u128) * down_u + half_u;
            let k_max = ((center / up_u) as usize).min(n_in - 1);
            let k_min = if center < numtaps_u {
                0
            } else {
                ((center - (numtaps_u - 1) + up_u - 1) / up_u) as usize
            };
            let mut acc = 0.0_f64;
            for k in k_min..=k_max {
                let h_idx = (center - (k as u128) * up_u) as usize;
                acc += col[k] * h[h_idx];
            }
            out[(out_i, c)] = acc;
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::Value;

    fn load_fixture() -> Value {
        let raw = include_str!("../tests/resample_reference.json");
        serde_json::from_str(raw).expect("valid resample_reference.json")
    }

    fn json_vec(v: &Value) -> Vec<f64> {
        v.as_array()
            .expect("json array")
            .iter()
            .map(|x| x.as_f64().expect("json number"))
            .collect()
    }

    fn max_abs_diff(a: &[f64], b: &[f64]) -> f64 {
        assert_eq!(a.len(), b.len());
        a.iter()
            .zip(b.iter())
            .map(|(x, y)| (x - y).abs())
            .fold(0.0_f64, f64::max)
    }

    #[test]
    fn matches_scipy_reference_for_standard_rates() {
        let fix = load_fixture();
        let cases = fix["standard_rates"].as_array().unwrap();
        let expected_rates = [250.0, 256.0, 500.0, 512.0, 1000.0, 1024.0];
        assert_eq!(cases.len(), expected_rates.len());

        for (case, &expected_srate) in cases.iter().zip(expected_rates.iter()) {
            let srate = case["srate"].as_f64().unwrap();
            let target = case["target"].as_f64().unwrap();
            assert_eq!(srate, expected_srate);
            assert_eq!(target, 100.0);

            let input = json_vec(&case["input"]);
            let expected = json_vec(&case["expected"]);
            let x = Mat::from_column_slice(input.len(), 1, &input);

            let y = resample_to(&x, target, srate);
            assert_eq!(y.nrows(), expected.len(), "rate {srate} -> {target}");
            assert_eq!(y.ncols(), 1);

            let got: Vec<f64> = y.column(0).iter().copied().collect();
            let diff = max_abs_diff(&got, &expected);
            assert!(
                diff < 1e-9,
                "rate {srate} -> {target}: max diff {diff:.3e} >= 1e-9"
            );
        }
    }

    #[test]
    fn three_columns_101_rows_resamples_along_rows() {
        let fix = load_fixture();
        let mfix = &fix["matrix_101x3"];
        let rows = mfix["rows"].as_u64().unwrap() as usize;
        let cols = mfix["cols"].as_u64().unwrap() as usize;
        assert_eq!((rows, cols), (101, 3));

        let in_cols: Vec<Vec<f64>> = mfix["columns"]
            .as_array()
            .unwrap()
            .iter()
            .map(json_vec)
            .collect();
        let x = Mat::from_fn(rows, cols, |r, c| in_cols[c][r]);

        for case in mfix["cases"].as_array().unwrap() {
            let srate = case["srate"].as_f64().unwrap();
            let target = case["target"].as_f64().unwrap();
            let expected_rows = case["expected_rows"].as_u64().unwrap() as usize;
            let expected_cols: Vec<Vec<f64>> = case["expected_columns"]
                .as_array()
                .unwrap()
                .iter()
                .map(json_vec)
                .collect();

            let y = resample_to(&x, target, srate);
            assert_eq!(y.nrows(), expected_rows);
            assert_eq!(y.ncols(), cols);

            for c in 0..cols {
                let got: Vec<f64> = y.column(c).iter().copied().collect();
                let diff = max_abs_diff(&got, &expected_cols[c]);
                assert!(
                    diff < 1e-9,
                    "101x3 col {c} at {srate} -> {target}: max diff {diff:.3e} >= 1e-9"
                );

                // Resampling a column inside the matrix matches resampling it standalone exactly.
                let single = Mat::from_column_slice(rows, 1, &in_cols[c]);
                let single_y = resample_to(&single, target, srate);
                let single_got: Vec<f64> = single_y.column(0).iter().copied().collect();
                assert_eq!(max_abs_diff(&got, &single_got), 0.0);
            }

            // Confirm the three output columns are genuinely distinct series.
            let d01 = max_abs_diff(
                &y.column(0).iter().copied().collect::<Vec<_>>(),
                &y.column(1).iter().copied().collect::<Vec<_>>(),
            );
            let d02 = max_abs_diff(
                &y.column(0).iter().copied().collect::<Vec<_>>(),
                &y.column(2).iter().copied().collect::<Vec<_>>(),
            );
            assert!(d01 > 0.1 && d02 > 0.1);
        }
    }

    #[test]
    fn output_length_matches_ceil_formula() {
        let rates: &[(f64, f64, usize, usize)] = &[
            (100.0, 250.0, 2, 5),
            (100.0, 256.0, 25, 64),
            (100.0, 500.0, 1, 5),
            (100.0, 512.0, 25, 128),
            (100.0, 1000.0, 1, 10),
            (100.0, 1024.0, 25, 256),
            (250.0, 100.0, 5, 2),
            (256.0, 100.0, 64, 25),
            (100.0, 250.5, 200, 501),
        ];
        for &n_in in &[1usize, 17, 101, 251, 257, 1025] {
            let x = Mat::from_fn(n_in, 2, |r, c| ((r + 1) * (c + 2)) as f64 * 0.01);
            for &(target, srate, up, down) in rates {
                let y = resample_to(&x, target, srate);
                let expected_rows = (n_in * up + down - 1) / down;
                assert_eq!(
                    y.nrows(),
                    expected_rows,
                    "n_in={n_in}, {srate} -> {target} ({up}/{down})"
                );
                assert_eq!(y.ncols(), 2);
            }
        }

        // Verify fractional rate values match SciPy reference.
        let fix = load_fixture();
        let ff = &fix["fractional_rate"];
        let srate = ff["srate"].as_f64().unwrap();
        let target = ff["target"].as_f64().unwrap();
        let input = json_vec(&ff["input"]);
        let expected = json_vec(&ff["expected"]);
        let x = Mat::from_column_slice(input.len(), 1, &input);
        let y = resample_to(&x, target, srate);
        assert_eq!(y.nrows(), expected.len());
        let got: Vec<f64> = y.column(0).iter().copied().collect();
        let diff = max_abs_diff(&got, &expected);
        assert!(
            diff < 1e-9,
            "fractional rate {srate} -> {target}: max diff {diff:.3e} >= 1e-9"
        );
    }

    #[test]
    fn equal_rates_returns_input_unchanged() {
        let x = Mat::from_fn(101, 3, |r, c| (r as f64 * 0.37) - (c as f64 * 1.25));
        assert_eq!(resample_to(&x, 256.0, 256.0), x);
        assert_eq!(resample_to(&x, 100.0, 100.0), x);
        assert_eq!(resample_to(&x, 250.5, 250.5), x);

        let empty = Mat::zeros(0, 3);
        assert_eq!(resample_to(&empty, 100.0, 250.0), empty);
        let no_cols = Mat::zeros(10, 0);
        assert_eq!(resample_to(&no_cols, 100.0, 250.0), no_cols);
    }
}

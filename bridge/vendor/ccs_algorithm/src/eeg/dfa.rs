//! Clean-room multi-band Detrended Fluctuation Analysis (DFA) implemented
//! strictly from Hardstone et al. (2012), doi:10.3389/fphys.2012.00450.
//!
//! fE/I is intentionally not implemented.
//!
//! # Pipeline per frequency band
//! 1. Subtract the global mean from the input signal.
//! 2. Band-pass filter with DFA's own Hamming-windowed sinc FIR kernel:
//!    - lower transition width: `min(max(0.25 * low, 2.0), low)`
//!    - upper transition width: `max(0.25 * high, 2.0)` (clamped against Nyquist)
//!    - cutoffs placed at the midpoints of the transition bands
//!      (`low - l_trans / 2`, `high + h_trans / 2`)
//!    - odd kernel length: `ceil(3.3 * srate / min(l_trans, h_trans))` (or
//!      `l_trans` when falling back to high-pass at Nyquist), made odd
//!    - returns `NaN` when the input signal is shorter than `2 * kernel_len`.
//!    This avoids the wide transition band of preprocessing's `fir_bandpass_custom`,
//!    which otherwise lets lower-frequency rhythms (e.g., 10 Hz alpha) leak into
//!    higher bands (e.g., Beta).
//! 3. Trim `kernel_len / 2` samples from each end so no reflected boundary
//!    samples remain.
//! 4. Extract the amplitude envelope via the FFT-based analytic signal
//!    (Hilbert transform).
//! 5. Subtract the envelope mean and take the cumulative sum (signal profile).
//! 6. Partition the profile into log-spaced windows with 50% overlap, remove
//!    the least-squares linear trend within each window, compute each window's
//!    RMS residual, and average across windows to form `F(n)`.
//! 7. Estimate the DFA scaling exponent as the ordinary least-squares slope of
//!    `ln F(n)` against `ln n`.
//!
//! # Fit range limits (Hardstone et al. 2012)
//! - **Standard (`all`) lower limit:** `2 * kernel_len` samples (twice the
//!   FIR impulse-response duration). Band-pass filtering introduces
//!   short-timescale temporal correlations that bend `F(n)` downward at small
//!   window sizes and bias white noise above 0.5; starting at `2 * kernel_len`
//!   excludes this filter-induced region.
//! - **Standard (`all`) upper limit:** `10%` of the post-edge-cut envelope
//!   length (`floor(0.10 * N)`), following Hardstone et al. (2012). This
//!   ensures at least 19 half-overlapping (10 non-overlapping) windows so
//!   finite-size estimation variance does not dominate `F(n)`.
//! - **25% fallback for shorter windows (e.g., 60 s default):** If
//!   `floor(0.10 * N) < 2 * min_win`, the upper limit is relaxed to
//!   `floor(0.25 * N)`. Values computed under this fallback are **less certain**
//!   because fewer windows are averaged at the largest scales, increasing
//!   finite-size variance.
//! - **Minimum window count:** At least `5` distinct log-spaced window sizes
//!   sampled at `15` windows per decade (requiring `max_win / min_win` >=
//!   `10^(4/15)` ≈ 1.85); otherwise `NaN` is returned.
//! - **Short-epoch (`all_short`) values are exploratory:** `all_short` relaxes
//!   the lower limit to `1 * kernel_len` (accepting modest residual filter
//!   correlation) and uses `25%` of the post-edge-cut envelope length (at least
//!   7 half-overlapping windows, higher variance) so shorter epochs can still
//!   produce exploratory estimates.

use std::collections::HashMap;

use rustfft::{num_complex::Complex64, FftPlanner};

use crate::eeg::preprocessing::{apply_centered_fir, fir_bandpass_kernel, fir_highpass_kernel};

const WINDOWS_PER_DECADE: f64 = 15.0;
const MIN_WINDOWS: usize = 5;
const MIN_WINDOW_SAMPLES: usize = 4;

const STANDARD_LOWER_KERNEL_MULT: f64 = 2.0;
const STANDARD_UPPER_LEN_FRACTION: f64 = 0.10;
const FALLBACK_UPPER_LEN_FRACTION: f64 = 0.25;

const SHORT_LOWER_KERNEL_MULT: f64 = 1.0;
const SHORT_UPPER_LEN_FRACTION: f64 = 0.25;

/// Compute multi-band DFA scaling exponents using the standard fit range
/// (`min_win = 2 * kernel_len`, `max_win = floor(0.10 * N_trimmed)`, falling
/// back to `floor(0.25 * N_trimmed)` when `floor(0.10 * N_trimmed) < 2 * min_win`;
/// fallback values are less certain due to higher finite-size variance).
pub fn all(signal: &[f64], srate: f64, bands: &[(f64, f64, &str)]) -> HashMap<String, f64> {
    compute_bands(
        signal,
        srate,
        bands,
        STANDARD_LOWER_KERNEL_MULT,
        STANDARD_UPPER_LEN_FRACTION,
    )
}

/// Compute multi-band short-epoch DFA scaling exponents.
///
/// **Exploratory only:** uses a relaxed fit range (`min_win = 1 * kernel_len`,
/// `max_win = floor(0.25 * N_trimmed)`), which retains modest residual
/// filter-induced correlations at the lower end and fewer windows at the upper
/// end than [`all`].
pub fn all_short(signal: &[f64], srate: f64, bands: &[(f64, f64, &str)]) -> HashMap<String, f64> {
    compute_bands(
        signal,
        srate,
        bands,
        SHORT_LOWER_KERNEL_MULT,
        SHORT_UPPER_LEN_FRACTION,
    )
}

fn nan_map(bands: &[(f64, f64, &str)]) -> HashMap<String, f64> {
    bands
        .iter()
        .map(|(_, _, name)| (format!("{name}_DFA"), f64::NAN))
        .collect()
}

fn is_constant(series: &[f64]) -> Option<(f64, f64, f64)> {
    let n = series.len();
    if n == 0 {
        return None;
    }
    let mut min_v = f64::INFINITY;
    let mut max_v = f64::NEG_INFINITY;
    let mut sum = 0.0;
    for &v in series {
        if !v.is_finite() {
            return None;
        }
        if v < min_v {
            min_v = v;
        }
        if v > max_v {
            max_v = v;
        }
        sum += v;
    }
    let scale = max_v.abs().max(min_v.abs());
    if max_v <= min_v || (max_v - min_v) <= 1e-12 * scale {
        return None;
    }
    let mean = sum / n as f64;
    let var_sum: f64 = series.iter().map(|&v| (v - mean) * (v - mean)).sum();
    let std_dev = (var_sum / n as f64).sqrt();
    if !std_dev.is_finite() || std_dev <= 1e-12 * scale {
        return None;
    }
    Some((mean, std_dev, scale))
}

fn dfa_bandpass_kernel(srate: f64, low: f64, high: f64) -> Vec<f64> {
    let nyquist = srate / 2.0;
    let eff_high = high.min(nyquist);
    let l_trans = (0.25 * low).max(2.0).min(low);
    let h_trans = (0.25 * eff_high).max(2.0);
    let low_cutoff = low - l_trans / 2.0;
    let high_cutoff = eff_high + h_trans / 2.0;
    let use_bandpass = eff_high < nyquist && high_cutoff < nyquist;
    let trans = if use_bandpass {
        l_trans.min(h_trans)
    } else {
        l_trans
    };
    let mut kernel_len = (3.3 * srate / trans).ceil() as usize;
    if kernel_len % 2 == 0 {
        kernel_len += 1;
    }
    let kernel_len = kernel_len.max(3);
    if use_bandpass {
        fir_bandpass_kernel(srate, low_cutoff, high_cutoff, kernel_len)
    } else {
        fir_highpass_kernel(srate, low_cutoff, kernel_len)
    }
}

fn compute_bands(
    signal: &[f64],
    srate: f64,
    bands: &[(f64, f64, &str)],
    lower_kernel_mult: f64,
    upper_len_fraction: f64,
) -> HashMap<String, f64> {
    if !srate.is_finite() || srate <= 0.0 || signal.is_empty() {
        return nan_map(bands);
    }
    let Some((mean, _, _)) = is_constant(signal) else {
        return nan_map(bands);
    };
    let centered: Vec<f64> = signal.iter().map(|&v| v - mean).collect();

    let mut out = HashMap::with_capacity(bands.len());
    for &(low, high, name) in bands {
        let key = format!("{name}_DFA");
        if !low.is_finite()
            || !high.is_finite()
            || low <= 0.0
            || high <= low
            || low >= srate / 2.0
        {
            out.insert(key, f64::NAN);
            continue;
        }
        let kernel = dfa_bandpass_kernel(srate, low, high);
        let kernel_len = kernel.len();
        if centered.len() < 2 * kernel_len {
            out.insert(key, f64::NAN);
            continue;
        }

        let mut filtered = centered.clone();
        apply_centered_fir(&mut filtered, &kernel);

        let edge = kernel_len / 2;
        if filtered.len() <= 2 * edge + MIN_WINDOW_SAMPLES {
            out.insert(key, f64::NAN);
            continue;
        }
        let trimmed = &filtered[edge..filtered.len() - edge];
        let envelope = hilbert_amplitude_envelope(trimmed);

        let min_win = ((lower_kernel_mult * kernel_len as f64).round() as usize)
            .max(MIN_WINDOW_SAMPLES);
        let max_primary = (upper_len_fraction * envelope.len() as f64).floor() as usize;
        let max_win = if max_primary < 2 * min_win {
            (FALLBACK_UPPER_LEN_FRACTION * envelope.len() as f64).floor() as usize
        } else {
            max_primary
        };
        out.insert(key, dfa_series(&envelope, min_win, max_win));
    }
    out
}

fn hilbert_amplitude_envelope(signal: &[f64]) -> Vec<f64> {
    let n = signal.len();
    if n == 0 {
        return Vec::new();
    }
    let mut planner = FftPlanner::<f64>::new();
    let fft = planner.plan_fft_forward(n);
    let ifft = planner.plan_fft_inverse(n);

    let mut buf: Vec<Complex64> = signal.iter().map(|&v| Complex64::new(v, 0.0)).collect();
    fft.process(&mut buf);

    let half = if n % 2 == 0 { n / 2 } else { (n + 1) / 2 };
    for v in &mut buf[1..half] {
        *v *= 2.0;
    }
    let zero_start = if n % 2 == 0 { half + 1 } else { half };
    for v in &mut buf[zero_start..] {
        *v = Complex64::new(0.0, 0.0);
    }

    ifft.process(&mut buf);
    let inv_n = 1.0 / n as f64;
    buf.into_iter().map(|c| (c * inv_n).norm()).collect()
}

fn log_spaced_windows(min_win: usize, max_win: usize) -> Option<Vec<usize>> {
    if min_win < MIN_WINDOW_SAMPLES || max_win <= min_win {
        return None;
    }
    let decades = (max_win as f64 / min_win as f64).log10();
    let n_steps = (decades * WINDOWS_PER_DECADE).floor() as usize + 1;
    if n_steps < MIN_WINDOWS {
        return None;
    }
    let log_min = (min_win as f64).ln();
    let log_max = (max_win as f64).ln();
    let denom = (n_steps - 1) as f64;
    let mut windows = Vec::with_capacity(n_steps);
    for i in 0..n_steps {
        let log_w = log_min + (log_max - log_min) * (i as f64 / denom);
        let w = log_w.exp().round() as usize;
        if windows.last().copied() != Some(w) && w >= MIN_WINDOW_SAMPLES && w <= max_win {
            windows.push(w);
        }
    }
    if windows.len() < MIN_WINDOWS {
        None
    } else {
        Some(windows)
    }
}

/// Core DFA step on a 1D time series over window sizes `[min_win, max_win]`.
///
/// Follows Hardstone et al. (2012): mean-center, cumulative sum, log-spaced
/// windows with 50% overlap, least-squares linear detrending per window,
/// arithmetic mean of window RMS residuals `F(n)`, and OLS slope of `ln F(n)`
/// against `ln n`.
pub(crate) fn dfa_series(series: &[f64], min_win: usize, max_win: usize) -> f64 {
    if series.len() < MIN_WINDOW_SAMPLES || max_win > series.len() {
        return f64::NAN;
    }
    let Some((mean, std_dev, _)) = is_constant(series) else {
        return f64::NAN;
    };
    let Some(windows) = log_spaced_windows(min_win, max_win) else {
        return f64::NAN;
    };

    let mut profile = Vec::with_capacity(series.len());
    let mut acc = 0.0;
    for &v in series {
        acc += v - mean;
        profile.push(acc);
    }

    let mut points: Vec<(f64, f64)> = Vec::with_capacity(windows.len());
    let min_fluct = 1e-12 * std_dev;

    for w in windows {
        let step = (w / 2).max(1);
        let w_f = w as f64;
        let t_mean = (w_f - 1.0) * 0.5;
        let s_uu = w_f * (w_f * w_f - 1.0) / 12.0;

        let mut rms_sum = 0.0;
        let mut count = 0usize;
        let mut start = 0usize;
        while start + w <= profile.len() {
            let seg = &profile[start..start + w];
            let y_mean = seg.iter().sum::<f64>() / w_f;
            let mut s_uy = 0.0;
            for (j, &val) in seg.iter().enumerate() {
                s_uy += (j as f64 - t_mean) * (val - y_mean);
            }
            let slope = s_uy / s_uu;
            let mut ss = 0.0;
            for (j, &val) in seg.iter().enumerate() {
                let residual = (val - y_mean) - slope * (j as f64 - t_mean);
                ss += residual * residual;
            }
            rms_sum += (ss / w_f).sqrt();
            count += 1;
            start += step;
        }
        if count == 0 {
            continue;
        }
        let f_w = rms_sum / count as f64;
        if f_w.is_finite() && f_w > min_fluct {
            points.push((w_f.ln(), f_w.ln()));
        }
    }

    if points.len() < MIN_WINDOWS {
        return f64::NAN;
    }

    let m = points.len() as f64;
    let x_mean = points.iter().map(|p| p.0).sum::<f64>() / m;
    let y_mean = points.iter().map(|p| p.1).sum::<f64>() / m;
    let mut s_xx = 0.0;
    let mut s_xy = 0.0;
    for &(x, y) in &points {
        let dx = x - x_mean;
        s_xx += dx * dx;
        s_xy += dx * (y - y_mean);
    }
    if s_xx <= 0.0 {
        return f64::NAN;
    }
    let slope = s_xy / s_xx;
    if slope.is_finite() {
        slope
    } else {
        f64::NAN
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use rand::{rngs::StdRng, Rng, SeedableRng};
    use std::f64::consts::PI;

    fn gaussian_series(n: usize, seed: u64) -> Vec<f64> {
        let mut rng = StdRng::seed_from_u64(seed);
        let mut out = Vec::with_capacity(n);
        while out.len() < n {
            let u1: f64 = rng.gen::<f64>().max(f64::MIN_POSITIVE);
            let u2: f64 = rng.gen::<f64>();
            let r = (-2.0 * u1.ln()).sqrt();
            let theta = 2.0 * PI * u2;
            out.push(r * theta.cos());
            if out.len() < n {
                out.push(r * theta.sin());
            }
        }
        out
    }

    /// Synthesize a standardized power-law time series with PSD ~ 1 / f^beta
    /// (so theoretical DFA exponent is alpha = (beta + 1) / 2). Generates 4*n
    /// samples and takes the central slice of length n to avoid periodic
    /// wrap-around bias at large scales.
    fn powerlaw_series(n: usize, beta: f64, seed: u64) -> Vec<f64> {
        powerlaw_series_band(n, beta, 1.0, 0.0, 0.5, seed)
    }

    fn powerlaw_series_band(
        n: usize,
        beta: f64,
        srate: f64,
        min_hz: f64,
        max_hz: f64,
        seed: u64,
    ) -> Vec<f64> {
        let full_n = 4 * n;
        let white = gaussian_series(full_n, seed);
        let mut planner = FftPlanner::<f64>::new();
        let fft = planner.plan_fft_forward(full_n);
        let ifft = planner.plan_fft_inverse(full_n);

        let mut buf: Vec<Complex64> = white.into_iter().map(|v| Complex64::new(v, 0.0)).collect();
        fft.process(&mut buf);

        let half = full_n / 2;
        buf[0] = Complex64::new(0.0, 0.0);
        for k in 1..=half {
            let f_norm = k as f64 / full_n as f64;
            let f_hz = f_norm * srate;
            let amp = if f_hz >= min_hz && f_hz <= max_hz {
                f_norm.powf(-beta * 0.5)
            } else {
                0.0
            };
            buf[k] *= amp;
            if k < half || full_n % 2 == 1 {
                buf[full_n - k] *= amp;
            }
        }
        ifft.process(&mut buf);

        let offset = (full_n - n) / 2;
        let inv_n = 1.0 / full_n as f64;
        let slice: Vec<f64> = buf[offset..offset + n].iter().map(|c| c.re * inv_n).collect();
        let mean = slice.iter().sum::<f64>() / n as f64;
        let std = (slice.iter().map(|&v| (v - mean) * (v - mean)).sum::<f64>() / n as f64).sqrt();
        slice.into_iter().map(|v| (v - mean) / std).collect()
    }

    #[test]
    fn dfa_series_white_and_pink_noise() {
        let n = 65_536;
        let white = gaussian_series(n, 2026_0101);
        let pink = powerlaw_series(n, 1.0, 2026_0102);

        let alpha_white = dfa_series(&white, 16, n / 10);
        let alpha_pink = dfa_series(&pink, 16, n / 10);
        eprintln!("dfa_series white={alpha_white:.4}, pink(1/f)={alpha_pink:.4}");

        assert!(
            (alpha_white - 0.5).abs() < 0.05,
            "white noise DFA={alpha_white:.4}, expected ~0.5"
        );
        assert!(
            (alpha_pink - 1.0).abs() < 0.05,
            "1/f noise DFA={alpha_pink:.4}, expected ~1.0"
        );
    }

    #[test]
    fn full_pipeline_filtered_white_noise() {
        let srate = 250.0;
        let n = 75_000; // 300 s
        let white = gaussian_series(n, 2026_0201);
        let bands = [
            (4.0, 8.0, "Theta"),
            (8.0, 12.0, "Alpha"),
            (12.0, 18.0, "Beta1"),
            (18.0, 30.0, "Beta2"),
        ];
        let out = all(&white, srate, &bands);
        for (_, _, name) in bands {
            let key = format!("{name}_DFA");
            let val = out[&key];
            eprintln!("filtered white noise {key}={val:.4}");
            assert!(val.is_finite(), "{key} is not finite: {val}");
            assert!(
                (val - 0.5).abs() < 0.08,
                "filtered white noise {key}={val:.4}, expected ~0.5"
            );
        }
    }

    #[test]
    fn full_pipeline_modulated_carrier_exponents() {
        let srate = 250.0;
        let n = 75_000; // 300 s
        let bands = [(8.0, 12.0, "Alpha")];
        let kernel_len = dfa_bandpass_kernel(srate, 8.0, 12.0).len();
        let edge = kernel_len / 2;
        let trimmed_len = n - 2 * edge;
        let ref_min = (STANDARD_LOWER_KERNEL_MULT * kernel_len as f64).round() as usize;
        let ref_max = (STANDARD_UPPER_LEN_FRACTION * trimmed_len as f64).floor() as usize;

        for (target, base_seed) in [(0.7_f64, 2026_0301_u64), (0.9_f64, 2026_0302_u64)] {
            let beta = 2.0 * target - 1.0;
            let n_trials = 5usize;
            let mut raw_sum = 0.0;
            let mut alpha_sum = 0.0;
            for k in 0..n_trials {
                let seed = base_seed + (k as u64) * 10;
                let m = powerlaw_series(n, beta, seed);
                let min_m = m.iter().copied().fold(f64::INFINITY, f64::min);
                let offset = (-min_m).max(0.0) + 2.0;
                let env: Vec<f64> = m.iter().map(|&v| v + offset).collect();
                let sig: Vec<f64> = env
                    .iter()
                    .enumerate()
                    .map(|(i, &e)| {
                        let t = i as f64 / srate;
                        e * (2.0 * PI * 10.0 * t).cos()
                    })
                    .collect();

                let raw_alpha = dfa_series(&env, ref_min, ref_max);
                let alpha = all(&sig, srate, &bands)["Alpha_DFA"];
                eprintln!(
                    "modulated carrier target={target:.2} seed={seed}: raw_env_DFA={raw_alpha:.4}, Alpha_DFA={alpha:.4}"
                );
                assert!(alpha.is_finite(), "target={target:.2} seed={seed}: non-finite");
                assert!(
                    (alpha - raw_alpha).abs() < 0.03,
                    "target={target:.2} seed={seed}: Alpha_DFA={alpha:.4} vs raw_env_DFA={raw_alpha:.4}"
                );
                raw_sum += raw_alpha;
                alpha_sum += alpha;
            }
            let mean_raw = raw_sum / n_trials as f64;
            let mean_alpha = alpha_sum / n_trials as f64;
            eprintln!(
                "modulated carrier target={target:.2} mean({n_trials}): raw_env_DFA={mean_raw:.4}, Alpha_DFA={mean_alpha:.4}"
            );
            assert!(
                (mean_alpha - target).abs() < 0.05,
                "modulated carrier target={target:.2} mean({n_trials}): Alpha_DFA={mean_alpha:.4}"
            );
        }
    }

    #[test]
    fn constant_and_too_short_signals_return_nan() {
        let srate = 250.0;
        let bands = [(4.0, 8.0, "Theta"), (8.0, 12.0, "Alpha")];

        for c in [0.0, 5.0, -1e-6] {
            let sig = vec![c; 30_000];
            assert!(dfa_series(&sig, 16, 1000).is_nan());
            for (k, v) in all(&sig, srate, &bands) {
                assert!(v.is_nan(), "constant {c} all[{k}]={v}, expected NaN");
            }
            for (k, v) in all_short(&sig, srate, &bands) {
                assert!(v.is_nan(), "constant {c} all_short[{k}]={v}, expected NaN");
            }
        }

        for len in [0usize, 1, 10, 100, 500] {
            let sig = gaussian_series(len, 99);
            for (k, v) in all(&sig, srate, &bands) {
                assert!(v.is_nan(), "short len={len} all[{k}]={v}, expected NaN");
            }
            for (k, v) in all_short(&sig, srate, &bands) {
                assert!(
                    v.is_nan(),
                    "short len={len} all_short[{k}]={v}, expected NaN"
                );
            }
        }

        let mut with_nan = gaussian_series(10_000, 100);
        with_nan[123] = f64::NAN;
        assert!(all(&with_nan, srate, &bands).values().all(|v| v.is_nan()));
        assert!(all_short(&with_nan, srate, &bands)
            .values()
            .all(|v| v.is_nan()));

        let mut with_inf = gaussian_series(10_000, 101);
        with_inf[456] = f64::INFINITY;
        assert!(all(&with_inf, srate, &bands).values().all(|v| v.is_nan()));
        assert!(all_short(&with_inf, srate, &bands)
            .values()
            .all(|v| v.is_nan()));

        let alpha_kernel_len = dfa_bandpass_kernel(srate, 8.0, 12.0).len();
        let too_short_for_two_kernels = gaussian_series(2 * alpha_kernel_len - 1, 103);
        assert!(all(&too_short_for_two_kernels, srate, &[(8.0, 12.0, "Alpha")])["Alpha_DFA"].is_nan());
        assert!(
            all_short(&too_short_for_two_kernels, srate, &[(8.0, 12.0, "Alpha")])["Alpha_DFA"]
                .is_nan()
        );

        let valid = gaussian_series(10_000, 102);
        assert!(all(&valid, 0.0, &bands).values().all(|v| v.is_nan()));
        assert!(all(&valid, -250.0, &bands).values().all(|v| v.is_nan()));
        assert!(all_short(&valid, f64::NAN, &bands)
            .values()
            .all(|v| v.is_nan()));

        // Exploratory all_short smoke check on a 30 s modulated alpha carrier.
        let n_short = 7_500;
        let m = powerlaw_series(n_short, 0.4, 2026_0401);
        let min_m = m.iter().copied().fold(f64::INFINITY, f64::min);
        let offset = (-min_m).max(0.0) + 2.0;
        let sig_short: Vec<f64> = m
            .iter()
            .enumerate()
            .map(|(i, &v)| (v + offset) * (2.0 * PI * 10.0 * (i as f64 / srate)).cos())
            .collect();
        let short_alpha = all_short(&sig_short, srate, &[(8.0, 12.0, "Alpha")])["Alpha_DFA"];
        eprintln!("exploratory all_short 30s modulated alpha (target ~0.7): Alpha_DFA={short_alpha:.4}");
        assert!(short_alpha.is_finite());
    }

    #[test]
    fn pink_plus_modulated_alpha_band_isolation() {
        let srate = 250.0;
        let n = 75_000; // 300 s
        let bands = [
            (1.0, 4.0, "Delta"),
            (4.0, 8.0, "Theta"),
            (8.0, 12.0, "Alpha"),
            (12.0, 18.0, "Beta1"),
            (18.0, 30.0, "Beta2"),
        ];
        let target = 0.80_f64;
        let pink = powerlaw_series_band(n, 1.0, srate, 0.5, srate / 2.0, 2026_0501);
        let m = powerlaw_series_band(n, 2.0 * target - 1.0, srate, 0.0, 1.5, 2026_0502);
        let env: Vec<f64> = m.iter().map(|&v| (1.0 + 0.35 * v).max(0.05)).collect();
        let sig: Vec<f64> = (0..n)
            .map(|i| {
                let t = i as f64 / srate;
                pink[i] + 1.0 * env[i] * (2.0 * PI * 10.0 * t).cos()
            })
            .collect();

        let alpha_len = dfa_bandpass_kernel(srate, 8.0, 12.0).len();
        let alpha_trimmed = n - 2 * (alpha_len / 2);
        let raw_env_dfa = dfa_series(
            &env,
            2 * alpha_len,
            (STANDARD_UPPER_LEN_FRACTION * alpha_trimmed as f64).floor() as usize,
        );
        eprintln!(
            "pink+alpha(target={target:.2}) 300s raw_env_DFA={raw_env_dfa:.4}"
        );

        let mut out_300 = HashMap::new();
        for dur in [30usize, 60, 120, 300] {
            let len = dur * srate as usize;
            let res = all(&sig[..len], srate, &bands);
            eprintln!(
                "pink+alpha dur={dur:3}s: Delta={:.4}, Theta={:.4}, Alpha={:.4}, Beta1={:.4}, Beta2={:.4}",
                res["Delta_DFA"],
                res["Theta_DFA"],
                res["Alpha_DFA"],
                res["Beta1_DFA"],
                res["Beta2_DFA"],
            );
            if dur == 300 {
                out_300 = res;
            }
        }

        for key in ["Theta_DFA", "Beta1_DFA", "Beta2_DFA"] {
            let val = out_300[key];
            assert!(val.is_finite(), "300s {key} is not finite: {val}");
            assert!(
                (val - 0.5).abs() < 0.1,
                "300s {key}={val:.4}, expected within 0.1 of 0.5"
            );
        }
        let alpha_val = out_300["Alpha_DFA"];
        assert!(
            alpha_val.is_finite(),
            "300s Alpha_DFA is not finite: {alpha_val}"
        );
        assert!(
            (alpha_val - target).abs() < 0.1,
            "300s Alpha_DFA={alpha_val:.4}, expected within 0.1 of {target:.2}"
        );
    }

    #[test]
    fn sixty_second_signal_finite_in_all_five_bands() {
        let srate = 250.0;
        let n = 15_000; // 60 s
        let bands = [
            (1.0, 4.0, "Delta"),
            (4.0, 8.0, "Theta"),
            (8.0, 12.0, "Alpha"),
            (12.0, 18.0, "Beta1"),
            (18.0, 30.0, "Beta2"),
        ];
        let pink = powerlaw_series_band(n, 1.0, srate, 0.5, srate / 2.0, 2026_0601);
        let m = powerlaw_series_band(n, 0.6, srate, 0.0, 1.5, 2026_0602);
        let sig: Vec<f64> = (0..n)
            .map(|i| {
                let t = i as f64 / srate;
                pink[i] + 1.0 * (1.0 + 0.35 * m[i]).max(0.05) * (2.0 * PI * 10.0 * t).cos()
            })
            .collect();

        let res = all(&sig, srate, &bands);
        eprintln!(
            "60s all bands: Delta={:.4}, Theta={:.4}, Alpha={:.4}, Beta1={:.4}, Beta2={:.4}",
            res["Delta_DFA"],
            res["Theta_DFA"],
            res["Alpha_DFA"],
            res["Beta1_DFA"],
            res["Beta2_DFA"],
        );
        for (_, _, name) in bands {
            let key = format!("{name}_DFA");
            let val = res[&key];
            assert!(val.is_finite(), "60s {key} must be finite, got {val}");
        }
    }
}

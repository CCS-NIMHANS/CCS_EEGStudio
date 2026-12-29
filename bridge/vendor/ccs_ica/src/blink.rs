//! Single-channel eye-blink detection based on Kleifges et al. (2017), BLINKER:
//! *Automated Extraction of Ocular Indices from EEG Enabling Large-Scale Analysis*,
//! Frontiers in Neuroscience 11:12, doi:10.3389/fnins.2017.00012.
//!
//! # From Kleifges et al. (2017)
//! - Band-pass filtering prior to blink detection (the article uses 1-20 Hz, see below).
//! - Candidate blink intervals above center + 1.5 SD, strictly longer than 50 ms
//!   and at least 50 ms apart (closer intervals are merged).
//! - Blink landmarks: `max_frame` (first maximum within the candidate interval),
//!   `left_zero` / `right_zero` (nearest zero crossing on each side, falling back
//!   to the minimum amplitude between adjacent blinks), `up_stroke`
//!   (`left_zero..=max_frame`), and `down_stroke` (`max_frame..=right_zero`).
//! - Tent-fitting linearity check: ordinary least-squares straight-line fits to
//!   the inner 80% of `up_stroke` and `down_stroke`, requiring `left_r2 >= 0.90`
//!   and `right_r2 >= 0.90` ("good" blinks) and `>= 0.98` ("best" blinks).
//! - Saccade rejection via the positive amplitude-velocity ratio (pAVR).
//! - Robust amplitude outlier rejection using median and `1.4826 * MAD` of the
//!   "best" blink peaks (keeping "best" blinks within ±5 robust SD and "good"
//!   blinks within ±2 robust SD).
//! - Signal-level blink-amplitude ratio (`BAR >= 3.0`): mean amplitude inside
//!   `[left_zero, right_zero]` divided by mean positive amplitude outside blinks.
//!
//! # Own engineering choices
//! - Upper band edge 7 Hz instead of 20 Hz: with 20 Hz, alpha and other background activity bend
//!   the flanks, and the straight-line check then rejects real blinks. A narrower band makes all
//!   waves slower, so the limit of both amplitude-velocity ratios is 4.5 centiseconds instead of 3.
//!   Both values were chosen on simulated blinks with alpha, theta, muscle, saccades and drift.
//! - Accepted blinks reach at least 0.4 of the median blink amplitude.
//! - Zero-phase 2nd-order Butterworth band-pass (effective 4th-order via
//!   `crate::butter::{butter_sos, sosfiltfilt, BType}`) with the upper cutoff
//!   clamped to `0.45 * srate` and lower cutoff clamped to `min(1.0, 0.2 * srate)`
//!   for low sampling rates.
//! - Non-finite sample sanitization and per-trial demeaning before filtering.
//! - Robust signal scale (`median` and `1.4826 * MAD`) for the initial 1.5 SD
//!   threshold so that a single very large artifact (e.g., 2 mV) cannot hide
//!   real blinks.
//! - Automatic polarity selection for a single channel: evaluates both `+x` and
//!   `-x` and selects the polarity with larger capped-SNR energy
//!   `sum(min(z, 15.0)^2)` across accepted blinks.
//! - Inner 80% of each stroke is selected outward from the peak between 90% and
//!   10% of `max_val` (expanding within `[lz, mf]` / `[mf, rz]` to at least 3
//!   samples at low sampling rates).
//! - Velocity uses a 10 ms finite-difference step (falling back to 1 sample when
//!   a stroke is shorter than 10 ms) for sampling-rate consistency. The falling side has the same
//!   limit as the rising side (`nAVR`), to reject downward/offset saccade steps.
//! - Tent-peak geometric sanity check: `lslope > 0`, `rslope < 0`, intersection
//!   `tent_x` inside `[lz, rz]`, and `tent_y >= 0.8 * max_val`.
//! - Opposite-polarity filter-ringing rejection: discards candidate lobes within
//!   ±0.45 s of an opposite-polarity excursion larger than `2.0 * max_val`.
//! - Minimum individual peak SNR (`(max_val - med) >= 3.0 * rsd`) and per-blink
//!   BAR (`>= 2.5`) computed against artifact-capped outside background
//!   (`0.0 < v <= med + 5.0 * rsd`).
//! - Amplitude dispersion floor `rsd_eff = rsd_amp.max(0.20 * med_amp)` and
//!   fallback from "best" to "good" reference blinks when fewer than 3 "best"
//!   blinks exist (skipping inter-blink dispersion rejection when `< 3`
//!   reference blinks exist).
//! - No upper BAR cap of 50 so that low-noise synthetic signals are not rejected.
//! - Independent per-trial filtering with a pooled threshold and statistics in
//!   `eyeblink_detection_trials`, never joining trials across boundaries.

use crate::butter::{butter_sos, sosfiltfilt, BType};

const MIN_INTERVAL_SEC: f64 = 0.050;
const MIN_GAP_SEC: f64 = 0.050;
const VELOCITY_STEP_SEC: f64 = 0.010;
const RINGING_RADIUS_SEC: f64 = 0.450;

const GOOD_R2_MIN: f64 = 0.90;
const BEST_R2_MIN: f64 = 0.98;
const UPPER_EDGE_HZ: f64 = 7.0;
const PAVR_MIN_CS: f64 = 4.5;
const NAVR_MIN_CS: f64 = 4.5;
const MIN_RELATIVE_AMPLITUDE: f64 = 0.4;
const MIN_PEAK_Z: f64 = 3.0;
const MIN_PER_BLINK_BAR: f64 = 2.5;
const MIN_SIGNAL_BAR: f64 = 3.0;
const POLARITY_Z_CAP: f64 = 15.0;
const MAD_TO_SD: f64 = 1.4826;

#[derive(Clone, Debug)]
struct Candidate {
    trial_idx: usize,
    offset: usize,
    mf: usize,
    lz: usize,
    rz: usize,
    amp: f64,
    lr2: f64,
    rr2: f64,
    in_sum: f64,
    in_cnt: usize,
    in_mean: f64,
}

/// Detect eye blinks in a single continuous channel sampled at `srate` Hz.
///
/// Returns groups of **1-based** sample indices in ascending time order (first
/// group holds accepted blink peaks). Returns `Ok(vec![])` when no blinks are
/// found or when the input is short, empty, flat, or has an invalid rate.
pub fn eyeblink_detection(x: &[f64], srate: f64) -> Result<Vec<Vec<usize>>, String> {
    eyeblink_detection_trials(&[x], srate)
}

/// Detect eye blinks across independent trials sampled at `srate` Hz.
///
/// Each trial is demeaned and zero-phase band-pass filtered on its own (trials
/// are never concatenated), while the detection threshold, polarity, amplitude
/// outlier statistics, and BAR are pooled across all trials. Returned indices
/// are **1-based** global sample indices (`trial_offset + peak + 1`) in
/// ascending time order.
pub fn eyeblink_detection_trials(trials: &[&[f64]], srate: f64) -> Result<Vec<Vec<usize>>, String> {
    if trials.is_empty() || !srate.is_finite() || srate <= 0.0 {
        return Ok(vec![]);
    }

    let lo = 1.0_f64.min(0.2 * srate);
    let hi = UPPER_EDGE_HZ.min(0.45 * srate);
    if hi <= lo + 0.5 {
        return Ok(vec![]);
    }

    let sos = butter_sos(2, BType::Bandpass(lo, hi), srate);

    let mut filt_trials: Vec<(usize, Vec<f64>)> = Vec::with_capacity(trials.len());
    let mut offset = 0usize;
    for &tr in trials {
        let tr_len = tr.len();
        let mut sum = 0.0_f64;
        let mut count = 0usize;
        for &v in tr {
            if v.is_finite() {
                sum += v;
                count += 1;
            }
        }
        if count > 0 {
            let mean = sum / count as f64;
            let clean: Vec<f64> = tr
                .iter()
                .map(|&v| if v.is_finite() { v - mean } else { 0.0 })
                .collect();
            if let Ok(filt) = sosfiltfilt(&sos, &clean) {
                filt_trials.push((offset, filt));
            }
        }
        offset += tr_len;
    }

    if filt_trials.is_empty() {
        return Ok(vec![]);
    }

    let (pos_cands, pos_score) = detect_for_polarity(&filt_trials, srate, 1.0);
    let (neg_cands, neg_score) = detect_for_polarity(&filt_trials, srate, -1.0);

    let chosen = if pos_score >= neg_score {
        pos_cands
    } else {
        neg_cands
    };

    if chosen.is_empty() {
        return Ok(vec![]);
    }

    let mut peaks: Vec<usize> = chosen.into_iter().map(|c| c.offset + c.mf + 1).collect();
    peaks.sort_unstable();
    peaks.dedup();
    Ok(vec![peaks])
}

fn median_and_rsd(values: &[f64]) -> (f64, f64) {
    if values.is_empty() {
        return (0.0, 0.0);
    }
    let mut sorted: Vec<f64> = values.iter().copied().filter(|v| v.is_finite()).collect();
    if sorted.is_empty() {
        return (0.0, 0.0);
    }
    sorted.sort_by(|a, b| a.total_cmp(b));
    let n = sorted.len();
    let med = if n % 2 == 1 {
        sorted[n / 2]
    } else {
        0.5 * (sorted[n / 2 - 1] + sorted[n / 2])
    };
    let mut devs: Vec<f64> = sorted.iter().map(|&v| (v - med).abs()).collect();
    devs.sort_by(|a, b| a.total_cmp(b));
    let mad = if n % 2 == 1 {
        devs[n / 2]
    } else {
        0.5 * (devs[n / 2 - 1] + devs[n / 2])
    };
    (med, MAD_TO_SD * mad)
}

fn ols_fit(x0: usize, ys: &[f64]) -> (f64, f64, f64) {
    let n = ys.len();
    if n < 3 {
        return (0.0, 0.0, 0.0);
    }
    let nf = n as f64;
    let mx = x0 as f64 + 0.5 * (n - 1) as f64;
    let my = ys.iter().sum::<f64>() / nf;
    let mut sxx = 0.0_f64;
    let mut syy = 0.0_f64;
    let mut sxy = 0.0_f64;
    for (i, &y) in ys.iter().enumerate() {
        let dx = (x0 + i) as f64 - mx;
        let dy = y - my;
        sxx += dx * dx;
        syy += dy * dy;
        sxy += dx * dy;
    }
    if sxx <= 1e-15 || syy <= 1e-15 {
        return (0.0, 0.0, 0.0);
    }
    let slope = sxy / sxx;
    let intercept = my - slope * mx;
    let r2 = (sxy * sxy) / (sxx * syy);
    (r2, slope, intercept)
}

fn inner_range_up(sig: &[f64], lz: usize, mf: usize, max_val: f64) -> (usize, usize) {
    let lo_v = 0.1 * max_val;
    let hi_v = 0.9 * max_val;
    let mut u1 = mf;
    while u1 > lz && sig[u1] > hi_v {
        u1 -= 1;
    }
    let mut u0 = u1;
    while u0 > lz && sig[u0] > lo_v {
        u0 -= 1;
    }
    if u0 < u1 && sig[u0] <= lo_v {
        u0 += 1;
    }
    while (u1 - u0 + 1) < 3 && (u0 > lz || u1 < mf) {
        if u1 < mf {
            u1 += 1;
        }
        if (u1 - u0 + 1) < 3 && u0 > lz {
            u0 -= 1;
        }
    }
    (u0, u1)
}

fn inner_range_down(sig: &[f64], mf: usize, rz: usize, max_val: f64) -> (usize, usize) {
    let lo_v = 0.1 * max_val;
    let hi_v = 0.9 * max_val;
    let mut d0 = mf;
    while d0 < rz && sig[d0] > hi_v {
        d0 += 1;
    }
    let mut d1 = d0;
    while d1 < rz && sig[d1] > lo_v {
        d1 += 1;
    }
    if d1 > d0 && sig[d1] <= lo_v {
        d1 -= 1;
    }
    while (d1 - d0 + 1) < 3 && (d0 > mf || d1 < rz) {
        if d0 > mf {
            d0 -= 1;
        }
        if (d1 - d0 + 1) < 3 && d1 < rz {
            d1 += 1;
        }
    }
    (d0, d1)
}

fn extract_candidates_from_trial(
    trial_idx: usize,
    offset: usize,
    sig: &[f64],
    srate: f64,
    med: f64,
    rsd: f64,
    thr: f64,
) -> Vec<Candidate> {
    let n = sig.len();
    let mut raw: Vec<(usize, usize)> = Vec::new();
    let mut i = 0usize;
    while i < n {
        if sig[i] > thr {
            let s = i;
            while i + 1 < n && sig[i + 1] > thr {
                i += 1;
            }
            if (i - s + 1) as f64 / srate > MIN_INTERVAL_SEC {
                raw.push((s, i));
            }
        }
        i += 1;
    }

    let mut merged: Vec<(usize, usize)> = Vec::with_capacity(raw.len());
    for (s, e) in raw {
        if let Some(last) = merged.last_mut() {
            if s.saturating_sub(last.1) as f64 / srate < MIN_GAP_SEC {
                last.1 = e;
                continue;
            }
        }
        merged.push((s, e));
    }
    if merged.is_empty() {
        return vec![];
    }

    let max_frames: Vec<usize> = merged
        .iter()
        .map(|&(s, e)| {
            let mut best_i = s;
            let mut best_v = sig[s];
            for k in (s + 1)..=e {
                if sig[k] > best_v {
                    best_v = sig[k];
                    best_i = k;
                }
            }
            best_i
        })
        .collect();

    let step = (VELOCITY_STEP_SEC * srate).round().max(1.0) as usize;
    let ring_rad = (RINGING_RADIUS_SEC * srate).round() as usize;

    let mut out = Vec::new();
    for (idx, &mf) in max_frames.iter().enumerate() {
        let prev_mf = if idx > 0 { max_frames[idx - 1] } else { 0 };
        let next_mf = if idx + 1 < max_frames.len() {
            max_frames[idx + 1]
        } else {
            n - 1
        };

        let lz = (prev_mf..mf).rev().find(|&k| sig[k] <= 0.0).unwrap_or_else(|| {
            if mf > prev_mf {
                let mut best_i = prev_mf;
                let mut best_v = sig[prev_mf];
                for k in (prev_mf + 1)..mf {
                    if sig[k] < best_v {
                        best_v = sig[k];
                        best_i = k;
                    }
                }
                best_i
            } else {
                mf
            }
        });

        let rz = ((mf + 1)..=next_mf)
            .find(|&k| sig[k] <= 0.0)
            .unwrap_or_else(|| {
                if next_mf > mf {
                    let mut best_i = mf + 1;
                    let mut best_v = sig[mf + 1];
                    for k in (mf + 2)..=next_mf {
                        if sig[k] < best_v {
                            best_v = sig[k];
                            best_i = k;
                        }
                    }
                    best_i
                } else {
                    mf
                }
            });

        let max_val = sig[mf];
        if lz >= mf || rz <= mf || max_val <= 0.0 {
            continue;
        }
        if (max_val - med) < MIN_PEAK_Z * rsd {
            continue;
        }

        // Reject filter-ringing sidelobes near a much larger opposite-polarity peak.
        let r0 = mf.saturating_sub(ring_rad);
        let r1 = (mf + ring_rad).min(n - 1);
        let opp_max = sig[r0..=r1]
            .iter()
            .fold(0.0_f64, |acc, &v| acc.max(-v));
        if opp_max > 2.0 * max_val {
            continue;
        }

        let (u0, u1) = inner_range_up(sig, lz, mf, max_val);
        let (d0, d1) = inner_range_down(sig, mf, rz, max_val);
        let (lr2, lslope, lintercept) = ols_fit(u0, &sig[u0..=u1]);
        let (rr2, rslope, rintercept) = ols_fit(d0, &sig[d0..=d1]);
        if lslope <= 0.0 || rslope >= 0.0 || lr2 < GOOD_R2_MIN || rr2 < GOOD_R2_MIN {
            continue;
        }

        // Tent-peak geometric sanity check.
        let denom = lslope - rslope;
        if denom.abs() <= 1e-15 {
            continue;
        }
        let tent_x = (rintercept - lintercept) / denom;
        let tent_y = lslope * tent_x + lintercept;
        if tent_x < lz as f64 || tent_x > rz as f64 || tent_y < 0.8 * max_val {
            continue;
        }

        // Positive and negative amplitude-velocity ratios (centiseconds).
        let max_up_vel = if mf >= lz + step {
            let mut mx = 0.0_f64;
            for k in lz..=(mf - step) {
                let v = (sig[k + step] - sig[k]) * srate / step as f64;
                if v > mx {
                    mx = v;
                }
            }
            mx
        } else {
            let mut mx = 0.0_f64;
            for k in lz..mf {
                let v = (sig[k + 1] - sig[k]) * srate;
                if v > mx {
                    mx = v;
                }
            }
            mx
        };

        let max_dn_vel = if rz >= mf + step {
            let mut mx = 0.0_f64;
            for k in mf..=(rz - step) {
                let v = (sig[k] - sig[k + step]) * srate / step as f64;
                if v > mx {
                    mx = v;
                }
            }
            mx
        } else {
            let mut mx = 0.0_f64;
            for k in mf..rz {
                let v = (sig[k] - sig[k + 1]) * srate;
                if v > mx {
                    mx = v;
                }
            }
            mx
        };

        if max_up_vel <= 1e-12 || max_dn_vel <= 1e-12 {
            continue;
        }
        let pavr = 100.0 * max_val / max_up_vel;
        let navr = 100.0 * max_val / max_dn_vel;
        if pavr <= PAVR_MIN_CS || navr <= NAVR_MIN_CS {
            continue;
        }

        let in_sum: f64 = sig[lz..=rz].iter().sum();
        let in_cnt = rz - lz + 1;
        let in_mean = in_sum / in_cnt as f64;

        out.push(Candidate {
            trial_idx,
            offset,
            mf,
            lz,
            rz,
            amp: max_val,
            lr2,
            rr2,
            in_sum,
            in_cnt,
            in_mean,
        });
    }
    out
}

fn detect_for_polarity(filt_trials: &[(usize, Vec<f64>)], srate: f64, sign: f64) -> (Vec<Candidate>, f64) {
    let signed_trials: Vec<Vec<f64>> = filt_trials
        .iter()
        .map(|(_, tr)| tr.iter().map(|&v| v * sign).collect())
        .collect();

    let total_len: usize = signed_trials.iter().map(Vec::len).sum();
    let mut pooled = Vec::with_capacity(total_len);
    for tr in &signed_trials {
        pooled.extend_from_slice(tr);
    }

    let (med, rsd) = median_and_rsd(&pooled);
    if !rsd.is_finite() || rsd < 1e-9 {
        return (vec![], 0.0);
    }
    let thr = med + 1.5 * rsd;

    let mut good = Vec::new();
    for (ti, ((offset, _), sig)) in filt_trials.iter().zip(signed_trials.iter()).enumerate() {
        good.extend(extract_candidates_from_trial(ti, *offset, sig, srate, med, rsd, thr));
    }
    if good.is_empty() {
        return (vec![], 0.0);
    }

    let best_amps: Vec<f64> = good
        .iter()
        .filter(|c| c.lr2 >= BEST_R2_MIN && c.rr2 >= BEST_R2_MIN)
        .map(|c| c.amp)
        .collect();
    let ref_amps: Vec<f64> = if best_amps.len() >= 3 {
        best_amps
    } else {
        good.iter().map(|c| c.amp).collect()
    };

    let mut kept = if ref_amps.len() >= 3 {
        let (med_amp, rsd_amp) = median_and_rsd(&ref_amps);
        let rsd_eff = rsd_amp.max(0.20 * med_amp);
        good.into_iter()
            .filter(|c| {
                let is_best = c.lr2 >= BEST_R2_MIN && c.rr2 >= BEST_R2_MIN;
                let k = if is_best { 5.0 } else { 2.0 };
                (c.amp - med_amp).abs() <= k * rsd_eff && c.amp >= MIN_RELATIVE_AMPLITUDE * med_amp
            })
            .collect::<Vec<_>>()
    } else {
        good
    };

    if kept.is_empty() {
        return (vec![], 0.0);
    }

    // Outside positive background average (artifact-capped to protect against large spikes).
    let mut masks: Vec<Vec<bool>> = signed_trials.iter().map(|tr| vec![false; tr.len()]).collect();
    for c in &kept {
        for flag in &mut masks[c.trial_idx][c.lz..=c.rz] {
            *flag = true;
        }
    }

    let out_cap = med + 5.0 * rsd;
    let mut outside_sum = 0.0_f64;
    let mut outside_cnt = 0usize;
    for (sig, mask) in signed_trials.iter().zip(masks.iter()) {
        for (&v, &inside) in sig.iter().zip(mask.iter()) {
            if !inside && v > 0.0 && v <= out_cap {
                outside_sum += v;
                outside_cnt += 1;
            }
        }
    }

    let out_avg = if outside_cnt > 0 {
        outside_sum / outside_cnt as f64
    } else {
        0.5 * rsd
    };
    let out_denom = out_avg.max(1e-12);

    kept.retain(|c| c.in_mean / out_denom >= MIN_PER_BLINK_BAR);
    if kept.is_empty() {
        return (vec![], 0.0);
    }

    let inside_sum: f64 = kept.iter().map(|c| c.in_sum).sum();
    let inside_cnt: usize = kept.iter().map(|c| c.in_cnt).sum();
    if inside_cnt == 0 {
        return (vec![], 0.0);
    }
    let bar = (inside_sum / inside_cnt as f64) / out_denom;
    if bar < MIN_SIGNAL_BAR {
        return (vec![], 0.0);
    }

    let score: f64 = kept
        .iter()
        .map(|c| {
            let z = ((c.amp - med) / rsd).min(POLARITY_Z_CAP);
            z * z
        })
        .sum();

    (kept, score)
}

#[cfg(test)]
mod tests {
    use super::*;
    use rustfft::{num_complex::Complex64, FftPlanner};
    use std::f64::consts::PI;

    struct Rng(u64);

    impl Rng {
        fn new(seed: u64) -> Self {
            Self(if seed == 0 { 0x9e37_79b9_7f4a_7c15 } else { seed })
        }
        fn next_u64(&mut self) -> u64 {
            let mut x = self.0;
            x ^= x << 13;
            x ^= x >> 7;
            x ^= x << 17;
            self.0 = x;
            x
        }
        fn uniform(&mut self) -> f64 {
            ((self.next_u64() >> 11) as f64) / ((1u64 << 53) as f64)
        }
        fn normal(&mut self) -> f64 {
            let u1 = self.uniform().max(1e-12);
            let u2 = self.uniform();
            (-2.0 * u1.ln()).sqrt() * (2.0 * PI * u2).cos()
        }
    }

    fn make_pink_eeg(n: usize, srate: f64, rms_uv: f64, seed: u64) -> Vec<f64> {
        let mut rng = Rng::new(seed);
        let mut buf: Vec<Complex64> = (0..n).map(|_| Complex64::new(rng.normal(), 0.0)).collect();
        let mut planner = FftPlanner::<f64>::new();
        let fft = planner.plan_fft_forward(n);
        let ifft = planner.plan_fft_inverse(n);
        fft.process(&mut buf);
        for (k, bin) in buf.iter_mut().enumerate() {
            let f_idx = if k <= n / 2 { k } else { n - k };
            let freq = f_idx as f64 * srate / n as f64;
            let scale = if freq > 0.5 { freq.powf(-0.75) } else { 0.0 };
            *bin *= scale;
        }
        ifft.process(&mut buf);
        let mut out: Vec<f64> = buf.into_iter().map(|c| c.re / n as f64).collect();
        let mean = out.iter().sum::<f64>() / n as f64;
        let var = out.iter().map(|&v| (v - mean) * (v - mean)).sum::<f64>() / n as f64;
        let sd = var.sqrt().max(1e-12);
        for v in &mut out {
            *v = (*v - mean) * rms_uv / sd;
        }
        out
    }

    fn add_blink(sig: &mut [f64], srate: f64, t_peak: f64, amp_uv: f64, dur_s: f64) {
        let n = sig.len();
        let t_rise = 0.38 * dur_s;
        let t_fall = 0.62 * dur_s;
        let i0 = ((t_peak - t_rise) * srate).floor().max(0.0) as usize;
        let i1 = ((t_peak + t_fall) * srate).ceil().min((n - 1) as f64) as usize;
        for (i, sample) in sig.iter_mut().enumerate().take(i1 + 1).skip(i0) {
            let dt = i as f64 / srate - t_peak;
            let u = if dt <= 0.0 {
                1.0 + dt / t_rise
            } else {
                1.0 - dt / t_fall
            };
            let w = 0.5 * (1.0 - (PI * u.clamp(0.0, 1.0)).cos());
            *sample += amp_uv * w.powf(1.3);
        }
    }

    fn add_saccade_step(sig: &mut [f64], srate: f64, t_start: f64, dur_s: f64, amp_uv: f64, tau_s: f64) {
        for (i, sample) in sig.iter_mut().enumerate() {
            let t = i as f64 / srate;
            let a = ((t - t_start) / tau_s).clamp(-50.0, 50.0);
            let b = ((t - (t_start + dur_s)) / tau_s).clamp(-50.0, 50.0);
            let step = 1.0 / (1.0 + (-a).exp()) - 1.0 / (1.0 + (-b).exp());
            *sample += amp_uv * step;
        }
    }

    struct Score {
        found_all: usize,
        missed_all: usize,
        total_all: usize,
        found_ge100: usize,
        missed_ge100: usize,
        total_ge100: usize,
        extra: usize,
    }

    fn evaluate(name: &str, detected_1based: &[usize], truth: &[(f64, f64)], srate: f64) -> Score {
        let det_times: Vec<f64> = detected_1based
            .iter()
            .map(|&p| (p.saturating_sub(1)) as f64 / srate)
            .collect();
        let mut used = vec![false; det_times.len()];
        let mut found_all = 0usize;
        let mut found_ge100 = 0usize;
        let mut total_ge100 = 0usize;

        for &(t_true, amp) in truth {
            let ge100 = amp.abs() >= 100.0;
            if ge100 {
                total_ge100 += 1;
            }
            let mut best_i: Option<usize> = None;
            let mut best_d = 0.15_f64;
            for (i, &t_det) in det_times.iter().enumerate() {
                if !used[i] {
                    let d = (t_det - t_true).abs();
                    if d < best_d {
                        best_d = d;
                        best_i = Some(i);
                    }
                }
            }
            if let Some(i) = best_i {
                used[i] = true;
                found_all += 1;
                if ge100 {
                    found_ge100 += 1;
                }
            }
        }
        let extra = used.iter().filter(|&&u| !u).count();
        let total_all = truth.len();
        let missed_all = total_all - found_all;
        let missed_ge100 = total_ge100 - found_ge100;
        println!(
            "{name:<32} all: found={found_all:2}/{total_all:2} missed={missed_all:2} | >=100uV: found={found_ge100:2}/{total_ge100:2} missed={missed_ge100:2} | extra={extra:2}"
        );
        Score {
            found_all,
            missed_all,
            total_all,
            found_ge100,
            missed_ge100,
            total_ge100,
            extra,
        }
    }

    fn assert_accuracy(name: &str, s: &Score) {
        if s.total_ge100 > 0 {
            let recall = s.found_ge100 as f64 / s.total_ge100 as f64;
            let extra_rate = s.extra as f64 / s.total_ge100 as f64;
            assert!(
                recall >= 0.95,
                "{name}: recall >=100uV {:.1}% < 95% (found {}/{}, missed {})",
                recall * 100.0,
                s.found_ge100,
                s.total_ge100,
                s.missed_ge100
            );
            assert!(
                extra_rate <= 0.05,
                "{name}: extra rate {:.1}% > 5% (extra={}, total_all={}, found_all={}, missed_all={})",
                extra_rate * 100.0,
                s.extra,
                s.total_all,
                s.found_all,
                s.missed_all
            );
        } else {
            assert_eq!(s.extra, 0, "{name}: expected 0 extra blinks, got {}", s.extra);
        }
    }

    fn run_rate_suite(srate: f64, seed: u64) {
        let secs = 100.0;
        let n = (secs * srate) as usize;
        let mut sig = make_pink_eeg(n, srate, 12.0, seed);
        // 25 blinks spanning 60..300 uV and 150..400 ms; 21 have amplitude >= 100 uV.
        let mut truth = Vec::new();
        for k in 0..25 {
            let t = 4.0 + 3.8 * k as f64;
            let amp = 60.0 + 10.0 * k as f64;
            let dur = 0.15 + 0.01 * k as f64;
            add_blink(&mut sig, srate, t, amp, dur);
            truth.push((t, amp));
        }
        let groups = eyeblink_detection(&sig, srate).unwrap();
        let det = groups.first().map(Vec::as_slice).unwrap_or(&[]);
        assert!(det.windows(2).all(|w| w[0] < w[1]), "peaks must be strictly ascending");
        let name = format!("Blinks 60-300uV @ {srate:.0} Hz");
        let score = evaluate(&name, det, &truth, srate);
        assert_accuracy(&name, &score);
    }

    #[test]
    fn blinks_across_sampling_rates() {
        run_rate_suite(100.0, 1001);
        run_rate_suite(250.0, 2502);
        run_rate_suite(1000.0, 10003);
    }

    #[test]
    fn inverted_channel_detection() {
        let srate = 250.0;
        let n = (100.0 * srate) as usize;
        let mut sig = make_pink_eeg(n, srate, 12.0, 2001);
        let mut truth = Vec::new();
        for k in 0..25 {
            let t = 4.0 + 3.8 * k as f64;
            let amp = -(60.0 + 10.0 * k as f64);
            let dur = 0.15 + 0.01 * k as f64;
            add_blink(&mut sig, srate, t, amp, dur);
            truth.push((t, amp));
        }
        let groups = eyeblink_detection(&sig, srate).unwrap();
        let det = groups.first().map(Vec::as_slice).unwrap_or(&[]);
        let score = evaluate("Inverted channel @ 250 Hz", det, &truth, srate);
        assert_accuracy("Inverted channel @ 250 Hz", &score);
    }

    #[test]
    fn strong_frontal_alpha_and_slow_drift() {
        let srate = 250.0;
        let secs = 100.0;
        let n = (secs * srate) as usize;

        // Strong bursty 10 Hz frontal alpha (25 uV peak).
        let mut sig_alpha = make_pink_eeg(n, srate, 12.0, 3001);
        for (i, v) in sig_alpha.iter_mut().enumerate() {
            let t = i as f64 / srate;
            let env = 25.0 * (0.5 + 0.5 * (2.0 * PI * 0.15 * t).sin());
            *v += env * (2.0 * PI * 10.0 * t).sin();
        }
        let mut truth_alpha = Vec::new();
        for k in 0..22 {
            let t = 4.0 + 4.2 * k as f64;
            let amp = 100.0 + 7.0 * k as f64;
            add_blink(&mut sig_alpha, srate, t, amp, 0.25);
            truth_alpha.push((t, amp));
        }
        let g_a = eyeblink_detection(&sig_alpha, srate).unwrap();
        let s_a = evaluate("Strong frontal alpha", g_a.first().map(Vec::as_slice).unwrap_or(&[]), &truth_alpha, srate);
        assert_accuracy("Strong frontal alpha", &s_a);

        // Slow drift (500 uV 0.15 Hz sine + 300 uV linear ramp).
        let mut sig_drift = make_pink_eeg(n, srate, 12.0, 3002);
        for (i, v) in sig_drift.iter_mut().enumerate() {
            let t = i as f64 / srate;
            *v += 500.0 * (2.0 * PI * 0.15 * t).sin() + 300.0 * (t / secs);
        }
        let mut truth_drift = Vec::new();
        for k in 0..22 {
            let t = 4.0 + 4.2 * k as f64;
            let amp = 100.0 + 7.0 * k as f64;
            add_blink(&mut sig_drift, srate, t, amp, 0.25);
            truth_drift.push((t, amp));
        }
        let g_d = eyeblink_detection(&sig_drift, srate).unwrap();
        let s_d = evaluate("Slow drift", g_d.first().map(Vec::as_slice).unwrap_or(&[]), &truth_drift, srate);
        assert_accuracy("Slow drift", &s_d);
    }

    #[test]
    fn saccade_steps_rejected() {
        let srate = 250.0;
        let n = (60.0 * srate) as usize;

        // Saccades only -> 0 detections.
        let mut sig_only = make_pink_eeg(n, srate, 12.0, 4001);
        for &ts in &[5.0, 12.0, 20.0, 30.0, 40.0, 50.0] {
            add_saccade_step(&mut sig_only, srate, ts, 1.5, 150.0, 0.008);
        }
        let g_only = eyeblink_detection(&sig_only, srate).unwrap();
        let s_only = evaluate("Saccade steps only", g_only.first().map(Vec::as_slice).unwrap_or(&[]), &[], srate);
        assert_accuracy("Saccade steps only", &s_only);

        // Blinks + saccade steps.
        let mut sig_mix = make_pink_eeg(n, srate, 12.0, 4002);
        let mut truth = Vec::new();
        for k in 0..10 {
            let t = 4.0 + 5.5 * k as f64;
            let amp = 120.0 + 12.0 * k as f64;
            add_blink(&mut sig_mix, srate, t, amp, 0.25);
            truth.push((t, amp));
        }
        for &ts in &[2.0, 12.5, 23.5, 34.5, 45.5] {
            add_saccade_step(&mut sig_mix, srate, ts, 1.0, 120.0, 0.008);
        }
        let g_mix = eyeblink_detection(&sig_mix, srate).unwrap();
        let s_mix = evaluate("Blinks + saccade steps", g_mix.first().map(Vec::as_slice).unwrap_or(&[]), &truth, srate);
        assert_accuracy("Blinks + saccade steps", &s_mix);
    }

    #[test]
    fn single_2mv_artifact_rejected() {
        let srate = 250.0;
        let secs = 100.0;
        let n = (secs * srate) as usize;

        for (label, sign, is_spike, seed) in [
            ("One +2mV blink-like artifact", 1.0, false, 5001),
            ("One -2mV blink-like artifact", -1.0, false, 5002),
            ("One +2mV sharp spike", 1.0, true, 5003),
            ("One -2mV sharp spike", -1.0, true, 5004),
        ] {
            let mut sig = make_pink_eeg(n, srate, 12.0, seed);
            let mut truth = Vec::new();
            for k in 0..22 {
                let t = 4.0 + 4.2 * k as f64;
                let amp = 100.0 + 7.0 * k as f64;
                add_blink(&mut sig, srate, t, amp, 0.25);
                truth.push((t, amp));
            }
            if is_spike {
                let idx = (48.0 * srate) as usize;
                for k in -2..=2 {
                    sig[(idx as isize + k) as usize] += sign * 2000.0;
                }
            } else {
                add_blink(&mut sig, srate, 48.0, sign * 2000.0, 0.25);
            }
            let groups = eyeblink_detection(&sig, srate).unwrap();
            let det = groups.first().map(Vec::as_slice).unwrap_or(&[]);
            let score = evaluate(label, det, &truth, srate);
            assert_accuracy(label, &score);
        }
    }

    #[test]
    fn two_second_trials_independent_with_shared_threshold() {
        let srate = 250.0;
        let ep = (2.0 * srate) as usize;
        let n_trials = 40usize;
        let mut trials: Vec<Vec<f64>> = Vec::with_capacity(n_trials);
        let mut truth = Vec::new();

        for k in 0..n_trials {
            let mut tr = make_pink_eeg(ep, srate, 12.0, 6000 + k as u64);
            // Large alternating DC offsets ensure adjacent trials would fail if ever joined.
            let dc = if k % 2 == 0 { 1000.0 } else { -1000.0 };
            for v in &mut tr {
                *v += dc;
            }
            if k < 25 {
                let amp = 100.0 + 6.0 * k as f64;
                add_blink(&mut tr, srate, 1.0, amp, 0.25);
                truth.push(((k * ep) as f64 + 1.0 * srate) / srate);
                trials.push(tr);
            } else {
                trials.push(tr);
            }
        }
        let truth_pairs: Vec<(f64, f64)> = truth
            .iter()
            .enumerate()
            .map(|(k, &t)| (t, 100.0 + 6.0 * k as f64))
            .collect();

        let refs: Vec<&[f64]> = trials.iter().map(Vec::as_slice).collect();
        let groups = eyeblink_detection_trials(&refs, srate).unwrap();
        let det = groups.first().map(Vec::as_slice).unwrap_or(&[]);
        assert!(det.windows(2).all(|w| w[0] < w[1]));
        let score = evaluate("2s trials (25 blinks, 15 empty)", det, &truth_pairs, srate);
        assert_accuracy("2s trials (25 blinks, 15 empty)", &score);
    }

    #[test]
    fn no_blinks_produces_zero_detections() {
        let srate = 250.0;
        let secs = 60.0;
        let n = (secs * srate) as usize;
        let mut total_extra = 0usize;

        for seed in 7000..7010 {
            let sig = make_pink_eeg(n, srate, 12.0, seed);
            let groups = eyeblink_detection(&sig, srate).unwrap();
            let det = groups.first().map(Vec::as_slice).unwrap_or(&[]);
            total_extra += det.len();
        }
        // Strong alpha only
        let mut sig_a = make_pink_eeg(n, srate, 12.0, 7100);
        for (i, v) in sig_a.iter_mut().enumerate() {
            let t = i as f64 / srate;
            let env = 25.0 * (0.5 + 0.5 * (2.0 * PI * 0.15 * t).sin());
            *v += env * (2.0 * PI * 10.0 * t).sin();
        }
        total_extra += eyeblink_detection(&sig_a, srate)
            .unwrap()
            .first()
            .map(Vec::len)
            .unwrap_or(0);

        // Slow drift only
        let mut sig_d = make_pink_eeg(n, srate, 12.0, 7101);
        for (i, v) in sig_d.iter_mut().enumerate() {
            let t = i as f64 / srate;
            *v += 500.0 * (2.0 * PI * 0.15 * t).sin() + 300.0 * (t / secs);
        }
        total_extra += eyeblink_detection(&sig_d, srate)
            .unwrap()
            .first()
            .map(Vec::len)
            .unwrap_or(0);

        println!(
            "{:<32} all: found= 0/ 0 missed= 0 | >=100uV: found= 0/ 0 missed= 0 | extra={total_extra:2}",
            "No blinks (12x60s)"
        );
        assert_eq!(total_extra, 0);
    }

    #[test]
    fn edge_cases_never_error_and_low_srate_works() {
        assert!(eyeblink_detection(&[], 250.0).unwrap().is_empty());
        assert!(eyeblink_detection(&[1.0], 250.0).unwrap().is_empty());
        assert!(eyeblink_detection(&vec![0.5; 10], 250.0).unwrap().is_empty());
        assert!(eyeblink_detection(&vec![0.5; 15], 250.0).unwrap().is_empty());
        assert!(eyeblink_detection(&vec![42.0; 2000], 250.0).unwrap().is_empty());
        assert!(eyeblink_detection(&vec![f64::NAN; 2000], 250.0).unwrap().is_empty());
        assert!(eyeblink_detection(&vec![0.0; 2000], 0.0).unwrap().is_empty());
        assert!(eyeblink_detection(&vec![0.0; 2000], f64::NAN).unwrap().is_empty());
        assert!(eyeblink_detection_trials(&[], 250.0).unwrap().is_empty());
        assert!(eyeblink_detection_trials(&[&[], &[1.0; 5]], 250.0).unwrap().is_empty());

        // Low sampling rate (30 Hz): upper cutoff clamps below Nyquist (15 Hz).
        let srate = 30.0;
        let n = (80.0 * srate) as usize;
        let mut sig = make_pink_eeg(n, srate, 12.0, 8001);
        let mut truth = Vec::new();
        for k in 0..16 {
            let t = 4.0 + 4.5 * k as f64;
            let amp = 110.0 + 10.0 * k as f64;
            add_blink(&mut sig, srate, t, amp, 0.28);
            truth.push((t, amp));
        }
        let groups = eyeblink_detection(&sig, srate).unwrap();
        let det = groups.first().map(Vec::as_slice).unwrap_or(&[]);
        let score = evaluate("Low srate @ 30 Hz", det, &truth, srate);
        assert!(
            score.found_ge100 * 4 >= score.total_ge100 * 3,
            "Low srate @ 30 Hz: expected >= 75% found, got {}/{}",
            score.found_ge100,
            score.total_ge100
        );
        assert_eq!(score.extra, 0, "Low srate @ 30 Hz: expected 0 extra, got {}", score.extra);
    }

    /// Blinks must be found when alpha or strong background activity lies on top of them.
    #[test]
    fn blinks_are_found_in_strong_background_activity() {
        let srate = 250.0;
        let n = (180.0 * srate) as usize;
        for (alpha, background, amplitude) in [(12.0, 8.0, 150.0), (0.0, 15.0, 110.0), (0.0, 8.0, 65.0)] {
            let (mut found, mut total, mut extra) = (0, 0, 0);
            for seed in 1..=4 {
                let mut rng = Rng::new(seed * 97);
                let mut x = make_pink_eeg(n, srate, background, seed * 31);
                let mut truth = Vec::new();
                let mut at = 2.0;
                while at < 177.0 {
                    let (width, height) = (0.05 + 0.04 * rng.uniform(), amplitude * (0.7 + 0.6 * rng.uniform()));
                    truth.push((at * srate) as usize);
                    for (i, v) in x.iter_mut().enumerate() {
                        let d = i as f64 / srate - at;
                        let w = if d < 0.0 { width } else { 1.6 * width };
                        *v += height * (-0.5 * (d / w).powi(2)).exp();
                    }
                    at += 2.0 + 4.0 * rng.uniform();
                }
                // Waxing and waning 10 Hz rhythm, SD equal to `alpha` on average.
                for (i, v) in x.iter_mut().enumerate() {
                    let t = i as f64 / srate;
                    *v += alpha * 2.0_f64.sqrt() * (2.0 * PI * 10.0 * t).sin() * (1.0 + 0.6 * (2.0 * PI * 0.31 * t).sin());
                }
                let peaks: Vec<usize> = eyeblink_detection(&x, srate).unwrap().into_iter().flatten().collect();
                let near = |a: usize, b: usize| a.abs_diff(b) <= 38;
                found += truth.iter().filter(|t| peaks.iter().any(|p| near(*p, **t))).count();
                extra += peaks.iter().filter(|p| !truth.iter().any(|t| near(**p, *t))).count();
                total += truth.len();
            }
            assert!(found as f64 >= 0.90 * total as f64, "alpha {alpha}, background {background}, {amplitude} uV: {found} of {total}");
            assert!(extra as f64 <= 0.03 * total as f64, "alpha {alpha}, background {background}: {extra} extra");
        }
    }
}

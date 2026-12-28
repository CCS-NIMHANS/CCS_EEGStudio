//! R-peak detection in one ECG channel.
//!
//! Own implementation (MIT) of the published method of Pan & Tompkins (1985), IEEE Trans.
//! Biomed. Eng. 32(3):230-236, doi:10.1109/TBME.1985.325532: slope, squaring, 150 ms moving
//! average, two running levels for beats and noise, 200 ms refractory period, T-wave check by
//! slope, and search-back after a long gap. The caller supplies a band-pass filtered signal.

/// Sample indices of upward R peaks. Call again with the inverted signal for downward ones.
pub fn detect_ecg_peaks(ecg: &[f64], fs: f64) -> Vec<usize> {
    let n = ecg.len();
    if !(fs >= 50.0) || (n as f64) < 4.0 * fs {
        return Vec::new();
    }
    let samples = |s: f64| ((s * fs).round() as usize).max(1);
    let (refractory, slope_window, near) = (samples(0.20), samples(0.15), samples(0.06));

    // Slope over about 16 ms, squared, then averaged around each sample.
    let h = samples(0.008);
    let steep: Vec<f64> = (0..n)
        .map(|i| (ecg[(i + h).min(n - 1)] - ecg[i.saturating_sub(h)]).powi(2))
        .map(|v| if v.is_finite() { v } else { 0.0 })
        .collect();
    let mut total = vec![0.0; n + 1];
    for i in 0..n {
        total[i + 1] = total[i] + steep[i];
    }
    let energy: Vec<f64> = (0..n)
        .map(|i| {
            let (a, b) = (i.saturating_sub(slope_window / 2), (i + slope_window / 2 + 1).min(n));
            (total[b] - total[a]) / (b - a) as f64
        })
        .collect();

    // Candidates: highest point within the refractory period on both sides.
    let mut candidates: Vec<usize> = Vec::new();
    for i in 1..n - 1 {
        if energy[i] > 0.0 && energy[i] >= energy[i - 1] && energy[i] > energy[i + 1] {
            match candidates.last().copied() {
                Some(last) if i - last < refractory => {
                    if energy[i] > energy[last] {
                        *candidates.last_mut().unwrap() = i;
                    }
                }
                _ => candidates.push(i),
            }
        }
    }
    if candidates.is_empty() {
        return Vec::new();
    }

    // Start levels: median of the largest value in each 2 s stretch, and the overall median.
    let median = |mut v: Vec<f64>| {
        v.sort_by(f64::total_cmp);
        v[v.len() / 2]
    };
    let mut beat = median(energy.chunks(samples(2.0)).map(|c| c.iter().copied().fold(0.0, f64::max)).collect());
    let mut noise = median(energy.clone());
    let level = |beat: f64, noise: f64| noise + 0.25 * (beat - noise);
    let slope_at = |i: usize| steep[i.saturating_sub(near)..(i + near).min(n)].iter().copied().fold(0.0, f64::max);

    let mut beats: Vec<usize> = Vec::new();
    for (k, &c) in candidates.iter().enumerate() {
        let since = beats.last().map(|b| c - b);
        // A wave soon after a beat with less than half its slope is a T wave (slope is squared).
        let t_wave = since.is_some_and(|d| d < samples(0.36) && slope_at(c) < 0.25 * slope_at(*beats.last().unwrap()));
        if energy[c] > level(beat, noise) && !t_wave {
            beat = 0.125 * energy[c].min(4.0 * beat) + 0.875 * beat;
            beats.push(c);
        } else {
            noise = 0.125 * energy[c].min(beat) + 0.875 * noise;
        }
        // Search back: no beat for 1.66 usual intervals, so accept the best at half the level.
        let recent: Vec<f64> = beats.windows(2).rev().take(8).map(|w| (w[1] - w[0]) as f64).collect();
        if recent.len() >= 3 && beats.last() == Some(&c) {
            let before = beats[beats.len() - 2];
            let usual = median(recent);
            if (c - before) as f64 > 1.66 * usual {
                let missed = candidates[..k]
                    .iter()
                    .copied()
                    .filter(|&m| m > before + samples(0.36) && m + refractory < c && energy[m] > 0.5 * level(beat, noise))
                    .max_by(|a, b| energy[*a].total_cmp(&energy[*b]));
                if let Some(m) = missed {
                    let last = beats.len() - 1;
                    beats.insert(last, m);
                }
            }
        }
    }

    // Move each beat to the top of the R wave.
    let mut peaks: Vec<usize> = Vec::with_capacity(beats.len());
    for b in beats {
        let (from, to) = (b.saturating_sub(near), (b + near).min(n - 1));
        let top = (from..=to).fold(from, |best, i| if ecg[i] > ecg[best] { i } else { best });
        if peaks.last().is_none_or(|&p| top > p && top - p >= refractory) {
            peaks.push(top);
        }
    }
    peaks
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Beats with P, QRS and T waves at uneven intervals, plus slow drift and noise.
    fn synthetic(fs: f64, noise: f64, gain: impl Fn(usize) -> f64) -> (Vec<f64>, Vec<usize>) {
        let n = (60.0 * fs) as usize;
        let mut state = 9u64;
        let mut random = || {
            state = state.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
            (state >> 33) as f64 / (1u64 << 31) as f64 - 0.5
        };
        let (mut x, mut truth, mut t) = (vec![0.0; n], Vec::new(), 0.7);
        while t < 59.3 {
            let a = gain(truth.len());
            truth.push((t * fs).round() as usize);
            for i in ((t - 0.4) * fs).max(0.0) as usize..(((t + 0.5) * fs) as usize).min(n) {
                let d = i as f64 / fs - t;
                let g = |m: f64, s: f64| (-0.5 * ((d - m) / s).powi(2)).exp();
                x[i] += a * (120.0 * g(-0.17, 0.02) - 150.0 * g(-0.025, 0.008) + 1000.0 * g(0.0, 0.010) - 200.0 * g(0.028, 0.009) + 300.0 * g(0.26, 0.04));
            }
            t += 0.85 + 0.25 * random();
        }
        for v in &mut x {
            *v += 2.0 * noise * random();
        }
        (x, truth)
    }
    fn hits(found: &[usize], truth: &[usize], fs: f64) -> usize {
        truth.iter().filter(|t| found.iter().any(|f| f.abs_diff(**t) as f64 <= 0.02 * fs)).count()
    }

    #[test]
    fn finds_every_beat_and_nothing_else() {
        for fs in [100.0, 250.0, 1000.0] {
            let (x, truth) = synthetic(fs, 60.0, |_| 1.0);
            let found = detect_ecg_peaks(&x, fs);
            assert_eq!(hits(&found, &truth, fs), truth.len(), "missed beats at {fs} Hz");
            assert_eq!(found.len(), truth.len(), "extra beats at {fs} Hz");
        }
    }

    #[test]
    fn follows_changing_amplitude() {
        let (x, truth) = synthetic(250.0, 30.0, |k| if k % 7 == 3 { 0.55 } else { 1.0 + 0.3 * (k as f64 * 0.3).sin() });
        let found = detect_ecg_peaks(&x, 250.0);
        assert!(hits(&found, &truth, 250.0) + 1 >= truth.len());
        assert!(found.len() <= truth.len() + 1);
    }

    #[test]
    fn short_and_flat_input_is_safe() {
        assert!(detect_ecg_peaks(&[0.0; 100], 250.0).is_empty());
        assert!(detect_ecg_peaks(&[0.0; 5000], 250.0).is_empty());
        assert!(detect_ecg_peaks(&[1.0; 5000], f64::NAN).is_empty());
    }
}

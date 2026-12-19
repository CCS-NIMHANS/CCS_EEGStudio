//! Filter-safe fit ranges for IRASA and FOOOF/specparam.
//!
//! Why this exists
//! ---------------
//! * **IRASA** (Wen & Liu 2016; Gerster et al. 2022) estimates the aperiodic power at
//!   frequency `f` from the spectra of the signal resampled by `h` and `1/h`, so it reads the
//!   spectrum on `[f/h_max, f*h_max]`, much wider than the band that is fitted. Anything inside
//!   that band that is not the signal (a low-pass roll-off, a high-pass, a notch) bends the
//!   aperiodic estimate. A fit to 40 Hz with `h_max` = 1.9 reads up to 76 Hz.
//! * **FOOOF / specparam** reads only the band it fits, but a roll-off, plateau or high-pass
//!   transition inside that band biases the exponent.
//!
//! The fit range is therefore set from the filters that were applied, so neither method
//! ever looks at filter-shaped parts of the spectrum:
//!
//! * FOOOF: `[high-pass edge, low-pass edge]`
//! * IRASA: `[high-pass edge * h_max, low-pass edge / h_max]`
//!
//! Filter edges come, in order of trust, from (1) the filter this program applied during
//! preprocessing, (2) the acquisition filter declared by the user or file header, and
//! (3) a roll-off detected in the data itself. Detection is only a safety net: it misses
//! gentle roll-offs and can mistake a steep beta peak for a filter, so it never replaces
//! a declared filter. IIR filters attenuate before their cutoff, so a margin is applied to them.
//!
//! Validation (synthetic 1/f and real EEG, known added filters) is in the app's
//! `docs/methods_and_validation.md`.

use super::features::welch_median_nperseg;
use serde::{Deserialize, Serialize};

/// Highest frequency the 1 Hz-bin spectral features fit (their band definitions end at 40 Hz).
pub const MAX_FIT_HZ: usize = 40;
/// Smallest fit span (Hz) that still gives a meaningful aperiodic fit.
pub const MIN_SPAN_HZ: usize = 8;

/// Filters applied to the data before feature extraction. All fields are optional in JSON.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct FilterContext {
    /// False when the preprocessing step did not band-pass filter.
    pub filter_applied: bool,
    /// High-pass edge in Hz (0 = none).
    pub low_hz: f64,
    /// Low-pass edge in Hz (0 = none).
    pub high_hz: f64,
    /// "fir" (default) or "iir".
    pub filter_type: String,
    pub iir_order: usize,
    /// Custom FIR length; 0 means the automatic, MNE-style length.
    pub fir_taps: usize,
    /// Mains notch frequency in Hz applied during preprocessing (0 = none/unknown).
    pub notch_hz: f64,
}

/// Range for one method, in whole Hz (the features use 1 Hz bins).
#[derive(Debug, Clone, Serialize)]
pub struct MethodRange {
    pub min_hz: usize,
    pub max_hz: usize,
    /// Lowest/highest frequency the method actually reads (equals the fit range for FOOOF).
    pub reads_min_hz: f64,
    pub reads_max_hz: f64,
    pub usable: bool,
}

#[derive(Debug, Clone, Serialize)]
pub struct ResolvedRanges {
    pub mode: String,
    pub irasa: MethodRange,
    pub fooof: MethodRange,
    pub hmax: f64,
    /// Highest frequency considered clean of low-pass effects (None = nothing limits it but Nyquist).
    pub clean_max_hz: Option<f64>,
    /// Lowest frequency considered clean of high-pass effects.
    pub clean_min_hz: f64,
    pub detected_lowpass_hz: Option<f64>,
    pub sources: Vec<String>,
    pub warnings: Vec<String>,
}

impl ResolvedRanges {
    /// Ranges used when no resolution has happened: the original fixed 1-40 Hz fit.
    pub fn legacy(hmax: f64) -> Self {
        let m = MethodRange {
            min_hz: 1,
            max_hz: MAX_FIT_HZ,
            reads_min_hz: 1.0,
            reads_max_hz: MAX_FIT_HZ as f64,
            usable: true,
        };
        let mut irasa = m.clone();
        irasa.reads_min_hz = 1.0 / hmax;
        irasa.reads_max_hz = MAX_FIT_HZ as f64 * hmax;
        ResolvedRanges {
            mode: "legacy".into(),
            irasa,
            fooof: m,
            hmax,
            clean_max_hz: None,
            clean_min_hz: 0.0,
            detected_lowpass_hz: None,
            sources: vec!["legacy fixed 1-40 Hz fit; filters not considered".into()],
            warnings: Vec::new(),
        }
    }
}

/// How far below its cutoff an IIR low-pass (zero-phase, so the cutoff is -6 dB) has
/// already attenuated enough to bias an exponent. Chosen from tests with known filters
/// (largest IRASA bias: 2nd order 0.02 at 0.6x, 4th/8th order 0.005 at 0.75x).
fn iir_margin(order: usize) -> f64 {
    if order <= 2 {
        0.6
    } else {
        0.75
    }
}

/// Highest frequency left unaffected by the low-pass that was applied.
pub fn applied_lowpass_limit(c: &FilterContext, rate: f64) -> Option<(f64, String)> {
    if !c.filter_applied || c.high_hz <= 0.0 || c.high_hz >= rate / 2.0 {
        return None;
    }
    if c.filter_type.eq_ignore_ascii_case("iir") {
        let order = if c.iir_order == 0 { 4 } else { c.iir_order };
        let m = iir_margin(order);
        return Some((
            c.high_hz * m,
            format!(
                "applied {}-order IIR low-pass at {} Hz (limit {:.1} Hz)",
                order,
                c.high_hz,
                c.high_hz * m
            ),
        ));
    }
    // FIR designed like MNE: passband edge at high_hz, -6 dB at high_hz + transition/2.
    let transition = (c.high_hz * 0.25).max(2.0).min(c.high_hz);
    let mut edge = c.high_hz;
    if c.fir_taps > 0 {
        // A short custom filter has a wider real transition than designed.
        let real_transition = 3.3 * rate / c.fir_taps as f64;
        edge = edge.min(c.high_hz + transition / 2.0 - real_transition / 2.0);
    }
    Some((
        edge.max(1.0),
        format!("applied FIR low-pass, passband edge {:.1} Hz", edge),
    ))
}

/// Lowest frequency left unaffected by the high-pass that was applied.
pub fn applied_highpass_limit(c: &FilterContext, rate: f64) -> Option<(f64, String)> {
    if !c.filter_applied || c.low_hz <= 0.0 || c.low_hz >= rate / 2.0 {
        return None;
    }
    if c.filter_type.eq_ignore_ascii_case("iir") {
        let order = if c.iir_order == 0 { 4 } else { c.iir_order };
        // Zero-phase Butterworth high-pass: power gain 1/(1+(fc/f)^(2n))^2. Order 2 is still
        // -0.5 dB at 2*fc, which tilts a log-log fit that starts there; use 3*fc (order 2)
        // or 2*fc (order >= 4), where the loss is below ~0.1 dB.
        let factor = if order <= 2 { 3.0 } else { 2.0 };
        return Some((
            c.low_hz * factor,
            format!("applied {}-order IIR high-pass at {} Hz", order, c.low_hz),
        ));
    }
    // Mirror `preprocessing::fir_bandpass_custom`: with the automatic filter length
    // (`fir_taps == 0`) the transition follows the high-pass (floor 0.5 Hz), so a 0.5 Hz
    // high-pass has a 0.5 Hz passband edge. Segments shorter than three kernel lengths
    // (short epochs) fall back to a 2 Hz transition in the filter and are not covered here.
    let l_trans = c.low_hz;
    let low_cutoff = c.low_hz - l_trans / 2.0;
    let real_transition = if c.fir_taps > 0 {
        3.3 * rate / (c.fir_taps.max(3) | 1) as f64
    } else {
        let h_trans = if c.high_hz > 0.0 && c.high_hz < rate / 2.0 {
            (c.high_hz * 0.25).max(2.0).min(c.high_hz)
        } else {
            f64::INFINITY
        };
        l_trans.min(h_trans).max(0.5)
    };
    let edge = (low_cutoff + real_transition / 2.0).max(c.low_hz);
    Some((
        edge,
        format!("applied FIR high-pass at {} Hz (passband edge {:.2} Hz)", c.low_hz, edge),
    ))
}

fn interp_over_mains(freq: &[f64], l: &[f64], mains: f64) -> Vec<f64> {
    // Replace +/-3 Hz around each mains harmonic by interpolation, so a line-noise
    // peak or notch is not mistaken for a filter.
    let bad: Vec<bool> = freq
        .iter()
        .map(|&f| mains > 0.0 && (1..=10).any(|k| (f - k as f64 * mains).abs() <= 3.0))
        .collect();
    let good: Vec<usize> = (0..freq.len()).filter(|&i| !bad[i]).collect();
    if good.len() < 4 {
        return l.to_vec();
    }
    (0..freq.len())
        .map(|i| {
            if !bad[i] {
                return l[i];
            }
            let right = good.partition_point(|&g| g < i);
            if right == 0 {
                return l[good[0]];
            }
            if right >= good.len() {
                return l[good[good.len() - 1]];
            }
            let (a, b) = (good[right - 1], good[right]);
            l[a] + (l[b] - l[a]) * (freq[i] - freq[a]) / (freq[b] - freq[a])
        })
        .collect()
}

fn polyfit_line(x: &[f64], y: &[f64]) -> (f64, f64) {
    let n = x.len() as f64;
    let mx = x.iter().sum::<f64>() / n;
    let my = y.iter().sum::<f64>() / n;
    let sxx: f64 = x.iter().map(|v| (v - mx).powi(2)).sum();
    let sxy: f64 = x.iter().zip(y).map(|(a, b)| (a - mx) * (b - my)).sum();
    let slope = if sxx > 0.0 { sxy / sxx } else { 0.0 };
    (slope, my - slope * mx)
}

/// Passband edge (Hz) of a steep low-pass visible in a PSD, or None.
///
/// `freq`/`psd` come from a long Welch window (0.25 Hz bins). The detector looks for the
/// lowest frequency from which the log-log slope over the next 35% of the axis is steeper
/// than 7 (a 1/f spectrum is 1-3) and power stays at least 3 dB below the earlier trend
/// beyond it (so a steep peak is not mistaken for a filter), then walks back to where power was
/// still within 1.5 dB of the pre-roll-off trend. Settings were tuned on 22 recordings with known filters.
pub fn detect_lowpass(freq: &[f64], psd: &[f64], mains_hz: f64) -> Option<f64> {
    if freq.len() < 40 {
        return None;
    }
    let l: Vec<f64> = psd.iter().map(|p| p.max(1e-30).log10()).collect();
    let l = interp_over_mains(freq, &l, mains_hz);
    // 9-bin moving average (edge padded)
    let half = 4usize;
    let sm: Vec<f64> = (0..l.len())
        .map(|i| {
            let s: f64 = (0..9)
                .map(|k| l[(i + k).saturating_sub(half).min(l.len() - 1)])
                .sum();
            s / 9.0
        })
        .collect();
    let x: Vec<f64> = freq.iter().map(|f| f.max(1e-9).log10()).collect();
    let fmax = *freq.last().unwrap();
    for (i, &f0) in freq.iter().enumerate() {
        if f0 < 20.0 || f0 * 1.35 > fmax {
            continue;
        }
        let idx: Vec<usize> = (i..freq.len()).filter(|&j| freq[j] <= 1.35 * f0).collect();
        if idx.len() < 4 {
            continue;
        }
        let (slope, _) = polyfit_line(
            &idx.iter().map(|&j| x[j]).collect::<Vec<_>>(),
            &idx.iter().map(|&j| sm[j]).collect::<Vec<_>>(),
        );
        if -slope > 7.0 {
            let base: Vec<usize> = (0..freq.len())
                .filter(|&j| freq[j] >= f0 / 2.5 && freq[j] <= f0 / 1.25)
                .collect();
            if base.len() < 4 {
                continue;
            }
            let (bs, bi) = polyfit_line(
                &base.iter().map(|&j| x[j]).collect::<Vec<_>>(),
                &base.iter().map(|&j| sm[j]).collect::<Vec<_>>(),
            );
            // A real low-pass stays low afterwards; a steep spectral peak returns to the trend.
            let hold: Vec<usize> = (0..freq.len())
                .filter(|&j| freq[j] >= 1.2 * f0 && freq[j] <= (1.6 * f0).min(fmax))
                .collect();
            if hold.len() >= 4 {
                // Trend from below any peak (2 Hz .. min(15, f0/1.5)), extrapolated upward.
                let low: Vec<usize> = (0..freq.len())
                    .filter(|&j| freq[j] >= 2.0 && freq[j] <= 15.0f64.min(f0 / 1.5))
                    .collect();
                let (ls, li) = if low.len() >= 6 {
                    polyfit_line(
                        &low.iter().map(|&j| x[j]).collect::<Vec<_>>(),
                        &low.iter().map(|&j| sm[j]).collect::<Vec<_>>(),
                    )
                } else {
                    (bs, bi)
                };
                let mut resid: Vec<f64> =
                    hold.iter().map(|&j| sm[j] - (ls * x[j] + li)).collect();
                resid.sort_by(f64::total_cmp);
                if resid[resid.len() / 2] > -0.5 {
                    continue;
                }
            }
            let edge = (0..freq.len())
                .filter(|&j| {
                    freq[j] <= 1.35 * f0
                        && freq[j] >= f0 / 1.25
                        && sm[j] >= bs * x[j] + bi - 0.15
                })
                .map(|j| freq[j])
                .fold(f64::NAN, f64::max);
            return Some(if edge.is_nan() { f0 / 1.25 } else { edge });
        }
    }
    None
}

/// Median PSD over `channels` (long Welch windows) for detection. `max_seconds` bounds the cost.
pub fn detection_psd(channels: &[&[f64]], rate: f64, max_seconds: f64) -> Option<(Vec<f64>, Vec<f64>)> {
    let nper = (4.0 * rate).round() as usize;
    let mut spectra: Vec<Vec<f64>> = Vec::new();
    for ch in channels {
        let n = ch.len().min((max_seconds * rate) as usize);
        if n < nper {
            continue;
        }
        let (_, p) = welch_median_nperseg(&ch[..n], rate, nper);
        if !p.is_empty() {
            spectra.push(p);
        }
    }
    if spectra.is_empty() {
        return None;
    }
    let bins = spectra[0].len();
    let med: Vec<f64> = (0..bins)
        .map(|b| {
            let mut v: Vec<f64> = spectra.iter().map(|s| s[b]).collect();
            v.sort_by(f64::total_cmp);
            v[v.len() / 2]
        })
        .collect();
    let freq: Vec<f64> = (0..bins).map(|b| b as f64 * rate / nper as f64).collect();
    Some((freq, med))
}

pub struct ResolveInput<'a> {
    /// "auto", "manual" or "legacy".
    pub mode: &'a str,
    pub manual_min_hz: f64,
    pub manual_max_hz: f64,
    pub filter: Option<&'a FilterContext>,
    /// Low-/high-pass the acquisition system declared (0 = unknown).
    pub source_lowpass_hz: f64,
    pub source_highpass_hz: f64,
    pub detected_lowpass_hz: Option<f64>,
    pub rate: f64,
    /// Largest IRASA resampling factor in use.
    pub hmax: f64,
}

pub fn resolve(i: &ResolveInput) -> ResolvedRanges {
    let hmax = if i.hmax.is_finite() && i.hmax > 1.0 { i.hmax } else { 1.9 };
    let mode = i.mode.to_ascii_lowercase();
    if mode == "legacy" {
        return ResolvedRanges::legacy(hmax);
    }
    let nyq_top = 0.9 * i.rate / 2.0;
    let mut sources = Vec::new();
    let mut warnings = Vec::new();

    // ---- clean band from filters
    let mut tops: Vec<f64> = vec![nyq_top];
    let mut declared_top = false;
    if let Some(c) = i.filter {
        if let Some((v, s)) = applied_lowpass_limit(c, i.rate) {
            tops.push(v);
            declared_top = true;
            sources.push(s);
        }
    }
    if i.source_lowpass_hz > 0.0 {
        let v = i.source_lowpass_hz * 0.75;
        tops.push(v);
        declared_top = true;
        sources.push(format!(
            "acquisition low-pass declared at {} Hz (limit {:.1} Hz, IIR assumed)",
            i.source_lowpass_hz, v
        ));
    }
    if let Some(d) = i.detected_lowpass_hz {
        let v = d * 0.75;
        if !declared_top {
            tops.push(v);
            sources.push(format!(
                "no filter declared; roll-off detected in the data near {:.1} Hz (limit {:.1} Hz)",
                d, v
            ));
        } else if d < 0.9 * tops.iter().cloned().fold(f64::INFINITY, f64::min) {
            warnings.push(format!(
                "A roll-off near {:.1} Hz was detected in the data, below the declared filters; \
                 check the recording (an undeclared hardware filter, or a steep spectral peak read as a filter).",
                d
            ));
        }
    }
    let top = tops.iter().cloned().fold(f64::INFINITY, f64::min);
    let clean_max = if declared_top || i.detected_lowpass_hz.is_some() { Some(top) } else { None };

    let mut bottom = 0.0f64;
    if let Some(c) = i.filter {
        if let Some((v, s)) = applied_highpass_limit(c, i.rate) {
            bottom = bottom.max(v);
            sources.push(s);
        }
    }
    if i.source_highpass_hz > 0.0 {
        let v = i.source_highpass_hz * 2.0;
        bottom = bottom.max(v);
        sources.push(format!(
            "acquisition high-pass declared at {} Hz (limit {:.2} Hz)",
            i.source_highpass_hz, v
        ));
    }

    // ---- per-method ranges
    let (f_lo, f_hi, i_lo, i_hi);
    if mode == "manual" {
        let lo = i.manual_min_hz.max(1.0).ceil();
        let hi = if i.manual_max_hz > 0.0 { i.manual_max_hz } else { MAX_FIT_HZ as f64 }.min(MAX_FIT_HZ as f64).floor();
        f_lo = lo;
        f_hi = hi;
        i_lo = lo;
        i_hi = hi;
        sources.push(format!("manual fit range {}-{} Hz", lo, hi));
        if let Some(t) = clean_max {
            if hi * hmax > t {
                warnings.push(format!(
                    "IRASA reads up to {:.0} Hz (fit max x h_max {:.1}); the filters leave only {:.0} Hz clean. \
                     Its aperiodic estimate may be biased; FOOOF is affected only if the fit max exceeds {:.0} Hz.",
                    hi * hmax, hmax, t, t
                ));
            } else if hi > t {
                warnings.push(format!("Fit max {} Hz is above the {:.0} Hz the filters leave clean.", hi, t));
            }
        }
        if bottom > 0.0 && lo < bottom {
            warnings.push(format!("Fit min {} Hz is inside the high-pass transition (clean above {:.2} Hz).", lo, bottom));
        }
    } else {
        f_lo = bottom.ceil().max(1.0);
        f_hi = top.floor().min(MAX_FIT_HZ as f64);
        i_lo = (bottom * hmax).ceil().max(1.0);
        i_hi = (top / hmax).floor().min(MAX_FIT_HZ as f64);
    }
    let make = |lo: f64, hi: f64, reads_lo: f64, reads_hi: f64| {
        let usable = hi.is_finite() && lo.is_finite() && hi >= lo + (MIN_SPAN_HZ as f64 - 1.0);
        MethodRange {
            min_hz: lo.max(1.0) as usize,
            max_hz: if hi.is_finite() { hi.max(0.0) as usize } else { 0 },
            reads_min_hz: reads_lo,
            reads_max_hz: reads_hi,
            usable,
        }
    };
    let fooof = make(f_lo, f_hi, f_lo, f_hi);
    let irasa = make(i_lo, i_hi, i_lo / hmax, i_hi * hmax);
    if !fooof.usable {
        warnings.push(format!(
            "FOOOF/specparam range {}-{} Hz is too narrow (needs >= {} Hz); its features are left empty (NaN).",
            fooof.min_hz, fooof.max_hz, MIN_SPAN_HZ
        ));
    }
    if !irasa.usable {
        warnings.push(format!(
            "IRASA range {}-{} Hz is too narrow with h_max {:.1} (needs >= {} Hz); its features are left empty (NaN). \
             Use smaller resampling factors or a higher low-pass.",
            irasa.min_hz, irasa.max_hz, hmax, MIN_SPAN_HZ
        ));
    }
    if sources.is_empty() {
        sources.push("no filter declared or detected; limited only by the 1-40 Hz band definition and Nyquist".into());
    }
    ResolvedRanges {
        mode: mode,
        irasa,
        fooof,
        hmax,
        clean_max_hz: clean_max,
        clean_min_hz: bottom,
        detected_lowpass_hz: i.detected_lowpass_hz,
        sources,
        warnings,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ctx(fir: bool, low: f64, high: f64, order: usize) -> FilterContext {
        FilterContext {
            filter_applied: true,
            low_hz: low,
            high_hz: high,
            filter_type: if fir { "fir".into() } else { "iir".into() },
            iir_order: order,
            fir_taps: 0,
            notch_hz: 50.0,
        }
    }
    fn input<'a>(c: Option<&'a FilterContext>) -> ResolveInput<'a> {
        ResolveInput {
            mode: "auto",
            manual_min_hz: 0.0,
            manual_max_hz: 0.0,
            filter: c,
            source_lowpass_hz: 0.0,
            source_highpass_hz: 0.0,
            detected_lowpass_hz: None,
            rate: 250.0,
            hmax: 1.9,
        }
    }

    #[test]
    fn app_default_fir_0p5_40() {
        let c = ctx(true, 0.5, 40.0, 4);
        let r = resolve(&input(Some(&c)));
        // Automatic FIR: 0.5 Hz transition, passband edge 0.5 Hz, so delta is kept.
        assert_eq!((r.fooof.min_hz, r.fooof.max_hz), (1, 40));
        assert_eq!((r.irasa.min_hz, r.irasa.max_hz), (1, 21)); // 0.5*1.9=0.95->1, 40/1.9=21.05->21
        assert!(r.irasa.usable && r.fooof.usable);
        assert!(r.irasa.reads_min_hz >= 0.5);
        assert!(r.irasa.reads_max_hz <= 40.0);
    }
    #[test]
    fn iir_gets_margin() {
        let c = ctx(false, 0.5, 45.0, 4);
        let r = resolve(&input(Some(&c)));
        assert_eq!(r.fooof.max_hz, 33); // 45 * 0.75 = 33.75
        assert_eq!(r.irasa.max_hz, 17); // 33.75 / 1.9 = 17.8
        let c2 = ctx(false, 0.5, 45.0, 2);
        assert_eq!(resolve(&input(Some(&c2))).fooof.max_hz, 27);
    }
    #[test]
    fn highpass_raises_irasa_minimum() {
        let c = ctx(true, 1.0, 40.0, 4);
        let r = resolve(&input(Some(&c)));
        // Automatic FIR: 1 Hz transition, passband edge 1.0 Hz.
        assert_eq!(r.fooof.min_hz, 1);
        assert_eq!(r.irasa.min_hz, 2); // 1.0 * 1.9 -> 2
    }
    #[test]
    fn sharp_custom_fir_restores_1hz_and_delta() {
        let mut c = ctx(true, 0.5, 40.0, 4);
        c.fir_taps = 1651; // 3.3 * 250 / 1651 = 0.50 Hz transition -> edge = 0.50 Hz
        let r = resolve(&input(Some(&c)));
        assert_eq!((r.fooof.min_hz, r.fooof.max_hz), (1, 40));
        assert_eq!((r.irasa.min_hz, r.irasa.max_hz), (1, 21));
    }
    #[test]
    fn no_filter_uses_full_band_and_detection_is_a_net() {
        let r = resolve(&input(None));
        assert_eq!((r.irasa.min_hz, r.irasa.max_hz), (1, 40));
        let mut i = input(None);
        i.detected_lowpass_hz = Some(42.0);
        let r = resolve(&i);
        assert_eq!(r.fooof.max_hz, 31); // 42 * 0.75
        assert_eq!(r.irasa.max_hz, 16);
    }
    #[test]
    fn declared_filter_is_not_overridden_by_detection() {
        let c = ctx(true, 0.5, 40.0, 4);
        let mut i = input(Some(&c));
        i.detected_lowpass_hz = Some(33.0);
        let r = resolve(&i);
        assert_eq!(r.irasa.max_hz, 21);
        assert!(!r.warnings.is_empty());
    }
    #[test]
    fn too_narrow_is_unusable() {
        let c = ctx(true, 0.5, 12.0, 4);
        let r = resolve(&input(Some(&c)));
        assert!(!r.irasa.usable);
        assert!(r.fooof.usable);
    }
    #[test]
    fn legacy_and_manual() {
        let mut i = input(None);
        i.mode = "legacy";
        let r = resolve(&i);
        assert_eq!((r.irasa.min_hz, r.irasa.max_hz), (1, 40));
        let c = ctx(true, 0.5, 40.0, 4);
        let mut m = input(Some(&c));
        m.mode = "manual";
        m.manual_min_hz = 2.0;
        m.manual_max_hz = 30.0;
        let r = resolve(&m);
        assert_eq!((r.irasa.min_hz, r.irasa.max_hz), (2, 30));
        assert!(!r.warnings.is_empty()); // IRASA reads 57 Hz > 40
    }
    #[test]
    fn short_fir_has_wider_transition() {
        let mut c = ctx(true, 0.5, 40.0, 4);
        c.fir_taps = 51; // real transition 3.3*250/51 = 16 Hz
        let (v, _) = applied_lowpass_limit(&c, 250.0).unwrap();
        assert!(v < 40.0 && v > 35.0, "{v}");
    }

    fn pink_psd(edge: Option<f64>, transition: f64, bump: bool) -> (Vec<f64>, Vec<f64>) {
        let freq: Vec<f64> = (0..=500).map(|k| k as f64 * 0.25).collect();
        let psd = freq
            .iter()
            .map(|&f| {
                let f = f.max(0.25);
                let mut p = f.powf(-1.5);
                if bump { p *= 1.0 + 8.0 * (-((f - 22.0) / 3.0).powi(2)).exp(); }
                if let Some(e) = edge {
                    let g = if f <= e { 1.0 } else if f >= e + transition { 1e-4 } else { 0.5 * (1.0 + (std::f64::consts::PI * (f - e) / transition).cos()) };
                    p *= g * g;
                }
                p
            })
            .collect();
        (freq, psd)
    }
    #[test]
    fn detects_lowpass_and_ignores_unfiltered_spectra() {
        let (f, p) = pink_psd(Some(40.0), 10.0, false);
        let d = detect_lowpass(&f, &p, 50.0).expect("filter found");
        assert!((d - 40.0).abs() < 5.0, "{d}");
        let (f, p) = pink_psd(None, 0.0, true); // beta bump, no filter
        assert!(detect_lowpass(&f, &p, 50.0).is_none());
        let (f, p) = pink_psd(None, 0.0, false);
        assert!(detect_lowpass(&f, &p, 50.0).is_none());
    }
}

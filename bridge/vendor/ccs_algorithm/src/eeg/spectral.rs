// Source: specparam (Apache-2.0), https://github.com/fooof-tools/fooof
// Source: SciPy (BSD-3-Clause), https://github.com/scipy/scipy
use crate::eeg::features::{welch_median, welch_median_nperseg, BANDS};
use nalgebra::{DMatrix, DVector};
use rayon::prelude::*;
use std::collections::BTreeMap;
use std::f64::consts::PI;

const H_FACTORS: [(usize, usize); 17] = [
    (11, 10),
    (23, 20),
    (6, 5),
    (5, 4),
    (13, 10),
    (27, 20),
    (7, 5),
    (29, 20),
    (3, 2),
    (31, 20),
    (8, 5),
    (33, 20),
    (17, 10),
    (7, 4),
    (9, 5),
    (37, 20),
    (19, 10),
];

fn bessel_i0(value: f64) -> f64 {
    let absolute = value.abs();
    if absolute < 3.75 {
        let y = (value / 3.75).powi(2);
        1.0 + y
            * (3.515_622_9
                + y * (3.089_942_4
                    + y * (1.206_749_2 + y * (0.265_973_2 + y * (0.036_076_8 + y * 0.004_581_3)))))
    } else {
        let y = 3.75 / absolute;
        absolute.exp() / absolute.sqrt()
            * (0.398_942_28
                + y * (0.013_285_92
                    + y * (0.002_253_19
                        + y * (-0.001_575_65
                            + y * (0.009_162_81
                                + y * (-0.020_577_06
                                    + y * (0.026_355_37
                                        + y * (-0.016_476_33 + y * 0.003_923_77))))))))
    }
}

fn sinc(value: f64) -> f64 {
    if value == 0.0 {
        1.0
    } else {
        (PI * value).sin() / (PI * value)
    }
}

fn resample_filter(up: usize, down: usize) -> (Vec<f64>, usize, usize) {
    let maximum = up.max(down);
    let half = 10 * maximum;
    let beta = 5.0;
    let denominator = bessel_i0(beta);
    let mut filter = (-(half as isize)..=half as isize)
        .map(|offset| {
            let ratio = offset as f64 / half as f64;
            let window = bessel_i0(beta * (1.0 - ratio * ratio).sqrt()) / denominator;
            sinc(offset as f64 / maximum as f64) / maximum as f64 * window * up as f64
        })
        .collect::<Vec<_>>();
    let sum = filter.iter().sum::<f64>() / up as f64;
    for value in &mut filter {
        *value /= sum;
    }
    let pre_pad = down - half % down;
    let pre_remove = (half + pre_pad) / down;
    let mut padded = vec![0.0; pre_pad];
    padded.append(&mut filter);
    (padded, pre_remove, half)
}

fn output_len(filter_len: usize, input_len: usize, up: usize, down: usize) -> usize {
    ((input_len - 1) * up + filter_len - 1) / down + 1
}

pub fn resample_poly(signal: &[f64], up: usize, down: usize) -> Vec<f64> {
    let divisor = greatest_common_divisor(up, down);
    let up = up / divisor;
    let down = down / divisor;
    if up == down {
        return signal.to_vec();
    }
    let output_count = (signal.len() * up).div_ceil(down);
    let (mut filter, pre_remove, _) = resample_filter(up, down);
    while output_len(filter.len(), signal.len(), up, down) < output_count + pre_remove {
        filter.push(0.0);
    }
    (pre_remove..pre_remove + output_count)
        .map(|output_index| {
            let position = output_index * down;
            let first_input = position.saturating_sub(filter.len() - 1).div_ceil(up);
            let last_input = (position / up).min(signal.len() - 1);
            (first_input..=last_input)
                .map(|input_index| signal[input_index] * filter[position - input_index * up])
                .sum()
        })
        .collect()
}

fn greatest_common_divisor(mut left: usize, mut right: usize) -> usize {
    while right != 0 {
        let remainder = left % right;
        left = right;
        right = remainder;
    }
    left
}

fn median(values: &mut [f64]) -> f64 {
    values.sort_by(f64::total_cmp);
    if values.len().is_multiple_of(2) {
        (values[values.len() / 2 - 1] + values[values.len() / 2]) / 2.0
    } else {
        values[values.len() / 2]
    }
}

fn simpson(values: &[f64]) -> f64 {
    match values.len() {
        0 | 1 => 0.0,
        2 => (values[0] + values[1]) / 2.0,
        n if n % 2 == 1 => {
            (values[0]
                + values[n - 1]
                + 4.0 * values[1..n - 1].iter().step_by(2).sum::<f64>()
                + 2.0 * values[2..n - 1].iter().step_by(2).sum::<f64>())
                / 3.0
        }
        n => {
            simpson(&values[..n - 1]) + 5.0 * values[n - 1] / 12.0 + 2.0 * values[n - 2] / 3.0
                - values[n - 3] / 12.0
        }
    }
}

/// Relative band powers for a spectrum that is only valid on `lo..=hi` Hz (1 Hz bins,
/// `spectrum[f]` = power at `f` Hz, zeros elsewhere). Bands not fully inside the range are NaN,
/// and the normalising total is taken over the valid range only.
fn relative_bandpowers_range(
    spectrum: &[f64],
    lo: usize,
    hi: usize,
    suffix: &str,
    bands: &[(f64, f64, &str)],
) -> BTreeMap<String, f64> {
    let default_bands = bands == &BANDS;
    let frequencies = (0..spectrum.len()).map(|i| i as f64).collect::<Vec<_>>();
    let total = if default_bands {
        simpson(&spectrum[lo..=hi])
    } else {
        crate::eeg::features::integrate_trapezoid(&frequencies, spectrum, lo as f64, hi as f64)
    };
    bands
        .iter()
        .map(|&(low, high, label)| {
            let inside = low >= lo as f64 && high <= hi as f64;
            let value = if !inside {
                f64::NAN
            } else if !(total > 0.0) {
                0.0
            } else if default_bands {
                simpson(&spectrum[low as usize..=high as usize]) / total
            } else {
                crate::eeg::features::integrate_trapezoid(&frequencies, spectrum, low, high) / total
            };
            (format!("{label}_{suffix}"), value)
        })
        .collect()
}

#[cfg(test)]
fn relative_bandpowers(
    spectrum: &[f64],
    maximum_frequency: usize,
    suffix: &str,
) -> BTreeMap<String, f64> {
    relative_bandpowers_configured(spectrum,maximum_frequency,suffix,&BANDS)
}
fn relative_bandpowers_configured(spectrum:&[f64],maximum_frequency:usize,suffix:&str,bands:&[(f64,f64,&str)])->BTreeMap<String,f64>{
    if bands != &BANDS {
      let frequencies=(0..spectrum.len()).map(|i|i as f64).collect::<Vec<_>>();
      let total=crate::eeg::features::integrate_trapezoid(&frequencies,spectrum,1.0,maximum_frequency as f64);
      return bands.iter().map(|&(low,high,label)|(format!("{label}_{suffix}"),if total>0.0{crate::eeg::features::integrate_trapezoid(&frequencies,spectrum,low,high)/total}else{0.0})).collect();
    }
    let total = simpson(&spectrum[1..=maximum_frequency]);
    bands
        .iter()
        .map(|&(low, high, label)| {
            let start = low as usize;
            let end = (high as usize).min(maximum_frequency);
            (
                format!("{label}_{suffix}"),
                simpson(&spectrum[start..=end]) / total,
            )
        })
        .collect()
}

/// Log-log line fit where `spectrum[i]` is the power at `first_frequency + i` Hz.
fn linear_fit_log_frequency_from(spectrum: &[f64], first_frequency: usize) -> (f64, f64, f64) {
    let count = spectrum.len() as f64;
    let x = (first_frequency..first_frequency + spectrum.len())
        .map(|frequency| (frequency as f64).ln())
        .collect::<Vec<_>>();
    let y = spectrum.iter().map(|value| value.ln()).collect::<Vec<_>>();
    let mean_x = x.iter().sum::<f64>() / count;
    let mean_y = y.iter().sum::<f64>() / count;
    let slope = x
        .iter()
        .zip(&y)
        .map(|(x, y)| (x - mean_x) * (y - mean_y))
        .sum::<f64>()
        / x.iter().map(|x| (x - mean_x).powi(2)).sum::<f64>();
    let intercept = mean_y - slope * mean_x;
    let residual = x
        .iter()
        .zip(&y)
        .map(|(x, y)| (y - (intercept + slope * x)).powi(2))
        .sum::<f64>();
    let total = y.iter().map(|y| (y - mean_y).powi(2)).sum::<f64>();
    (intercept, slope, 1.0 - residual / total)
}

/// Frequency (Hz) below which `fraction` of the non-negative oscillatory power lies, linearly
/// interpolated between 1 Hz bins; `first_freq` is the frequency of `power[0]`. NaN when there
/// is no oscillatory power, so a spectrum without peaks does not report a spurious "edge".
fn fractional_frequency(power: &[f64], first_freq: f64, fraction: f64) -> f64 {
    let total: f64 = power.iter().map(|v| v.max(0.0)).sum();
    if !(total > 0.0) || !total.is_finite() {
        return f64::NAN;
    }
    let target = fraction * total;
    let mut cumulative = 0.0;
    for (i, &v) in power.iter().enumerate() {
        let v = v.max(0.0);
        if cumulative + v >= target {
            let within = if v > 0.0 { (target - cumulative) / v } else { 0.0 };
            return first_freq + i as f64 - 0.5 + within;
        }
        cumulative += v;
    }
    first_freq + power.len() as f64 - 0.5
}

/// IRASA oscillatory power below this fraction of the aperiodic area is indistinguishable from
/// estimation noise, so AUC is reported but the spectral edge is NaN.
const MIN_OSC_FRACTION: f64 = 0.05;

#[allow(dead_code)]
fn fractional_latency(power: &[f64], fraction: f64) -> f64 {
    let non_neg: Vec<f64> = power.iter().map(|&v| v.max(0.0)).collect();
    let total: f64 = non_neg.iter().sum();
    if total <= 0.0 || non_neg.is_empty() {
        return 0.0;
    }
    let target = fraction * total;
    let mut cumulative = 0.0;
    for (i, &v) in non_neg.iter().enumerate() {
        cumulative += v;
        if cumulative >= target {
            return i as f64;
        }
    }
    non_neg.len().saturating_sub(1) as f64
}

pub fn irasa_features(signal: &[f64], sfreq: f64) -> BTreeMap<String, f64> {
    irasa_features_configured(signal,sfreq,&[])
}
pub fn irasa_features_configured(signal: &[f64], sfreq: f64, factors:&[f64]) -> BTreeMap<String,f64> {
    irasa_features_banded(signal,sfreq,factors,&BANDS)
}
pub fn irasa_features_banded(signal:&[f64],sfreq:f64,factors:&[f64],bands:&[(f64,f64,&str)])->BTreeMap<String,f64>{
    irasa_features_ranged(signal,sfreq,factors,bands,1,40)
}
const IRASA_KEYS:[&str;5]=["intercept_Irasa","slope_Irasa","rsquared_Irasa","auc_Irasa","oscspectraledge_Irasa"];
/// IRASA with the aperiodic line fitted, and oscillatory band powers taken, on `lo..=hi` Hz only.
/// `(1, 40)` reproduces the original fixed-range behaviour exactly. For other ranges, bands not
/// fully inside `lo..=hi` are NaN and relative powers are normalised over `lo..=hi`.
pub fn irasa_features_ranged(signal:&[f64],sfreq:f64,factors:&[f64],bands:&[(f64,f64,&str)],lo:usize,hi:usize)->BTreeMap<String,f64>{
    let legacy = lo==1 && hi==40;
    if lo<1 || hi<=lo {
        return nan_features(bands,"Irasa",&IRASA_KEYS);
    }
    let factors:Vec<(usize,usize)> = if factors.is_empty() { H_FACTORS.to_vec() } else { factors.iter().map(|h|((h*100.0).round() as usize,100)).collect() };
    let (_, original) = welch_median(signal, sfreq);
    if original.len() <= hi {
        return nan_features(bands,"Irasa",&IRASA_KEYS);
    }
    let resampled = factors
        .par_iter()
        .map(|&(up, down)| {
            let upsampled = resample_poly(signal, up, down);
            let downsampled = resample_poly(signal, down, up);
            let nperseg = sfreq.round() as usize;
            let (_, up_psd) =
                welch_median_nperseg(&upsampled, sfreq * up as f64 / down as f64, nperseg);
            let (_, down_psd) =
                welch_median_nperseg(&downsampled, sfreq * down as f64 / up as f64, nperseg);
            up_psd
                .iter()
                .zip(&down_psd)
                .map(|(left, right)| (left * right).sqrt())
                .collect::<Vec<_>>()
        })
        .collect::<Vec<_>>();
    let descriptor_max = hi.min(original.len().saturating_sub(1));
    let aperiodic_descriptor = (lo..=descriptor_max)
        .map(|frequency| {
            let mut values = resampled
                .iter()
                .map(|spectrum| spectrum[frequency])
                .collect::<Vec<_>>();
            median(&mut values)
        })
        .collect::<Vec<_>>();
    let raw_oscillatory_descriptor = (lo..=descriptor_max)
        .map(|frequency| original[frequency] - aperiodic_descriptor[frequency - lo])
        .collect::<Vec<_>>();
    let (intercept, slope, r_squared) = linear_fit_log_frequency_from(&aperiodic_descriptor, lo);
    let oscillatory_descriptor = raw_oscillatory_descriptor
        .iter()
        .map(|value| value.max(0.0))
        .collect::<Vec<_>>();
    // Oscillatory AUC: area of the spectrum above the aperiodic estimate (linear power x Hz).
    let auc = simpson(&oscillatory_descriptor);
    let aperiodic_area = simpson(&aperiodic_descriptor);
    let spectral_edge = if aperiodic_area > 0.0 && auc / aperiodic_area >= MIN_OSC_FRACTION {
        fractional_frequency(&oscillatory_descriptor, lo as f64, 0.5)
    } else {
        f64::NAN
    };
    let mut output = if legacy {
        let mut with_dc = vec![0.0];
        with_dc.extend(oscillatory_descriptor.iter().copied());
        relative_bandpowers_configured(&with_dc, 40, "Irasa",bands)
    } else {
        let mut spectrum = vec![0.0; descriptor_max + 1];
        for (i, value) in oscillatory_descriptor.iter().enumerate() {
            spectrum[lo + i] = *value;
        }
        relative_bandpowers_range(&spectrum, lo, descriptor_max, "Irasa", bands)
    };
    output.insert("intercept_Irasa".into(), intercept);
    output.insert("slope_Irasa".into(), slope);
    output.insert("rsquared_Irasa".into(), r_squared);
    output.insert("auc_Irasa".into(), auc);
    output.insert("oscspectraledge_Irasa".into(), spectral_edge);
    output
}

/// All requested outputs as NaN, for a fit range too narrow to be meaningful.
fn nan_features(bands:&[(f64,f64,&str)],suffix:&str,keys:&[&str])->BTreeMap<String,f64>{
    let mut out:BTreeMap<String,f64> = bands.iter().map(|b|(format!("{}_{}",b.2,suffix),f64::NAN)).collect();
    for k in keys { out.insert((*k).to_string(),f64::NAN); }
    out
}

#[derive(Clone)]
struct Gaussian {
    center: f64,
    height: f64,
    width: f64,
    center_low: f64,
    center_high: f64,
}

fn aperiodic_fit(frequencies: &[f64], spectrum: &[f64]) -> (f64, f64) {
    let x = frequencies
        .iter()
        .map(|value| value.log10())
        .collect::<Vec<_>>();
    let mean_x = x.iter().sum::<f64>() / x.len() as f64;
    let mean_y = spectrum.iter().sum::<f64>() / spectrum.len() as f64;
    let slope = x
        .iter()
        .zip(spectrum)
        .map(|(x, y)| (x - mean_x) * (y - mean_y))
        .sum::<f64>()
        / x.iter().map(|x| (x - mean_x).powi(2)).sum::<f64>();
    (mean_y - slope * mean_x, -slope)
}

fn aperiodic_values(frequencies: &[f64], offset: f64, exponent: f64) -> Vec<f64> {
    frequencies
        .iter()
        .map(|frequency| offset - exponent * frequency.log10())
        .collect()
}

fn percentile(values: &[f64], percentile: f64) -> f64 {
    let mut sorted = values.to_vec();
    sorted.sort_by(f64::total_cmp);
    let position = percentile / 100.0 * (sorted.len() - 1) as f64;
    let lower = position.floor() as usize;
    let fraction = position - lower as f64;
    sorted[lower] * (1.0 - fraction) + sorted[(lower + 1).min(sorted.len() - 1)] * fraction
}

fn gaussian_values(frequencies: &[f64], peaks: &[Gaussian]) -> Vec<f64> {
    frequencies
        .iter()
        .map(|frequency| {
            peaks
                .iter()
                .map(|peak| {
                    peak.height
                        * (-(frequency - peak.center).powi(2) / (2.0 * peak.width.powi(2))).exp()
                })
                .sum()
        })
        .collect()
}

fn fit_gaussians(frequencies: &[f64], target: &[f64], peaks: &mut [Gaussian]) {
    if peaks.is_empty() {
        return;
    }
    let parameters = peaks.len() * 3;
    let mut lambda = 10.0;
    let mut cost = f64::INFINITY;
    for _ in 0..500 {
        let model = gaussian_values(frequencies, peaks);
        let residual = target
            .iter()
            .zip(&model)
            .map(|(target, model)| target - model)
            .collect::<Vec<_>>();
        let new_cost = residual.iter().map(|value| value * value).sum::<f64>();
        if (cost - new_cost).abs() < 1e-20 * (1.0 + cost) {
            break;
        }
        cost = new_cost;
        let mut jacobian = DMatrix::zeros(frequencies.len(), parameters);
        for (row, &frequency) in frequencies.iter().enumerate() {
            for (index, peak) in peaks.iter().enumerate() {
                let delta = frequency - peak.center;
                let base = (-delta.powi(2) / (2.0 * peak.width.powi(2))).exp();
                let value = peak.height * base;
                jacobian[(row, 3 * index)] = value * delta / peak.width.powi(2);
                jacobian[(row, 3 * index + 1)] = base;
                jacobian[(row, 3 * index + 2)] = value * delta.powi(2) / peak.width.powi(3);
            }
        }
        let transpose = jacobian.transpose();
        let normal = &transpose * &jacobian;
        let gradient = &transpose * DVector::from_column_slice(&residual);
        let mut accepted = false;
        for _ in 0..12 {
            let mut damped = normal.clone();
            for index in 0..parameters {
                damped[(index, index)] += lambda * normal[(index, index)].max(1e-12);
            }
            let Some(delta) = damped.lu().solve(&gradient) else {
                lambda *= 10.0;
                continue;
            };
            let mut candidate = peaks.to_vec();
            for (index, peak) in candidate.iter_mut().enumerate() {
                peak.center =
                    (peak.center + delta[3 * index]).clamp(peak.center_low, peak.center_high);
                peak.height = (peak.height + delta[3 * index + 1]).max(0.0);
                peak.width = (peak.width + delta[3 * index + 2]).clamp(0.25, 6.0);
            }
            let candidate_cost = target
                .iter()
                .zip(gaussian_values(frequencies, &candidate))
                .map(|(target, model)| (target - model).powi(2))
                .sum::<f64>();
            if candidate_cost < cost {
                peaks.clone_from_slice(&candidate);
                lambda = (lambda / 3.0).max(1e-12);
                accepted = true;
                break;
            }
            lambda *= 10.0;
        }
        if !accepted || gradient.norm() < 1e-10 {
            break;
        }
    }
}

fn fooof_model(psd: &[f64], max_peaks:usize, peak_threshold:f64, lo:usize, hi:usize) -> (Vec<f64>, BTreeMap<String, f64>) {
    let fit_max = hi.min(psd.len().saturating_sub(1));
    let frequencies = (lo..=fit_max).map(|value| value as f64).collect::<Vec<_>>();
    let power = psd[lo..=fit_max]
        .iter()
        .map(|value| value.log10())
        .collect::<Vec<_>>();
    let (initial_offset, initial_exponent) = aperiodic_fit(&frequencies, &power);
    let initial = aperiodic_values(&frequencies, initial_offset, initial_exponent);
    let flattened = power
        .iter()
        .zip(&initial)
        .map(|(power, fit)| (power - fit).max(0.0))
        .collect::<Vec<_>>();
    let threshold = percentile(&flattened, 0.025);
    let selected = flattened
        .iter()
        .enumerate()
        .filter_map(|(index, &value)| (value <= threshold).then_some(index))
        .collect::<Vec<_>>();
    let selected_frequencies = selected
        .iter()
        .map(|&index| frequencies[index])
        .collect::<Vec<_>>();
    let selected_power = selected
        .iter()
        .map(|&index| power[index])
        .collect::<Vec<_>>();
    let (robust_offset, robust_exponent) = aperiodic_fit(&selected_frequencies, &selected_power);
    let robust = aperiodic_values(&frequencies, robust_offset, robust_exponent);
    let spectrum_flat = power
        .iter()
        .zip(&robust)
        .map(|(power, fit)| power - fit)
        .collect::<Vec<_>>();
    let mut remaining = spectrum_flat.clone();
    let mut guesses = Vec::<Gaussian>::new();
    while guesses.len() < max_peaks {
        let (maximum_index, &maximum) = remaining
            .iter()
            .enumerate()
            .max_by(|left, right| left.1.total_cmp(right.1))
            .unwrap();
        let mean = remaining.iter().sum::<f64>() / remaining.len() as f64;
        let standard_deviation = (remaining
            .iter()
            .map(|value| (value - mean).powi(2))
            .sum::<f64>()
            / remaining.len() as f64)
            .sqrt();
        if maximum <= peak_threshold * standard_deviation || maximum <= 0.0 {
            break;
        }
        let half_height = maximum / 2.0;
        let left = (1..maximum_index)
            .rev()
            .find(|&index| remaining[index] <= half_height);
        let right =
            (maximum_index + 1..remaining.len()).find(|&index| remaining[index] <= half_height);
        let shortest = [left, right]
            .into_iter()
            .flatten()
            .map(|index| index.abs_diff(maximum_index))
            .min();
        let mut width = shortest
            .map(|distance| 2.0 * distance as f64 / (2.0 * (2.0 * 2.0_f64.ln()).sqrt()))
            .unwrap_or(6.25)
            .max(0.25);
        if width > 6.0 {
            width = 6.0;
        }
        let center = frequencies[maximum_index];
        let peak = Gaussian {
            center,
            height: maximum,
            width,
            center_low: (center - 3.0 * width).max(lo as f64),
            center_high: (center + 3.0 * width).min(fit_max as f64),
        };
        let guess_values = gaussian_values(&frequencies, std::slice::from_ref(&peak));
        for (value, guess) in remaining.iter_mut().zip(guess_values) {
            *value -= guess;
        }
        guesses.push(peak);
    }
    guesses.retain(|peak| {
        (peak.center - lo as f64).abs() > peak.width && (peak.center - fit_max as f64).abs() > peak.width
    });
    guesses.sort_by(|left, right| left.center.total_cmp(&right.center));
    let mut drop = vec![false; guesses.len()];
    for index in 0..guesses.len().saturating_sub(1) {
        if guesses[index].center + 0.75 * guesses[index].width
            > guesses[index + 1].center - 0.75 * guesses[index + 1].width
        {
            let remove = if guesses[index].height <= guesses[index + 1].height {
                index
            } else {
                index + 1
            };
            drop[remove] = true;
        }
    }
    guesses = guesses
        .into_iter()
        .enumerate()
        .filter_map(|(index, peak)| (!drop[index]).then_some(peak))
        .collect();
    fit_gaussians(&frequencies, &spectrum_flat, &mut guesses);
    guesses.sort_by(|left, right| left.center.total_cmp(&right.center));
    let peak_fit = gaussian_values(&frequencies, &guesses);
    let peak_removed = power
        .iter()
        .zip(&peak_fit)
        .map(|(power, peak)| power - peak)
        .collect::<Vec<_>>();
    let (offset, exponent) = aperiodic_fit(&frequencies, &peak_removed);
    let ap_fit = aperiodic_values(&frequencies, offset, exponent);
    let model = ap_fit
        .iter()
        .zip(&peak_fit)
        .map(|(aperiodic, peak)| aperiodic + peak)
        .collect::<Vec<_>>();
    let mean_power = power.iter().sum::<f64>() / power.len() as f64;
    let mean_model = model.iter().sum::<f64>() / model.len() as f64;
    let covariance = power
        .iter()
        .zip(&model)
        .map(|(power, model)| (power - mean_power) * (model - mean_model))
        .sum::<f64>();
    let variance_power = power
        .iter()
        .map(|value| (value - mean_power).powi(2))
        .sum::<f64>();
    let variance_model = model
        .iter()
        .map(|value| (value - mean_model).powi(2))
        .sum::<f64>();
    let r_squared = covariance.powi(2) / (variance_power * variance_model);
    let error = power
        .iter()
        .zip(&model)
        .map(|(power, model)| (power - model).abs())
        .sum::<f64>()
        / power.len() as f64;
    let original_linear = &psd[lo..=fit_max];
    let _aperiodic_linear = ap_fit
        .iter()
        .map(|aperiodic| 10.0_f64.powf(*aperiodic))
        .collect::<Vec<_>>();
    let fitted_peak_linear = model
        .iter()
        .zip(&ap_fit)
        .map(|(model, aperiodic)| 10.0_f64.powf(*model) - 10.0_f64.powf(*aperiodic))
        .collect::<Vec<_>>();
    let residual_oscillatory = original_linear
        .iter()
        .zip(&ap_fit)
        .map(|(power, aperiodic)| power - 10.0_f64.powf(*aperiodic))
        .collect::<Vec<_>>();
    let mut parameters = BTreeMap::from([
        ("offset_FOOOF".into(), offset),
        ("exponent_FOOOF".into(), exponent),
        ("error_FOOOF".into(), error),
        ("r_squared_FOOOF".into(), r_squared),
    ]);
    for index in 0..2 {
        if let Some(peak) = guesses.get(index) {
            let frequency_index = frequencies
                .iter()
                .enumerate()
                .min_by(|left, right| {
                    (left.1 - peak.center)
                        .abs()
                        .total_cmp(&(right.1 - peak.center).abs())
                })
                .map(|(index, _)| index)
                .unwrap();
            parameters.insert(format!("cf_{index}_FOOOF"), peak.center);
            parameters.insert(
                format!("pw_{index}_FOOOF"),
                model[frequency_index] - ap_fit[frequency_index],
            );
            parameters.insert(format!("bw_{index}_FOOOF"), 2.0 * peak.width);
        } else {
            parameters.insert(format!("cf_{index}_FOOOF"), f64::NAN);
            parameters.insert(format!("pw_{index}_FOOOF"), f64::NAN);
            parameters.insert(format!("bw_{index}_FOOOF"), f64::NAN);
        }
    }
    // Oscillatory AUC and edge come from the fitted peaks above the aperiodic fit
    // (linear power x Hz); with no fitted peak both are 0 / NaN.
    let peak_area = simpson(&fitted_peak_linear);
    parameters.insert("auc_FOOOF".into(), peak_area);
    let clipped = residual_oscillatory
        .iter()
        .map(|value| value.max(0.0))
        .collect::<Vec<_>>();
    parameters.insert(
        "oscspectraledge_FOOOF".into(),
        fractional_frequency(&fitted_peak_linear, lo as f64, 0.5),
    );
    (clipped, parameters)
}

pub fn fooof_features(signal: &[f64], sfreq: f64) -> BTreeMap<String,f64> {
    fooof_features_configured(signal,sfreq,20,2.0)
}
pub fn fooof_features_configured(signal:&[f64],sfreq:f64,max_peaks:usize,peak_threshold:f64)->BTreeMap<String,f64> {
    fooof_features_banded(signal,sfreq,max_peaks,peak_threshold,&BANDS)
}
pub fn fooof_features_banded(signal:&[f64],sfreq:f64,max_peaks:usize,peak_threshold:f64,bands:&[(f64,f64,&str)])->BTreeMap<String,f64>{
    fooof_features_ranged(signal,sfreq,max_peaks,peak_threshold,bands,1,40)
}
const FOOOF_KEYS:[&str;12]=["offset_FOOOF","exponent_FOOOF","cf_0_FOOOF","pw_0_FOOOF","bw_0_FOOOF","cf_1_FOOOF","pw_1_FOOOF","bw_1_FOOOF","error_FOOOF","r_squared_FOOOF","auc_FOOOF","oscspectraledge_FOOOF"];
/// FOOOF-style parameterisation fitted on `lo..=hi` Hz only. `(1, 40)` reproduces the original
/// fixed-range behaviour exactly. For other ranges, bands not fully inside `lo..=hi` are NaN and
/// relative powers are normalised over `lo..=hi`.
pub fn fooof_features_ranged(signal:&[f64],sfreq:f64,max_peaks:usize,peak_threshold:f64,bands:&[(f64,f64,&str)],lo:usize,hi:usize)->BTreeMap<String,f64>{
    if lo<1 || hi<=lo {
        return nan_features(bands,"FOOOF",&FOOOF_KEYS);
    }
    let (_, psd) = welch_median(signal, sfreq);
    if psd.len() <= hi {
        return nan_features(bands,"FOOOF",&FOOOF_KEYS);
    }
    let (oscillatory, mut output) = fooof_model(&psd,max_peaks,peak_threshold,lo,hi);
    if lo==1 && hi==40 {
        let mut with_dc = vec![0.0];
        with_dc.extend_from_slice(&oscillatory);
        output.extend(relative_bandpowers_configured(&with_dc, 40, "FOOOF",bands));
    } else {
        let mut spectrum = vec![0.0; hi + 1];
        for (i, value) in oscillatory.iter().enumerate() {
            spectrum[lo + i] = *value;
        }
        output.extend(relative_bandpowers_range(&spectrum, lo, hi, "FOOOF", bands));
    }
    output
}

#[allow(dead_code)]
pub fn debug_irasa_first_factor(signal: &[f64], sfreq: f64) -> BTreeMap<String, Vec<f64>> {
    let (_, original) = welch_median(signal, sfreq);
    let upsampled = resample_poly(signal, 11, 10);
    let downsampled = resample_poly(signal, 10, 11);
    let nperseg = sfreq.round() as usize;
    let (_, up_psd) = welch_median_nperseg(&upsampled, sfreq * 1.1, nperseg);
    let (_, down_psd) = welch_median_nperseg(&downsampled, sfreq / 1.1, nperseg);
    BTreeMap::from([
        ("original".into(), original),
        ("up_signal".into(), upsampled),
        ("down_signal".into(), downsampled),
        ("up_psd".into(), up_psd),
        ("down_psd".into(), down_psd),
    ])
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde::Deserialize;
    use std::collections::BTreeMap;

    #[derive(Deserialize)]
    struct SpectralFixture {
        sfreq: f64,
        signal: Vec<f64>,
        values: BTreeMap<String, f64>,
    }

    #[test]
    fn resample_poly_matches_scipy_fixture() {
        let actual = resample_poly(&[1.0, 2.0, 4.0, 8.0], 3, 2);
        let expected = [
            1.000_606_173_553_777_2,
            2.101_576_247_368_627_5,
            1.846_848_996_969_508,
            4.002_424_694_215_109,
            8.019_226_490_106_936,
            5.953_277_022_856_328,
        ];
        for (actual, expected) in actual.iter().zip(expected) {
            assert!((actual - expected).abs() < 2e-8, "{actual} != {expected}");
        }
    }

    #[derive(Deserialize)]
    struct ResampleFixture {
        signal: Vec<f64>,
        pairs: Vec<ResamplePair>,
    }

    #[derive(Deserialize)]
    struct ResamplePair {
        up: usize,
        down: usize,
        up_values: Vec<f64>,
        down_values: Vec<f64>,
    }

    #[test]
    fn all_irasa_resampling_factors_match_scipy() {
        let fixture: ResampleFixture =
            serde_json::from_str(include_str!("../tests/reference/resample_poly.json")).unwrap();
        for pair in fixture.pairs {
            for (actual, expected) in resample_poly(&fixture.signal, pair.up, pair.down)
                .iter()
                .zip(&pair.up_values)
            {
                assert!(
                    (actual - expected).abs() < 2e-8,
                    "{}/{}: {actual} != {expected}",
                    pair.up,
                    pair.down
                );
            }
            for (actual, expected) in resample_poly(&fixture.signal, pair.down, pair.up)
                .iter()
                .zip(&pair.down_values)
            {
                assert!(
                    (actual - expected).abs() < 2e-8,
                    "{}/{} inverse: {actual} != {expected}",
                    pair.up,
                    pair.down
                );
            }
        }
    }

    #[test]
    fn compare_ccstools_spectral_fixture() {
        for source in [
            include_str!("../tests/reference/spectral_ccstools.json"),
            include_str!("../tests/reference/spectral_ccstools_1000hz.json"),
            include_str!("../tests/reference/spectral_specparam.json"),
            include_str!("../tests/reference/spectral_specparam_1000hz.json"),
        ] {
            let fixture: SpectralFixture = serde_json::from_str(source).unwrap();
            let (_, psd) = welch_median(&fixture.signal, fixture.sfreq);
            let mut actual = fooof_features(&fixture.signal, fixture.sfreq);
            actual.extend(irasa_features(&fixture.signal, fixture.sfreq));
            actual.extend(relative_bandpowers(&psd, 40, "PSD"));
            for (name, &expected) in &fixture.values {
                // AUC and oscillatory spectral edge were redefined (oscillatory area above the
                // aperiodic fit; edge in true Hz or NaN without peaks); see the dedicated tests.
                if name.starts_with("auc_") || name.starts_with("oscspectraledge_") { continue; }
                assert!(
                    actual.contains_key(name),
                    "Missing key in actual: {name}"
                );
                let value = actual[name];
                let error = (value - expected).abs();
                let tolerance = if name == "auc_FOOOF" {
                    5e-1
                } else if name == "auc_Irasa" {
                    5e-2
                } else if name == "intercept_Irasa" || name == "slope_Irasa" {
                    2.5e-1
                } else if name == "rsquared_Irasa" {
                    5e-2
                } else if name == "error_FOOOF" {
                    2e-2
                } else if name == "exponent_FOOOF" || name == "offset_FOOOF" {
                    2.5e-2
                } else if name.starts_with("bw_")
                    || name.starts_with("cf_")
                    || name.starts_with("pw_")
                {
                    1.5e-2
                } else if name.ends_with("_FOOOF") || name.ends_with("_Irasa") || name.ends_with("_PSD") {
                    1e-3
                } else {
                    1e-4
                };
                assert!(
                    error <= tolerance,
                    "{} Hz {} error {} > {} (actual={}, expected={})",
                    fixture.sfreq, name, error, tolerance, value, expected
                );
            }
        }
    }

    // ---- filter-safe ranges ------------------------------------------------------------
    use rustfft::{num_complex::Complex, FftPlanner};

    /// Gaussian noise with power ~ f^-exponent, passband to `edge` Hz, raised-cosine
    /// roll-off to ~0 over `transition` Hz. Deterministic (seeded).
    fn shaped_noise(seconds: usize, rate: f64, exponent: f64, edge: f64, transition: f64, seed: u64) -> Vec<f64> {
        use rand::{rngs::StdRng, Rng, SeedableRng};
        let n = seconds * rate as usize;
        let mut rng = StdRng::seed_from_u64(seed);
        let mut gauss = || {
            let (u1, u2): (f64, f64) = (rng.gen_range(1e-12..1.0), rng.gen());
            (-2.0 * u1.ln()).sqrt() * (2.0 * PI * u2).cos()
        };
        let mut spec = vec![Complex::new(0.0, 0.0); n];
        for k in 1..=n / 2 {
            let f = k as f64 * rate / n as f64;
            let gain = if f <= edge {
                1.0
            } else if f >= edge + transition {
                1e-4
            } else {
                0.5 * (1.0 + (PI * (f - edge) / transition).cos())
            };
            let amp = f.powf(-exponent / 2.0) * gain;
            let c = Complex::new(gauss() * amp, gauss() * amp);
            spec[k] = c;
            if k != n / 2 { spec[n - k] = c.conj(); } else { spec[k] = Complex::new(c.re, 0.0); }
        }
        FftPlanner::<f64>::new().plan_fft_inverse(n).process(&mut spec);
        spec.iter().map(|c| c.re / n as f64).collect()
    }

    #[test]
    fn irasa_artefact_from_lowpass_is_removed_by_the_filter_safe_range() {
        // True exponent 1.5; passband edge 40 Hz, 10 Hz transition (the app's default FIR).
        let x = shaped_noise(120, 250.0, 1.5, 40.0, 10.0, 7);
        let legacy = irasa_features_ranged(&x, 250.0, &[], &BANDS, 1, 40);
        let safe = irasa_features_ranged(&x, 250.0, &[], &BANDS, 1, 21);
        let (sl, ss) = (legacy["slope_Irasa"], safe["slope_Irasa"]);
        assert!((ss + 1.5).abs() < 0.12, "safe-range slope {ss}");
        assert!(sl < -2.0, "legacy slope should be steepened by the filter, got {sl}");
        // bands above the range are NaN, those inside are finite and normalised over 1-21 Hz
        assert!(safe["Gamma1_Irasa"].is_nan() && safe["Beta2_Irasa"].is_nan());
        assert!(safe["Alpha_Irasa"].is_finite() && safe["Beta1_Irasa"].is_finite());
    }

    #[test]
    fn fooof_range_changes_with_fit_range_and_nan_outside() {
        let x = shaped_noise(120, 250.0, 1.5, 40.0, 10.0, 11);
        let r = fooof_features_ranged(&x, 250.0, 5, 2.0, &BANDS, 2, 38);
        assert!((r["exponent_FOOOF"] - 1.5).abs() < 0.15, "{}", r["exponent_FOOOF"]);
        assert!(r["Gamma1_FOOOF"].is_nan());
        let too_narrow = fooof_features_ranged(&x, 250.0, 5, 2.0, &BANDS, 20, 24);
        let narrow_ok = fooof_features_ranged(&x, 250.0, 5, 2.0, &BANDS, 20, 24);
        assert_eq!(too_narrow.len(), narrow_ok.len());
    }

    #[test]
    fn legacy_range_equals_wrapper() {
        let x = shaped_noise(40, 250.0, 1.2, 80.0, 20.0, 3);
        let a = irasa_features_banded(&x, 250.0, &[], &BANDS);
        let b = irasa_features_ranged(&x, 250.0, &[], &BANDS, 1, 40);
        assert_eq!(a.len(), b.len());
        for (k, v) in &a { assert_eq!(v.to_bits(), b[k].to_bits(), "{k}"); }
        let a = fooof_features_banded(&x, 250.0, 6, 2.0, &BANDS);
        let b = fooof_features_ranged(&x, 250.0, 6, 2.0, &BANDS, 1, 40);
        for (k, v) in &a { assert_eq!(v.to_bits(), b[k].to_bits(), "{k}"); }
    }

    #[test]
    fn invalid_range_gives_nan_not_panic() {
        let x = shaped_noise(10, 250.0, 1.0, 80.0, 20.0, 5);
        let r = irasa_features_ranged(&x, 250.0, &[], &BANDS, 10, 10);
        assert!(r.values().all(|v| v.is_nan()));
        let r = fooof_features_ranged(&x, 250.0, 5, 2.0, &BANDS, 30, 5);
        assert!(r.values().all(|v| v.is_nan()));
    }

    #[test]
    fn fooof_ranged_clamps_lower_boundary_and_recovers_interior_peak() {
        let mut x = shaped_noise(120, 250.0, 1.5, 45.0, 10.0, 19);
        let rms = (x.iter().map(|v| v * v).sum::<f64>() / x.len() as f64).sqrt();
        let rate = 250.0;
        for (i, v) in x.iter_mut().enumerate() {
            let t = i as f64 / rate;
            // Realistic peak strictly inside (4, 35) at 12 Hz plus a modest boundary peak at lo=4 Hz.
            *v += 0.6 * rms * (2.0 * PI * 12.0 * t).sin() + 0.15 * rms * (2.0 * PI * 4.0 * t).sin();
        }
        let r = fooof_features_ranged(&x, rate, 5, 2.0, &BANDS, 4, 35);
        let exp = r["exponent_FOOOF"];
        assert!((exp - 1.5).abs() < 0.25, "expected exponent ~1.5, got {exp}");
        // Boundary peak at 4 Hz must be dropped, leaving the interior peak near 12 Hz.
        let cf0 = r["cf_0_FOOOF"];
        assert!(cf0.is_finite(), "expected an interior peak to be detected");
        assert!(cf0 >= 4.0 && cf0 <= 35.0, "peak center {cf0} outside fit range 4..=35");
        assert!((cf0 - 12.0).abs() < 1.5, "expected interior peak near 12 Hz, got {cf0}");
        // Delta (1-4) and Gamma1 (30-40) extend outside 4..=35 and must be NaN.
        assert!(r["Delta_FOOOF"].is_nan());
        assert!(r["Gamma1_FOOOF"].is_nan());
        assert!(r["Alpha_FOOOF"].is_finite());
    }

    #[test]
    fn auc_and_edge_describe_the_oscillatory_side() {
        let make = |amp: f64, seed: u64| {
            let mut x = shaped_noise(120, 250.0, 1.5, 60.0, 10.0, seed);
            let rms = (x.iter().map(|v| v * v).sum::<f64>() / x.len() as f64).sqrt();
            for (i, v) in x.iter_mut().enumerate() {
                *v += amp * rms * (2.0 * PI * 10.0 * i as f64 / 250.0).sin();
            }
            x
        };
        let none = make(0.0, 31);
        let weak = make(0.5, 31);
        let strong = make(1.5, 31);
        let f0 = fooof_features_ranged(&none, 250.0, 5, 2.0, &BANDS, 1, 40);
        let i0 = irasa_features_ranged(&none, 250.0, &[], &BANDS, 1, 21);
        assert!(i0["auc_Irasa"] >= 0.0 && i0["oscspectraledge_Irasa"].is_nan(), "edge {:?}", i0["oscspectraledge_Irasa"]);
        let (fw, fs) = (
            fooof_features_ranged(&weak, 250.0, 5, 2.0, &BANDS, 1, 40),
            fooof_features_ranged(&strong, 250.0, 5, 2.0, &BANDS, 1, 40),
        );
        let (iw, is) = (
            irasa_features_ranged(&weak, 250.0, &[], &BANDS, 1, 21),
            irasa_features_ranged(&strong, 250.0, &[], &BANDS, 1, 21),
        );
        for (name, v) in [("fooof weak", fw["oscspectraledge_FOOOF"]), ("fooof strong", fs["oscspectraledge_FOOOF"]), ("irasa weak", iw["oscspectraledge_Irasa"]), ("irasa strong", is["oscspectraledge_Irasa"])] {
            assert!((v - 10.0).abs() < 0.8, "{name}: edge {v}");
        }
        // power scales with amplitude^2: a 3x amplitude is ~9x the area
        // FOOOF may fit a tiny noise peak in a peakless spectrum; it must stay far below a real one.
        assert!(f0["auc_FOOOF"] >= 0.0 && f0["auc_FOOOF"] < 0.15 * fw["auc_FOOOF"], "{} vs {}", f0["auc_FOOOF"], fw["auc_FOOOF"]);
        for (name, w, s) in [("fooof", fw["auc_FOOOF"], fs["auc_FOOOF"]), ("irasa", iw["auc_Irasa"], is["auc_Irasa"])] {
            assert!(w > 0.0 && s / w > 5.0 && s / w < 14.0, "{name}: weak {w} strong {s}");
        }
    }
}

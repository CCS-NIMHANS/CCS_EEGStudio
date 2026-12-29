use serde::{Deserialize, Serialize};
use std::{f64::consts::PI, fs, io::Write, path::Path};

use crate::eeg::{spectral::resample_poly, Recording};
use rayon::prelude::*;

#[derive(Serialize, Deserialize, Clone)]
pub struct PreprocessOptions {
    /// Private persistent interactive checkpoint directory; identity verified by the caller.
    #[serde(default)]
    pub preview_cache_dir: Option<String>,
    #[serde(default = "default_true")]
    pub downsample: bool,
    #[serde(default = "default_target_rate")]
    pub downsample_freq: f64,
    #[serde(default = "default_true")]
    pub filter: bool,
    #[serde(default = "default_low")]
    pub low_hz: f64,
    #[serde(default = "default_high")]
    pub high_hz: f64,
    #[serde(default = "default_notch")]
    pub notch_hz: f64,
    #[serde(default = "default_true")]
    pub badchannel: bool,
    #[serde(default)]
    pub manual_bad_channels: Vec<String>,
    #[serde(default="default_bad_variance_ratio")]
    pub bad_variance_ratio:f64,
    #[serde(default="default_spline_stiffness")]
    pub spline_stiffness:i32,
    #[serde(default="default_spline_regularization")]
    pub spline_regularization:f64,
    /// Legacy removed field: accepted when loading old settings; skipped with a warning.
    #[serde(default)]
    pub gedai: bool,
    #[serde(default = "default_true")]
    pub interpolate: bool,
    #[serde(default = "default_true")]
    pub interpolate_require_surround: bool,
    #[serde(default = "default_interp_min_neighbors")]
    pub interpolate_min_neighbors: usize,
    #[serde(default = "default_interp_max_angle")]
    pub interpolate_max_angle_deg: f64,
    #[serde(default = "default_interp_max_gap")]
    pub interpolate_max_gap_deg: f64,
    #[serde(default = "default_epoch")]
    pub gedai_epoch_seconds: f64,
    #[serde(default = "default_threshold")]
    pub gedai_threshold: String,
    #[serde(default)]
    pub source_localization: bool,
    #[serde(default)]
    pub reference_mode: String,
    #[serde(default)]
    pub reference_channels: Vec<String>,
    #[serde(default)]
    pub fir_taps: usize,
    #[serde(default="default_filter_type")]
    pub filter_type: String,
    #[serde(default="default_iir_order")]
    pub iir_order: usize,
    #[serde(default = "default_notch_width")]
    pub notch_width_hz: f64,
    #[serde(default = "default_notch_transition")]
    pub notch_transition_hz: f64,
    #[serde(default = "default_source_snr")]
    pub source_snr: f64,
    #[serde(default)]
    pub source_method: String,
    #[serde(default)]
    pub source_model_path: String,
    #[serde(default)]
    pub source_regions: Vec<String>,
    #[serde(default)]
    pub epoch_before_gedai: bool,
    #[serde(default)]
    pub epoch_length_seconds: Option<f64>,
    /// Explicit non-EEG channel labels resolved by the UI.  Empty means "use
    /// the built-in `is_eeg_label` heuristic".
    #[serde(default)]
    pub non_eeg_channels: Vec<String>,
    /// Stimulus-locked epoching (ERP). When set, the continuous recording is
    /// downsampled and filtered first, then cut into epochs around these
    /// events, and bad-channel detection / ICA / interpolation run on the epochs.
    #[serde(default)]
    pub stim_epochs: Option<StimEpochOptions>,
    /// ICA-based cleaning ("none" | "runica" | "picard"). Blink-locked ICA stage plus a
    /// second ICA stage; components are classified with ICLabel.
    #[serde(default)]
    pub ica_method: String,
    #[serde(default = "default_true")]
    pub ica_blink: bool,
    #[serde(default = "default_true")]
    pub ica_other: bool,
    /// Eye channel used to detect blinks (empty = Fp1/Fp2/AFz/Fz/F7/F8/AF3/AF4, else first channel).
    #[serde(default)]
    pub ica_eye_channel: String,
    #[serde(default = "default_ica_blink_epochs")]
    pub ica_blink_epochs: usize,
    #[serde(default = "default_ica_blink_hi")]
    pub ica_blink_threshold: f64,
    #[serde(default = "default_ica_blink_lo")]
    pub ica_blink_threshold_floor: f64,
    #[serde(default = "default_true")]
    pub ica_remove_ecg: bool,
    /// ICLabel classes removed by the second stage (empty = Muscle, Line Noise, Channel Noise).
    #[serde(default)]
    pub ica_artefacts: Vec<String>,
    #[serde(default = "default_ica_other_hi")]
    pub ica_other_threshold: f64,
    #[serde(default = "default_ica_other_lo")]
    pub ica_other_threshold_floor: f64,
    /// Legacy removed field: accepted when loading old settings; controls ASR reject on the ICA fit copy.
    #[serde(default)]
    pub ica_fit_asr: Option<bool>,
    /// Legacy cutoff for ICA fit copy (old scale; halved when `ica_fit_repair_cutoff` is absent).
    #[serde(default)]
    pub ica_fit_asr_cutoff: Option<f64>,
    /// Standard ASR cutoff for the ICA fit copy (default 7.5; 7.5 ≈ 15 in EEGLAB).
    #[serde(default)]
    pub ica_fit_repair_cutoff: Option<f64>,
    #[serde(default = "default_ica_seed")]
    pub ica_seed: u32,
    /// Standard ASR mode: "" | "off" | "none" | "correct" | "reject".
    #[serde(default)]
    pub asr_mode: String,
    /// Legacy ASR cutoff (old scale; halved when `asr_repair_cutoff` is absent).
    #[serde(default)]
    pub asr_cutoff: Option<f64>,
    /// Standard ASR cutoff (default 10.0; 10 ≈ 20 in EEGLAB).
    #[serde(default)]
    pub asr_repair_cutoff: Option<f64>,
    /// Legacy variant field: old variants run standard ASR with a clear note.
    #[serde(default)]
    pub asr_variant: String,
    #[serde(default = "default_adapt_alpha")]
    pub asr_adapt_alpha: f64,
    #[serde(default = "default_adapt_block")]
    pub asr_adapt_block_seconds: f64,
    #[serde(default = "default_embed_dim")]
    pub asr_embed_dim: usize,
    #[serde(default = "default_embed_tau")]
    pub asr_embed_tau: usize,
    #[serde(default = "default_n_modes")]
    pub asr_modes: usize,
    #[serde(default = "default_dbscan_topk")]
    pub asr_dbscan_top_k: usize,
    /// Muscle / motion cleaner run after ICA: "" | "none" | "bss_cca". Legacy "wica" / "icanclean" are skipped with a warning.
    #[serde(default)]
    pub muscle_method: String,
    /// BSS-CCA: number of lowest-autocorrelation sources removed (0 = use `bsscca_rho`).
    #[serde(default = "default_bsscca_n")]
    pub bsscca_n_remove: usize,
    #[serde(default)]
    pub bsscca_rho: f64,
    #[serde(default = "default_icc_threshold")]
    pub icc_threshold: f64,
    #[serde(default = "default_icc_segment")]
    pub icc_segment_seconds: f64,
    #[serde(default = "default_icc_lo")]
    pub icc_stop_low_hz: f64,
    #[serde(default = "default_icc_hi")]
    pub icc_stop_high_hz: f64,
    #[serde(default = "default_wica_levels")]
    pub wica_levels: usize,
    #[serde(default = "default_wica_mult")]
    pub wica_threshold_mult: f64,
}

# [derive(Serialize, Deserialize, Clone, Default, Debug)]
pub struct StimEpochOptions {
    /// Event onsets in seconds from the start of the recording.
    pub onsets: Vec<f64>,
    /// Event label per onset (e.g. "Stimulus/S 51"); becomes epoch_labels.
    pub labels: Vec<String>,
    /// Epoch start / end relative to the event, seconds (MNE: tmax inclusive).
    pub tmin: f64,
    pub tmax: f64,
    /// Optional per-epoch baseline correction window (seconds).
    #[serde(default)]
    pub baseline: Option<[f64; 2]>,
}

/// Epoch timing written next to the data so analyses know the time axis.
#[derive(Serialize, Deserialize, Clone, Debug, Default)]
pub struct EpochMeta {
    pub epoch_tmin: f64,
    pub epoch_tmax: f64,
    #[serde(default)]
    pub epoch_baseline: Option<[f64; 2]>,
    #[serde(default)]
    pub epoch_onsets: Vec<f64>,
    #[serde(default)]
    pub epochs_dropped: usize,
}

/// Cuts stimulus-locked epochs (MNE semantics: samples round(tmin*rate) ..=
/// round(tmax*rate) around round(onset*rate); epochs running past either end
/// are dropped). Returns the concatenated epochs, labels, samples per epoch
/// and the timing metadata.
pub fn cut_stim_epochs(
    data: &[Vec<f64>],
    rate: f64,
    stim: &StimEpochOptions,
) -> Result<(Vec<Vec<f64>>, Vec<String>, usize, EpochMeta), String> {
    if !(stim.tmax > stim.tmin) {
        return Err(format!("epoch tmax ({}) must be after tmin ({})", stim.tmax, stim.tmin));
    }
    let len = data.first().map(Vec::len).unwrap_or(0);
    let start_off = (stim.tmin * rate).round() as i64;
    let stop_off = (stim.tmax * rate).round() as i64;
    let n = (stop_off - start_off + 1) as usize;
    let times: Vec<f64> = (0..n).map(|k| (start_off + k as i64) as f64 / rate).collect();
    let base_idx: Vec<usize> = match stim.baseline {
        Some([b0, b1]) => (0..n)
            .filter(|&k| times[k] >= b0 - 1e-9 && times[k] <= b1 + 1e-9)
            .collect(),
        None => Vec::new(),
    };
    let mut out = vec![Vec::with_capacity(n * stim.onsets.len()); data.len()];
    let mut labels = Vec::new();
    let mut onsets = Vec::new();
    let mut dropped = 0usize;
    for (i, onset) in stim.onsets.iter().enumerate() {
        let ev = (onset * rate).round() as i64;
        let a = ev + start_off;
        if a < 0 || (a as usize) + n > len {
            dropped += 1;
            continue;
        }
        let a = a as usize;
        for (c, ch) in data.iter().enumerate() {
            let seg = &ch[a..a + n];
            let bm = if base_idx.is_empty() {
                0.0
            } else {
                base_idx.iter().map(|&k| seg[k]).sum::<f64>() / base_idx.len() as f64
            };
            out[c].extend(seg.iter().map(|v| v - bm));
        }
        labels.push(stim.labels.get(i).cloned().unwrap_or_else(|| format!("Event {}", i + 1)));
        onsets.push(*onset);
    }
    if labels.len() < 2 {
        return Err(format!(
            "only {} stimulus epoch(s) fit inside the recording ({} events, {} dropped at the edges)",
            labels.len(),
            stim.onsets.len(),
            dropped
        ));
    }
    let meta = EpochMeta {
        epoch_tmin: start_off as f64 / rate,
        epoch_tmax: stop_off as f64 / rate,
        epoch_baseline: stim.baseline,
        epoch_onsets: onsets,
        epochs_dropped: dropped,
    };
    Ok((out, labels, n, meta))
}

#[derive(Serialize, Deserialize, Clone, Debug, Default)]
pub struct PreprocessOutcomes {
    pub input_channels_total: usize,
    pub non_eeg_channels_removed: Vec<String>,
    pub input_eeg_channels: usize,
    pub output_channels: usize,
    pub input_sample_rate_hz: f64,
    pub output_sample_rate_hz: f64,
    pub input_samples: usize,
    pub output_samples: usize,
    pub input_duration_sec: f64,
    pub output_duration_sec: f64,
    pub duration_lost_sec: f64,
    pub signal_lost_pct: f64,
    pub epochs_dropped: usize,
    pub bad_channels_count: usize,
    pub interpolated_channels_count: usize,
    pub skipped_interpolation_count: usize,
    pub ica_blink_components_removed: usize,
    pub ica_other_components_removed: usize,
    pub ica_total_components: usize,
    #[serde(default)]
    pub asr_samples_modified: usize,
    #[serde(default)]
    pub asr_samples_total: usize,
    #[serde(default)]
    pub asr_modified_pct: f64,
    pub input_rms_uv: f64,
    pub output_rms_uv: f64,
    pub rms_change_pct: f64,
    pub input_range_min_uv: f64,
    pub input_range_max_uv: f64,
    pub input_p01_uv: f64,
    pub input_p99_uv: f64,
    pub output_range_min_uv: f64,
    pub output_range_max_uv: f64,
    pub output_p01_uv: f64,
    pub output_p99_uv: f64,
    pub signal_change_nrmse_pct: Option<f64>,
    pub signal_correlation_median: Option<f64>,
    pub steps_applied: Vec<String>,
}

#[derive(Serialize)]
pub struct PreprocessSummary {
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub cache_hits: Vec<String>,
    pub input: String,
    pub output: String,
    pub sample_rate: f64,
    pub channels: usize,
    pub samples: usize,
    pub bad_channels: Vec<String>,
    pub interpolated_channels: Vec<String>,
    #[serde(default)]
    pub skipped_interpolation_channels: Vec<String>,
    pub thresholds: Vec<f64>,
    pub warnings: Vec<String>,
    pub source_localized: bool,
    /// ICA / muscle-cleaner / ASR report (components removed, ICLabel classes, ASR samples changed ...); `null` when none ran.
    pub ica: Option<serde_json::Value>,
    pub outcomes: PreprocessOutcomes,
}

#[derive(Serialize, Deserialize)]
pub struct PortableRecording {
    pub format: String,
    pub sample_rate: f64,
    pub labels: Vec<String>,
    pub channels: Vec<Vec<f32>>,
    #[serde(default)]
    pub source_epoch_samples: Option<usize>,
    #[serde(default)]
    pub epoch_labels: Option<Vec<String>>,
    #[serde(flatten)]
    pub epoch_meta: Option<EpochMeta>,
}


pub fn run(
    rec: &mut Recording,
    input: &str,
    output: &str,
    options: &PreprocessOptions,
) -> Result<PreprocessSummary, String> {
    if !["fir","iir"].contains(&options.filter_type.as_str()) { return Err("Filter type must be fir or iir".into()); }
    if options.iir_order < 2 || options.iir_order > 12 || options.iir_order % 2 != 0 { return Err("IIR order must be even, from 2 to 12".into()); }
    if !options.source_snr.is_finite() || options.source_snr<=0.0 { return Err("Source SNR must be positive".into()); }
    if !options.notch_width_hz.is_finite() || options.notch_width_hz<=0.0 || !options.notch_transition_hz.is_finite() || options.notch_transition_hz<=0.0 { return Err("Notch widths must be positive".into()); }
    if !options.bad_variance_ratio.is_finite() || options.bad_variance_ratio<2.0 || options.spline_stiffness<2 || options.spline_stiffness>8 || !options.spline_regularization.is_finite() || options.spline_regularization<=0.0 {return Err("Invalid bad-channel or interpolation parameters".into());}
    if options.interpolate_min_neighbors < 1 || !options.interpolate_max_angle_deg.is_finite() || options.interpolate_max_angle_deg <= 0.0 || options.interpolate_max_angle_deg > 180.0 || !options.interpolate_max_gap_deg.is_finite() || options.interpolate_max_gap_deg <= 0.0 || options.interpolate_max_gap_deg > 360.0 {
        return Err("Invalid interpolation surround-support parameters".into());
    }
    if !["", "none", "runica", "picard"].contains(&options.ica_method.as_str()) { return Err("ICA method must be none, runica or picard".into()); }
    if !["", "off", "none", "correct", "reject"].contains(&options.asr_mode.as_str()) { return Err("ASR mode must be off, correct or reject".into()); }
    if !["", "none", "bss_cca", "icanclean", "wica"].contains(&options.muscle_method.as_str()) { return Err("Muscle method must be none or bss_cca".into()); }
    if options.muscle_method == "bss_cca" && options.bsscca_n_remove == 0 && !(options.bsscca_rho > 0.0 && options.bsscca_rho < 1.0) { return Err("BSS-CCA needs a number of sources to remove or a correlation threshold in (0,1)".into()); }
    if !(options.ica_blink_threshold <= 1.0 && options.ica_blink_threshold_floor > 0.0 && options.ica_other_threshold <= 1.0 && options.ica_other_threshold_floor > 0.0) { return Err("ICLabel thresholds must be in (0, 1]".into()); }
    let ica_on = matches!(options.ica_method.as_str(), "runica" | "picard");
    let asr_on = matches!(options.asr_mode.as_str(), "correct" | "reject");
    let ica_fit_enabled = options.ica_fit_asr.unwrap_or(true);
    let mut warnings = Vec::new();
    let effective_asr_cutoff = if let Some(v) = options.asr_repair_cutoff {
        v
    } else if let Some(old) = options.asr_cutoff {
        let halved = old * 0.5;
        if asr_on {
            warnings.push(format!(
                "Legacy asr_cutoff ({old}) halved to {halved} for the new ASR cutoff scale."
            ));
        }
        halved
    } else {
        10.0
    };
    let effective_ica_fit_cutoff = if let Some(v) = options.ica_fit_repair_cutoff {
        v
    } else if let Some(old) = options.ica_fit_asr_cutoff {
        let halved = old * 0.5;
        if ica_on && ica_fit_enabled {
            warnings.push(format!(
                "Legacy ica_fit_asr_cutoff ({old}) halved to {halved} for the new ASR cutoff scale."
            ));
        }
        halved
    } else {
        7.5
    };
    if !effective_asr_cutoff.is_finite() || effective_asr_cutoff < 0.5 || effective_asr_cutoff > 200.0 {
        return Err("ASR cutoff must be between 0.5 and 200".into());
    }
    if !effective_ica_fit_cutoff.is_finite() || effective_ica_fit_cutoff < 0.5 || effective_ica_fit_cutoff > 200.0 {
        return Err("ICA fit ASR cutoff must be between 0.5 and 200".into());
    }
    if options.asr_mode == "reject" && options.stim_epochs.as_ref().is_some_and(|s| !s.onsets.is_empty()) {
        return Err("ASR reject removes time samples and cannot precede event-locked epoching; use ASR correct to preserve event timing".into());
    }
    if asr_on {
        let v = options.asr_variant.trim();
        if !v.is_empty() && !v.eq_ignore_ascii_case("standard") {
            warnings.push(format!(
                "ASR variant '{v}' is not included in this release; running standard ASR instead."
            ));
        }
    }
    let mut removed_requested = Vec::new();
    if options.gedai { removed_requested.push("GEDAI"); }
    if options.muscle_method == "wica" { removed_requested.push("wICA"); }
    if options.muscle_method == "icanclean" { removed_requested.push("iCanClean"); }
    if !removed_requested.is_empty() {
        warnings.push(format!(
            "Skipped removed method(s) (no longer included for licence reasons): {}.",
            removed_requested.join(", ")
        ));
    }
    let mut ica_report: Option<serde_json::Value> = None;
    let input_channels_total = rec.labels.len();
    let input_sample_rate_hz = rec.rate;
    let input_samples = rec.channels.first().map(Vec::len).unwrap_or(0);
    let input_duration_sec = if input_sample_rate_hz > 0.0 {
        input_samples as f64 / input_sample_rate_hz
    } else {
        0.0
    };
    let (non_eeg_channels_removed, renamed_map) = normalize_channel_set(rec, &options.non_eeg_channels);
    let input_eeg_channels = rec.labels.len();
    let mapped_manual_bad: Vec<String> = options
        .manual_bad_channels
        .iter()
        .map(|ch| {
            renamed_map
                .iter()
                .find(|(old, _)| old.eq_ignore_ascii_case(ch.trim()))
                .map(|(_, new_label)| new_label.clone())
                .unwrap_or_else(|| ch.clone())
        })
        .collect();
    let mapped_reference_channels: Vec<String> = options
        .reference_channels
        .iter()
        .map(|ch| {
            renamed_map
                .iter()
                .find(|(old, _)| old.eq_ignore_ascii_case(ch.trim()))
                .map(|(_, new_label)| new_label.clone())
                .unwrap_or_else(|| ch.clone())
        })
        .collect();

    eprintln!("PROGRESS 10 Converting channels to f64...");
    // Convert to f64 for all processing in parallel
    let mut f64_channels: Vec<Vec<f64>> = rec
        .channels
        .par_iter()
        .map(|ch| ch.iter().map(|v| *v as f64).collect())
        .collect();
    let (input_rms_uv, input_range_min_uv, input_range_max_uv, input_p01_uv, input_p99_uv) =
        compute_signal_stats(&f64_channels);

    let mut cache = super::preprocessing_cache::PrefixCache::new(options.preview_cache_dir.as_deref(), &rec.labels, &options.non_eeg_channels);
    let option_json = serde_json::to_value(options).map_err(err)?;
    let params = |keys: &[&str]| -> serde_json::Value {
        serde_json::Value::Object(keys.iter().map(|&k| (k.to_string(), option_json[k].clone())).collect())
    };
    if options.downsample && (options.downsample_freq - rec.rate).abs() > 0.5 && options.downsample_freq > 0.0 {
        cache.apply("resample", params(&["downsample_freq"]), &mut f64_channels, rec, &mut warnings, |f64_channels, rec, _| {
    if options.downsample && (options.downsample_freq - rec.rate).abs() > 0.5 && options.downsample_freq > 0.0 {
        eprintln!(
            "PROGRESS 30 Downsampling from {} Hz to {} Hz...",
            rec.rate, options.downsample_freq
        );
        // Represent the rates in millihertz before forming the rational ratio.
        // Multiplying by target/source and rounding each side independently
        // changes the ratio (256 -> 250 became 244/250), causing event drift.
        let scale = 1000.0;
        let up = (options.downsample_freq * scale).round().max(1.0) as usize;
        let down = (rec.rate * scale).round().max(1.0) as usize;
        let output_rate = rec.rate * up as f64 / down as f64;
        let pts_per_epoch = rec.source_epoch_samples;
        f64_channels.par_iter_mut().for_each(|ch| {
            if let Some(pts) = pts_per_epoch {
                if pts > 0 && ch.len() >= pts {
                    let mut resampled = Vec::with_capacity(
                        (ch.len() as f64 * (options.downsample_freq / rec.rate)) as usize + 100,
                    );
                    for chunk in ch.chunks(pts) {
                        resampled.extend(resample_poly(chunk, up, down));
                    }
                    *ch = resampled;
                    return;
                }
            }
            *ch = resample_poly(ch, up, down);
        });
        if let Some(pts) = rec.source_epoch_samples {
            rec.source_epoch_samples =
                Some((pts * up).div_ceil(down));
        }
        // Label the samples with their actual generated rate, including when
        // an unusual requested rate is rounded to millihertz precision.
        rec.rate = output_rate;
    }
            Ok(serde_json::Value::Null)
        })?;
    }
    let pre_clean_channels = f64_channels.clone();
    if options.filter {
        cache.apply("filter", params(&["low_hz","high_hz","notch_hz","filter_type","iir_order","fir_taps","notch_width_hz","notch_transition_hz"]), &mut f64_channels, rec, &mut warnings, |f64_channels, rec, _| {
    if options.filter {
        eprintln!("PROGRESS 40 Applying {} bandpass / FIR notch filters...",options.filter_type);
        let rate = rec.rate;
        let low = options.low_hz;
        let high = options.high_hz;
        let notch = options.notch_hz;
        let pts_per_epoch = rec.source_epoch_samples;
        f64_channels.par_iter_mut().for_each(|ch| {
            if let Some(pts) = pts_per_epoch {
                if pts > 0 && ch.len() >= pts {
                    for chunk in ch.chunks_mut(pts) {
                        apply_bandpass(chunk, rate, low, high, options);
                        if notch > 0.0 {
                            fir_notch_custom(chunk, rate, notch, options.notch_width_hz, options.notch_transition_hz);
                        }
                    }
                    return;
                }
            }
            apply_bandpass(ch, rate, low, high, options);
            if notch > 0.0 {
                fir_notch_custom(ch, rate, notch, options.notch_width_hz, options.notch_transition_hz);
            }
        });
    }
            Ok(serde_json::Value::Null)
        })?;
    }

    let mut bad_channels = if options.badchannel {
        detect_bad_channels_f64(&f64_channels, &rec.labels, rec.rate, options.bad_variance_ratio)
    } else {
        Vec::new()
    };
    for manual in &mapped_manual_bad {
        let trimmed = manual.trim();
        if !trimmed.is_empty() && !bad_channels.iter().any(|b| b.eq_ignore_ascii_case(trimmed)) {
            bad_channels.push(trimmed.to_string());
        }
    }
    if options.badchannel || !options.manual_bad_channels.is_empty() {
        cache.add("badchannels", params(&["badchannel", "bad_variance_ratio", "manual_bad_channels"]));
    }
    let is_multi_epoch = rec
        .source_epoch_samples
        .is_some_and(|ep| ep > 0 && ep < f64_channels.first().map_or(0, Vec::len));
    let effective_epoch_samples = if is_multi_epoch {
        rec.source_epoch_samples
    } else {
        None
    };
    let muscle_on = options.muscle_method == "bss_cca";
    if cache.enabled() {
        let mut merged = serde_json::json!({});
        // Keep scientific order: ICA -> muscle (BSS-CCA) -> standalone ASR.
        for (name, enabled, keys) in [
            ("ica", ica_on, vec!["ica_method","ica_blink","ica_other","ica_eye_channel","ica_blink_epochs","ica_blink_threshold","ica_blink_threshold_floor","ica_remove_ecg","ica_artefacts","ica_other_threshold","ica_other_threshold_floor","ica_fit_asr","ica_fit_repair_cutoff","ica_fit_asr_cutoff","ica_seed","filter","low_hz","fir_taps"]),
            ("muscle", muscle_on, vec!["muscle_method","bsscca_n_remove","bsscca_rho","ica_seed","filter","low_hz","fir_taps"]),
            ("asr", asr_on, vec!["asr_mode","asr_repair_cutoff","asr_cutoff","ica_seed","filter","low_hz","fir_taps"]),
        ] {
            if !enabled { continue; }
            let report = cache.apply(name, params(&keys), &mut f64_channels, rec, &mut warnings, |data, rec, warnings| {
                let mut stage_options = options.clone();
                if name != "ica" { stage_options.ica_method = "none".into(); }
                if name != "muscle" { stage_options.muscle_method = "none".into(); }
                if name != "asr" { stage_options.asr_mode = "off".into(); }
                if is_multi_epoch && name == "muscle" {
                    warnings.push("Standalone muscle cleaning skipped for epoched input; ICA keeps trial boundaries".into());
                    return Ok(serde_json::json!({}));
                }
                if is_multi_epoch && name == "asr" && stage_options.asr_mode == "reject" {
                    warnings.push("ASR reject skipped for epoched input; use ASR correct to repair bursts within each trial without changing trial length".into());
                    return Ok(serde_json::json!({}));
                }
                match run_ica_muscle_asr(data, rec.rate, &rec.labels, &bad_channels, &stage_options, effective_asr_cutoff, effective_ica_fit_cutoff, effective_epoch_samples, warnings) {
                    Ok((report, keep_mask)) => {
                        if let Some(mask) = keep_mask {
                            for ch in data.iter_mut() {
                                let kept: Vec<f64> = ch.iter().zip(mask.iter()).filter(|(_, &k)| k).map(|(v, _)| *v).collect();
                                *ch = kept;
                            }
                        }
                        Ok(report)
                    }
                    Err(e) => {
                        warnings.push(if name == "asr" {
                            format!("ASR skipped: {e}")
                        } else {
                            format!("ICA/muscle cleaning skipped: {e}")
                        });
                        Ok(serde_json::json!({}))
                    }
                }
            })?;
            if let Some(obj) = report.as_object() { for (k,v) in obj { merged[k] = v.clone(); } }
        }
        if ica_on || muscle_on || asr_on { ica_report = Some(merged); }
    } else if ica_on || muscle_on || asr_on {
        let mut trial_options = options.clone();
        if is_multi_epoch {
            trial_options.muscle_method = "none".into();
            if muscle_on {
                warnings.push("Standalone muscle cleaning skipped for epoched input; ICA keeps trial boundaries".into());
            }
            if asr_on && trial_options.asr_mode == "reject" {
                trial_options.asr_mode = "off".into();
                warnings.push("ASR reject skipped for epoched input; use ASR correct to repair bursts within each trial without changing trial length".into());
            }
        }
        match run_ica_muscle_asr(&mut f64_channels, rec.rate, &rec.labels, &bad_channels, &trial_options, effective_asr_cutoff, effective_ica_fit_cutoff, effective_epoch_samples, &mut warnings) {
            Ok((report, keep_mask)) => {
                if let Some(mask) = keep_mask {
                    for ch in f64_channels.iter_mut() {
                        let kept: Vec<f64> = ch.iter().zip(mask.iter()).filter(|(_, &k)| k).map(|(v, _)| *v).collect();
                        *ch = kept;
                    }
                }
                ica_report = Some(report);
            }
            Err(e) => warnings.push(format!("ICA/muscle/ASR skipped: {e}")),
        }
    }
    let mut epoch_meta: Option<EpochMeta> = None;
    if let Some(stim) = options.stim_epochs.as_ref().filter(|s| !s.onsets.is_empty()) {
        if is_multi_epoch {
            warnings.push("input is already epoched; stimulus epoching skipped".into());
        } else {
            let (epochs, labels, n, meta) = cut_stim_epochs(&f64_channels, rec.rate, stim)?;
            eprintln!(
                "PROGRESS 53 Cut {} stimulus-locked epochs ({} samples, {:.3}..{:.3} s){}",
                labels.len(),
                n,
                meta.epoch_tmin,
                meta.epoch_tmax,
                if meta.epochs_dropped > 0 {
                    format!(", {} dropped at the recording edges", meta.epochs_dropped)
                } else {
                    String::new()
                }
            );
            if meta.epochs_dropped > 0 {
                warnings.push(format!(
                    "{} event(s) too close to the recording edges were dropped",
                    meta.epochs_dropped
                ));
            }
            f64_channels = epochs;
            rec.source_epoch_samples = Some(n);
            rec.epoch_labels = Some(labels);
            epoch_meta = Some(meta);
        }
    }

    // Already-epoched data (stimulus epochs, -epo.fif, epoched .set) keeps its
    // own epochs: re-chunking would break the trial alignment and labels.
    if epoch_meta.is_none()
        && !is_multi_epoch
        && (options.epoch_before_gedai || options.epoch_length_seconds.is_some())
    {
        let sec = options
            .epoch_length_seconds
            .unwrap_or(options.gedai_epoch_seconds);
        if sec > 0.0 {
            let pts = (rec.rate * sec).round() as usize;
            if pts > 0 && f64_channels.first().map(|c| c.len()).unwrap_or(0) >= pts {
                let total_pts = f64_channels[0].len();
                let valid_pts = (total_pts / pts) * pts;
                for ch in &mut f64_channels {
                    ch.truncate(valid_pts);
                }
                rec.source_epoch_samples = Some(pts);
                eprintln!("PROGRESS 54 Epoched continuous recording into {} epochs of {} samples for output", valid_pts / pts, pts);
            }
        }
    }
    let thresholds = Vec::new();
    let mut interpolated_channels = Vec::new();
    let mut skipped_interpolation_channels = Vec::new();
    if options.interpolate && !bad_channels.is_empty() {
        let repaired = cache.apply("interpolate", serde_json::json!({
            "settings": params(&[
                "spline_stiffness",
                "spline_regularization",
                "interpolate_require_surround",
                "interpolate_min_neighbors",
                "interpolate_max_angle_deg",
                "interpolate_max_gap_deg"
            ]),
            "bad_channels": &bad_channels,
            "implementation": "interpolation-surround-v3"
        }), &mut f64_channels, rec, &mut warnings, |data, rec, w| {
            let (repaired, skipped, notes) = interpolate_bad_channels_configured(
                data,
                &rec.labels,
                &bad_channels,
                options.spline_stiffness,
                options.spline_regularization,
                options.interpolate_require_surround,
                options.interpolate_min_neighbors,
                options.interpolate_max_angle_deg,
                options.interpolate_max_gap_deg,
            );
            w.extend(notes);
            Ok(serde_json::json!({"repaired": repaired, "skipped": skipped}))
        })?;
        interpolated_channels = serde_json::from_value(repaired["repaired"].clone()).unwrap_or_default();
        skipped_interpolation_channels = serde_json::from_value(repaired["skipped"].clone()).unwrap_or_default();
    }
    if !options.reference_mode.is_empty() && options.reference_mode != "none" {
        cache.apply("reference", params(&["reference_mode","reference_channels"]), &mut f64_channels, rec, &mut warnings, |data, rec, _| {
            apply_output_reference(data, &rec.labels, &options.reference_mode, &mapped_reference_channels)?;
            Ok(serde_json::Value::Null)
        })?;
    }
    let (signal_change_nrmse_pct, signal_correlation_median) =
        if options.stim_epochs.as_ref().is_none_or(|s| s.onsets.is_empty())
        {
            compute_signal_change(&pre_clean_channels, &f64_channels)
        } else {
            (None, None)
        };
    let mut source_localized = false;
    if options.source_localization {
        eprintln!("PROGRESS 85 Converting to source space (selected inverse and atlas)...");
        match crate::eeg::source_loc::convert_with_model(&f64_channels, &rec.labels, options.source_snr, if options.source_method.is_empty(){"mne"}else{&options.source_method}, &options.source_model_path) {
            Ok((roi_data, roi_labels)) => {
                if options.source_regions.is_empty() {
                    f64_channels = roi_data;
                    rec.labels = roi_labels;
                } else {
                    let indices: Vec<usize> = options.source_regions.iter().map(|name| roi_labels.iter().position(|label| label.eq_ignore_ascii_case(name)).ok_or_else(|| format!("Unknown source region: {name}"))).collect::<Result<_,_>>()?;
                    f64_channels = indices.iter().map(|i| roi_data[*i].clone()).collect();
                    rec.labels = indices.iter().map(|i| roi_labels[*i].clone()).collect();
                }
                source_localized = true;
            }
            Err(e) => return Err(format!("Source localization failed: {e}")),
        }
    }

    let (output_rms_uv, output_range_min_uv, output_range_max_uv, output_p01_uv, output_p99_uv) =
        compute_signal_stats(&f64_channels);
    let output_samples = f64_channels.first().map(Vec::len).unwrap_or(0);
    let output_duration_sec = if rec.rate > 0.0 {
        output_samples as f64 / rec.rate
    } else {
        0.0
    };
    let duration_lost_sec = (input_duration_sec - output_duration_sec).max(0.0);
    let signal_lost_pct = if input_duration_sec > 1e-9 && options.stim_epochs.as_ref().is_none_or(|s| s.onsets.is_empty()) {
        (duration_lost_sec / input_duration_sec * 100.0).clamp(0.0, 100.0)
    } else {
        0.0
    };
    let rms_change_pct = if input_rms_uv > 1e-12 {
        (output_rms_uv - input_rms_uv) / input_rms_uv * 100.0
    } else {
        0.0
    };
    let ica_blink_components_removed = ica_report
        .as_ref()
        .and_then(|r| r.get("ica"))
        .and_then(|i| i.get("blink_stage"))
        .and_then(|s| s.get("removed"))
        .and_then(|v| v.as_array())
        .map(Vec::len)
        .unwrap_or(0);
    let ica_other_components_removed = ica_report
        .as_ref()
        .and_then(|r| r.get("ica"))
        .and_then(|i| i.get("other_stage"))
        .and_then(|s| s.get("removed"))
        .and_then(|v| v.as_array())
        .map(Vec::len)
        .unwrap_or(0);
    let ica_total_components = ica_report
        .as_ref()
        .and_then(|r| r.get("ica"))
        .and_then(|i| {
            i.get("other_stage")
                .and_then(|s| s.get("components"))
                .and_then(|v| v.as_u64())
                .or_else(|| {
                    i.get("blink_stage")
                        .and_then(|s| s.get("components"))
                        .and_then(|v| v.as_u64())
                })
        })
        .unwrap_or(0) as usize;
    let asr_samples_modified = ica_report
        .as_ref()
        .and_then(|r| r.get("asr"))
        .and_then(|a| a.get("samples_changed"))
        .and_then(|v| v.as_u64())
        .unwrap_or(0) as usize;
    let asr_samples_total = ica_report
        .as_ref()
        .and_then(|r| r.get("asr"))
        .and_then(|a| a.get("samples_total"))
        .and_then(|v| v.as_u64())
        .unwrap_or(0) as usize;
    let asr_modified_pct = if asr_samples_total > 0 {
        (asr_samples_modified as f64 / asr_samples_total as f64) * 100.0
    } else {
        0.0
    };
    let epochs_dropped = epoch_meta.as_ref().map(|m| m.epochs_dropped).unwrap_or(0);
    let mut steps_applied = Vec::new();
    if options.downsample && (options.downsample_freq - input_sample_rate_hz).abs() > 0.5 {
        steps_applied.push(format!("Resample ({} Hz)", options.downsample_freq));
    }
    if options.filter {
        steps_applied.push(format!(
            "Filter ({}-{} Hz, notch {} Hz)",
            options.low_hz, options.high_hz, options.notch_hz
        ));
    }
    if options.badchannel || !options.manual_bad_channels.is_empty() {
        steps_applied.push("Bad channel detection".into());
    }
    if ica_on {
        steps_applied.push(format!("ICA ({})", options.ica_method));
    }
    if muscle_on {
        steps_applied.push(format!("Muscle ({})", options.muscle_method));
    }
    if asr_on && ica_report.as_ref().and_then(|r| r.get("asr")).is_some() {
        steps_applied.push(format!("ASR ({}, cutoff {})", options.asr_mode, effective_asr_cutoff));
    }
    if options.interpolate && !interpolated_channels.is_empty() {
        steps_applied.push("Spline interpolation".into());
    }
    if !options.reference_mode.is_empty() && options.reference_mode != "none" {
        steps_applied.push(format!("Ref ({})", options.reference_mode));
    }
    if source_localized {
        steps_applied.push(format!(
            "Source ({})",
            if options.source_method.is_empty() { "mne" } else { &options.source_method }
        ));
    }
    let outcomes = PreprocessOutcomes {
        input_channels_total,
        non_eeg_channels_removed,
        input_eeg_channels,
        output_channels: f64_channels.len(),
        input_sample_rate_hz,
        output_sample_rate_hz: rec.rate,
        input_samples,
        output_samples,
        input_duration_sec,
        output_duration_sec,
        duration_lost_sec,
        signal_lost_pct,
        epochs_dropped,
        bad_channels_count: bad_channels.len(),
        interpolated_channels_count: interpolated_channels.len(),
        skipped_interpolation_count: skipped_interpolation_channels.len(),
        ica_blink_components_removed,
        ica_other_components_removed,
        ica_total_components,
        asr_samples_modified,
        asr_samples_total,
        asr_modified_pct,
        input_rms_uv,
        output_rms_uv,
        rms_change_pct,
        input_range_min_uv,
        input_range_max_uv,
        input_p01_uv,
        input_p99_uv,
        output_range_min_uv,
        output_range_max_uv,
        output_p01_uv,
        output_p99_uv,
        signal_change_nrmse_pct,
        signal_correlation_median,
        steps_applied,
    };

    // Copy back to f32 in parallel
    eprintln!("PROGRESS 88 Copying back to f32...");
    rec.channels = f64_channels
        .par_iter()
        .map(|ch| ch.iter().map(|v| *v as f32).collect())
        .collect();

    eprintln!("PROGRESS 90 Writing buffered recording transfer to {}...", output);
    save_portable_with(output, rec, epoch_meta)?;
    Ok(PreprocessSummary {
        cache_hits: cache.hits,
        input: input.into(),
        output: output.into(),
        sample_rate: rec.rate,
        channels: rec.channels.len(),
        samples: rec.channels.first().map(Vec::len).unwrap_or(0),
        bad_channels,
        interpolated_channels,
        skipped_interpolation_channels,
        thresholds,
        warnings,
        source_localized,
        ica: ica_report,
        outcomes,
    })
}

fn compute_signal_stats(channels: &[Vec<f64>]) -> (f64, f64, f64, f64, f64) {
    if channels.is_empty() {
        return (0.0, 0.0, 0.0, 0.0, 0.0);
    }
    let mut rms_list = Vec::with_capacity(channels.len());
    let mut min_v = f64::INFINITY;
    let mut max_v = f64::NEG_INFINITY;
    let total_pts: usize = channels.iter().map(Vec::len).sum();
    let stride = (total_pts / 200_000).max(1);
    let mut sample_pool = Vec::with_capacity((total_pts / stride).min(200_000) + 1);

    for ch in channels {
        let mut sq_sum = 0.0_f64;
        let mut count = 0usize;
        for (i, &v) in ch.iter().enumerate() {
            if !v.is_finite() {
                continue;
            }
            sq_sum += v * v;
            count += 1;
            if v < min_v {
                min_v = v;
            }
            if v > max_v {
                max_v = v;
            }
            if i % stride == 0 {
                sample_pool.push(v);
            }
        }
        if count > 0 {
            rms_list.push((sq_sum / count as f64).sqrt());
        }
    }
    if rms_list.is_empty() || sample_pool.is_empty() {
        return (0.0, 0.0, 0.0, 0.0, 0.0);
    }
    let rms_med = median(rms_list);
    sample_pool.sort_by(|a, b| a.total_cmp(b));
    let n = sample_pool.len();
    let p01 = sample_pool[(n / 100).min(n - 1)];
    let p99 = sample_pool[((n * 99) / 100).min(n - 1)];
    (rms_med, min_v, max_v, p01, p99)
}

fn compute_signal_change(before: &[Vec<f64>], after: &[Vec<f64>]) -> (Option<f64>, Option<f64>) {
    if before.is_empty() || before.len() != after.len() {
        return (None, None);
    }
    let mut nrmse_vals = Vec::with_capacity(before.len());
    let mut corr_vals = Vec::with_capacity(before.len());
    for (b, a) in before.iter().zip(after.iter()) {
        let n = b.len().min(a.len());
        if n < 8 {
            continue;
        }
        let b_sl = &b[..n];
        let a_sl = &a[..n];
        let mb = b_sl.iter().sum::<f64>() / n as f64;
        let ma = a_sl.iter().sum::<f64>() / n as f64;
        let (mut diff_sq, mut ref_sq, mut sab, mut saa, mut sbb) = (0.0, 0.0, 0.0, 0.0, 0.0);
        for k in 0..n {
            if !b_sl[k].is_finite() || !a_sl[k].is_finite() {
                continue;
            }
            let d = a_sl[k] - b_sl[k];
            diff_sq += d * d;
            ref_sq += b_sl[k] * b_sl[k];
            let db = b_sl[k] - mb;
            let da = a_sl[k] - ma;
            sab += db * da;
            sbb += db * db;
            saa += da * da;
        }
        if ref_sq > 1e-12 {
            nrmse_vals.push((diff_sq / ref_sq).sqrt() * 100.0);
        }
        let denom = (saa * sbb).sqrt();
        if denom > 1e-12 {
            corr_vals.push((sab / denom).clamp(-1.0, 1.0));
        }
    }
    let nrmse = if nrmse_vals.is_empty() {
        None
    } else {
        Some(median(nrmse_vals))
    };
    let corr = if corr_vals.is_empty() {
        None
    } else {
        Some(median(corr_vals))
    };
    (nrmse, corr)
}

#[cfg(windows)]
pub fn long_path(path: &Path) -> std::path::PathBuf {
    let s = path.to_string_lossy();
    if s.starts_with(r"\\?\") {
        return path.to_path_buf();
    }
    let abs = if path.is_absolute() {
        path.to_path_buf()
    } else {
        std::env::current_dir()
            .map(|d| d.join(path))
            .unwrap_or_else(|_| path.to_path_buf())
    };
    let abs_str = abs.to_string_lossy().replace('/', "\\");
    if abs_str.len() >= 240 && !abs_str.starts_with(r"\\?\") {
        if let Some(unc) = abs_str.strip_prefix(r"\\") {
            return std::path::PathBuf::from(format!(r"\\?\UNC\{unc}"));
        }
        return std::path::PathBuf::from(format!(r"\\?\{abs_str}"));
    }
    abs
}

#[cfg(not(windows))]
pub fn long_path(path: &Path) -> std::path::PathBuf {
    path.to_path_buf()
}

pub fn load_portable(path: &Path) -> Result<Recording, String> {
    let resolved = long_path(path);
    let parsed: PortableRecording =
        serde_json::from_slice(&fs::read(&resolved).map_err(err)?).map_err(err)?;
    if parsed.format != "ccseeg-v1" {
        return Err("unsupported portable EEG file".into());
    }
    Ok(Recording {
        rate: parsed.sample_rate,
        labels: parsed.labels,
        channels: parsed.channels,
        source_epoch_samples: parsed.source_epoch_samples,
        epoch_labels: parsed.epoch_labels,
    })
}

#[cfg(test)]
fn save_portable(path: &str, rec: &Recording) -> Result<(), String> {
    save_portable_with(path, rec, None)
}

fn save_portable_with(path: &str, rec: &Recording, epoch_meta: Option<EpochMeta>) -> Result<(), String> {
    #[derive(Serialize)]
    struct PortableRef<'a> {
        format: &'static str,
        sample_rate: f64,
        labels: &'a [String],
        channels: &'a [Vec<f32>],
        source_epoch_samples: Option<usize>,
        epoch_labels: &'a Option<Vec<String>>,
        #[serde(flatten)]
        epoch_meta: Option<EpochMeta>,
    }
    let portable = PortableRef {
        epoch_meta, format: "ccseeg-v1", sample_rate: rec.rate,
        labels: &rec.labels, channels: &rec.channels,
        source_epoch_samples: rec.source_epoch_samples, epoch_labels: &rec.epoch_labels,
    };
    let resolved = long_path(Path::new(path));
    let file = fs::File::create(&resolved).map_err(err)?;
    let mut writer = std::io::BufWriter::with_capacity(1024 * 1024, file);
    serde_json::to_writer(&mut writer, &portable).map_err(err)?;
    writer.write_all(b"\n").map_err(err)?;
    writer.flush().map_err(err)
}

fn strip_channel_affixes_upper(label: &str) -> String {
    let mut s = label.trim().to_ascii_uppercase();
    if let Some(rest) = s.strip_prefix("EEG ") {
        s = rest.trim_start().to_string();
    }
    for suffix in ["-REF", "_REF", "-LE", "_LE", "-RE", "_RE", "-AVG", "_AVG", "-CAR", "_CAR"] {
        if let Some(prefix) = s.strip_suffix(suffix) {
            s = prefix.trim_end().to_string();
            break;
        }
    }
    s
}

fn canonicalize_mastoid_labels(labels: &mut [String]) -> Vec<(String, String)> {
    let has_tp9 = labels
        .iter()
        .any(|l| strip_channel_affixes_upper(l) == "TP9");
    let has_tp10 = labels
        .iter()
        .any(|l| strip_channel_affixes_upper(l) == "TP10");
    let mut renamed = Vec::new();
    for label in labels.iter_mut() {
        let base = strip_channel_affixes_upper(label);
        if base == "M1" && !has_tp9 {
            let old = label.clone();
            *label = "TP9".to_string();
            renamed.push((old, "TP9".to_string()));
        } else if base == "M2" && !has_tp10 {
            let old = label.clone();
            *label = "TP10".to_string();
            renamed.push((old, "TP10".to_string()));
        }
    }
    renamed
}

fn normalize_channel_set(rec: &mut Recording, non_eeg: &[String]) -> (Vec<String>, Vec<(String, String)>) {
    let keep: Vec<usize> = if non_eeg.is_empty() {
        rec.labels
            .iter()
            .enumerate()
            .filter(|(_, label)| is_eeg_label(label))
            .map(|(i, _)| i)
            .collect()
    } else {
        let drop: std::collections::HashSet<String> =
            non_eeg.iter().map(|l| l.trim().to_uppercase()).collect();
        rec.labels
            .iter()
            .enumerate()
            .filter(|(_, label)| !drop.contains(&label.trim().to_uppercase()))
            .map(|(i, _)| i)
            .collect()
    };
    let mut removed = Vec::new();
    if !keep.is_empty() && keep.len() < rec.labels.len() {
        let keep_set: std::collections::HashSet<usize> = keep.iter().copied().collect();
        for (idx, label) in rec.labels.iter().enumerate() {
            if !keep_set.contains(&idx) {
                removed.push(label.clone());
            }
        }
        rec.labels = keep.iter().map(|i| rec.labels[*i].clone()).collect();
        rec.channels = keep.iter().map(|i| rec.channels[*i].clone()).collect();
    }
    let renamed = canonicalize_mastoid_labels(&mut rec.labels);
    (removed, renamed)
}

fn is_eeg_label(label: &str) -> bool {
    let upper = label.to_uppercase();
    ![
        "GSR", "ECG", "EOG", "EMG", "RESP", "X_DIR", "Y_DIR", "Z_DIR", "STATUS", "MARK",
    ]
    .iter()
    .any(|bad| upper.contains(bad))
}

#[allow(dead_code)]
fn resample_polyphase(rec: &mut Recording, target: f64) -> Result<(), String> {
    if target <= 0.0 {
        return Err("target sample rate must be positive".into());
    }
    let scale = 1000usize;
    let up = (target * scale as f64).round().max(1.0) as usize;
    let down = (rec.rate * scale as f64).round().max(1.0) as usize;
    for ch in &mut rec.channels {
        let old: Vec<f64> = ch.iter().map(|value| *value as f64).collect();
        *ch = resample_poly(&old, up, down)
            .into_iter()
            .map(|value| value as f32)
            .collect();
    }
    rec.rate = target;
    Ok(())
}

fn apply_bandpass(x:&mut [f64],rate:f64,low:f64,high:f64,options:&PreprocessOptions) {
    if options.filter_type=="fir" { fir_bandpass_custom(x,rate,low,high,options.fir_taps); return; }
    for highpass in [true,false] {
      let cutoff=if highpass {low}else{high};
      if cutoff<=0.0 || cutoff>=rate/2.0 {continue;}
      for section in 0..options.iir_order/2 {
        let q=1.0/(2.0*((2*section+1) as f64*PI/(2*options.iir_order) as f64).cos());
        let omega=2.0*PI*cutoff/rate; let cosine=omega.cos(); let alpha=omega.sin()/(2.0*q); let a0=1.0+alpha;
        let b0=if highpass {(1.0+cosine)/2.0}else{(1.0-cosine)/2.0};
        let b1=if highpass {-(1.0+cosine)}else{1.0-cosine};
        biquad_zero_phase(x,[b0/a0,b1/a0,b0/a0],[-2.0*cosine/a0,(1.0-alpha)/a0]);
      }
    }
}
fn biquad_zero_phase(x:&mut [f64],b:[f64;3],a:[f64;2]) {
    if x.len()<3 {return;}
    let pad=12.min(x.len()-1);
    let mut values=Vec::with_capacity(x.len()+2*pad);
    for i in (1..=pad).rev(){values.push(2.0*x[0]-x[i]);}
    values.extend_from_slice(x);
    for i in 1..=pad {values.push(2.0*x[x.len()-1]-x[x.len()-1-i]);}
    for _ in 0..2 {
      let initial=values[0]; let gain=(b[0]+b[1]+b[2])/(1.0+a[0]+a[1]);
      let mut z1=(gain-b[0])*initial; let mut z2=(b[2]-a[1]*gain)*initial;
      for v in &mut values {let input=*v; let output=b[0]*input+z1; z1=b[1]*input-a[0]*output+z2; z2=b[2]*input-a[1]*output; *v=output;}
      values.reverse();
    }
    x.copy_from_slice(&values[pad..pad+x.len()]);
}

/// Smallest transition band (Hz) the automatic FIR length will resolve.
pub const MIN_FIR_TRANSITION_HZ: f64 = 0.5;

fn fir_bandpass_custom(x: &mut [f64], rate: f64, low: f64, high: f64, taps: usize) {
    if x.is_empty() {
        return;
    }
    let high = high.min(rate / 2.0);

    // MNE calculates transition bands and sets the -6dB cutoff to the middle
    let l_trans = low.max(0.5).min(low); // For lowpass edge of highpass
    let h_trans = (high * 0.25).max(2.0).min(high); // For highpass edge of lowpass

    let low_cutoff = low - l_trans / 2.0;
    let high_cutoff = high + h_trans / 2.0;

    // Calculate filter length based on transition band, clamped to min 2.0 Hz for speed & stability
    let trans = if low > 0.0 && high > 0.0 {
        l_trans.min(h_trans)
    } else if low > 0.0 {
        l_trans
    } else {
        h_trans
    };
    // Automatic length follows the real transition band (MNE-style, floor 0.5 Hz), so a
    // 0.5 Hz high-pass is a 0.5 Hz high-pass and 1-4 Hz delta stays in the passband for
    // IRASA/FOOOF. Segments shorter than three kernel lengths (short epochs) keep the older,
    // shorter 2 Hz-transition kernel, because a long kernel would mostly see reflected padding.
    let sharp_len = mne_filter_len(rate, trans.max(MIN_FIR_TRANSITION_HZ));
    let len = if taps != 0 {
        taps.max(3) | 1
    } else if x.len() >= 3 * sharp_len {
        sharp_len
    } else {
        mne_filter_len(rate, trans.max(2.0))
    };

    let kernel = match (low > 0.0, high > 0.0 && high < rate / 2.0) {
        (true, true) => fir_bandpass_kernel(rate, low_cutoff, high_cutoff, len),
        (true, false) => fir_highpass_kernel(rate, low_cutoff, len),
        (false, true) => fir_lowpass_kernel(rate, high_cutoff, len),
        (false, false) => return,
    };
    apply_centered_fir(x, &kernel);
}

fn fir_notch_custom(x: &mut [f64], rate: f64, freq: f64, width: f64, trans: f64) {
    if x.is_empty() || freq <= 0.0 || freq >= rate / 2.0 {
        return;
    }
    let width = width.max(0.1);
    let trans = trans.max(0.1);

    // For bandstop, MNE sets transition band 0.5 Hz by default
    let low_cutoff = (freq - width / 2.0) - trans / 2.0;
    let high_cutoff = (freq + width / 2.0) + trans / 2.0;

    let mut kernel =
        fir_bandpass_kernel(rate, low_cutoff, high_cutoff, mne_filter_len(rate, trans));
    for value in &mut kernel {
        *value = -*value;
    }
    let center = kernel.len() / 2;
    kernel[center] += 1.0;
    apply_centered_fir(x, &kernel);
}

fn mne_filter_len(rate: f64, transition: f64) -> usize {
    let transition = transition.abs();
    let mut len = (3.3 * rate / transition).ceil() as usize;
    if len % 2 == 0 {
        len += 1;
    }
    len.max(3)
}

pub(crate) fn fir_bandpass_kernel(rate: f64, low: f64, high: f64, len: usize) -> Vec<f64> {
    let lp_high = fir_lowpass_kernel(rate, high, len);
    let lp_low = fir_lowpass_kernel(rate, low, len);
    lp_high
        .into_iter()
        .zip(lp_low)
        .map(|(high, low)| high - low)
        .collect()
}

pub(crate) fn fir_highpass_kernel(rate: f64, cutoff: f64, len: usize) -> Vec<f64> {
    let mut kernel = fir_lowpass_kernel(rate, cutoff, len);
    for value in &mut kernel {
        *value = -*value;
    }
    let center = len / 2;
    kernel[center] += 1.0;
    kernel
}

fn fir_lowpass_kernel(rate: f64, cutoff: f64, len: usize) -> Vec<f64> {
    let center = len / 2;
    let fc = cutoff / rate;
    let mut kernel = (0..len)
        .map(|i| {
            let n = i as isize - center as isize;
            let sinc = if n == 0 {
                2.0 * fc
            } else {
                (2.0 * PI * fc * n as f64).sin() / (PI * n as f64)
            };
            let window = 0.54 - 0.46 * (2.0 * PI * i as f64 / (len - 1) as f64).cos();
            sinc * window
        })
        .collect::<Vec<_>>();
    let sum = kernel.iter().sum::<f64>();
    if sum.abs() > f64::MIN_POSITIVE {
        for value in &mut kernel {
            *value /= sum;
        }
    }
    kernel
}

pub(crate) fn apply_centered_fir(x: &mut [f64], kernel: &[f64]) {
    let input = x.to_vec();
    let center = kernel.len() / 2;
    let len = input.len();
    for i in 0..len {
        let mut acc = 0.0;
        if i >= center && i + kernel.len() - center <= len {
            let start = i - center;
            for (k, coeff) in kernel.iter().enumerate() {
                acc += coeff * input[start + k];
            }
        } else {
            for (k, coeff) in kernel.iter().enumerate() {
                let pos = reflect_index(i as isize + k as isize - center as isize, len);
                acc += coeff * input[pos];
            }
        }
        x[i] = acc;
    }
}

fn reflect_index(index: isize, len: usize) -> usize {
    if len <= 1 {
        return 0;
    }
    let period = 2 * len as isize - 2;
    let mut idx = index % period;
    if idx < 0 {
        idx += period;
    }
    if idx >= len as isize {
        (period - idx) as usize
    } else {
        idx as usize
    }
}

#[cfg(test)]
fn detect_bad_channels(rec: &Recording) -> Vec<String> {
    detect_bad_channels_configured(rec, 25.0)
}

#[cfg(test)]
fn detect_bad_channels_configured(rec: &Recording, variance_ratio: f64) -> Vec<String> {
    let f64_channels: Vec<Vec<f64>> = rec
        .channels
        .iter()
        .map(|ch| ch.iter().map(|&v| v as f64).collect())
        .collect();
    detect_bad_channels_f64(&f64_channels, &rec.labels, rec.rate, variance_ratio)
}

fn robust_mad_sorted(slice: &[f64]) -> (f64, f64) {
    if slice.is_empty() {
        return (0.0, 0.0);
    }
    let mut sorted = slice.to_vec();
    sorted.sort_by(f64::total_cmp);
    let mid = sorted[sorted.len() / 2];
    let range = sorted[sorted.len() - 1] - sorted[0];
    let mut devs: Vec<f64> = sorted.iter().map(|&v| (v - mid).abs()).collect();
    devs.sort_by(f64::total_cmp);
    let mad_sd = 1.4826 * devs[devs.len() / 2];
    (mad_sd, range)
}

/// PREP / clean_rawdata-inspired multi-window robust bad-channel detector
/// (Bigdely-Shamlo et al., 2015). Operates on preprocessed f64 signals so DC
/// offsets and filtered line noise do not mask noisy electrodes, and brief
/// global saturation spikes do not blind channel statistics.
fn detect_bad_channels_f64(
    channels: &[Vec<f64>],
    labels: &[String],
    rate: f64,
    variance_ratio: f64,
) -> Vec<String> {
    let mut bad_chs: Vec<String> = Vec::new();
    let n_ch = channels.len().min(labels.len());
    if n_ch == 0 {
        return bad_chs;
    }

    let n_samp = channels.iter().map(Vec::len).min().unwrap_or(0);
    if n_samp < 4 {
        return labels[..n_ch].to_vec();
    }

    let win_len = if rate >= 10.0 && n_samp as f64 >= 4.0 * rate {
        ((2.0 * rate).round() as usize).clamp(32, n_samp)
    } else {
        n_samp
    };
    let total_wins = (n_samp / win_len).max(1);
    let max_eval_wins = 240_usize;
    let win_step = (total_wins / max_eval_wins).max(1);
    let win_starts: Vec<usize> = (0..total_wins)
        .step_by(win_step)
        .map(|w| w * win_len)
        .collect();
    let n_win = win_starts.len();

    let mut ch_mad = vec![0.0_f64; n_ch];
    let mut ch_hf = vec![0.0_f64; n_ch];
    let mut ch_flat_frac = vec![0.0_f64; n_ch];
    let mut ch_all_finite = vec![true; n_ch];
    let mut win_mads: Vec<Vec<f64>> = vec![vec![0.0; n_win]; n_ch];

    for (i, ch) in channels.iter().take(n_ch).enumerate() {
        if ch.iter().any(|v| !v.is_finite()) {
            ch_all_finite[i] = false;
            continue;
        }
        let mut sds = Vec::with_capacity(n_win);
        let mut hfs = Vec::with_capacity(n_win);
        let mut flat_cnt = 0_usize;
        for (wi, &ws) in win_starts.iter().enumerate() {
            let raw_seg = &ch[ws..(ws + win_len).min(ch.len())];
            // remove the window's linear trend so slow drift / DC steps do not mask or mimic noisy electrodes
            let detrended: Vec<f64> = {
                let m = raw_seg.len();
                if m < 8 { raw_seg.to_vec() } else {
                    let mf = m as f64;
                    let mean_y = raw_seg.iter().sum::<f64>() / mf;
                    let mean_t = (mf - 1.0) / 2.0;
                    let (mut sty, mut stt) = (0.0, 0.0);
                    for (k, &y) in raw_seg.iter().enumerate() { let dt = k as f64 - mean_t; sty += dt * (y - mean_y); stt += dt * dt; }
                    let slope = if stt > 0.0 { sty / stt } else { 0.0 };
                    raw_seg.iter().enumerate().map(|(k, &y)| y - mean_y - slope * (k as f64 - mean_t)).collect()
                }
            };
            let seg = &detrended[..];
            let (mad_sd, range) = robust_mad_sorted(seg);
            if range < 1e-6 || mad_sd < 1e-8 {
                flat_cnt += 1;
            }
            win_mads[i][wi] = mad_sd;
            sds.push(mad_sd);
            if rate >= 100.0 && seg.len() >= 16 {
                let diff_sq = seg
                    .windows(2)
                    .map(|p| {
                        let d = p[1] - p[0];
                        d * d
                    })
                    .sum::<f64>()
                    / (seg.len() - 1) as f64;
                hfs.push(diff_sq.sqrt() / mad_sd.max(1e-12));
            }
        }
        ch_flat_frac[i] = flat_cnt as f64 / n_win as f64;
        ch_mad[i] = if sds.is_empty() { 0.0 } else { median(sds) };
        ch_hf[i] = if hfs.is_empty() { 0.0 } else { median(hfs) };
    }

    let finite_mads: Vec<f64> = (0..n_ch)
        .filter(|&i| ch_all_finite[i])
        .map(|i| ch_mad[i])
        .collect();
    let pop_mad = if finite_mads.is_empty() {
        0.0
    } else {
        median(finite_mads)
    };
    let log_mads: Vec<f64> = ch_mad.iter().map(|&v| (v + 1e-12).log10()).collect();
    let med_log_mad = median(log_mads.clone());
    let abs_dev_mad: Vec<f64> = log_mads.iter().map(|&lv| (lv - med_log_mad).abs()).collect();
    let mad_log_sd = (median(abs_dev_mad) * 1.4826).max(0.12);
    // amplitude ratio to the population median: default variance_ratio 25 -> 4x (was 5x, which missed P3/FC2 at 4.5-6x)
    let amp_ratio = (variance_ratio.max(4.0).sqrt() * 0.8).max(2.5);

    let mut flagged = vec![false; n_ch];
    for i in 0..n_ch {
        let z_log = (log_mads[i] - med_log_mad) / mad_log_sd;
        let is_flat = !ch_all_finite[i]
            || ch_flat_frac[i] >= 0.50
            || ch_mad[i] < 1e-6
            || (pop_mad > 1e-3 && ch_mad[i] < pop_mad * 0.05);
        let is_huge = pop_mad > 0.0
            && (ch_mad[i] > pop_mad * amp_ratio
                || z_log > 4.5
                || (z_log > 3.5 && ch_mad[i] > pop_mad * 3.0));
        if is_flat || is_huge {
            flagged[i] = true;
            bad_chs.push(labels[i].clone());
        }
    }

    // High-frequency / muscle & line noise ratio criterion (PREP HF noise)
    let surviving_hf: Vec<usize> = (0..n_ch).filter(|&i| !flagged[i] && rate >= 100.0).collect();
    if surviving_hf.len() >= 4 {
        let hf_vals: Vec<f64> = surviving_hf.iter().map(|&i| ch_hf[i]).collect();
        let pop_hf = median(hf_vals.clone());
        let log_hf: Vec<f64> = hf_vals.iter().map(|&v| (v + 1e-12).log10()).collect();
        let med_lhf = median(log_hf.clone());
        let devs_lhf: Vec<f64> = log_hf.iter().map(|&v| (v - med_lhf).abs()).collect();
        let mad_lhf = (median(devs_lhf) * 1.4826).max(0.08);
        for &i in &surviving_hf {
            let z_hf = ((ch_hf[i] + 1e-12).log10() - med_lhf) / mad_lhf;
            if z_hf > 5.0 && pop_hf > 0.0 && ch_hf[i] > pop_hf * 3.0 {
                flagged[i] = true;
                bad_chs.push(labels[i].clone());
            }
        }
    }

    // PREP-style windowed spatial max-correlation criterion
    let good_indices: Vec<usize> = (0..n_ch).filter(|&i| !flagged[i]).collect();
    if n_ch >= 6 && good_indices.len() >= 4 && win_len >= 16 {
        let corr_win_step = (n_win / 120).max(1);
        let corr_wis: Vec<usize> = (0..n_win).step_by(corr_win_step).collect();
        let in_win_stride = (win_len / 256).max(1);

        let mut max_rs_per_ch: Vec<Vec<f64>> = vec![Vec::with_capacity(corr_wis.len()); n_ch];
        for &wi in &corr_wis {
            let ws = win_starts[wi];
            let we = (ws + win_len).min(n_samp);
            let sub_win: Vec<Vec<f64>> = good_indices
                .iter()
                .map(|&ci| channels[ci][ws..we].iter().step_by(in_win_stride).copied().collect())
                .collect();
            for (gi, &ci) in good_indices.iter().enumerate() {
                // Ignore windows contaminated by extreme transient glitches (>10x median MAD)
                if ch_mad[ci] > 0.0 && win_mads[ci][wi] > ch_mad[ci] * 10.0 {
                    continue;
                }
                let mut best_r = 0.0_f64;
                for (gj, &cj) in good_indices.iter().enumerate() {
                    if gi == gj {
                        continue;
                    }
                    if ch_mad[cj] > 0.0 && win_mads[cj][wi] > ch_mad[cj] * 10.0 {
                        continue;
                    }
                    let r = pearson_f64(&sub_win[gi], &sub_win[gj]).abs();
                    if r.is_finite() && r > best_r {
                        best_r = r;
                    }
                }
                max_rs_per_ch[ci].push(best_r);
            }
        }

        let min_corr = if n_win >= 3 { 0.35 } else { 0.25 };
        for &ci in &good_indices {
            let vals = &max_rs_per_ch[ci];
            if vals.is_empty() {
                continue;
            }
            let med_r = median(vals.clone());
            let low_frac = vals.iter().filter(|&&r| r < 0.35).count() as f64 / vals.len() as f64;
            if med_r < min_corr || (n_win >= 3 && low_frac > 0.40) {
                bad_chs.push(labels[ci].clone());
            }
        }
    }

    bad_chs
}

fn pearson_f64(left: &[f64], right: &[f64]) -> f64 {
    let n = left.len().min(right.len());
    if n < 2 {
        return 0.0;
    }
    let mean_left = left.iter().take(n).sum::<f64>() / n as f64;
    let mean_right = right.iter().take(n).sum::<f64>() / n as f64;
    let mut num = 0.0;
    let mut lv = 0.0;
    let mut rv = 0.0;
    for i in 0..n {
        let a = left[i] - mean_left;
        let b = right[i] - mean_right;
        num += a * b;
        lv += a * a;
        rv += b * b;
    }
    let denom = (lv * rv).sqrt();
    if denom <= 1e-18 { 0.0 } else { num / denom }
}

#[allow(dead_code)]
fn pearson_f32_f64(left: &[f32], right: &[f64]) -> f64 {
    let n = left.len().min(right.len());
    if n == 0 {
        return 0.0;
    }
    let mean_left = left.iter().take(n).map(|value| *value as f64).sum::<f64>() / n as f64;
    let mean_right = right.iter().take(n).sum::<f64>() / n as f64;
    let mut numerator = 0.0;
    let mut left_var = 0.0;
    let mut right_var = 0.0;
    for i in 0..n {
        let a = left[i] as f64 - mean_left;
        let b = right[i] - mean_right;
        numerator += a * b;
        left_var += a * a;
        right_var += b * b;
    }
    numerator / (left_var * right_var).sqrt().max(f64::MIN_POSITIVE)
}

fn normalize_unit(v: [f64; 3]) -> Option<[f64; 3]> {
    let norm = (v[0] * v[0] + v[1] * v[1] + v[2] * v[2]).sqrt();
    if norm <= 1e-12 || !norm.is_finite() {
        None
    } else {
        Some([v[0] / norm, v[1] / norm, v[2] / norm])
    }
}

fn lookup_1005_pos_for(label: &str, all_labels: &[String]) -> Option<[f64; 3]> {
    crate::eeg::montage::lookup_electrode_pos(label, all_labels)
}

fn check_surround_support(
    bad_pos: [f64; 3],
    good_coords: &[[f64; 3]],
    min_neighbors: usize,
    max_angle_deg: f64,
    max_gap_deg: f64,
) -> (bool, usize, f64) {
    let Some(n) = normalize_unit(bad_pos) else {
        return (false, 0, 360.0);
    };
    let ref_vec = if n[2].abs() < 0.9 { [0.0, 0.0, 1.0] } else { [1.0, 0.0, 0.0] };
    // u = normalize(cross(ref_vec, n))
    let u_raw = [
        ref_vec[1] * n[2] - ref_vec[2] * n[1],
        ref_vec[2] * n[0] - ref_vec[0] * n[2],
        ref_vec[0] * n[1] - ref_vec[1] * n[0],
    ];
    let Some(u) = normalize_unit(u_raw) else {
        return (false, 0, 360.0);
    };
    let v = [
        n[1] * u[2] - n[2] * u[1],
        n[2] * u[0] - n[0] * u[2],
        n[0] * u[1] - n[1] * u[0],
    ];

    let mut azimuths = Vec::new();
    for g in good_coords {
        let Some(gp) = normalize_unit(*g) else { continue };
        let dot = (n[0] * gp[0] + n[1] * gp[1] + n[2] * gp[2]).clamp(-1.0, 1.0);
        let angle = dot.acos().to_degrees();
        if angle <= max_angle_deg && angle > 1e-3 {
            let diff = [gp[0] - n[0], gp[1] - n[1], gp[2] - n[2]];
            let x = diff[0] * u[0] + diff[1] * u[1] + diff[2] * u[2];
            let y = diff[0] * v[0] + diff[1] * v[1] + diff[2] * v[2];
            let mut az = y.atan2(x).to_degrees();
            if az < 0.0 {
                az += 360.0;
            }
            azimuths.push(az);
        }
    }
    let count = azimuths.len();
    if count < min_neighbors {
        return (false, count, 360.0);
    }
    azimuths.sort_by(f64::total_cmp);
    let mut largest_gap = 0.0_f64;
    for w in azimuths.windows(2) {
        largest_gap = largest_gap.max(w[1] - w[0]);
    }
    largest_gap = largest_gap.max(azimuths[0] + 360.0 - azimuths[count - 1]);
    (largest_gap <= max_gap_deg, count, largest_gap)
}

#[allow(dead_code)]
fn interpolate_bad_channels(channels: &mut [Vec<f64>], labels: &[String], bad: &[String],stiffness:i32,regularization:f64) -> Vec<String> {
    interpolate_bad_channels_configured(channels, labels, bad, stiffness, regularization, false, 3, 60.0, 210.0).0
}

fn interpolate_bad_channels_configured(
    channels: &mut [Vec<f64>],
    labels: &[String],
    bad: &[String],
    stiffness: i32,
    regularization: f64,
    require_surround: bool,
    min_neighbors: usize,
    max_angle_deg: f64,
    max_gap_deg: f64,
) -> (Vec<String>, Vec<String>, Vec<String>) {
    let bad_idx: Vec<usize> = labels
        .iter()
        .enumerate()
        .filter(|(_, label)| bad.iter().any(|b| b == *label))
        .map(|(i, _)| i)
        .collect();
    if bad_idx.is_empty() || bad_idx.len() >= channels.len() {
        return (Vec::new(), Vec::new(), Vec::new());
    }
    let good_idx: Vec<usize> = (0..channels.len())
        .filter(|i| !bad_idx.contains(i))
        .collect();

    use nalgebra::DMatrix;

    let mut good_coords = Vec::new();
    let mut actual_good_idx = Vec::new();
    for &i in &good_idx {
        if let Some(pos) = lookup_1005_pos_for(&labels[i], labels) {
            actual_good_idx.push(i);
            good_coords.push(pos);
        }
    }

    let mut bad_coords = Vec::new();
    let mut actual_bad_idx = Vec::new();
    let mut skipped = Vec::new();
    let mut notes = Vec::new();

    for &i in &bad_idx {
        if let Some(pos) = lookup_1005_pos_for(&labels[i], labels) {
            if require_surround {
                let (ok, n_nbrs, gap) = check_surround_support(
                    pos,
                    &good_coords,
                    min_neighbors,
                    max_angle_deg,
                    max_gap_deg,
                );
                if !ok {
                    skipped.push(labels[i].clone());
                    notes.push(format!(
                        "Skipped interpolation for {}: insufficient surround support ({} neighbors within {}°, max gap {:.0}° > {:.0}°)",
                        labels[i], n_nbrs, max_angle_deg.round(), gap, max_gap_deg
                    ));
                    continue;
                }
            }
            actual_bad_idx.push(i);
            bad_coords.push(pos);
        } else if require_surround {
            skipped.push(labels[i].clone());
            notes.push(format!(
                "Skipped interpolation for {}: no 3D electrode coordinates for surround check",
                labels[i]
            ));
        }
    }

    if actual_bad_idx.is_empty() {
        if !require_surround && (actual_good_idx.is_empty() || bad_coords.is_empty()) {
            // Legacy fallback to mean when surround check is disabled and no coordinates exist
            for &bad_i in &bad_idx {
                for s in 0..channels[0].len() {
                    let mut sum = 0.0;
                    for &g in &good_idx {
                        sum += channels[g][s];
                    }
                    channels[bad_i][s] = sum / good_idx.len() as f64;
                }
            }
            return (bad_idx.iter().map(|&i| labels[i].clone()).collect(), skipped, notes);
        }
        return (Vec::new(), skipped, notes);
    }

    if actual_good_idx.is_empty() {
        return (Vec::new(), bad_idx.iter().map(|&i| labels[i].clone()).collect(), notes);
    }

    let pos_good = DMatrix::from_fn(actual_good_idx.len(), 3, |r, c| good_coords[r][c]);
    let pos_bad = DMatrix::from_fn(actual_bad_idx.len(), 3, |r, c| bad_coords[r][c]);

    // Compute spherical spline interpolation matrix
    let w = crate::eeg::ransac::make_interpolation_matrix_configured(&pos_good, &pos_bad,stiffness,regularization);

    let len = channels[0].len();
    for (b_local, &b_global) in actual_bad_idx.iter().enumerate() {
        for s in 0..len {
            let mut interp_val = 0.0;
            for (g_local, &g_global) in actual_good_idx.iter().enumerate() {
                interp_val += channels[g_global][s] * w[(g_local, b_local)];
            }
            channels[b_global][s] = interp_val;
        }
    }
    (actual_bad_idx.iter().map(|&i| labels[i].clone()).collect(), skipped, notes)
}

#[allow(dead_code)]
fn standard_position(label: &str) -> Option<[f64; 3]> {
    match label {
        "Fz" => Some([0.0003122, 0.058512, 0.066462]),
        "F3" => Some([-0.0502438, 0.0531112, 0.042192]),
        "F4" => Some([0.0518362, 0.0543048, 0.040814]),
        "C3" => Some([-0.0653581, -0.0116317, 0.064358]),
        "C4" => Some([0.0671179, -0.0109003, 0.06358]),
        "P3" => Some([-0.0530073, -0.0787878, 0.05594]),
        "P4" => Some([0.0556667, -0.0785602, 0.056561]),
        "Pz" => Some([0.0003247, -0.081115, 0.082615]),
        "O1" => Some([-0.0294134, -0.112449, 0.008839]),
        "O2" => Some([0.0298426, -0.112156, 0.0088]),
        _ => None,
    }
}

fn median(mut x: Vec<f64>) -> f64 {
    if x.is_empty() {
        return 0.0;
    }
    x.sort_by(|a, b| a.total_cmp(b));
    x[x.len() / 2]
}

fn default_bad_variance_ratio()->f64 {25.0}
fn default_spline_stiffness()->i32 {4}
fn default_spline_regularization()->f64 {1e-5}
fn default_interp_min_neighbors() -> usize { 3 }
fn default_interp_max_angle() -> f64 { 60.0 }
fn default_interp_max_gap() -> f64 { 210.0 }
fn default_filter_type()->String {"fir".into()}
fn default_iir_order()->usize {4}
fn default_notch_width() -> f64 { 1.0 }
fn default_notch_transition() -> f64 { 2.0 }
fn default_source_snr() -> f64 { 3.0 }

pub fn apply_output_reference(data: &mut [Vec<f64>], labels: &[String], mode: &str, channels: &[String]) -> Result<(),String> {
    if mode.is_empty() || mode == "none" { return Ok(()); }
    let indices: Vec<usize> = match mode {
      "average" => (0..data.len()).collect(),
      "channels" => channels.iter().map(|name| labels.iter().position(|label| label.eq_ignore_ascii_case(name)).ok_or_else(|| format!("Reference channel {name} is not available among EEG channels"))).collect::<Result<_,_>>()?,
      _ => return Err(format!("Unsupported reference mode: {mode}")),
    };
    if indices.is_empty() { return Err("Choose at least one reference channel".into()); }
    for sample in 0..data[0].len() {
      let reference = indices.iter().map(|i| data[*i][sample]).sum::<f64>() / indices.len() as f64;
      for channel in data.iter_mut() { channel[sample] -= reference; }
    }
    Ok(())
}

fn default_ica_blink_epochs() -> usize { 20 }
fn default_ica_blink_hi() -> f64 { 0.99 }
fn default_ica_blink_lo() -> f64 { 0.60 }
fn default_ica_other_hi() -> f64 { 0.99 }
fn default_ica_other_lo() -> f64 { 0.60 }
fn default_ica_seed() -> u32 { 1 }
fn default_adapt_alpha() -> f64 { 0.05 }
fn default_adapt_block() -> f64 { 2.0 }
fn default_embed_dim() -> usize { 8 }
fn default_embed_tau() -> usize { 2 }
fn default_n_modes() -> usize { 4 }
fn default_dbscan_topk() -> usize { 5 }
fn default_bsscca_n() -> usize { 3 }
fn default_icc_threshold() -> f64 { 0.7 }
fn default_icc_segment() -> f64 { 2.0 }
fn default_icc_lo() -> f64 { 1.0 }
fn default_icc_hi() -> f64 { 8.0 }
fn default_wica_levels() -> usize { 5 }
fn default_wica_mult() -> f64 { 1.0 }
fn default_true() -> bool {
    true
}
fn default_target_rate() -> f64 {
    250.0
}
fn default_low() -> f64 {
    0.5
}
fn default_high() -> f64 {
    40.0
}
fn default_notch() -> f64 {
    50.0
}
fn default_epoch() -> f64 {
    1.0
}
fn default_threshold() -> String {
    "auto".into()
}
fn err<E: std::fmt::Display>(e: E) -> String {
    e.to_string()
}

#[cfg(test)]
mod tests {
    use super::*;


    #[test]
    fn cut_stim_epochs_follows_mne_sample_convention() {
        let rate = 250.0;
        let ch: Vec<f64> = (0..5000).map(|s| s as f64).collect();
        let stim = StimEpochOptions {
            onsets: vec![0.2, 4.0, 10.0, 19.9],
            labels: vec!["S 51".into(), "S 52".into(), "S 51".into(), "S 52".into()],
            tmin: -0.5,
            tmax: 1.2,
            baseline: None,
        };
        let (out, labels, n, meta) = cut_stim_epochs(&[ch.clone(), ch], rate, &stim).unwrap();
        assert_eq!(n, 426); // -125 ..= 300
        assert_eq!(labels, vec!["S 52".to_string(), "S 51".to_string()]); // first + last dropped
        assert_eq!(meta.epochs_dropped, 2);
        assert_eq!(out[0].len(), 2 * 426);
        assert_eq!(out[0][0], 1000.0 - 125.0);
        assert_eq!(out[0][426], 2500.0 - 125.0);
        assert!((meta.epoch_tmin + 0.5).abs() < 1e-12 && (meta.epoch_tmax - 1.2).abs() < 1e-12);
    }

    #[test]
    fn stim_epoch_baseline_is_removed() {
        let ch: Vec<f64> = vec![3.0; 1000];
        let stim = StimEpochOptions {
            onsets: vec![2.0, 5.0],
            labels: vec!["a".into(), "b".into()],
            tmin: -0.2,
            tmax: 0.5,
            baseline: Some([-0.2, 0.0]),
        };
        let (out, _, n, _) = cut_stim_epochs(&[ch], 100.0, &stim).unwrap();
        assert_eq!(n, 71);
        assert!(out[0].iter().all(|v| v.abs() < 1e-12));
    }

    #[test]
    fn stim_epochs_keep_every_trial() {
        let rate = 100.0;
        let labels: Vec<String> = ["Fz", "Cz", "Pz", "Oz", "C3", "C4", "F3", "F4"]
            .iter()
            .map(|s| s.to_string())
            .collect();
        let n = 6000;
        let mut channels = vec![vec![0f32; n]; labels.len()];
        for (c, ch) in channels.iter_mut().enumerate() {
            for (s, v) in ch.iter_mut().enumerate() {
                let t = s as f64 / rate;
                *v = ((t * 7.3 * (c + 1) as f64).sin() * 5.0
                    + (t * 1.1 + c as f64).cos() * 2.0
                    + ((s * 7919 + c * 104729) % 97) as f64 / 97.0) as f32;
            }
        }
        let mut rec = Recording {
            rate,
            labels,
            channels,
            source_epoch_samples: None,
            epoch_labels: None,
        };
        let mut onsets: Vec<f64> = (0..25).map(|i| 1.0 + i as f64 * 2.3).collect();
        onsets.insert(0, 0.2); // too close to the start: dropped
        let ev_labels: Vec<String> = (0..onsets.len())
            .map(|i| if i % 4 == 0 { "Stimulus/S 52".into() } else { "Stimulus/S 51".into() })
            .collect();
        let opts: PreprocessOptions = serde_json::from_value(serde_json::json!({
            "downsample": false, "downsample_freq": 100.0,
            "filter": true, "low_hz": 0.5, "high_hz": 30.0, "notch_hz": 0.0,
            "badchannel": false, "gedai": false, "interpolate": false,
            "epoch_before_gedai": true, "gedai_epoch_seconds": 1.0, "gedai_threshold": "auto",
            "stim_epochs": {"onsets": onsets, "labels": ev_labels,
                            "tmin": -0.5, "tmax": 1.2, "baseline": [-0.2, 0.0]}
        }))
        .unwrap();
        let out = "/tmp/ccs_stim_epochs_test.ccseeg.json";
        run(&mut rec, "synthetic", out, &opts).unwrap();
        assert_eq!(rec.source_epoch_samples, Some(171));
        assert_eq!(rec.epoch_labels.as_ref().unwrap().len(), 25);
        assert_eq!(rec.channels[0].len(), 25 * 171);
        assert!(rec.channels[0].iter().all(|v| v.is_finite()));
        let v: serde_json::Value = serde_json::from_slice(&fs::read(out).unwrap()).unwrap();
        assert_eq!(v["source_epoch_samples"], 171);
        assert!((v["epoch_tmin"].as_f64().unwrap() + 0.5).abs() < 1e-12);
        assert!((v["epoch_tmax"].as_f64().unwrap() - 1.2).abs() < 1e-12);
        assert_eq!(v["epoch_labels"].as_array().unwrap().len(), 25);
        assert_eq!(v["epochs_dropped"], 1);
        let back = load_portable(Path::new(out)).unwrap();
        assert_eq!(back.source_epoch_samples, Some(171));
    }

    #[test]
    fn epoched_input_is_not_rechunked_or_truncated() {
        let rate = 100.0;
        let labels: Vec<String> = ["Fz", "Cz", "Pz", "Oz", "C3", "C4"].iter().map(|s| s.to_string()).collect();
        let per = 171;
        let epochs = 13;
        let mut channels = vec![vec![0f32; per * epochs]; labels.len()];
        for (c, ch) in channels.iter_mut().enumerate() {
            for (s, v) in ch.iter_mut().enumerate() {
                *v = ((s as f64 * 0.21 * (c + 2) as f64).sin() * 4.0 + ((s * 31 + c * 7) % 13) as f64 * 0.1) as f32;
            }
        }
        let mut rec = Recording {
            rate,
            labels,
            channels,
            source_epoch_samples: Some(per),
            epoch_labels: Some((0..epochs).map(|i| format!("S {}", 51 + i % 2)).collect()),
        };
        let opts: PreprocessOptions = serde_json::from_value(serde_json::json!({
            "downsample_freq": 100.0, "filter": false, "badchannel": false, "gedai": true,
            "interpolate": false, "epoch_before_gedai": true, "gedai_epoch_seconds": 1.0
        }))
        .unwrap();
        run(&mut rec, "synthetic", "/tmp/ccs_epoched_input_test.ccseeg.json", &opts).unwrap();
        assert_eq!(rec.source_epoch_samples, Some(per));
        assert_eq!(rec.channels[0].len(), per * epochs);
    }

    fn varied_recording() -> Recording {
        // Six well-behaved channels with comparable variance, one dead channel
        // and one artefact-dominated channel.
        let mut channels: Vec<Vec<f32>> = (0..6)
            .map(|c| {
                (0..200)
                    .map(|i| ((i + c) as f32 * 0.1).sin())
                    .collect::<Vec<f32>>()
            })
            .collect();
        channels.push(vec![0.0; 200]); // dead electrode
        channels.push((0..200).map(|i| (i as f32) * 50.0).collect()); // artefact

        Recording {
            rate: 100.0,
            labels: vec![
                "AF3".into(),
                "AF4".into(),
                "Fz".into(),
                "F3".into(),
                "F4".into(),
                "T7".into(),
                "DEAD".into(),
                "NOISY".into(),
            ],
            channels,
            source_epoch_samples: None,
            epoch_labels: None,
        }
    }

    #[test]
    fn bad_channel_detection_is_data_driven() {
        let bad = detect_bad_channels(&varied_recording());

        // The dead and artefact channels must be caught.
        assert!(
            bad.contains(&"DEAD".to_string()),
            "flat channel not detected"
        );
        assert!(
            bad.contains(&"NOISY".to_string()),
            "artefact channel not detected"
        );

        // Regression: these seven labels used to be hardcoded as bad on every
        // recording. Healthy channels carrying those names must now pass.
        for label in ["AF4", "Fz", "AF3", "F3", "F4", "T7"] {
            assert!(
                !bad.contains(&label.to_string()),
                "{label} was flagged bad despite healthy data — the hardcoded \
                 bad-channel list has come back"
            );
        }
    }

    #[test]
    fn clean_recording_has_no_bad_channels() {
        let rec = Recording {
            rate: 100.0,
            labels: vec!["AF3".into(), "Fz".into(), "PO4".into()],
            channels: (0..3)
                .map(|c| {
                    (0..200)
                        .map(|i| ((i + c) as f32 * 0.1).sin())
                        .collect::<Vec<f32>>()
                })
                .collect(),
            source_epoch_samples: None,
            epoch_labels: None,
        };
        assert!(
            detect_bad_channels(&rec).is_empty(),
            "a clean recording must yield no bad channels"
        );
    }

    #[test]
    fn detect_bad_channels_handles_global_spike_and_finds_noisy_and_uncorrelated_channels() {
        let rate = 250.0;
        let n = 30 * 250;
        let labels: Vec<String> = (0..13)
            .map(|k| format!("Ch{k}"))
            .chain(["FLAT", "NOISY", "UNCORR"].into_iter().map(String::from))
            .collect();
        let mut channels = Vec::with_capacity(16);
        let shared: Vec<f64> = (0..n)
            .map(|s| {
                let t = s as f64 / rate;
                18.0 * (2.0 * PI * 10.0 * t).sin() + 6.0 * (2.0 * PI * 5.2 * t).sin()
            })
            .collect();
        for c in 0..13 {
            let mut sig = vec![0.0_f64; n];
            let mut state = 1000_u64 + c as u64 * 977;
            for s in 0..n {
                state = state.wrapping_mul(6364136223846793005).wrapping_add(1);
                let u = ((state >> 33) as f64 / u32::MAX as f64) - 0.5;
                let t = s as f64 / rate;
                sig[s] = shared[s] * (0.85 + 0.02 * c as f64) + 2.5 * (2.0 * PI * 12.0 * t + c as f64 * 0.2).sin() + 4.0 * u;
            }
            channels.push(sig);
        }
        // Flat channel
        channels.push(vec![12.0; n]);
        // 8x noisy channel (above 5x amplitude / 25x variance ratio)
        let mut noisy = vec![0.0_f64; n];
        let mut st_n = 42_u64;
        for s in 0..n {
            st_n = st_n.wrapping_mul(6364136223846793005).wrapping_add(1);
            let u = ((st_n >> 33) as f64 / u32::MAX as f64) - 0.5;
            noisy[s] = 350.0 * u;
        }
        channels.push(noisy);
        // Uncorrelated white noise at normal amplitude
        let mut uncorr = vec![0.0_f64; n];
        let mut st_u = 99991_u64;
        for s in 0..n {
            st_u = st_u.wrapping_mul(6364136223846793005).wrapping_add(1);
            let u = ((st_u >> 33) as f64 / u32::MAX as f64) - 0.5;
            uncorr[s] = 35.0 * u;
        }
        channels.push(uncorr);

        // Inject a 0.1 s global saturation spike across all channels (500,000 uV)
        for ch in &mut channels {
            for s in 2500..2525 {
                ch[s] += 500_000.0;
            }
        }

        let bad = detect_bad_channels_f64(&channels, &labels, rate, 25.0);
        assert!(bad.contains(&"FLAT".to_string()), "missed flat channel: {bad:?}");
        assert!(bad.contains(&"NOISY".to_string()), "missed noisy channel despite spike: {bad:?}");
        assert!(bad.contains(&"UNCORR".to_string()), "missed uncorrelated channel: {bad:?}");
        for k in 0..13 {
            assert!(!bad.contains(&format!("Ch{k}")), "false positive Ch{k}: {bad:?}");
        }
    }

    #[test]
    fn explicit_non_eeg_list_drives_channel_normalisation() {
        let mut rec = Recording {
            rate: 100.0,
            labels: vec!["Fp1".into(), "ECG".into(), "FT9".into()],
            channels: vec![vec![1.0; 10], vec![2.0; 10], vec![3.0; 10]],
            source_epoch_samples: None,
            epoch_labels: None,
        };
        let (removed, _renamed) = normalize_channel_set(&mut rec, &["ECG".to_string()]);
        assert_eq!(removed, vec!["ECG"]);
        assert_eq!(rec.labels, vec!["Fp1", "FT9"]);
        assert_eq!(rec.channels.len(), 2);
    }

    #[test]
    fn portable_roundtrip() {
        let mut rec = Recording {
            rate: 100.0,
            labels: vec!["Fz".into(), "Cz".into(), "Pz".into(), "Oz".into()],
            channels: vec![vec![0.0; 100]; 4],
            source_epoch_samples: None,
            epoch_labels: None,
        };
        for s in 0..100 {
            rec.channels[0][s] = (2.0 * PI * 10.0 * s as f64 / 100.0).sin() as f32;
        }
        let path = "/tmp/ccs_preprocess_roundtrip.ccseeg.json";
        save_portable(path, &rec).unwrap();
        let loaded = load_portable(Path::new(path)).unwrap();
        assert_eq!(loaded.labels.len(), 4);
        assert_eq!(loaded.channels[0].len(), 100);
    }

    #[test]
    fn buffered_portable_matches_legacy_bytes() {
        let rec = Recording { rate: 1000., labels: vec!["Pz".into()],
            channels: vec![(0..100_000).map(|i| (i as f32 * 0.013).sin()).collect()],
            source_epoch_samples: Some(1000), epoch_labels: Some(vec!["Standard".into();100]) };
        let base = std::env::temp_dir().join(format!("ccs-buffer-check-{}", std::process::id()));
        let legacy_path = base.with_extension("legacy");
        let buffered_path = base.with_extension("buffered");
        let owned = PortableRecording { format: "ccseeg-v1".into(), sample_rate:rec.rate,
            labels: rec.labels.clone(), channels: rec.channels.clone(), source_epoch_samples: rec.source_epoch_samples,
            epoch_labels:rec.epoch_labels.clone(), epoch_meta:None };
        let started = std::time::Instant::now();
        let mut legacy = fs::File::create(&legacy_path).unwrap();
        serde_json::to_writer(&mut legacy, &owned).unwrap(); legacy.write_all(b"\n").unwrap();
        drop(legacy);
        let old = started.elapsed(); let started = std::time::Instant::now();
        save_portable(buffered_path.to_str().unwrap(), &rec).unwrap();
        eprintln!("Portable save 100k samples: legacy {:?}, buffered {:?}", old, started.elapsed());
        let old_bytes = fs::read(&legacy_path).unwrap();
        let new_bytes = fs::read(&buffered_path).unwrap();
        // JSON property order is immaterial; values, labels and samples must match.
        assert_eq!(serde_json::from_slice::<serde_json::Value>(&old_bytes).unwrap(), serde_json::from_slice::<serde_json::Value>(&new_bytes).unwrap());
        let restored = load_portable(&buffered_path).unwrap();
        assert_eq!(restored.channels, rec.channels);
        assert_eq!(restored.epoch_labels, rec.epoch_labels);
        assert_eq!(restored.source_epoch_samples, rec.source_epoch_samples);
        fs::remove_file(legacy_path).unwrap(); fs::remove_file(buffered_path).unwrap();
    }

    #[test]
    fn surround_aware_interpolation_skips_unsupported_electrodes() {
        // Central Cz surrounded by Fz, C3, C4, Pz has full 360° surround support;
        // Edge Fp1 with only Fz/C3/C4/Pz has large angular gap & >60° neighbors.
        let labels = vec![
            "Fp1".into(), "Fz".into(), "C3".into(), "Cz".into(), "C4".into(), "Pz".into(),
        ];
        let mut ch = vec![
            vec![999.0; 20],
            vec![1.0; 20],
            vec![2.0; 20],
            vec![888.0; 20],
            vec![4.0; 20],
            vec![5.0; 20],
        ];
        let bad = vec!["Fp1".into(), "Cz".into()];
        let (repaired, skipped, _notes) = interpolate_bad_channels_configured(
            &mut ch, &labels, &bad, 4, 1e-5, true, 3, 60.0, 210.0,
        );
        assert!(repaired.contains(&"Cz".to_string()), "Cz should be interpolated: {repaired:?}");
        assert!(skipped.contains(&"Fp1".to_string()), "Fp1 should be skipped when surround required: {skipped:?}");
        assert!((ch[0][0] - 999.0).abs() < 1e-9, "Fp1 should remain untouched");

        // When surround requirement is disabled, Fp1 is interpolated too.
        let mut ch2 = vec![
            vec![999.0; 20],
            vec![1.0; 20],
            vec![2.0; 20],
            vec![888.0; 20],
            vec![4.0; 20],
            vec![5.0; 20],
        ];
        let (repaired2, skipped2, _) = interpolate_bad_channels_configured(
            &mut ch2, &labels, &bad, 4, 1e-5, false, 3, 60.0, 210.0,
        );
        assert!(repaired2.contains(&"Fp1".to_string()));
        assert!(skipped2.is_empty());
        assert!((ch2[0][0] - 999.0).abs() > 1.0);
    }

    #[test]
    fn single_epoch_recording_runs_muscle_cleaning_without_epoched_skip() {
        let rate = 128.0;
        let n_samp = 128 * 12; // 12s single epoch
        let labels = vec![
            "Fp1".into(), "Fp2".into(), "F3".into(), "F4".into(),
            "C3".into(), "C4".into(), "P3".into(), "P4".into(),
        ];
        let channels: Vec<Vec<f32>> = (0..labels.len())
            .map(|c| {
                (0..n_samp)
                    .map(|i| {
                        let t = i as f64 / rate;
                        (10.0 * (2.0 * std::f64::consts::PI * 10.0 * t + c as f64 * 0.2).sin()
                            + 4.0 * (2.0 * std::f64::consts::PI * 35.0 * t + c as f64).sin())
                            as f32
                    })
                    .collect()
            })
            .collect();
        let mut rec = Recording {
            channels,
            labels,
            rate,
            source_epoch_samples: Some(n_samp),
            epoch_labels: Some(vec!["trial1".into()]),
        };
        let opts: PreprocessOptions = serde_json::from_value(serde_json::json!({
            "downsample": false, "downsample_freq": 128.0,
            "filter": false, "low_hz": 1.0, "high_hz": 40.0, "notch_hz": 0.0,
            "badchannel": false, "gedai": false, "interpolate": false,
            "ica_method": "none", "asr_mode": "off", "muscle_method": "bss_cca",
            "reference_mode": "none"
        }))
        .unwrap();
        let out_file = std::env::temp_dir().join(format!("ccs_single_ep_muscle_{}.ccseeg.json", std::process::id()));
        let summary = run(&mut rec, "synthetic", out_file.to_str().unwrap(), &opts)
            .expect("single-epoch bss_cca should succeed");
        let _ = fs::remove_file(&out_file);
        let skipped = summary
            .warnings
            .iter()
            .any(|s| s.contains("skipped for epoched input"));
        assert!(!skipped, "Unexpected epoched skip warnings: {:?}", summary.warnings);
    }
}


// ---------------------------------------------------------------------------------------------------------------
// ICA (runica / Picard + ICLabel + blink detection) and BSS-CCA muscle cleaning, backed by the `ccs_ica` crate
// ---------------------------------------------------------------------------------------------------------------

/// ICLabel/topoplot location (EEGLAB `theta` deg, `radius`) of a channel from the built-in 10-05 table.
/// The table is in MNE head coordinates (x right, y anterior, z up); EEGLAB's `theta` is measured from the nose,
/// positive to the right, and `radius = 0.5 - elevation/180`.
fn ica_chan_loc(label: &str, net: crate::eeg::montage::MontageNet) -> ccs_ica::iclabel::ChanLoc {
    let pos = crate::eeg::montage::lookup_electrode_pos_for_montage(label, net);
    let (theta, radius) = match pos {
        Some([x, y, z]) => {
            let theta = x.atan2(y).to_degrees();
            let elev = z.atan2((x * x + y * y).sqrt()).to_degrees();
            (Some(theta), Some(0.5 - elev / 180.0))
        }
        None => (None, None),
    };
    ccs_ica::iclabel::ChanLoc { label: label.to_string(), theta, radius }
}

/// Runs ICA (blink stage + general stage with ASR reject on the fit copy), BSS-CCA muscle cleaning, and/or standard ASR.
/// Bad channels are left out of the decomposition/repair (they are interpolated later).
/// Returns `(report, keep_mask)` where `keep_mask` is `Some` in ASR reject mode.
fn run_ica_muscle_asr(
    data: &mut Vec<Vec<f64>>,
    rate: f64,
    labels: &[String],
    bad_channels: &[String],
    options: &PreprocessOptions,
    effective_asr_cutoff: f64,
    effective_ica_fit_cutoff: f64,
    epoch_samples: Option<usize>,
    warnings: &mut Vec<String>,
) -> Result<(serde_json::Value, Option<Vec<bool>>), String> {
    use ccs_ica::pipeline::IcaMethod;
    use ccs_ica::studio::*;
    let bad: std::collections::HashSet<String> = bad_channels.iter().map(|b| b.to_lowercase()).collect();
    let mut report = serde_json::json!({});
    let mut keep_mask: Option<Vec<bool>> = None;

    if matches!(options.ica_method.as_str(), "runica" | "picard") {
        let net = crate::eeg::montage::detect_montage_net(labels);
        let locs_all: Vec<_> = labels.iter().map(|l| ica_chan_loc(l, net)).collect();
        let good: Vec<usize> = (0..labels.len()).filter(|&i| !bad.contains(&labels[i].to_lowercase()) && locs_all[i].theta.is_some()).collect();
        let unlocated: Vec<&str> = (0..labels.len()).filter(|&i| locs_all[i].theta.is_none()).map(|i| labels[i].as_str()).collect();
        if !unlocated.is_empty() {
            warnings.push(format!("ICA/ICLabel left out channels without a 10-05 scalp position: {}", unlocated.join(", ")));
        }
        if good.len() < 8 {
            return Err(format!("ICA needs at least 8 good channels with scalp positions (found {})", good.len()));
        }
        if data[0].len() as f64 / rate < 20.0 {
            return Err("ICA needs at least 20 s of data".into());
        }
        eprintln!("PROGRESS 46 ICA ({}): high-pass copy for the decomposition...", options.ica_method);
        let target: Vec<Vec<f64>> = good.iter().map(|&i| data[i].clone()).collect();
        let hp: Vec<Vec<f64>> = if options.filter && options.low_hz >= 1.0 {
            target.clone()
        } else {
            target.par_iter().map(|ch| { let mut c = ch.clone(); for trial in c.chunks_mut(epoch_samples.unwrap_or(ch.len())) { fir_bandpass_custom(trial, rate, 1.0, 0.0, options.fir_taps); } c }).collect()
        };
        let locs: Vec<_> = good.iter().map(|&i| locs_all[i].clone()).collect();
        let mut o = StudioIcaOpts::default();
        o.method = if options.ica_method == "picard" { IcaMethod::Picard } else { IcaMethod::Runica };
        o.blink_stage = options.ica_blink;
        o.other_stage = options.ica_other;
        o.eye_chan = if options.ica_eye_channel.trim().is_empty() { None } else { Some(options.ica_eye_channel.trim().to_string()) };
        o.nepochs = options.ica_blink_epochs.max(2);
        o.blink_threshold = vec![options.ica_blink_threshold, options.ica_blink_threshold_floor];
        o.remove_ecg = options.ica_remove_ecg;
        if !options.ica_artefacts.is_empty() { o.other_artefacts = options.ica_artefacts.clone(); }
        o.other_threshold = vec![options.ica_other_threshold, options.ica_other_threshold_floor];
        o.fit_repair = options.ica_fit_asr.unwrap_or(true);
        o.fit_repair_cutoff = effective_ica_fit_cutoff;
        o.seed = options.ica_seed;
        o.epoch_samples = epoch_samples;
        eprintln!("PROGRESS 48 ICA ({}): blink detection, decomposition and ICLabel...", options.ica_method);
        let (clean, rep) = clean_ica(&target, &hp, &locs, rate, &o)?;
        for (k, &i) in good.iter().enumerate() {
            data[i] = clean[k].clone();
        }
        let stage = |s: &StageReport| serde_json::json!({
            "ran": s.ran, "components": s.components, "removed": s.removed, "removed_class": s.removed_class,
            "signals_lost": s.signals_lost, "note": s.note, "review": s.review,
        });
        for n in &rep.notes {
            if !n.starts_with("Blink detection filters saved trials independently") { warnings.push(n.clone()); }
        }
        if !rep.stage1.note.is_empty() { warnings.push(rep.stage1.note.clone()); }
        report["ica"] = serde_json::json!({
            "method": options.ica_method, "channels_used": good.iter().map(|&i| labels[i].clone()).collect::<Vec<_>>(),
            "notes": rep.notes, "eye_channel": rep.eye_chan, "blink_events": rep.blink_events, "blink_epochs": rep.blink_epochs_used,
            "blink_stage": stage(&rep.stage1), "other_stage": stage(&rep.stage2),
        });
    }

    if options.muscle_method == "bss_cca" {
        let good: Vec<usize> = (0..labels.len()).filter(|&i| !bad.contains(&labels[i].to_lowercase())).collect();
        if good.len() < 4 {
            return Err("BSS-CCA muscle cleaning needs at least 4 good channels".into());
        }
        eprintln!("PROGRESS 50 Muscle/motion cleaner (bss_cca)...");
        let rows: Vec<Vec<f64>> = good.iter().map(|&i| data[i].clone()).collect();
        let hp_rows: Vec<Vec<f64>> = if options.filter && options.low_hz >= 1.0 {
            rows.clone()
        } else {
            rows.par_iter().map(|ch| { let mut c = ch.clone(); fir_bandpass_custom(&mut c, rate, 1.0, 0.0, options.fir_taps); c }).collect()
        };
        let vopts = VariantOpts {
            muscle_method: "bss_cca".into(),
            bsscca_n_remove: options.bsscca_n_remove,
            bsscca_rho: options.bsscca_rho,
            seed: options.ica_seed,
            epoch_samples,
        };
        match extra_clean(&hp_rows, rate, &vopts) {
            Ok((clean, rep)) => {
                for (k, &i) in good.iter().enumerate() {
                    for t in 0..data[i].len() {
                        data[i][t] += clean[k][t] - hp_rows[k][t];
                    }
                }
                report["muscle"] = rep;
            }
            Err(e) => warnings.push(format!("Muscle cleaner (bss_cca) skipped: {e}")),
        }
    }

    if matches!(options.asr_mode.as_str(), "correct" | "reject") {
        let good: Vec<usize> = (0..labels.len()).filter(|&i| !bad.contains(&labels[i].to_lowercase())).collect();
        if good.len() < 2 {
            return Err("ASR needs at least 2 good channels".into());
        }
        eprintln!("PROGRESS 51 ASR ({}, cutoff {:.1})...", options.asr_mode, effective_asr_cutoff);
        let rows: Vec<Vec<f64>> = good.iter().map(|&i| data[i].clone()).collect();
        let hp_rows: Vec<Vec<f64>> = if options.filter && options.low_hz >= 1.0 {
            rows.clone()
        } else {
            rows.par_iter().map(|ch| {
                let mut c = ch.clone();
                let boundary = epoch_samples.unwrap_or(c.len()).max(1);
                for trial in c.chunks_mut(boundary) {
                    fir_bandpass_custom(trial, rate, 1.0, 0.0, options.fir_taps);
                }
                c
            }).collect()
        };
        let asr_epoch = if options.asr_mode == "correct" { epoch_samples } else { None };
        let (clean, outcome) = burst_repair_clean(&hp_rows, rate, &options.asr_mode, effective_asr_cutoff, asr_epoch)?;
        if options.asr_mode == "correct" {
            for (k, &i) in good.iter().enumerate() {
                for t in 0..data[i].len() {
                    data[i][t] += clean[k][t] - hp_rows[k][t];
                }
            }
        } else {
            keep_mask = outcome.keep_mask.clone();
        }
        report["asr"] = serde_json::json!({
            "mode": outcome.mode,
            "cutoff": outcome.cutoff,
            "samples_changed": outcome.samples_changed,
            "samples_total": outcome.samples_total,
            "changed_pct": outcome.changed_pct,
        });
    }

    Ok((report, keep_mask))
}

#[cfg(test)]
mod outcome_tests {
    use super::*;

    #[test]
    fn preprocessing_summary_populates_outcomes_metrics() {
        let fs = 250.0;
        let n = 2500;
        let labels: Vec<String> = ["Fp1", "Fp2", "F3", "F4", "C3", "C4", "ECG"]
            .iter()
            .map(|s| s.to_string())
            .collect();
        let mut channels = Vec::new();
        for ci in 0..labels.len() {
            let mut ch = Vec::with_capacity(n);
            for s in 0..n {
                let t = s as f64 / fs;
                let v = if labels[ci] == "C4" {
                    // Huge flat/noisy contrast to trigger bad channel or manual bad channel
                    0.0
                } else {
                    20.0 * (2.0 * PI * 10.0 * t + ci as f64 * 0.2).sin()
                        + 5.0 * (2.0 * PI * 50.0 * t).sin()
                };
                ch.push(v as f32);
            }
            channels.push(ch);
        }
        let mut rec = Recording {
            rate: fs,
            labels,
            channels,
            source_epoch_samples: None,
            epoch_labels: None,
        };
        let opts: PreprocessOptions = serde_json::from_value(serde_json::json!({
            "downsample": false,
            "filter": true,
            "low_hz": 1.0,
            "high_hz": 40.0,
            "notch_hz": 50.0,
            "badchannel": true,
            "gedai": false,
            "interpolate": true,
            "interpolate_require_surround": false,
            "reference_mode": "average"
        }))
        .unwrap();
        let tmp = std::env::temp_dir().join("ccs_outcome_test.ccseeg");
        let tmp_str = tmp.to_string_lossy().to_string();
        let summary = run(&mut rec, "synthetic.edf", &tmp_str, &opts).unwrap();
        let _ = std::fs::remove_file(&tmp);

        assert_eq!(summary.outcomes.input_channels_total, 7);
        assert_eq!(summary.outcomes.non_eeg_channels_removed, vec!["ECG".to_string()]);
        assert_eq!(summary.outcomes.input_eeg_channels, 6);
        assert_eq!(summary.outcomes.output_channels, 6);
        assert!(summary.outcomes.input_rms_uv > 10.0);
        assert!(summary.outcomes.output_rms_uv > 1.0);
        assert!(summary.outcomes.signal_change_nrmse_pct.is_some());
        assert!(summary.outcomes.signal_correlation_median.is_some());
        assert_eq!(summary.outcomes.interpolated_channels_count, summary.interpolated_channels.len());
        assert_eq!(summary.outcomes.output_range_max_uv > summary.outcomes.output_range_min_uv, true);
        assert!(summary.outcomes.signal_lost_pct >= 0.0);
    }

    #[test]
    fn mastoid_m1_m2_are_kept_and_canonicalized_to_tp9_tp10() {
        let mut rec = Recording {
            rate: 100.0,
            labels: vec![
                "Fp1".into(),
                "EEG M1-Ref".into(),
                "M2".into(),
                "ECG".into(),
            ],
            channels: vec![vec![1.0; 10], vec![2.0; 10], vec![3.0; 10], vec![4.0; 10]],
            source_epoch_samples: None,
            epoch_labels: None,
        };
        let (removed, renamed) = normalize_channel_set(&mut rec, &["ECG".to_string()]);
        assert_eq!(removed, vec!["ECG"]);
        assert_eq!(rec.labels, vec!["Fp1", "TP9", "TP10"]);
        assert_eq!(rec.channels.len(), 3);
        assert_eq!(
            renamed,
            vec![
                ("EEG M1-Ref".to_string(), "TP9".to_string()),
                ("M2".to_string(), "TP10".to_string()),
            ]
        );
    }

    #[test]
    fn mastoid_m1_m2_can_be_explicitly_excluded_and_do_not_collide_with_existing_tp9_tp10() {
        let mut rec = Recording {
            rate: 100.0,
            labels: vec!["Fp1".into(), "TP9".into(), "M1".into(), "M2".into()],
            channels: vec![vec![1.0; 10], vec![2.0; 10], vec![3.0; 10], vec![4.0; 10]],
            source_epoch_samples: None,
            epoch_labels: None,
        };
        let (removed, renamed) = normalize_channel_set(&mut rec, &["M2".to_string()]);
        assert_eq!(removed, vec!["M2"]);
        // TP9 already exists so M1 stays M1 instead of creating duplicate TP9
        assert_eq!(rec.labels, vec!["Fp1", "TP9", "M1"]);
        assert!(renamed.is_empty());
    }

    #[test]
    fn default_fir_keeps_delta_in_passband() {
        // Impulse response of the default 0.5-40 Hz FIR at 250 Hz, measured on a long impulse train.
        let rate = 250.0;
        let n = 60_000usize;
        let mut x = vec![0.0; n];
        x[n / 2] = 1.0;
        fir_bandpass_custom(&mut x, rate, 0.5, 40.0, 0);
        let gain = |f: f64| {
            let (mut re, mut im) = (0.0, 0.0);
            for (i, v) in x.iter().enumerate() {
                let w = 2.0 * std::f64::consts::PI * f * i as f64 / rate;
                re += v * w.cos();
                im -= v * w.sin();
            }
            20.0 * (re * re + im * im).sqrt().log10()
        };
        assert!(gain(1.0).abs() < 0.2, "1 Hz gain {}", gain(1.0));
        assert!(gain(0.5).abs() < 0.6, "0.5 Hz is the passband edge, got {}", gain(0.5));
        assert!(gain(0.25) < -3.0 && gain(0.25) > -9.0, "-6 dB point at 0.25 Hz, got {}", gain(0.25));
        assert!(gain(20.0).abs() < 0.1);
        // a short segment keeps the older, shorter kernel (no panic, still filters)
        let mut short = vec![1.0; 600];
        fir_bandpass_custom(&mut short, rate, 0.5, 40.0, 0);
        assert!(short.iter().all(|v| v.is_finite()));
    }
}

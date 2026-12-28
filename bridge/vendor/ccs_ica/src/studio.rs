//! High-level, in-memory cleaning API used by the CCS EEG Studio engine: blink-locked ICA stage + general ICA stage
//! (`runica` or Picard, ICLabel selection) with optional standard ASR reject screening on the ICA fit copy,
//! BSS-CCA muscle cleaning, and standalone standard ASR burst repair (`burst_repair.rs`).
//!
//! All data are `channels x samples` in microvolts.  The caller supplies the 1 Hz high-passed copy of the data
//! (`hp`) that ICA and ASR operate on.

use crate::autoremove::pop_subcomp;
use crate::blink::eyeblink_detection;
use crate::burst_repair::{
    apply_burst_repair, apply_burst_repair_trials, BurstMode, BurstRepairConfig, BurstRepairOutput,
    TrialBurstRepairOutput,
};
use crate::iclabel::{ChanLoc, Eeg};
use crate::linalg::*;
use crate::pipeline::{ica1_blink_ecg, ica2_other, Ica1Opts, Ica2Opts, IcaMethod};
use crate::rng::{NativeRng, Rng};

#[derive(Clone, Debug)]
pub struct StudioIcaOpts {
    pub method: IcaMethod,
    /// Run the blink-locked ICA stage (`accs_eyeblinkremoval`).
    pub blink_stage: bool,
    /// Eye channel for blink detection (case-insensitive label); `None` -> Fp1/Fp2/AFz/Fz/F7/F8/AF3/AF4, else first.
    pub eye_chan: Option<String>,
    pub nepochs: usize,
    pub nsteps: usize,
    pub blink_threshold: Vec<f64>,
    pub remove_ecg: bool,
    /// Run the second ICA stage (muscle / line noise / channel noise).
    pub other_stage: bool,
    pub other_artefacts: Vec<String>,
    pub other_threshold: Vec<f64>,
    pub maxcomp2rem: f64,
    pub maxsig2rem: f64,
    /// Apply standard ASR reject screening on the 1 Hz ICA fit copy only (default on).
    pub fit_repair: bool,
    /// Cutoff for standard ASR on the ICA fit copy (default 7.5; 7.5 ≈ 15 in EEGLAB).
    pub fit_repair_cutoff: f64,
    pub seed: u32,
    /// Trial length; temporal operations never bridge adjacent trials.
    pub epoch_samples: Option<usize>,
}

impl Default for StudioIcaOpts {
    fn default() -> Self {
        StudioIcaOpts {
            method: IcaMethod::Runica,
            blink_stage: true,
            eye_chan: None,
            nepochs: 20,
            nsteps: 50,
            blink_threshold: vec![0.99, 0.60],
            remove_ecg: true,
            other_stage: true,
            other_artefacts: vec!["Muscle".into(), "Line Noise".into(), "Channel Noise".into()],
            other_threshold: vec![0.99, 0.60],
            maxcomp2rem: 0.1,
            maxsig2rem: 0.3,
            fit_repair: true,
            fit_repair_cutoff: 7.5,
            seed: 1,
            epoch_samples: None,
        }
    }
}

#[derive(Clone, Debug, Default)]
pub struct StageReport {
    pub ran: bool,
    pub components: usize,
    /// 1-based indices of removed components.
    pub removed: Vec<usize>,
    /// Dominant ICLabel class of each removed component.
    pub removed_class: Vec<String>,
    pub signals_lost: f64,
    pub note: String,
    /// Retained decomposition and bounded display traces for post-cleaning review.
    pub review: serde_json::Value,
}

#[derive(Clone, Debug, Default)]
pub struct StudioIcaReport {
    pub blink_events: usize,
    pub blink_epochs_used: usize,
    pub eye_chan: String,
    pub stage1: StageReport,
    pub stage2: StageReport,
    pub notes: Vec<String>,
}

const CLASSES: [&str; 7] = ["Brain", "Muscle", "Eye", "Heart", "Line Noise", "Channel Noise", "Other"];

fn to_mat(rows: &[Vec<f64>]) -> Mat {
    let c = rows.len();
    let n = rows[0].len();
    Mat::from_fn(c, n, |i, j| rows[i][j])
}

fn from_mat(m: &Mat) -> Vec<Vec<f64>> {
    (0..m.nrows()).map(|i| m.row(i).iter().cloned().collect()).collect()
}

fn dominant_class(classif: &Mat, comp1: usize) -> String {
    let r = comp1 - 1;
    let mut best = 0;
    for k in 1..classif.ncols().min(7) {
        if classif[(r, k)] > classif[(r, best)] {
            best = k;
        }
    }
    CLASSES[best].to_string()
}

fn component_review(r: &crate::pipeline::StageResult, target: &Mat, srate: f64, epoch_samples: Option<usize>) -> serde_json::Value {
    let w = &r.ica.icaweights * &r.ica.icasphere;
    // Keep display activations across the full recording, including every saved trial.
    let n = target.ncols();
    let stride = ((srate / 200.0).ceil() as usize).max(1);
    let indices = &r.ica.icachansind;
    let epoch_size = epoch_samples.unwrap_or(n).max(1);
    let display_indices: Vec<usize> = (0..n).step_by(epoch_size).flat_map(|start| (start..(start+epoch_size).min(n)).step_by(stride)).collect();
    let traces: Vec<Vec<f64>> = (0..w.nrows()).map(|ic| display_indices.iter().map(|&t|
        (0..w.ncols()).map(|ch| w[(ic,ch)] * target[(indices[ch],t)]).sum()
    ).collect()).collect();
    serde_json::json!({
        "class_names": CLASSES,
        "probabilities": from_mat(&r.classifications),
        "mixing": from_mat(&r.ica.icawinv),
        "unmixing": from_mat(&w),
        "channel_indices": indices,
        "traces": traces,
        "trace_sample_rate": srate / stride as f64,
        "trace_start_seconds": 0.0,
        "trace_duration_seconds": n as f64 / srate,
        "epoch_duration_seconds": epoch_samples.map(|n| n as f64 / srate),
        "trace_points_per_epoch": epoch_samples.map(|n| n.div_ceil(stride)),
        "trace_note": "Full recording; display traces sampled at up to 200 Hz. ICA amplitude has arbitrary scale. Saved trials are shown separately.",
    })
}

fn removal_criteria(r: &crate::pipeline::StageResult, thresholds: &[f64], classes: &[String], max_components: f64, max_brain: f64) -> serde_json::Value {
    // Selection.final_threshold is decremented AFTER each test. Report the threshold actually tested.
    let applied = r.selection.final_threshold + if r.selection.iterations > 0 {0.0005} else {0.0};
    serde_json::json!({
        "target_classes": classes,
        "initial_threshold": thresholds[0], "floor_threshold": thresholds.get(1),
        "applied_threshold": applied, "comparison": ">=", "threshold_step": 0.0005,
        "iterations": r.selection.iterations,
        "max_component_fraction": max_components, "max_brain_probability_sum": max_brain,
        "accumulated_brain_probability": r.selection.signalslost,
        "explanation": "Remove components whose score for any targeted class meets the last tested threshold. The threshold decreases by 0.05 percentage points until the component-count limit, cumulative Brain-score limit, or threshold floor stops the search. Limits stop the search; they are not hard caps on the final removal count. Brain score is a classifier probability, not measured signal variance.",
    })
}

fn pick_eye_channel(locs: &[ChanLoc], wanted: &Option<String>) -> usize {
    // accs_CCScleaningpipeline: keep the requested channel if present, otherwise `intersect(lower(chanlist), candidates, 'stable')`
    // i.e. the first channel *in recording order* that is one of the candidates; else the first channel.
    if let Some(w) = wanted {
        if let Some(i) = locs.iter().position(|l| l.label.eq_ignore_ascii_case(w)) {
            return i;
        }
    }
    let cands = ["fp1", "fp2", "afz", "fz", "f7", "f8", "af3", "af4"];
    locs.iter().position(|l| cands.iter().any(|c| l.label.eq_ignore_ascii_case(c))).unwrap_or(0)
}

/// Blink-locked epochs (`[-1 1]` s, `round(2*srate)` samples) of the high-passed data, at most `nepochs`, random subset.
fn blink_epochs(hp: &Mat, events_1based: &[usize], srate: f64, nepochs: usize, epoch_samples: Option<usize>, rng: &mut dyn Rng) -> (Mat, usize, usize) {
    let pnts = epoch_samples.unwrap_or(usize::MAX).min((2.0 * srate).round() as usize);
    let half = (pnts / 2) as i64;
    let total = hp.ncols() as i64;
    let mut starts: Vec<usize> = vec![];
    if events_1based.is_empty() {
        // eeg_regepochs fallback: consecutive 2 s windows
        let mut s = 0usize;
        while s + pnts <= hp.ncols() {
            starts.push(s);
            s += pnts;
        }
    } else {
        for &e in events_1based {
            let mut s = e as i64 - 1 - half;
            if let Some(n) = epoch_samples {
                let first = ((e.saturating_sub(1) / n) * n) as i64;
                let last = (first + n as i64).min(total) - pnts as i64;
                if last < first { continue; }
                s = s.clamp(first, last);
            }
            if s >= 0 && s + pnts as i64 <= total {
                starts.push(s as usize);
            }
        }
    }
    if let Some(n) = epoch_samples { starts.retain(|&s| s / n == (s + pnts - 1) / n); }
    starts.sort_unstable(); starts.dedup();
    let trials = starts.len();
    let take = nepochs.min(trials);
    let perm = rng.randperm(trials);
    let mut out = Mat::zeros(hp.nrows(), take * pnts);
    for (k, &p) in perm.iter().take(take).enumerate() {
        for c in 0..hp.nrows() {
            for t in 0..pnts {
                out[(c, k * pnts + t)] = hp[(c, starts[p] + t)];
            }
        }
    }
    (out, pnts, take)
}

fn split_trials_mat(m: &Mat, epoch_samples: usize) -> Vec<Mat> {
    let n_ch = m.nrows();
    let total = m.ncols();
    let mut out = Vec::new();
    let mut start = 0usize;
    while start < total {
        let len = (total - start).min(epoch_samples);
        out.push(Mat::from_fn(n_ch, len, |r, c| m[(r, start + c)]));
        start += len;
    }
    out
}

fn concat_trials_mat(trials: &[Mat]) -> Mat {
    let n_ch = trials.first().map(Mat::nrows).unwrap_or(0);
    let total: usize = trials.iter().map(Mat::ncols).sum();
    let mut out = Mat::zeros(n_ch, total);
    let mut col = 0usize;
    for tr in trials {
        for c in 0..tr.ncols() {
            for r in 0..n_ch {
                out[(r, col + c)] = tr[(r, c)];
            }
        }
        col += tr.ncols();
    }
    out
}

fn reject_mask_for_fit(
    hpm: &Mat,
    srate: f64,
    cutoff: f64,
    epoch_samples: Option<usize>,
) -> Result<Vec<bool>, String> {
    let mut cfg = BurstRepairConfig::new(srate);
    cfg.cutoff = cutoff;
    cfg.mode = BurstMode::Reject;
    match epoch_samples {
        Some(ep) if ep > 0 && ep < hpm.ncols() => {
            let trials = split_trials_mat(hpm, ep);
            let refs: Vec<&Mat> = trials.iter().collect();
            match apply_burst_repair_trials(&refs, &cfg)? {
                TrialBurstRepairOutput::Rejected { drop_masks, .. } => {
                    Ok(drop_masks.into_iter().flatten().collect())
                }
                _ => unreachable!("BurstMode::Reject must return Rejected"),
            }
        }
        _ => match apply_burst_repair(hpm, &cfg)? {
            BurstRepairOutput::Rejected { drop_mask, .. } => Ok(drop_mask),
            _ => unreachable!("BurstMode::Reject must return Rejected"),
        },
    }
}

fn select_columns_mat(m: &Mat, keep_mask: &[bool]) -> Mat {
    let keep_count = keep_mask.iter().filter(|&&k| k).count();
    let mut out = Mat::zeros(m.nrows(), keep_count);
    let mut col = 0usize;
    for (t, &keep) in keep_mask.iter().enumerate() {
        if keep {
            for r in 0..m.nrows() {
                out[(r, col)] = m[(r, t)];
            }
            col += 1;
        }
    }
    out
}

/// Summary reported by standalone standard ASR (`burst_repair_clean`).
#[derive(Clone, Debug)]
pub struct BurstOutcome {
    pub mode: String,
    pub cutoff: f64,
    pub samples_total: usize,
    pub samples_changed: usize,
    pub changed_pct: f64,
    pub keep_mask: Option<Vec<bool>>,
}

/// Run standalone standard (Euclidean) ASR on a 1 Hz high-passed `channels x samples` matrix.
///
/// Saved trials (when `epoch_samples` splits the recording) are calibrated from per-trial
/// windows and repaired independently without bridging two trials.
pub fn burst_repair_clean(
    hp: &[Vec<f64>],
    srate: f64,
    mode: &str,
    cutoff: f64,
    epoch_samples: Option<usize>,
) -> Result<(Vec<Vec<f64>>, BurstOutcome), String> {
    if hp.len() < 2 {
        return Err("ASR needs at least 2 good channels".into());
    }
    let samples_total = hp[0].len();
    if samples_total == 0 {
        return Err("ASR cannot run on empty data".into());
    }
    if hp.iter().any(|ch| ch.len() != samples_total) {
        return Err("ASR channel length mismatch".into());
    }
    let mat = to_mat(hp);
    let mut cfg = BurstRepairConfig::new(srate);
    cfg.cutoff = cutoff;
    let is_multi = epoch_samples.is_some_and(|ep| ep > 0 && ep < samples_total);
    match mode {
        "correct" => {
            cfg.mode = BurstMode::Correct;
            let repaired = if is_multi {
                let trials = split_trials_mat(&mat, epoch_samples.unwrap());
                let refs: Vec<&Mat> = trials.iter().collect();
                match apply_burst_repair_trials(&refs, &cfg)? {
                    TrialBurstRepairOutput::Corrected { trials, .. } => concat_trials_mat(&trials),
                    _ => unreachable!("BurstMode::Correct must return Corrected"),
                }
            } else {
                match apply_burst_repair(&mat, &cfg)? {
                    BurstRepairOutput::Corrected { data, .. } => data,
                    _ => unreachable!("BurstMode::Correct must return Corrected"),
                }
            };
            let mut changed = 0usize;
            for t in 0..samples_total {
                if (0..mat.nrows()).any(|r| (repaired[(r, t)] - mat[(r, t)]).abs() > 1e-12) {
                    changed += 1;
                }
            }
            let pct = (changed as f64 / samples_total as f64) * 100.0;
            Ok((
                from_mat(&repaired),
                BurstOutcome {
                    mode: "correct".into(),
                    cutoff,
                    samples_total,
                    samples_changed: changed,
                    changed_pct: pct,
                    keep_mask: None,
                },
            ))
        }
        "reject" => {
            cfg.mode = BurstMode::Reject;
            let drop_mask: Vec<bool> = if is_multi {
                let trials = split_trials_mat(&mat, epoch_samples.unwrap());
                let refs: Vec<&Mat> = trials.iter().collect();
                match apply_burst_repair_trials(&refs, &cfg)? {
                    TrialBurstRepairOutput::Rejected { drop_masks, .. } => {
                        drop_masks.into_iter().flatten().collect()
                    }
                    _ => unreachable!("BurstMode::Reject must return Rejected"),
                }
            } else {
                match apply_burst_repair(&mat, &cfg)? {
                    BurstRepairOutput::Rejected { drop_mask, .. } => drop_mask,
                    _ => unreachable!("BurstMode::Reject must return Rejected"),
                }
            };
            let keep_mask: Vec<bool> = drop_mask.iter().map(|&d| !d).collect();
            let kept = keep_mask.iter().filter(|&&k| k).count();
            if kept == 0 {
                return Err("ASR reject would drop all samples".into());
            }
            let dropped = samples_total - kept;
            let pct = (dropped as f64 / samples_total as f64) * 100.0;
            Ok((
                hp.to_vec(),
                BurstOutcome {
                    mode: "reject".into(),
                    cutoff,
                    samples_total,
                    samples_changed: dropped,
                    changed_pct: pct,
                    keep_mask: Some(keep_mask),
                },
            ))
        }
        other => Err(format!("unknown ASR mode '{other}'")),
    }
}

/// Two-stage ICA cleaning.  `target` = data to be cleaned, `hp` = its 1 Hz high-passed copy, `locs` the per-channel
/// ICLabel locations (every channel must have one).
pub fn clean_ica(target: &[Vec<f64>], hp: &[Vec<f64>], locs: &[ChanLoc], srate: f64, o: &StudioIcaOpts) -> Result<(Vec<Vec<f64>>, StudioIcaReport), String> {
    let c = target.len();
    if c < 4 {
        return Err("ICA needs at least 4 channels".into());
    }
    if locs.len() != c || hp.len() != c {
        return Err("channel/location count mismatch".into());
    }
    if locs.iter().any(|l| l.theta.is_none() || l.radius.is_none()) {
        return Err("ICA/ICLabel needs a scalp position for every channel".into());
    }
    let mut rng = NativeRng::new(o.seed);
    let mut rep = StudioIcaReport::default();
    let mut data = to_mat(target);
    let mut hpm = to_mat(hp);

    if o.blink_stage {
        let eye = pick_eye_channel(locs, &o.eye_chan);
        rep.eye_chan = locs[eye].label.clone();
        let mut events = Vec::new();
        let boundary = o.epoch_samples.unwrap_or(target[eye].len());
        eprintln!("PROGRESS 47 ICA: blink detection within {} saved trial(s)", target[eye].len().div_ceil(boundary));
        let trial_filter = if o.epoch_samples.is_some() {
            rep.notes.push("Blink detection filters saved trials independently with within-trial reflection for short windows; event times and boundaries are retained".into());
            Some(crate::blink::eegfilt_coefficients(srate, 1.5, 15.0)?)
        } else { None };
        for (trial, samples) in target[eye].chunks(boundary).enumerate() {
            let groups = if let Some(ref b) = trial_filter {
                crate::blink::eyeblink_detection_epoch(samples, srate, b)?
            } else { eyeblink_detection(samples, srate)? };
            events.extend(groups.iter().flatten().map(|&e| e + trial * boundary));
        }
        rep.blink_events = events.len();
        let (epochs, pnts, trials) = blink_epochs(&hpm, &events, srate, o.nepochs, o.epoch_samples, &mut rng);
        rep.blink_epochs_used = trials;
        if trials < 2 {
            rep.stage1.note = "too few blink epochs; blink ICA skipped".into();
        } else {
            let mut o1 = Ica1Opts::default();
            o1.method = o.method;
            o1.nsteps = o.nsteps;
            o1.threshold = o.blink_threshold.clone();
            o1.removeecg = o.remove_ecg;
            eprintln!("PROGRESS 48 ICA pass 1/{}: eye/ECG fitting and ICLabel", if o.other_stage {2} else {1});
            let r = ica1_blink_ecg(&epochs, pnts, trials, srate, locs, &data, &o1, &mut rng)?;
            rep.stage1 = StageReport {
                ran: true,
                components: r.ica.icaweights.nrows(),
                removed: r.selection.comp2remove.clone(),
                removed_class: r.selection.comp2remove.iter().map(|&k| dominant_class(&r.classifications, k)).collect(),
                signals_lost: r.selection.signalslost,
                note: String::new(),
                review: {
                    let mut v = component_review(&r, &data, srate, o.epoch_samples);
                    let mut classes = vec!["Eye".to_string()];
                    if o.remove_ecg { classes.push("Heart".to_string()); }
                    v["criteria"] = removal_criteria(&r, &o.blink_threshold, &classes, 0.1, 0.4);
                    v
                },
            };
            if !r.selection.comp2remove.is_empty() {
                // the cleaning is a linear projection, so applying it to the high-passed copy equals high-passing the cleaned data
                let (hp_clean, _, _) = pop_subcomp(&hpm, &r.ica.icaweights, &r.ica.icasphere, &r.ica.icawinv, &r.ica.icachansind, &r.selection.comp2remove)?;
                data = r.clean;
                hpm = hp_clean;
            }
        }
    }

    if o.other_stage {
        eprintln!(
            "PROGRESS 49 ICA: prepare fit copy (standard ASR reject {}; original output samples retained)",
            if o.fit_repair { "on" } else { "off" }
        );
        let fit = if o.fit_repair {
            let min_keep = (10.0 * srate).round() as usize;
            match reject_mask_for_fit(&hpm, srate, o.fit_repair_cutoff, o.epoch_samples) {
                Ok(drop_mask) => {
                    let keep_mask: Vec<bool> = drop_mask.iter().map(|&d| !d).collect();
                    let kept = keep_mask.iter().filter(|&&k| k).count();
                    let total = hpm.ncols();
                    if kept < min_keep {
                        rep.notes.push(format!(
                            "ICA fit ASR rejected too many samples ({kept}/{total} kept, < 10 s remaining); using unrejected fit copy"
                        ));
                        hpm.clone()
                    } else {
                        let rejected = total - kept;
                        if rejected > 0 {
                            rep.notes.push(format!(
                                "ICA fit ASR excluded {rejected}/{total} sample(s) (cutoff {:.1}); original output samples retained",
                                o.fit_repair_cutoff
                            ));
                            select_columns_mat(&hpm, &keep_mask)
                        } else {
                            hpm.clone()
                        }
                    }
                }
                Err(e) => {
                    rep.notes.push(format!(
                        "ICA fit ASR skipped ({e}); using unrejected fit copy"
                    ));
                    hpm.clone()
                }
            }
        } else {
            hpm.clone()
        };
        let mut o2 = Ica2Opts::default();
        o2.method = o.method;
        o2.threshold = o.other_threshold.clone();
        o2.artefacts = o.other_artefacts.clone();
        o2.maxcomp2rem = o.maxcomp2rem;
        o2.maxsig2rem = o.maxsig2rem;
        let target_eeg = Eeg {
            data: data.clone(),
            pnts: data.ncols(),
            trials: 1,
            srate,
            chanlocs: locs.to_vec(),
            icaweights: Mat::zeros(0, 0),
            icasphere: Mat::zeros(0, 0),
            icawinv: Mat::zeros(0, 0),
            icachansind: vec![],
            reference: "common".to_string(),
        };
        eprintln!("PROGRESS 50 ICA pass {}/{}: general artifact fitting and ICLabel", if o.blink_stage {2} else {1}, if o.blink_stage {2} else {1});
        let r = ica2_other(&fit, &target_eeg, &o2, &mut rng)?;
        rep.stage2 = StageReport {
            ran: true,
            components: r.ica.icaweights.nrows(),
            removed: r.selection.comp2remove.clone(),
            removed_class: r.selection.comp2remove.iter().map(|&k| dominant_class(&r.classifications, k)).collect(),
            signals_lost: r.selection.signalslost,
            note: String::new(),
            review: {
                let mut v = component_review(&r, &data, srate, o.epoch_samples);
                v["criteria"] = removal_criteria(&r, &o.other_threshold, &o.other_artefacts, o.maxcomp2rem, o.maxsig2rem);
                v
            },
        };
        data = r.clean;
    }
    Ok((from_mat(&data), rep))
}

/// Options for BSS-CCA muscle / motion cleaning as exposed in the CCS_EEGStudio preprocessing step.
#[derive(Clone, Debug)]
pub struct VariantOpts {
    /// "" | "bss_cca"
    pub muscle_method: String,
    pub bsscca_n_remove: usize,
    pub bsscca_rho: f64,
    pub seed: u32,
    /// Trial length; temporal operations never bridge adjacent trials.
    pub epoch_samples: Option<usize>,
}

impl Default for VariantOpts {
    fn default() -> Self {
        VariantOpts {
            muscle_method: String::new(),
            bsscca_n_remove: 3,
            bsscca_rho: 0.0,
            seed: 1,
            epoch_samples: None,
        }
    }
}

/// Muscle / motion artefact cleaner (BSS-CCA, mne-denoise BSD-3-Clause).
pub fn extra_clean(data: &[Vec<f64>], _srate: f64, v: &VariantOpts) -> Result<(Vec<Vec<f64>>, serde_json::Value), String> {
    use crate::bss_cca::*;
    let input = data.to_vec();
    match v.muscle_method.as_str() {
        "bss_cca" => {
            let o = if v.bsscca_n_remove > 0 {
                BssCcaOpts { lag: 1, n_remove: Some(v.bsscca_n_remove), rho_threshold: None }
            } else {
                BssCcaOpts { lag: 1, n_remove: None, rho_threshold: Some(v.bsscca_rho) }
            };
            let (y, rep) = bss_cca(&input, &o)?;
            let lo: Vec<f64> = rep.rho.iter().rev().take(5).cloned().collect();
            Ok((y, serde_json::json!({"method": "bss_cca", "removed": rep.removed, "components": rep.rho.len(), "lowest_rho": lo})))
        }
        other => Err(format!("unknown muscle method '{other}'")),
    }
}

#[cfg(test)]
mod epoch_boundary_tests {
    use super::*;
    #[test]
    fn blink_training_windows_never_span_trials() {
        let hp = Mat::from_fn(4, 600, |_, t| (t / 150) as f64);
        let mut rng = NativeRng::new(1);
        let (epochs, points, trials) = blink_epochs(&hp, &[76, 151, 226, 301, 376, 451, 526], 100., 20, Some(150), &mut rng);
        assert_eq!(points, 150);
        assert!(trials >= 2);
        for trial in 0..trials {
            let first = epochs[(0, trial * points)];
            for t in 0..points { assert_eq!(epochs[(0, trial * points + t)], first); }
        }
    }

    #[test]
    fn ica_fit_asr_fallback_when_under_10s_remains() {
        let srate = 100.0;
        let n = 1200; // 12 s total: aggressive cutoff drops > 2 s -> < 10 s remaining
        let hpm = Mat::from_fn(4, n, |c, t| {
            let burst = if t >= 200 && t < 1000 { 200.0 } else { 1.0 };
            burst * (t as f64 * 0.25 + c as f64 * 0.5).sin()
        });
        let drop_mask = reject_mask_for_fit(&hpm, srate, 1.0, None).unwrap();
        let kept = drop_mask.iter().filter(|&&d| !d).count();
        let min_keep = (10.0 * srate).round() as usize;
        assert!(kept < min_keep, "expected < 10 s kept, got {kept}/{n}");
    }

    #[test]
    fn burst_repair_clean_correct_and_trials_do_not_bridge() {
        let srate = 250.0;
        let ep = 2000usize; // 8 s per trial
        let total = ep * 2;
        let mut rng = NativeRng::new(0x1357_2468);
        let mut hp = vec![vec![0.0_f64; total]; 6];
        for c in 0..6 {
            let ws = rng.rand(total);
            let mut state = 0.0_f64;
            for t in 0..total {
                let w = (ws[t] - 0.5) * 2.0;
                state = 0.85 * state + w;
                hp[c][t] = state + 0.5 * (2.0 * std::f64::consts::PI * 10.0 * (t as f64 / srate) + c as f64 * 0.4).sin();
            }
        }
        let trial2_before: Vec<Vec<f64>> = hp.iter().map(|ch| ch[ep..].to_vec()).collect();
        // Inject a large AC burst right at the trailing edge of trial 1.
        for t in (ep - 100)..ep {
            let burst = 40.0 * (2.0 * std::f64::consts::PI * 20.0 * (t as f64 / srate)).sin();
            hp[0][t] += burst;
            hp[1][t] -= 0.8 * burst;
        }
        let (repaired, outcome) = burst_repair_clean(&hp, srate, "correct", 10.0, Some(ep)).unwrap();
        assert_eq!(repaired[0].len(), total);
        assert_eq!(outcome.mode, "correct");
        assert!(outcome.samples_changed > 0);
        // Trial 2 must be untouched by the burst at the end of trial 1.
        let trial2_diff: f64 = (0..6)
            .flat_map(|c| repaired[c][ep..].iter().zip(trial2_before[c].iter()).map(|(a, b)| (a - b).abs()))
            .fold(0.0, f64::max);
        assert!(trial2_diff < 1e-12, "trial 2 changed by {trial2_diff}");
    }
}

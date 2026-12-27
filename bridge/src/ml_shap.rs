// bridge/src/ml_shap.rs
//
// High-performance Rust ML, Out-of-Sample Exact TreeSHAP, Ledoit-Wolf
// Crossnobis RDM, Classical 2D MDS, and Rayon-parallelized Block Permutation
// Testing backend for CCS_EEGStudio.

use std::collections::{HashMap, HashSet};
use std::fs::{self, File};
use std::io::{BufRead, BufReader, Write};
use std::path::Path;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::Instant;

use nalgebra::{DMatrix, SymmetricEigen};
use rand::prelude::*;
use rayon::prelude::*;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Deserialize)]
pub struct MlShapJob {
    #[serde(default = "default_mode")]
    pub analysis_mode: String,
    pub output_dir: String,
    #[serde(default = "default_spatial")]
    pub spatial_mode: String,
    #[serde(default = "default_blocks")]
    pub n_blocks: usize,
    #[serde(default = "default_perms")]
    pub n_perms: usize,
    pub subjects: Vec<SubjectInput>,
}

fn default_mode() -> String {
    "single_subject".to_string()
}
fn default_spatial() -> String {
    "4_region".to_string()
}
fn default_blocks() -> usize {
    5
}
fn default_perms() -> usize {
    200
}

#[derive(Debug, Clone, Deserialize)]
pub struct SubjectInput {
    pub sub_id: String,
    pub recordings: Vec<RecordingInput>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct RecordingInput {
    pub csv_path: String,
    #[serde(default)]
    pub markers: Vec<MarkerInput>,
    pub segments: Vec<SegmentInput>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct MarkerInput {
    pub description: String,
    #[serde(default)]
    pub r#type: String,
    pub start_seconds: f64,
}

#[derive(Debug, Clone, Deserialize)]
pub struct SegmentInput {
    pub state: String,
    #[serde(default = "default_seg_mode")]
    pub mode: String,
    pub start_s: Option<f64>,
    pub end_s: Option<f64>,
    pub marker_desc: Option<String>,
    pub offset_start_s: Option<f64>,
    pub offset_end_s: Option<f64>,
    pub occurrence: Option<usize>,
}

fn default_seg_mode() -> String {
    "manual".to_string()
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MlModelMetrics {
    pub model: String,
    pub balanced_accuracy: f64,
    pub macro_f1: f64,
    pub macro_ovr_auc: f64,
    pub block_perm_p: Option<f64>,
    pub chance_level: f64,
    pub confusion_matrix: Vec<Vec<usize>>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MlPairwiseContrast {
    #[serde(rename = "state_A")]
    pub state_a: String,
    #[serde(rename = "state_B")]
    pub state_b: String,
    pub rms_z_shift: f64,
    pub crossnobis_d: f64,
    pub sum_abs_g: f64,
    pub pairwise_auc_mean: f64,
    pub n_fdr_sig: usize,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MlFeatureSignature {
    pub feature: String,
    pub region: String,
    pub family: String,
    pub hedges_g: f64,
    pub signed_shap_rf: f64,
    pub abs_shap: f64,
    pub p_value: f64,
    pub q_value: f64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MlSubjectResult {
    pub sub_id: String,
    pub n_epochs: usize,
    pub n_features: usize,
    pub states: Vec<String>,
    pub epoch_counts: HashMap<String, usize>,
    pub models: Vec<MlModelMetrics>,
    pub pairwise: Vec<MlPairwiseContrast>,
    pub rdm_matrix: Vec<Vec<f64>>,
    pub mds_coords: Vec<Vec<f64>>,
    #[serde(default)]
    pub mds_r2: f64,
    #[serde(default)]
    pub mds_stress1: f64,
    pub top_markers: HashMap<String, Vec<MlFeatureSignature>>,
    #[serde(default)]
    pub pairwise_markers: HashMap<String, Vec<MlFeatureSignature>>,
    pub region_labels: Vec<String>,
    pub family_labels: Vec<String>,
    pub region_family_shap: Vec<Vec<f64>>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MlShapResult {
    pub engine: String,
    pub analysis_mode: String,
    pub spatial_mode: String,
    pub n_blocks: usize,
    pub n_perms: usize,
    pub states: Vec<String>,
    pub n_subjects: usize,
    pub elapsed_s: f64,
    pub output_dir: String,
    pub subjects: Vec<MlSubjectResult>,
    pub group_rdm: Vec<Vec<f64>>,
    pub group_mds_coords: Vec<Vec<f64>>,
    #[serde(default)]
    pub group_mds_r2: f64,
    #[serde(default)]
    pub group_mds_stress1: f64,
    pub exported_files: Vec<String>,
}

fn emit_progress(progress: f64, message: &str) {
    let payload = serde_json::json!({
        "progress": progress.clamp(0.0, 1.0),
        "message": message,
    });
    let mut err = std::io::stderr().lock();
    let _ = writeln!(err, "{payload}");
    let _ = err.flush();
}

fn finite_or(v: f64, fallback: f64) -> f64 {
    if v.is_finite() { v } else { fallback }
}

fn infer_brain_region(channel: &str) -> &'static str {
    let u = channel.trim().to_ascii_uppercase();
    match u.as_str() {
        "FP1" | "FP2" | "F7" | "F3" | "FZ" | "F4" | "F8" | "FT9" | "FT10" | "AF3" | "AF4"
        | "AF7" | "AF8" => "Frontal",
        "FC5" | "FC1" | "FC2" | "FC6" | "C3" | "CZ" | "C4" | "T7" | "T8" => "Central",
        "CP5" | "CP1" | "CP2" | "CP6" | "P7" | "P3" | "PZ" | "P4" | "P8" | "TP9" | "TP10" => {
            "Parietal"
        }
        "O1" | "OZ" | "O2" | "PO3" | "PO4" | "PO7" | "PO8" => "Occipital",
        _ => {
            if u.starts_with("FP")
                || u.starts_with("AF")
                || u.starts_with("FT")
                || (u.starts_with('F') && !u.starts_with("FC"))
            {
                "Frontal"
            } else if (u.starts_with("FC") || u.starts_with('C') || u.starts_with('T'))
                && !u.starts_with("CP")
                && !u.starts_with("TP")
            {
                "Central"
            } else if u.starts_with("CP")
                || u.starts_with("TP")
                || (u.starts_with('P') && !u.starts_with("PO"))
            {
                "Parietal"
            } else if u.starts_with("PO") || u.starts_with('O') || u.starts_with('I') {
                "Occipital"
            } else {
                "Other"
            }
        }
    }
}

fn infer_feature_family(feat_name: &str) -> &'static str {
    let raw = feat_name.trim();
    let no_reg = raw.split("__").last().unwrap_or(raw);
    let base = no_reg.split(" [").next().unwrap_or(no_reg).trim();
    let l = base.to_ascii_lowercase();
    if l.starts_with("conn_")
        || l.contains("wpli")
        || l.contains("dwpli")
        || l.contains("pli")
        || l.contains("coh")
        || l.contains("plv")
        || l.contains("aec")
        || l.contains("conn_mic")
    {
        "Connectivity"
    } else if l == "acw"
        || l == "dfa_nonlinear"
        || l.contains("dfa")
        || l.contains("fei")
        || l.contains("hurst")
    {
        "Timescale"
    } else if l.ends_with("_nonlinear")
        || l.contains("entrop")
        || l.contains("lz")
        || l.contains("hjorth")
        || l.contains("higuchi")
        || l.contains("petrosian")
        || l.contains("katz")
        || l.contains("complexity")
    {
        "Complexity"
    } else if matches!(
        l.as_str(),
        "offset_fooof"
            | "exponent_fooof"
            | "error_fooof"
            | "r_squared_fooof"
            | "intercept_irasa"
            | "irasa_exponent"
            | "slope_irasa"
            | "rsquared_irasa"
    ) || l.contains("aperiodic")
        || l.contains("offset_")
        || l.contains("exponent")
        || l.contains("intercept_irasa")
        || l.contains("slope_irasa")
        || l.contains("rsquared")
        || l.contains("r_squared")
    {
        "Aperiodic"
    } else if l.ends_with("_fooof") || l.contains("fooof") {
        "Oscillatory_FOOOF"
    } else if l.ends_with("_irasa") || l.contains("irasa") {
        "Oscillatory_IRASA"
    } else if l.ends_with("_psd")
        || matches!(
            l.as_str(),
            "iaf_hz" | "theta_freqsliding_hz" | "alpha_freqsliding_hz"
        )
        || l.contains("psd")
        || l.contains("power")
        || l.contains("ratio")
        || l.contains("peak")
        || l.contains("iaf")
        || l.contains("alpha")
        || l.contains("beta")
        || l.contains("gamma")
        || l.contains("theta")
        || l.contains("delta")
    {
        "Oscillatory_PSD"
    } else {
        "Other"
    }
}

fn format_window_tag(w_s: f64) -> String {
    if (w_s - w_s.round()).abs() < 1e-3 {
        format!("{}s", w_s.round() as i64)
    } else {
        let s = format!("{w_s:.2}");
        let trimmed = s.trim_end_matches('0').trim_end_matches('.');
        format!("{trimmed}s")
    }
}

fn is_meta_col(name: &str) -> bool {
    matches!(
        name.trim().to_ascii_lowercase().as_str(),
        "chan"
            | "epoch"
            | "epoch_label"
            | "filename"
            | "subjid"
            | "sessn"
            | "condn"
            | "bin_idx"
            | "bin_start_s"
            | "bin_end_s"
            | "mode"
            | "epoch_start_s"
            | "epoch_end_s"
            | "analysis_window_s"
            | "dfa_window_s"
            | "dfa_context_start_s"
            | "dfa_context_end_s"
            | "dfa_fei_window_s"
            | "dfa_fei_context_start_s"
            | "dfa_fei_context_end_s"
            | "connectivity_settings"
            | "event_markers"
    )
}

fn split_csv_line(line: &str) -> Vec<String> {
    if !line.contains('"') {
        return line.split(',').map(|s| s.trim().to_string()).collect();
    }
    let mut fields = Vec::new();
    let mut cur = String::new();
    let mut in_quotes = false;
    let mut chars = line.chars().peekable();
    while let Some(ch) = chars.next() {
        if ch == '"' {
            if in_quotes && chars.peek() == Some(&'"') {
                cur.push('"');
                chars.next();
            } else {
                in_quotes = !in_quotes;
            }
        } else if ch == ',' && !in_quotes {
            fields.push(cur.trim().to_string());
            cur.clear();
        } else {
            cur.push(ch);
        }
    }
    fields.push(cur.trim().to_string());
    fields
}

fn resolve_segment_window(seg: &SegmentInput, markers: &[MarkerInput]) -> Option<(f64, f64)> {
    if seg.mode == "manual" {
        let a = seg.start_s.unwrap_or(0.0);
        let b = seg.end_s.unwrap_or(60.0);
        let lo = a.min(b);
        let hi = a.max(b);
        if hi > lo { Some((lo, hi)) } else { None }
    } else {
        let target = seg.marker_desc.as_deref().unwrap_or("").trim();
        let hits: Vec<&MarkerInput> = markers
            .iter()
            .filter(|m| m.description.trim() == target)
            .collect();
        if hits.is_empty() {
            return None;
        }
        let occ = seg.occurrence.unwrap_or(0).min(hits.len() - 1);
        let t = hits[occ].start_seconds;
        let o0 = seg.offset_start_s.unwrap_or(-120.0);
        let o1 = seg.offset_end_s.unwrap_or(0.0);
        let a = t + o0;
        let b = t + o1;
        let lo = a.min(b);
        let hi = a.max(b);
        if hi > lo { Some((lo, hi)) } else { None }
    }
}

struct ExtractedDataset {
    sub_id: String,
    x: Vec<Vec<f64>>, // N × P
    y: Vec<usize>,    // N
    state_names: Vec<String>,
    feature_names: Vec<String>,
    feature_regions: Vec<String>,
    feature_families: Vec<String>,
}

fn extract_subject_dataset(sub: &SubjectInput, spatial_mode: &str) -> Result<ExtractedDataset, String> {
    use std::collections::BTreeMap;

    let mut state_order: Vec<String> = Vec::new();
    let mut state_idx_map: HashMap<String, usize> = HashMap::new();

    let mut col_keys: Vec<String> = Vec::new();
    let mut col_key_to_idx: HashMap<String, usize> = HashMap::new();
    let mut col_feat: Vec<String> = Vec::new();
    let mut col_reg: Vec<String> = Vec::new();
    let mut col_fam: Vec<String> = Vec::new();

    let mut reg_names: Vec<String> = Vec::new();
    let mut reg_name_to_idx: HashMap<String, usize> = HashMap::new();

    let mut row_maps: Vec<HashMap<usize, f64>> = Vec::new();
    let mut row_cnts: Vec<HashMap<usize, usize>> = Vec::new();
    let mut row_state: Vec<usize> = Vec::new();
    let mut row_start_s: Vec<f64> = Vec::new();

    struct EpochBucket {
        t0: f64,
        t1: f64,
        sums: HashMap<(usize, usize), f64>, // (local_feat_idx, reg_idx)
        cnts: HashMap<(usize, usize), usize>,
    }

    for (ri, rec) in sub.recordings.iter().enumerate() {
        if !Path::new(&rec.csv_path).exists() {
            continue;
        }
        let mut resolved_segs: Vec<(usize, f64, f64)> = Vec::new();
        for seg in &rec.segments {
            let st = seg.state.trim();
            if st.is_empty() {
                continue;
            }
            if let Some((s, e)) = resolve_segment_window(seg, &rec.markers) {
                let s_idx = if let Some(&idx) = state_idx_map.get(st) {
                    idx
                } else {
                    let idx = state_order.len();
                    state_idx_map.insert(st.to_string(), idx);
                    state_order.push(st.to_string());
                    idx
                };
                resolved_segs.push((s_idx, s, e));
            }
        }
        if resolved_segs.is_empty() {
            continue;
        }

        let file = File::open(&rec.csv_path)
            .map_err(|e| format!("Failed opening {}: {e}", rec.csv_path))?;
        let mut reader = BufReader::with_capacity(512 * 1024, file);
        let mut header_line = String::new();
        if reader.read_line(&mut header_line).map_err(|e| e.to_string())? == 0 {
            continue;
        }
        let header = split_csv_line(&header_line);
        let chan_idx = match header.iter().position(|h| h == "Chan") {
            Some(i) => i,
            None => continue,
        };
        let epoch_idx = match header.iter().position(|h| h == "Epoch") {
            Some(i) => i,
            None => continue,
        };
        let start_idx = header.iter().position(|h| h == "epoch_start_s");
        let end_idx = header.iter().position(|h| h == "epoch_end_s");
        let win_idx = header
            .iter()
            .position(|h| h.eq_ignore_ascii_case("Analysis_Window_s"));

        let mut feat_cols: Vec<(usize, String)> = Vec::new();
        for (i, h) in header.iter().enumerate() {
            let t = h.trim();
            if !t.is_empty() && !is_meta_col(t) {
                feat_cols.push((i, t.to_string()));
            }
        }
        if feat_cols.is_empty() {
            continue;
        }

        // Group epochs cleanly by (win_ms, epoch_num) so multiple windows never overwrite each other
        let mut buckets_by_win: BTreeMap<i64, Vec<EpochBucket>> = BTreeMap::new();
        let mut bucket_pos: HashMap<(i64, i64), usize> = HashMap::new();
        let mut line_buf = String::new();

        while reader.read_line(&mut line_buf).map_err(|e| e.to_string())? > 0 {
            let line = line_buf.trim_end_matches(['\r', '\n']);
            if !line.is_empty() {
                let fields = split_csv_line(line);
                if fields.len() > chan_idx && fields.len() > epoch_idx {
                    if let Ok(ep) = fields[epoch_idx].trim().parse::<i64>() {
                        let t0 = start_idx
                            .and_then(|idx| fields.get(idx))
                            .and_then(|v| v.trim().parse::<f64>().ok())
                            .unwrap_or(ep as f64 * 2.0);
                        let w_s = win_idx
                            .and_then(|idx| fields.get(idx))
                            .and_then(|v| v.trim().parse::<f64>().ok())
                            .filter(|w| w.is_finite() && *w > 0.0)
                            .unwrap_or(0.0);
                        let t1 = end_idx
                            .and_then(|idx| fields.get(idx))
                            .and_then(|v| v.trim().parse::<f64>().ok())
                            .unwrap_or(t0 + if w_s > 0.0 { w_s } else { 2.0 });
                        let win_ms = if w_s > 0.0 {
                            (w_s * 1000.0).round() as i64
                        } else {
                            0
                        };

                        // Keep row if [t0, t1] overlaps any segment (or midpoint inside)
                        let overlaps_any = resolved_segs
                            .iter()
                            .any(|&(_, s0, s1)| t1 > s0 - 1e-6 && t0 < s1 + 1e-6);
                        if overlaps_any {
                            let ch = fields[chan_idx].trim();
                            let reg = if spatial_mode == "per_channel" {
                                ch.to_string()
                            } else {
                                infer_brain_region(ch).to_string()
                            };
                            if !(spatial_mode == "4_region" && reg == "Other") {
                                let reg_id = if let Some(&id) = reg_name_to_idx.get(&reg) {
                                    id
                                } else {
                                    let id = reg_names.len();
                                    reg_name_to_idx.insert(reg.clone(), id);
                                    reg_names.push(reg);
                                    id
                                };

                                let vec_for_win = buckets_by_win.entry(win_ms).or_default();
                                let b_idx = *bucket_pos.entry((win_ms, ep)).or_insert_with(|| {
                                    let idx = vec_for_win.len();
                                    vec_for_win.push(EpochBucket {
                                        t0,
                                        t1,
                                        sums: HashMap::new(),
                                        cnts: HashMap::new(),
                                    });
                                    idx
                                });
                                let bucket = &mut vec_for_win[b_idx];
                                for (fi, (col_pos, _fname)) in feat_cols.iter().enumerate() {
                                    if let Some(raw) = fields.get(*col_pos) {
                                        if let Ok(val) = raw.trim().parse::<f64>() {
                                            if val.is_finite() {
                                                let k = (fi, reg_id);
                                                *bucket.sums.entry(k).or_insert(0.0) += val;
                                                *bucket.cnts.entry(k).or_insert(0) += 1;
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            line_buf.clear();
        }

        if buckets_by_win.is_empty() {
            continue;
        }

        let win_list: Vec<i64> = buckets_by_win.keys().copied().collect();
        let multi_win = win_list.len() >= 2;

        // Register a global feature column on demand
        let mut get_or_reg_col = |labeled_fname: &str, reg_id: usize| -> usize {
            let reg_str = &reg_names[reg_id];
            let key = format!("{labeled_fname}|{reg_str}");
            if let Some(&k) = col_key_to_idx.get(&key) {
                return k;
            }
            let k = col_keys.len();
            col_key_to_idx.insert(key.clone(), k);
            col_keys.push(key);
            col_feat.push(labeled_fname.to_string());
            col_reg.push(reg_str.clone());
            col_fam.push(infer_feature_family(labeled_fname).to_string());
            k
        };

        if !multi_win {
            let only_buckets = buckets_by_win.values().next().unwrap();
            for b in only_buckets {
                let t_mid = 0.5 * (b.t0 + b.t1);
                let mut matched_state: Option<usize> = None;
                for &(st_idx, s0, s1) in &resolved_segs {
                    if t_mid >= s0 - 1e-6 && t_mid <= s1 + 1e-6 {
                        matched_state = Some(st_idx);
                        break;
                    }
                }
                if let Some(st_idx) = matched_state {
                    let mut sm = HashMap::with_capacity(b.sums.len());
                    let mut cm = HashMap::with_capacity(b.cnts.len());
                    for (&(fi, reg_id), &val_sum) in &b.sums {
                        let cnt = b.cnts[&(fi, reg_id)];
                        if cnt > 0 {
                            let ck = get_or_reg_col(&feat_cols[fi].1, reg_id);
                            sm.insert(ck, val_sum / (cnt as f64));
                            cm.insert(ck, 1usize);
                        }
                    }
                    row_maps.push(sm);
                    row_cnts.push(cm);
                    row_state.push(st_idx);
                    row_start_s.push(b.t0 + (ri as f64) * 1e6);
                }
            }
        } else {
            // Pick coarsest base grid window yielding >= 20 epochs in the shortest resolved segment
            // (preferring >= 2s when available), falling back to finest window.
            let mut chosen_base: Option<i64> = None;
            for &w_ms in win_list.iter().rev() {
                let bvec = &buckets_by_win[&w_ms];
                let min_cnt = resolved_segs
                    .iter()
                    .map(|&(_, s0, s1)| {
                        bvec.iter()
                            .filter(|b| {
                                let tm = 0.5 * (b.t0 + b.t1);
                                tm >= s0 - 1e-6 && tm <= s1 + 1e-6
                            })
                            .count()
                    })
                    .min()
                    .unwrap_or(0);
                if min_cnt >= 20 {
                    if chosen_base.is_none() || (chosen_base.unwrap() < 2000 && w_ms >= 2000) {
                        chosen_base = Some(w_ms);
                        if w_ms >= 2000 {
                            break;
                        }
                    }
                }
            }
            let base_win_ms = chosen_base.unwrap_or(win_list[0]);

            // Prebuild labeled feature names per (win_ms, feat_idx)
            let labeled_names: HashMap<i64, Vec<String>> = win_list
                .iter()
                .map(|&w_ms| {
                    let tag = format_window_tag(w_ms as f64 / 1000.0);
                    let names = feat_cols
                        .iter()
                        .map(|(_, f)| format!("{f} [{tag}]"))
                        .collect();
                    (w_ms, names)
                })
                .collect();

            let base_buckets = &buckets_by_win[&base_win_ms];
            for base_b in base_buckets {
                let t_mid = 0.5 * (base_b.t0 + base_b.t1);
                let mut matched_seg: Option<(usize, f64, f64)> = None;
                for &(st_idx, s0, s1) in &resolved_segs {
                    if t_mid >= s0 - 1e-6 && t_mid <= s1 + 1e-6 {
                        matched_seg = Some((st_idx, s0, s1));
                        break;
                    }
                }
                let (st_idx, s0, s1) = match matched_seg {
                    Some(v) => v,
                    None => continue,
                };

                let row_idx = row_maps.len();
                row_maps.push(HashMap::new());
                row_cnts.push(HashMap::new());
                row_state.push(st_idx);
                row_start_s.push(base_b.t0 + (ri as f64) * 1e6);

                for &w_ms in &win_list {
                    let bvec = &buckets_by_win[&w_ms];
                    let fnames_w = &labeled_names[&w_ms];

                    let mut matched_buckets: Vec<&EpochBucket> = Vec::new();
                    if w_ms == base_win_ms {
                        matched_buckets.push(base_b);
                    } else if w_ms < base_win_ms {
                        for b in bvec {
                            let bm = 0.5 * (b.t0 + b.t1);
                            if bm >= base_b.t0 - 1e-6 && bm <= base_b.t1 + 1e-6 {
                                matched_buckets.push(b);
                            }
                        }
                        if matched_buckets.is_empty() {
                            if let Some(nearest) = bvec
                                .iter()
                                .filter(|b| {
                                    let bm = 0.5 * (b.t0 + b.t1);
                                    bm >= s0 - 1e-6 && bm <= s1 + 1e-6
                                })
                                .min_by(|a, b| {
                                    let da = (0.5 * (a.t0 + a.t1) - t_mid).abs();
                                    let db = (0.5 * (b.t0 + b.t1) - t_mid).abs();
                                    da.partial_cmp(&db).unwrap_or(std::cmp::Ordering::Equal)
                                })
                            {
                                matched_buckets.push(nearest);
                            }
                        }
                    } else {
                        for b in bvec {
                            if b.t0 - 1e-6 <= t_mid && t_mid <= b.t1 + 1e-6 {
                                matched_buckets.push(b);
                            }
                        }
                        if matched_buckets.is_empty() {
                            if let Some(nearest) = bvec
                                .iter()
                                .filter(|b| b.t1 > s0 - 1e-6 && b.t0 < s1 + 1e-6)
                                .min_by(|a, b| {
                                    let da = (0.5 * (a.t0 + a.t1) - t_mid).abs();
                                    let db = (0.5 * (b.t0 + b.t1) - t_mid).abs();
                                    da.partial_cmp(&db).unwrap_or(std::cmp::Ordering::Equal)
                                })
                            {
                                matched_buckets.push(nearest);
                            }
                        }
                    }

                    let sm = &mut row_maps[row_idx];
                    let cm = &mut row_cnts[row_idx];
                    for mb in matched_buckets {
                        for (&(fi, reg_id), &val_sum) in &mb.sums {
                            let cnt = mb.cnts[&(fi, reg_id)];
                            if cnt > 0 {
                                let ck = get_or_reg_col(&fnames_w[fi], reg_id);
                                *sm.entry(ck).or_insert(0.0) += val_sum / (cnt as f64);
                                *cm.entry(ck).or_insert(0) += 1;
                            }
                        }
                    }
                }
            }
        }
    }

    let n = row_maps.len();
    let min_cov = (n as f64 * 0.3).floor() as usize;
    let min_cov = min_cov.max(3);
    let mut keep_cols: Vec<usize> = Vec::new();
    for c in 0..col_keys.len() {
        let non_nan = row_cnts
            .iter()
            .filter(|cm| cm.get(&c).copied().unwrap_or(0) > 0)
            .count();
        if n > 0 && non_nan >= min_cov {
            keep_cols.push(c);
        }
    }
    let p = keep_cols.len();
    if n < 6 || state_order.len() < 2 || p == 0 {
        return Err(format!(
            "Insufficient data for {}: {} epochs across {} states, {} valid features.",
            sub.sub_id,
            n,
            state_order.len(),
            p
        ));
    }

    let mut order: Vec<usize> = (0..n).collect();
    order.sort_by(|&a, &b| {
        row_start_s[a]
            .partial_cmp(&row_start_s[b])
            .unwrap_or(std::cmp::Ordering::Equal)
    });

    let mut x = vec![vec![f64::NAN; p]; n];
    let mut y = vec![0usize; n];
    for (ni, &orig) in order.iter().enumerate() {
        y[ni] = row_state[orig];
        let sm = &row_maps[orig];
        let cm = &row_cnts[orig];
        for (j, &orig_col) in keep_cols.iter().enumerate() {
            let cnt = cm.get(&orig_col).copied().unwrap_or(0);
            if cnt > 0 {
                x[ni][j] = sm[&orig_col] / (cnt as f64);
            }
        }
    }

    Ok(ExtractedDataset {
        sub_id: sub.sub_id.clone(),
        x,
        y,
        state_names: state_order,
        feature_names: keep_cols.iter().map(|&c| col_feat[c].clone()).collect(),
        feature_regions: keep_cols.iter().map(|&c| col_reg[c].clone()).collect(),
        feature_families: keep_cols.iter().map(|&c| col_fam[c].clone()).collect(),
    })
}

// ---------------------------------------------------------------------------
// Fold Standardization & Temporal Block CV Splitting
// ---------------------------------------------------------------------------

struct Standardizer {
    medians: Vec<f64>,
    means: Vec<f64>,
    stds: Vec<f64>,
}

impl Standardizer {
    fn fit(rows: &[&Vec<f64>], p: usize) -> Self {
        let mut medians = vec![0.0; p];
        let mut means = vec![0.0; p];
        let mut stds = vec![1.0; p];
        let mut buf = Vec::with_capacity(rows.len());
        for j in 0..p {
            buf.clear();
            let mut sum = 0.0;
            for r in rows {
                let v = r[j];
                if v.is_finite() {
                    buf.push(v);
                    sum += v;
                }
            }
            if buf.is_empty() {
                continue;
            }
            buf.sort_by(|a, b| a.partial_cmp(b).unwrap_or(std::cmp::Ordering::Equal));
            medians[j] = buf[buf.len() / 2];
            let m = sum / (buf.len() as f64);
            means[j] = m;
            let mut sq = 0.0;
            for &v in &buf {
                let d = v - m;
                sq += d * d;
            }
            let sd = if buf.len() > 1 {
                (sq / ((buf.len() - 1) as f64)).sqrt()
            } else {
                1.0
            };
            stds[j] = if sd > 1e-12 { sd } else { 1.0 };
        }
        Self { medians, means, stds }
    }

    fn transform(&self, rows: &[&Vec<f64>], p: usize) -> Vec<Vec<f64>> {
        rows.iter()
            .map(|r| {
                let mut out = vec![0.0; p];
                for j in 0..p {
                    let v = if r[j].is_finite() { r[j] } else { self.medians[j] };
                    out[j] = (v - self.means[j]) / self.stds[j];
                }
                out
            })
            .collect()
    }
}

fn assign_temporal_blocks(y: &[usize], k_states: usize, n_blocks: usize) -> Vec<usize> {
    let n = y.len();
    let mut blocks = vec![0usize; n];
    for s in 0..k_states {
        let idx: Vec<usize> = (0..n).filter(|&i| y[i] == s).collect();
        if idx.is_empty() {
            continue;
        }
        let b_count = n_blocks.min(idx.len());
        for (pos, &row_idx) in idx.iter().enumerate() {
            blocks[row_idx] = ((pos * b_count) / idx.len()).min(n_blocks.saturating_sub(1));
        }
    }
    blocks
}

// ---------------------------------------------------------------------------
// Contiguous Column-Major Feature Matrix + Histogram CART RF / ExtraTrees + TreeSHAP
// ---------------------------------------------------------------------------

struct ColMatrix {
    data: Vec<f64>,
    n: usize,
    p: usize,
}

impl ColMatrix {
    fn from_rows(rows: &[Vec<f64>], p: usize) -> Self {
        let n = rows.len();
        let mut data = vec![0.0; n * p];
        for (i, r) in rows.iter().enumerate() {
            for (j, &v) in r.iter().take(p).enumerate() {
                data[j * n + i] = v;
            }
        }
        Self { data, n, p }
    }

    #[inline]
    fn col(&self, f: usize) -> &[f64] {
        let start = f * self.n;
        &self.data[start..start + self.n]
    }
}

enum TreeNode {
    Leaf {
        probs: Vec<f64>,
        cover: f64,
    },
    Split {
        feature: usize,
        threshold: f64,
        cover: f64,
        left: Box<TreeNode>,
        right: Box<TreeNode>,
    },
}

struct CartForest {
    trees: Vec<TreeNode>,
    k_classes: usize,
}

impl CartForest {
    #[allow(clippy::too_many_arguments)]
    fn fit_indexed(
        x_col: &ColMatrix,
        y_all: &[usize],
        train_indices: &[usize],
        k_classes: usize,
        n_trees: usize,
        max_depth: usize,
        min_leaf: usize,
        extra_trees: bool,
        rng: &mut StdRng,
    ) -> Self {
        let m = train_indices.len();
        let p = x_col.p;
        if m == 0 || p == 0 {
            return Self {
                trees: Vec::new(),
                k_classes,
            };
        }
        let m_try = ((p as f64).sqrt().round() as usize).max(2).min(p);
        let mut trees = Vec::with_capacity(n_trees);
        let mut feat_perm: Vec<usize> = (0..p).collect();
        let mut scratch = TreeScratch::new(k_classes);

        for _ in 0..n_trees {
            let sample: Vec<usize> = if extra_trees {
                train_indices.to_vec()
            } else {
                (0..m)
                    .map(|_| train_indices[rng.gen_range(0..m)])
                    .collect()
            };
            trees.push(Self::build_node(
                x_col,
                y_all,
                &sample,
                0,
                max_depth,
                min_leaf,
                p,
                k_classes,
                m_try,
                extra_trees,
                &mut feat_perm,
                &mut scratch,
                rng,
            ));
        }
        Self { trees, k_classes }
    }

    #[allow(clippy::too_many_arguments)]
    fn build_node(
        x_col: &ColMatrix,
        y_all: &[usize],
        indices: &[usize],
        depth: usize,
        max_depth: usize,
        min_leaf: usize,
        p: usize,
        k_classes: usize,
        m_try: usize,
        extra_trees: bool,
        feat_perm: &mut [usize],
        scratch: &mut TreeScratch,
        rng: &mut StdRng,
    ) -> TreeNode {
        let n = indices.len();
        let mut counts = vec![0.0; k_classes];
        for &idx in indices {
            counts[y_all[idx]] += 1.0;
        }
        let denom = (n.max(1)) as f64;
        let probs: Vec<f64> = counts.iter().map(|&c| c / denom).collect();
        let gini_parent = 1.0 - probs.iter().map(|&pr| pr * pr).sum::<f64>();

        if depth >= max_depth || n < 2 * min_leaf || gini_parent <= 1e-9 {
            return TreeNode::Leaf {
                probs,
                cover: n as f64,
            };
        }

        for i in 0..m_try {
            let j = rng.gen_range(i..p);
            feat_perm.swap(i, j);
        }

        let mut best_gain = 0.0;
        let mut best_feat: Option<usize> = None;
        let mut best_thresh = 0.0;
        let mut best_left_cnt = 0usize;

        for fi in 0..m_try {
            let f = feat_perm[fi];
            let col = x_col.col(f);
            let mut f_min = f64::INFINITY;
            let mut f_max = f64::NEG_INFINITY;
            for &idx in indices {
                let v = col[idx];
                if v < f_min {
                    f_min = v;
                }
                if v > f_max {
                    f_max = v;
                }
            }
            let span = f_max - f_min;
            if !(span > 1e-12) {
                continue;
            }

            if extra_trees {
                let mut thrs = [
                    f_min + rng.gen::<f64>() * span,
                    f_min + rng.gen::<f64>() * span,
                    f_min + rng.gen::<f64>() * span,
                ];
                thrs.sort_by(|a, b| a.partial_cmp(b).unwrap_or(std::cmp::Ordering::Equal));

                scratch.bin_counts.fill(0.0);
                let mut bin_tot = [0usize; 4];
                for &idx in indices {
                    let v = col[idx];
                    let b = if v <= thrs[0] {
                        0
                    } else if v <= thrs[1] {
                        1
                    } else if v <= thrs[2] {
                        2
                    } else {
                        3
                    };
                    bin_tot[b] += 1;
                    scratch.bin_counts[b * k_classes + y_all[idx]] += 1.0;
                }

                scratch.left_counts.fill(0.0);
                let mut n_l = 0usize;
                for t in 0..3 {
                    let base = t * k_classes;
                    for c in 0..k_classes {
                        scratch.left_counts[c] += scratch.bin_counts[base + c];
                    }
                    n_l += bin_tot[t];
                    let n_r = n - n_l;
                    if n_l < min_leaf || n_r < min_leaf {
                        continue;
                    }
                    let gain = Self::gini_gain(gini_parent, n, n_l, n_r, &counts, &scratch.left_counts);
                    if gain > best_gain {
                        best_gain = gain;
                        best_feat = Some(f);
                        best_thresh = thrs[t];
                        best_left_cnt = n_l;
                    }
                }
            } else {
                const RF_BINS: usize = 7;
                scratch.bin_counts.fill(0.0);
                let mut bin_tot = [0usize; RF_BINS];
                let inv_span = (RF_BINS as f64) / span;
                for &idx in indices {
                    let v = col[idx];
                    let b = if v <= f_min {
                        0
                    } else if v >= f_max {
                        RF_BINS - 1
                    } else {
                        (((v - f_min) * inv_span).floor() as usize).min(RF_BINS - 1)
                    };
                    bin_tot[b] += 1;
                    scratch.bin_counts[b * k_classes + y_all[idx]] += 1.0;
                }

                scratch.left_counts.fill(0.0);
                let mut n_l = 0usize;
                for t in 0..(RF_BINS - 1) {
                    let base = t * k_classes;
                    for c in 0..k_classes {
                        scratch.left_counts[c] += scratch.bin_counts[base + c];
                    }
                    n_l += bin_tot[t];
                    let n_r = n - n_l;
                    if n_l < min_leaf || n_r < min_leaf {
                        continue;
                    }
                    let gain = Self::gini_gain(gini_parent, n, n_l, n_r, &counts, &scratch.left_counts);
                    if gain > best_gain {
                        best_gain = gain;
                        best_feat = Some(f);
                        best_thresh = f_min + ((t + 1) as f64 / RF_BINS as f64) * span;
                        best_left_cnt = n_l;
                    }
                }
            }
        }

        let feat = match best_feat {
            Some(f) if best_left_cnt >= min_leaf && (n - best_left_cnt) >= min_leaf => f,
            _ => {
                return TreeNode::Leaf {
                    probs,
                    cover: n as f64,
                };
            }
        };

        let col = x_col.col(feat);
        let mut left_idx = Vec::with_capacity(best_left_cnt);
        let mut right_idx = Vec::with_capacity(n - best_left_cnt);
        for &idx in indices {
            if col[idx] <= best_thresh {
                left_idx.push(idx);
            } else {
                right_idx.push(idx);
            }
        }

        TreeNode::Split {
            feature: feat,
            threshold: best_thresh,
            cover: n as f64,
            left: Box::new(Self::build_node(
                x_col,
                y_all,
                &left_idx,
                depth + 1,
                max_depth,
                min_leaf,
                p,
                k_classes,
                m_try,
                extra_trees,
                feat_perm,
                scratch,
                rng,
            )),
            right: Box::new(Self::build_node(
                x_col,
                y_all,
                &right_idx,
                depth + 1,
                max_depth,
                min_leaf,
                p,
                k_classes,
                m_try,
                extra_trees,
                feat_perm,
                scratch,
                rng,
            )),
        }
    }

    fn gini_gain(
        gini_parent: f64,
        n: usize,
        n_l: usize,
        n_r: usize,
        total: &[f64],
        left: &[f64],
    ) -> f64 {
        let mut sum_l = 0.0;
        let mut sum_r = 0.0;
        for c in 0..total.len() {
            let l = left[c];
            let r = total[c] - l;
            sum_l += l * l;
            sum_r += r * r;
        }
        let nl = n_l as f64;
        let nr = n_r as f64;
        let gl = 1.0 - sum_l / (nl * nl);
        let gr = 1.0 - sum_r / (nr * nr);
        gini_parent - (nl / n as f64) * gl - (nr / n as f64) * gr
    }

    fn predict_proba(&self, row: &[f64]) -> Vec<f64> {
        let mut out = vec![0.0; self.k_classes];
        for t in &self.trees {
            let mut cur = t;
            loop {
                match cur {
                    TreeNode::Leaf { probs, .. } => {
                        for c in 0..self.k_classes {
                            out[c] += probs[c];
                        }
                        break;
                    }
                    TreeNode::Split {
                        feature,
                        threshold,
                        left,
                        right,
                        ..
                    } => {
                        cur = if row[*feature] <= *threshold {
                            left
                        } else {
                            right
                        };
                    }
                }
            }
        }
        let inv = 1.0 / (self.trees.len().max(1) as f64);
        for v in &mut out {
            *v *= inv;
        }
        out
    }

    fn accumulate_tree_shap(&self, row: &[f64], shap_out: &mut [Vec<f64>]) {
        let inv = 1.0 / (self.trees.len().max(1) as f64);
        for root in &self.trees {
            let m = Vec::new();
            Self::tree_shap_recurse(root, row, &m, 1.0, 1.0, -1, inv, self.k_classes, shap_out);
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn tree_shap_recurse(
        node: &TreeNode,
        row: &[f64],
        m_prev: &[PathElem],
        p_zero: f64,
        p_one: f64,
        parent_feat: isize,
        scale: f64,
        k_classes: usize,
        shap_out: &mut [Vec<f64>],
    ) {
        let mut m = m_prev.to_vec();
        extend_path(&mut m, p_zero, p_one, parent_feat);

        match node {
            TreeNode::Leaf { probs, .. } => {
                for i in 1..m.len() {
                    let unwound = unwind_path(&m, i);
                    let w: f64 = unwound.iter().map(|el| el.w).sum();
                    let mult = w * (m[i].o - m[i].z) * scale;
                    let feat = m[i].d as usize;
                    for c in 0..k_classes {
                        shap_out[c][feat] += mult * probs[c];
                    }
                }
            }
            TreeNode::Split {
                feature,
                threshold,
                cover,
                left,
                right,
            } => {
                let split_feat = *feature;
                let (hot, cold) = if row[split_feat] <= *threshold {
                    (left.as_ref(), right.as_ref())
                } else {
                    (right.as_ref(), left.as_ref())
                };
                let hot_cov = node_cover(hot);
                let cold_cov = node_cover(cold);

                let mut in_z = 1.0;
                let mut in_o = 1.0;
                let mut m_next = m;
                if let Some(pos) = m_next.iter().position(|el| el.d == split_feat as isize) {
                    in_z = m_next[pos].z;
                    in_o = m_next[pos].o;
                    m_next = unwind_path(&m_next, pos);
                }

                let denom = cover.max(1.0);
                Self::tree_shap_recurse(
                    hot,
                    row,
                    &m_next,
                    in_z * (hot_cov / denom),
                    in_o,
                    split_feat as isize,
                    scale,
                    k_classes,
                    shap_out,
                );
                Self::tree_shap_recurse(
                    cold,
                    row,
                    &m_next,
                    in_z * (cold_cov / denom),
                    0.0,
                    split_feat as isize,
                    scale,
                    k_classes,
                    shap_out,
                );
            }
        }
    }
}

struct TreeScratch {
    bin_counts: Vec<f64>,
    left_counts: Vec<f64>,
}

impl TreeScratch {
    fn new(k_classes: usize) -> Self {
        Self {
            bin_counts: vec![0.0; 7 * k_classes],
            left_counts: vec![0.0; k_classes],
        }
    }
}

fn node_cover(node: &TreeNode) -> f64 {
    match node {
        TreeNode::Leaf { cover, .. } | TreeNode::Split { cover, .. } => *cover,
    }
}

#[derive(Clone, Copy)]
struct PathElem {
    d: isize,
    z: f64,
    o: f64,
    w: f64,
}

fn extend_path(m: &mut Vec<PathElem>, p_zero: f64, p_one: f64, p_index: isize) {
    let depth = m.len();
    m.push(PathElem {
        d: p_index,
        z: p_zero,
        o: p_one,
        w: if depth == 0 { 1.0 } else { 0.0 },
    });
    for i in (0..depth).rev() {
        m[i + 1].w += p_one * m[i].w * ((i + 1) as f64) / ((depth + 1) as f64);
        m[i].w = p_zero * m[i].w * ((depth - i) as f64) / ((depth + 1) as f64);
    }
}

fn unwind_path(m: &[PathElem], i: usize) -> Vec<PathElem> {
    let depth = m.len() - 1;
    let mut out = m[..depth].to_vec();
    let n = m[i].o;
    let z = m[i].z;
    let mut d = m[depth].w;
    if n != 0.0 {
        for j in (0..depth).rev() {
            let tmp = out[j].w;
            out[j].w = d * ((depth + 1) as f64) / (((j + 1) as f64) * n);
            d = tmp - out[j].w * z * ((depth - j) as f64) / ((depth + 1) as f64);
        }
    } else {
        for j in (0..depth).rev() {
            out[j].w = (out[j].w * ((depth + 1) as f64)) / (z * ((depth - j) as f64));
        }
    }
    for j in i..depth {
        out[j].d = m[j + 1].d;
        out[j].z = m[j + 1].z;
        out[j].o = m[j + 1].o;
    }
    out
}

// ---------------------------------------------------------------------------
// Orthonormal PCA Subspace + Flat Mini-Batch Linear Models (LogReg_L2 & SVM)
// ---------------------------------------------------------------------------

fn mgs_columns(cols: &mut Vec<Vec<f64>>, n: usize) {
    let mut kept = 0usize;
    for j in 0..cols.len() {
        let mut cur = std::mem::take(&mut cols[j]);
        for pass in 0..2 {
            let _ = pass;
            for k in 0..kept {
                let prev = &cols[k];
                let mut dot = 0.0;
                for i in 0..n {
                    dot += prev[i] * cur[i];
                }
                for i in 0..n {
                    cur[i] -= dot * prev[i];
                }
            }
        }
        let norm_sq: f64 = cur.iter().map(|&v| v * v).sum();
        if norm_sq > 1e-18 {
            let inv = 1.0 / norm_sq.sqrt();
            for v in &mut cur {
                *v *= inv;
            }
            cols[kept] = cur;
            kept += 1;
        }
    }
    cols.truncate(kept);
}

struct LinearSubspace {
    basis: Vec<f64>, // d × p row-major when basis is non-empty
    p: usize,
    d: usize,
}

impl LinearSubspace {
    fn fit(rows: &[Vec<f64>], p: usize, max_d: usize) -> Self {
        let n = rows.len();
        if p <= max_d || n < 4 || p == 0 {
            return Self {
                basis: Vec::new(),
                p,
                d: p,
            };
        }

        let target_d = max_d.min(p).min(n);
        let q_dim = (target_d + 8).min(p).min(n);
        let mut rng = StdRng::seed_from_u64(0x5A17_0001);
        let omega: Vec<f64> = (0..p * q_dim)
            .map(|_| rng.gen::<f64>() * 2.0 - 1.0)
            .collect();

        // Y = X * Omega (n × q_dim) stored directly as q_dim columns of length n
        let mut q_cols = vec![vec![0.0; n]; q_dim];
        let mut y_row = vec![0.0; q_dim];
        for (i, row) in rows.iter().enumerate() {
            y_row.fill(0.0);
            for j in 0..p {
                let v = row[j];
                if v == 0.0 {
                    continue;
                }
                let om = &omega[j * q_dim..(j + 1) * q_dim];
                for l in 0..q_dim {
                    y_row[l] += v * om[l];
                }
            }
            for l in 0..q_dim {
                q_cols[l][i] = y_row[l];
            }
        }
        mgs_columns(&mut q_cols, n);
        if q_cols.is_empty() {
            return Self {
                basis: Vec::new(),
                p,
                d: p,
            };
        }

        // 1 power iteration: Z = X^T * Q (p × aq), Y2 = X * Z (n × aq)
        let aq = q_cols.len();
        let mut z_mat = vec![0.0; p * aq];
        for (i, row) in rows.iter().enumerate() {
            for l in 0..aq {
                let qi = q_cols[l][i];
                if qi == 0.0 {
                    continue;
                }
                for j in 0..p {
                    z_mat[j * aq + l] += row[j] * qi;
                }
            }
        }
        for col in &mut q_cols {
            col.fill(0.0);
        }
        let mut z_row = vec![0.0; aq];
        for (i, row) in rows.iter().enumerate() {
            z_row.fill(0.0);
            for j in 0..p {
                let v = row[j];
                if v == 0.0 {
                    continue;
                }
                let zr = &z_mat[j * aq..(j + 1) * aq];
                for l in 0..aq {
                    z_row[l] += v * zr[l];
                }
            }
            for l in 0..aq {
                q_cols[l][i] = z_row[l];
            }
        }
        mgs_columns(&mut q_cols, n);
        let aq = q_cols.len();
        if aq == 0 {
            return Self {
                basis: Vec::new(),
                p,
                d: p,
            };
        }

        // B = Q^T * X (aq × p row-major)
        let mut b_mat = vec![0.0; aq * p];
        for l in 0..aq {
            let ql = &q_cols[l];
            let b_row = &mut b_mat[l * p..(l + 1) * p];
            for (i, row) in rows.iter().enumerate() {
                let qi = ql[i];
                if qi == 0.0 {
                    continue;
                }
                for j in 0..p {
                    b_row[j] += qi * row[j];
                }
            }
        }

        // Small Gram matrix G = B * B^T (aq × aq)
        let mut g_mat = vec![0.0; aq * aq];
        for r in 0..aq {
            let br = &b_mat[r * p..(r + 1) * p];
            for c in r..aq {
                let bc = &b_mat[c * p..(c + 1) * p];
                let mut s = 0.0;
                for j in 0..p {
                    s += br[j] * bc[j];
                }
                g_mat[r * aq + c] = s;
                g_mat[c * aq + r] = s;
            }
        }

        let eig = SymmetricEigen::new(DMatrix::from_row_slice(aq, aq, &g_mat));
        let mut order: Vec<usize> = (0..aq).collect();
        order.sort_by(|&a, &b| {
            eig.eigenvalues[b]
                .partial_cmp(&eig.eigenvalues[a])
                .unwrap_or(std::cmp::Ordering::Equal)
        });

        let mut basis = Vec::with_capacity(target_d * p);
        let mut out_d = 0usize;
        for &ei in order.iter().take(target_d) {
            let eval = eig.eigenvalues[ei];
            if !eval.is_finite() || eval <= 1e-12 {
                continue;
            }
            let mut v_row = vec![0.0; p];
            for r in 0..aq {
                let u_val = eig.eigenvectors[(r, ei)];
                let br = &b_mat[r * p..(r + 1) * p];
                for j in 0..p {
                    v_row[j] += u_val * br[j];
                }
            }
            let norm_sq: f64 = v_row.iter().map(|&x| x * x).sum();
            if norm_sq > 1e-18 {
                let inv = 1.0 / norm_sq.sqrt();
                for x in &mut v_row {
                    *x *= inv;
                }
                basis.extend_from_slice(&v_row);
                out_d += 1;
            }
        }

        if out_d == 0 {
            return Self {
                basis: Vec::new(),
                p,
                d: p,
            };
        }
        Self { basis, p, d: out_d }
    }

    fn transform_rows(&self, rows: &[Vec<f64>]) -> Vec<f64> {
        let mut out = vec![0.0; rows.len() * self.d];
        if self.basis.is_empty() {
            for (i, r) in rows.iter().enumerate() {
                let dst = &mut out[i * self.d..(i + 1) * self.d];
                for (j, &v) in r.iter().take(self.d).enumerate() {
                    dst[j] = v;
                }
            }
            return out;
        }
        for (i, r) in rows.iter().enumerate() {
            let dst = &mut out[i * self.d..(i + 1) * self.d];
            for k in 0..self.d {
                let bk = &self.basis[k * self.p..(k + 1) * self.p];
                let mut dot = 0.0;
                for j in 0..self.p {
                    dot += r[j] * bk[j];
                }
                dst[k] = dot;
            }
        }
        out
    }

    fn transform_indexed(&self, rows: &[Vec<f64>], indices: &[usize]) -> Vec<f64> {
        let mut out = vec![0.0; indices.len() * self.d];
        if self.basis.is_empty() {
            for (pos, &ri) in indices.iter().enumerate() {
                let dst = &mut out[pos * self.d..(pos + 1) * self.d];
                for (j, &v) in rows[ri].iter().take(self.d).enumerate() {
                    dst[j] = v;
                }
            }
            return out;
        }
        for (pos, &ri) in indices.iter().enumerate() {
            let r = &rows[ri];
            let dst = &mut out[pos * self.d..(pos + 1) * self.d];
            for k in 0..self.d {
                let bk = &self.basis[k * self.p..(k + 1) * self.p];
                let mut dot = 0.0;
                for j in 0..self.p {
                    dot += r[j] * bk[j];
                }
                dst[k] = dot;
            }
        }
        out
    }
}

struct LinearSoftmax {
    w: Vec<f64>, // k_classes × d row-major
    b: Vec<f64>,
    d: usize,
    k_classes: usize,
}

impl LinearSoftmax {
    #[allow(clippy::too_many_arguments)]
    fn fit_flat(
        x_flat: &[f64],
        y: &[usize],
        n: usize,
        d: usize,
        k_classes: usize,
        epochs: usize,
        batch_size: usize,
        lr: f64,
        seed: u64,
    ) -> Self {
        let mut w = vec![0.0; k_classes * d];
        let mut b = vec![0.0; k_classes];
        if n == 0 || d == 0 || k_classes == 0 {
            return Self { w, b, d, k_classes };
        }
        let bs = batch_size.max(1);
        let l2_step = 0.5 / (n as f64);
        let mut grad_w = vec![0.0; k_classes * d];
        let mut grad_b = vec![0.0; k_classes];
        let mut logits = vec![0.0; k_classes];
        let mut order: Vec<usize> = (0..n).collect();
        let mut rng = StdRng::seed_from_u64(seed);

        for ep in 0..epochs {
            order.shuffle(&mut rng);
            let step = lr / (1.0 + 0.08 * (ep as f64));
            for batch in order.chunks(bs) {
                grad_w.fill(0.0);
                grad_b.fill(0.0);
                let inv_bs = 1.0 / (batch.len() as f64);
                for &i in batch {
                    let row = &x_flat[i * d..(i + 1) * d];
                    let mut max_l = f64::NEG_INFINITY;
                    for c in 0..k_classes {
                        let wc = &w[c * d..(c + 1) * d];
                        let mut s = b[c];
                        for j in 0..d {
                            s += wc[j] * row[j];
                        }
                        logits[c] = s;
                        if s > max_l {
                            max_l = s;
                        }
                    }
                    let mut sum_e = 0.0;
                    for c in 0..k_classes {
                        logits[c] = (logits[c] - max_l).clamp(-30.0, 30.0).exp();
                        sum_e += logits[c];
                    }
                    let yi = y[i];
                    for c in 0..k_classes {
                        let err = ((logits[c] / sum_e) - if c == yi { 1.0 } else { 0.0 }) * inv_bs;
                        grad_b[c] += err;
                        let gwc = &mut grad_w[c * d..(c + 1) * d];
                        for j in 0..d {
                            gwc[j] += err * row[j];
                        }
                    }
                }
                for c in 0..k_classes {
                    b[c] -= step * grad_b[c];
                    let wc = &mut w[c * d..(c + 1) * d];
                    let gwc = &grad_w[c * d..(c + 1) * d];
                    for j in 0..d {
                        wc[j] -= step * (gwc[j] + l2_step * wc[j]);
                    }
                }
            }
        }
        Self { w, b, d, k_classes }
    }

    fn predict_proba_flat(&self, row: &[f64]) -> Vec<f64> {
        let mut out = vec![0.0; self.k_classes];
        let mut max_l = f64::NEG_INFINITY;
        for c in 0..self.k_classes {
            let wc = &self.w[c * self.d..(c + 1) * self.d];
            let mut s = self.b[c];
            for (j, &v) in row.iter().take(self.d).enumerate() {
                s += wc[j] * v;
            }
            out[c] = s;
            if s > max_l {
                max_l = s;
            }
        }
        let mut sum_e = 0.0;
        for v in &mut out {
            *v = (*v - max_l).clamp(-30.0, 30.0).exp();
            sum_e += *v;
        }
        for v in &mut out {
            *v /= sum_e;
        }
        out
    }
}

struct LinearSvmOvr {
    w: Vec<f64>, // k_classes × d row-major
    b: Vec<f64>,
    d: usize,
    k_classes: usize,
}

impl LinearSvmOvr {
    #[allow(clippy::too_many_arguments)]
    fn fit_flat(
        x_flat: &[f64],
        y: &[usize],
        n: usize,
        d: usize,
        k_classes: usize,
        epochs: usize,
        batch_size: usize,
        lr: f64,
        seed: u64,
    ) -> Self {
        let mut w = vec![0.0; k_classes * d];
        let mut b = vec![0.0; k_classes];
        if n == 0 || d == 0 || k_classes == 0 {
            return Self { w, b, d, k_classes };
        }
        let bs = batch_size.max(1);
        let l2_step = 0.5 / (n as f64);
        let mut grad_w = vec![0.0; k_classes * d];
        let mut grad_b = vec![0.0; k_classes];
        let mut order: Vec<usize> = (0..n).collect();
        let mut rng = StdRng::seed_from_u64(seed);

        for ep in 0..epochs {
            order.shuffle(&mut rng);
            let step = lr / (1.0 + 0.08 * (ep as f64));
            for batch in order.chunks(bs) {
                grad_w.fill(0.0);
                grad_b.fill(0.0);
                let inv_bs = 1.0 / (batch.len() as f64);
                for &i in batch {
                    let row = &x_flat[i * d..(i + 1) * d];
                    let yi = y[i];
                    for c in 0..k_classes {
                        let wc = &w[c * d..(c + 1) * d];
                        let mut score = b[c];
                        for j in 0..d {
                            score += wc[j] * row[j];
                        }
                        let target = if yi == c { 1.0 } else { -1.0 };
                        if target * score < 1.0 {
                            let mult = -target * inv_bs;
                            grad_b[c] += mult;
                            let gwc = &mut grad_w[c * d..(c + 1) * d];
                            for j in 0..d {
                                gwc[j] += mult * row[j];
                            }
                        }
                    }
                }
                for c in 0..k_classes {
                    b[c] -= step * grad_b[c];
                    let wc = &mut w[c * d..(c + 1) * d];
                    let gwc = &grad_w[c * d..(c + 1) * d];
                    for j in 0..d {
                        wc[j] -= step * (gwc[j] + l2_step * wc[j]);
                    }
                }
            }
        }
        Self { w, b, d, k_classes }
    }

    fn predict_proba_flat(&self, row: &[f64]) -> Vec<f64> {
        let mut out = vec![0.0; self.k_classes];
        let mut max_s = f64::NEG_INFINITY;
        for c in 0..self.k_classes {
            let wc = &self.w[c * self.d..(c + 1) * self.d];
            let mut s = self.b[c];
            for (j, &v) in row.iter().take(self.d).enumerate() {
                s += wc[j] * v;
            }
            out[c] = s;
            if s > max_s {
                max_s = s;
            }
        }
        let mut sum_e = 0.0;
        for v in &mut out {
            *v = (*v - max_s).clamp(-30.0, 30.0).exp();
            sum_e += *v;
        }
        for v in &mut out {
            *v /= sum_e;
        }
        out
    }
}

// ---------------------------------------------------------------------------
// Metrics, Ledoit-Wolf Crossnobis, Classical MDS, Stats
// ---------------------------------------------------------------------------

fn binary_roc_auc(y_true: &[usize], scores: &[f64], target: usize) -> f64 {
    let mut pairs: Vec<(f64, bool)> = y_true
        .iter()
        .zip(scores.iter())
        .map(|(&yt, &sc)| (sc, yt == target))
        .collect();
    pairs.sort_by(|a, b| b.0.partial_cmp(&a.0).unwrap_or(std::cmp::Ordering::Equal));
    let n_pos = pairs.iter().filter(|e| e.1).count();
    let n_neg = pairs.len() - n_pos;
    if n_pos == 0 || n_neg == 0 {
        return 0.5;
    }
    let mut tp = 0.0;
    let mut fp = 0.0;
    let mut prev_tp = 0.0;
    let mut prev_fp = 0.0;
    let mut auc = 0.0;
    for i in 0..pairs.len() {
        if pairs[i].1 {
            tp += 1.0;
        } else {
            fp += 1.0;
        }
        if i == pairs.len() - 1 || pairs[i + 1].0 != pairs[i].0 {
            auc += (fp - prev_fp) * (tp + prev_tp) * 0.5;
            prev_tp = tp;
            prev_fp = fp;
        }
    }
    (auc / ((n_pos * n_neg) as f64)).clamp(0.0, 1.0)
}

fn compute_metrics(
    y_true: &[usize],
    probs: &[Vec<f64>],
    k_classes: usize,
) -> (f64, f64, f64, Vec<Vec<usize>>) {
    let n = y_true.len();
    let mut cm = vec![vec![0usize; k_classes]; k_classes];
    for i in 0..n {
        let mut best_c = 0;
        let mut best_p = probs[i][0];
        for c in 1..k_classes {
            if probs[i][c] > best_p {
                best_p = probs[i][c];
                best_c = c;
            }
        }
        cm[y_true[i]][best_c] += 1;
    }

    let mut rec_sum = 0.0;
    let mut f1_sum = 0.0;
    let mut auc_sum = 0.0;
    let mut valid = 0usize;
    for c in 0..k_classes {
        let tp = cm[c][c];
        let mut fnn = 0usize;
        let mut fpp = 0usize;
        for j in 0..k_classes {
            if j != c {
                fnn += cm[c][j];
                fpp += cm[j][c];
            }
        }
        if tp + fnn > 0 {
            valid += 1;
            let rec = tp as f64 / (tp + fnn) as f64;
            let prec = if tp + fpp > 0 {
                tp as f64 / (tp + fpp) as f64
            } else {
                0.0
            };
            let f1 = if prec + rec > 0.0 {
                2.0 * prec * rec / (prec + rec)
            } else {
                0.0
            };
            rec_sum += rec;
            f1_sum += f1;
            let class_scores: Vec<f64> = probs.iter().map(|p| p[c]).collect();
            auc_sum += binary_roc_auc(y_true, &class_scores, c);
        }
    }
    let denom = valid.max(1) as f64;
    (rec_sum / denom, f1_sum / denom, auc_sum / denom, cm)
}

struct LedoitWolfPrec {
    chol_l: Vec<f64>, // p × p flat row-major lower-triangular Cholesky factor
    p: usize,
}

impl LedoitWolfPrec {
    fn fit_within_state(x_z: &[Vec<f64>], y: &[usize], k_classes: usize, p: usize) -> Self {
        let n = x_z.len().max(1);
        let mut state_means = vec![vec![0.0; p]; k_classes];
        let mut state_cnts = vec![0usize; k_classes];
        for (i, r) in x_z.iter().enumerate() {
            state_cnts[y[i]] += 1;
            for j in 0..p {
                state_means[y[i]][j] += r[j];
            }
        }
        for c in 0..k_classes {
            let cnt = state_cnts[c].max(1) as f64;
            for j in 0..p {
                state_means[c][j] /= cnt;
            }
        }
        let resids: Vec<Vec<f64>> = x_z
            .iter()
            .enumerate()
            .map(|(i, r)| (0..p).map(|j| r[j] - state_means[y[i]][j]).collect())
            .collect();

        let inv_n = 1.0 / (n as f64);
        let mut cov: Vec<Vec<f64>> = (0..p)
            .into_par_iter()
            .map(|j| {
                let mut row = vec![0.0; p];
                for r in &resids {
                    let rj = r[j] * inv_n;
                    for k in j..p {
                        row[k] += rj * r[k];
                    }
                }
                row
            })
            .collect();
        for j in 0..p {
            for k in 0..j {
                cov[j][k] = cov[k][j];
            }
        }

        let trace: f64 = (0..p).map(|j| cov[j][j]).sum();
        let mu = trace / (p.max(1) as f64);
        let mut sum_s2 = 0.0;
        let mut d2 = 0.0;
        for j in 0..p {
            for k in 0..p {
                let v = cov[j][k];
                sum_s2 += v * v;
                let diff = v - if j == k { mu } else { 0.0 };
                d2 += diff * diff;
            }
        }
        d2 /= p.max(1) as f64;

        let b2_bar_sum: f64 = resids
            .par_iter()
            .map(|r| {
                let norm_sq: f64 = r.iter().map(|&v| v * v).sum();
                let r_sr: f64 = (0..p)
                    .map(|j| {
                        let dot: f64 = cov[j].iter().zip(r.iter()).map(|(&c, &rv)| c * rv).sum();
                        r[j] * dot
                    })
                    .sum();
                (norm_sq * norm_sq - 2.0 * r_sr + sum_s2) / (p.max(1) as f64)
            })
            .sum();
        let b2_bar = b2_bar_sum * inv_n * inv_n;
        let b2 = b2_bar.min(d2);
        let shrink = if d2 > 1e-12 {
            (b2 / d2).clamp(0.05, 1.0)
        } else {
            1.0
        };

        for j in 0..p {
            for k in 0..p {
                cov[j][k] = (1.0 - shrink) * cov[j][k] + if j == k { shrink * mu + 1e-5 } else { 0.0 };
            }
        }

        let mut chol = vec![0.0; p * p];
        for j in 0..p {
            for k in 0..=j {
                let mut s = cov[j][k];
                let row_j = j * p;
                let row_k = k * p;
                for m in 0..k {
                    s -= chol[row_j + m] * chol[row_k + m];
                }
                if j == k {
                    chol[row_j + j] = s.max(1e-8).sqrt();
                } else {
                    chol[row_j + k] = s / chol[row_k + k];
                }
            }
        }
        Self { chol_l: chol, p }
    }

    fn solve_lower(&self, v: &[f64]) -> Vec<f64> {
        let mut y = vec![0.0; self.p];
        for j in 0..self.p {
            let row = &self.chol_l[j * self.p..(j + 1) * self.p];
            let mut s = v[j];
            for k in 0..j {
                s -= row[k] * y[k];
            }
            y[j] = s / row[j];
        }
        y
    }
}

fn classical_mds_2d(dist: &[Vec<f64>]) -> Vec<Vec<f64>> {
    let k = dist.len();
    if k <= 1 {
        return vec![vec![0.0, 0.0]; k];
    }
    if k == 2 {
        let d = dist[0][1];
        return vec![vec![-0.5 * d, 0.0], vec![0.5 * d, 0.0]];
    }
    let mut d2 = vec![vec![0.0; k]; k];
    let mut row_mean = vec![0.0; k];
    let mut grand_mean = 0.0;
    for i in 0..k {
        for j in 0..k {
            d2[i][j] = dist[i][j] * dist[i][j];
            row_mean[i] += d2[i][j];
        }
        row_mean[i] /= k as f64;
        grand_mean += row_mean[i];
    }
    grand_mean /= k as f64;

    let mut gram = vec![vec![0.0; k]; k];
    for i in 0..k {
        for j in 0..k {
            gram[i][j] = -0.5 * (d2[i][j] - row_mean[i] - row_mean[j] + grand_mean);
        }
    }

    let mut coords = vec![vec![0.0; 2]; k];
    for dim in 0..2 {
        let mut v: Vec<f64> = (0..k)
            .map(|i| (((i + 1) * (dim + 1)) as f64 * 1.1).cos())
            .collect();
        let norm0 = v.iter().map(|&x| x * x).sum::<f64>().sqrt().max(1e-12);
        for x in &mut v {
            *x /= norm0;
        }
        let mut eig_val = 0.0;
        let mut next = vec![0.0; k];
        for _ in 0..60 {
            next.fill(0.0);
            for i in 0..k {
                for j in 0..k {
                    next[i] += gram[i][j] * v[j];
                }
            }
            eig_val = (0..k).map(|i| v[i] * next[i]).sum();
            let norm = next.iter().map(|&x| x * x).sum::<f64>().sqrt();
            if norm < 1e-12 {
                break;
            }
            for i in 0..k {
                v[i] = next[i] / norm;
            }
        }
        let scale = if eig_val > 0.0 { eig_val.sqrt() } else { 0.0 };
        for i in 0..k {
            coords[i][dim] = v[i] * scale;
            for j in 0..k {
                gram[i][j] -= eig_val * v[i] * v[j];
            }
        }
    }
    coords
}

fn mds_goodness_of_fit(rdm: &[Vec<f64>], coords: &[Vec<f64>]) -> (f64, f64) {
    let k = rdm.len().min(coords.len());
    if k < 2 {
        return (1.0, 0.0);
    }
    let mut d_true = Vec::with_capacity(k * (k - 1) / 2);
    let mut d_emb = Vec::with_capacity(k * (k - 1) / 2);
    for i in 0..k {
        for j in (i + 1)..k {
            let dt = finite_or(rdm[i][j], 0.0).max(0.0);
            let dx = coords[i].first().copied().unwrap_or(0.0)
                - coords[j].first().copied().unwrap_or(0.0);
            let dy = coords[i].get(1).copied().unwrap_or(0.0)
                - coords[j].get(1).copied().unwrap_or(0.0);
            d_true.push(dt);
            d_emb.push((dx * dx + dy * dy).sqrt());
        }
    }
    let sum_t2: f64 = d_true.iter().map(|&v| v * v).sum();
    let sum_diff2: f64 = d_true
        .iter()
        .zip(d_emb.iter())
        .map(|(&t, &e)| (t - e) * (t - e))
        .sum();
    let stress1 = finite_or((sum_diff2 / sum_t2.max(1e-12)).sqrt(), 0.0);
    if d_true.len() < 2 {
        return (if stress1 < 1e-6 { 1.0 } else { 0.0 }, stress1);
    }
    let m = d_true.len() as f64;
    let mt = d_true.iter().sum::<f64>() / m;
    let me = d_emb.iter().sum::<f64>() / m;
    let mut num = 0.0;
    let mut vt = 0.0;
    let mut ve = 0.0;
    for (&t, &e) in d_true.iter().zip(d_emb.iter()) {
        let dt = t - mt;
        let de = e - me;
        num += dt * de;
        vt += dt * dt;
        ve += de * de;
    }
    let r2 = if vt > 1e-12 && ve > 1e-12 {
        let r = (num / (vt * ve).sqrt()).clamp(-1.0, 1.0);
        finite_or(r * r, 0.0)
    } else if stress1 < 1e-6 {
        1.0
    } else {
        0.0
    };
    (r2, stress1)
}

fn align_mds_orientation(
    sub_coords: &mut [Vec<f64>],
    sub_states: &[String],
    ref_coords: &[Vec<f64>],
    ref_states: &[String],
) {
    for dim in 0..2 {
        let mut dot = 0.0;
        for (si, st) in sub_states.iter().enumerate() {
            if let Some(ri) = ref_states.iter().position(|r| r == st) {
                let sv = sub_coords.get(si).and_then(|c| c.get(dim)).copied().unwrap_or(0.0);
                let rv = ref_coords.get(ri).and_then(|c| c.get(dim)).copied().unwrap_or(0.0);
                dot += sv * rv;
            }
        }
        if dot < 0.0 {
            for pt in sub_coords.iter_mut() {
                if let Some(v) = pt.get_mut(dim) {
                    *v = -*v;
                }
            }
        }
    }
}

fn normal_survival(abs_z: f64) -> f64 {
    let x = abs_z / std::f64::consts::SQRT_2;
    let t = 1.0 / (1.0 + 0.3275911 * x);
    let poly = ((((1.061405429 * t - 1.453152027) * t + 1.421413741) * t - 0.284496736) * t
        + 0.254829592)
        * t;
    (poly * (-x * x).exp()).clamp(0.0, 1.0)
}

fn bh_fdr(p_vals: &[f64]) -> Vec<f64> {
    let m = p_vals.len();
    if m == 0 {
        return Vec::new();
    }
    let mut idx: Vec<usize> = (0..m).collect();
    idx.sort_by(|&a, &b| {
        p_vals[a]
            .partial_cmp(&p_vals[b])
            .unwrap_or(std::cmp::Ordering::Equal)
    });
    let mut q = vec![1.0; m];
    let mut prev = 1.0_f64;
    for rank in (1..=m).rev() {
        let i = idx[rank - 1];
        let val = prev.min((p_vals[i] * (m as f64) / (rank as f64)).clamp(0.0, 1.0));
        q[i] = val;
        prev = val;
    }
    q
}

fn analyze_single_subject(
    ds: &ExtractedDataset,
    n_blocks: usize,
    n_perms: usize,
    base_p: f64,
    span_p: f64,
) -> MlSubjectResult {
    let n = ds.x.len();
    let p = ds.feature_names.len();
    let k = ds.state_names.len();
    let blocks = assign_temporal_blocks(&ds.y, k, n_blocks);
    let active_blocks = blocks.iter().copied().max().unwrap_or(0) + 1;
    let mut rng = StdRng::seed_from_u64(42);

    let mut oof_rf = vec![vec![0.0; k]; n];
    let mut oof_et = vec![vec![0.0; k]; n];
    let mut oof_lr = vec![vec![0.0; k]; n];
    let mut oof_svm = vec![vec![0.0; k]; n];
    let mut oof_shap = vec![vec![vec![0.0; p]; k]; n];

    for b in 0..active_blocks {
        emit_progress(
            base_p + span_p * (0.1 + 0.45 * (b as f64 / active_blocks.max(1) as f64)),
            &format!("{}: Temporal block CV fold {}/{}…", ds.sub_id, b + 1, active_blocks),
        );
        let mut train_idx = Vec::new();
        let mut test_idx = Vec::new();
        for i in 0..n {
            if blocks[i] == b {
                test_idx.push(i);
            } else {
                train_idx.push(i);
            }
        }
        if test_idx.is_empty() || train_idx.is_empty() {
            continue;
        }
        let train_refs: Vec<&Vec<f64>> = train_idx.iter().map(|&i| &ds.x[i]).collect();
        let test_refs: Vec<&Vec<f64>> = test_idx.iter().map(|&i| &ds.x[i]).collect();
        let std = Standardizer::fit(&train_refs, p);
        let train_z = std.transform(&train_refs, p);
        let test_z = std.transform(&test_refs, p);
        let y_train: Vec<usize> = train_idx.iter().map(|&i| ds.y[i]).collect();
        let all_train_pos: Vec<usize> = (0..train_z.len()).collect();
        let train_col = ColMatrix::from_rows(&train_z, p);

        let rf = CartForest::fit_indexed(
            &train_col,
            &y_train,
            &all_train_pos,
            k,
            60,
            5,
            3,
            false,
            &mut rng,
        );
        let et = CartForest::fit_indexed(
            &train_col,
            &y_train,
            &all_train_pos,
            k,
            60,
            5,
            3,
            true,
            &mut rng,
        );
        let train_lin_sub = LinearSubspace::fit(&train_z, p, 64);
        let ld = train_lin_sub.d;
        let train_lin_flat = train_lin_sub.transform_rows(&train_z);
        let test_lin_flat = train_lin_sub.transform_rows(&test_z);
        let lr = LinearSoftmax::fit_flat(
            &train_lin_flat,
            &y_train,
            train_z.len(),
            ld,
            k,
            18,
            64,
            0.25,
            42 + b as u64,
        );
        let svm = LinearSvmOvr::fit_flat(
            &train_lin_flat,
            &y_train,
            train_z.len(),
            ld,
            k,
            14,
            64,
            0.15,
            142 + b as u64,
        );

        for (ti, &gi) in test_idx.iter().enumerate() {
            let row_z = &test_z[ti];
            let row_l = &test_lin_flat[ti * ld..(ti + 1) * ld];
            oof_rf[gi] = rf.predict_proba(row_z);
            oof_et[gi] = et.predict_proba(row_z);
            oof_lr[gi] = lr.predict_proba_flat(row_l);
            oof_svm[gi] = svm.predict_proba_flat(row_l);
            rf.accumulate_tree_shap(row_z, &mut oof_shap[gi]);
        }
    }

    let (rf_acc, rf_f1, rf_auc, rf_cm) = compute_metrics(&ds.y, &oof_rf, k);
    let (et_acc, et_f1, et_auc, et_cm) = compute_metrics(&ds.y, &oof_et, k);
    let (lr_acc, lr_f1, lr_auc, lr_cm) = compute_metrics(&ds.y, &oof_lr, k);
    let (svm_acc, svm_f1, svm_auc, svm_cm) = compute_metrics(&ds.y, &oof_svm, k);

    let all_refs: Vec<&Vec<f64>> = ds.x.iter().collect();
    let full_std = Standardizer::fit(&all_refs, p);
    let full_z = full_std.transform(&all_refs, p);
    let full_col = ColMatrix::from_rows(&full_z, p);

    // Rayon-parallel block permutation test with live progress
    let (rf_perm_p, et_perm_p, lr_perm_p, svm_perm_p) = if n_perms > 0 {
        emit_progress(
            base_p + span_p * 0.60,
            &format!("{}: Running {} parallel block permutations (Rayon)…", ds.sub_id, n_perms),
        );
        let mut units: Vec<(usize, Vec<usize>)> = Vec::new();
        for s in 0..k {
            for b in 0..active_blocks {
                let u_idx: Vec<usize> = (0..n).filter(|&i| ds.y[i] == s && blocks[i] == b).collect();
                if !u_idx.is_empty() {
                    units.push((s, u_idx));
                }
            }
        }
        let fold_splits: Vec<(Vec<usize>, Vec<usize>)> = (0..active_blocks)
            .map(|b| {
                let tr: Vec<usize> = (0..n).filter(|&i| blocks[i] != b).collect();
                let te: Vec<usize> = (0..n).filter(|&i| blocks[i] == b).collect();
                (tr, te)
            })
            .collect();
        let full_lin_sub = LinearSubspace::fit(&full_z, p, 64);
        let full_ld = full_lin_sub.d;
        let full_lin_flat = full_lin_sub.transform_rows(&full_z);
        let fold_lin_tr: Vec<Vec<f64>> = fold_splits
            .iter()
            .map(|(tr_idx, _)| full_lin_sub.transform_indexed(&full_z, tr_idx))
            .collect();
        let perm_step = (n_perms / 25).max(1);
        let done_perms = AtomicUsize::new(0);

        let counts: (usize, usize, usize, usize) = (0..n_perms)
            .into_par_iter()
            .map(|pi| {
                let mut prng = StdRng::seed_from_u64(10_000 + pi as u64);
                let mut unit_states: Vec<usize> = units.iter().map(|u| u.0).collect();
                unit_states.shuffle(&mut prng);
                let mut perm_y = vec![0usize; n];
                for (ui, &st) in unit_states.iter().enumerate() {
                    for &idx in &units[ui].1 {
                        perm_y[idx] = st;
                    }
                }

                let mut p_rf = vec![vec![0.0; k]; n];
                let mut p_et = vec![vec![0.0; k]; n];
                let mut p_lr = vec![vec![0.0; k]; n];
                let mut p_svm = vec![vec![0.0; k]; n];

                for (fi, (tr_idx, te_idx)) in fold_splits.iter().enumerate() {
                    if tr_idx.is_empty() || te_idx.is_empty() {
                        continue;
                    }
                    let tr_y: Vec<usize> = tr_idx.iter().map(|&i| perm_y[i]).collect();

                    let m_rf = CartForest::fit_indexed(
                        &full_col,
                        &perm_y,
                        tr_idx,
                        k,
                        16,
                        4,
                        3,
                        false,
                        &mut prng,
                    );
                    let m_et = CartForest::fit_indexed(
                        &full_col,
                        &perm_y,
                        tr_idx,
                        k,
                        16,
                        4,
                        3,
                        true,
                        &mut prng,
                    );
                    let m_lr = LinearSoftmax::fit_flat(
                        &fold_lin_tr[fi],
                        &tr_y,
                        tr_idx.len(),
                        full_ld,
                        k,
                        6,
                        64,
                        0.30,
                        20_000 + (pi as u64) * 31 + fi as u64,
                    );
                    let m_svm = LinearSvmOvr::fit_flat(
                        &fold_lin_tr[fi],
                        &tr_y,
                        tr_idx.len(),
                        full_ld,
                        k,
                        5,
                        64,
                        0.20,
                        30_000 + (pi as u64) * 31 + fi as u64,
                    );

                    for &i in te_idx {
                        let row_l = &full_lin_flat[i * full_ld..(i + 1) * full_ld];
                        p_rf[i] = m_rf.predict_proba(&full_z[i]);
                        p_et[i] = m_et.predict_proba(&full_z[i]);
                        p_lr[i] = m_lr.predict_proba_flat(row_l);
                        p_svm[i] = m_svm.predict_proba_flat(row_l);
                    }
                }

                let done = done_perms.fetch_add(1, Ordering::Relaxed) + 1;
                if done % perm_step == 0 || done == n_perms {
                    emit_progress(
                        base_p + span_p * (0.60 + 0.24 * (done as f64 / n_perms as f64)),
                        &format!("{}: Block permutations {}/{} (Rayon)…", ds.sub_id, done, n_perms),
                    );
                }

                (
                    usize::from(compute_metrics(&perm_y, &p_rf, k).0 >= rf_acc),
                    usize::from(compute_metrics(&perm_y, &p_et, k).0 >= et_acc),
                    usize::from(compute_metrics(&perm_y, &p_lr, k).0 >= lr_acc),
                    usize::from(compute_metrics(&perm_y, &p_svm, k).0 >= svm_acc),
                )
            })
            .reduce(
                || (0, 0, 0, 0),
                |a, b| (a.0 + b.0, a.1 + b.1, a.2 + b.2, a.3 + b.3),
            );
        let denom = (n_perms + 1) as f64;
        (
            Some((counts.0 + 1) as f64 / denom),
            Some((counts.1 + 1) as f64 / denom),
            Some((counts.2 + 1) as f64 / denom),
            Some((counts.3 + 1) as f64 / denom),
        )
    } else {
        (None, None, None, None)
    };

    emit_progress(
        base_p + span_p * 0.85,
        &format!("{}: Computing Ledoit-Wolf Crossnobis RDM, MDS & TreeSHAP stats…", ds.sub_id),
    );

    // Crossnobis RDM & pairwise contrasts (pre-whiten each class mean once per fold)
    let lw_prec = LedoitWolfPrec::fit_within_state(&full_z, &ds.y, k, p);
    let mut w_in: Vec<Vec<Option<Vec<f64>>>> = vec![vec![None; k]; active_blocks];
    let mut w_out: Vec<Vec<Option<Vec<f64>>>> = vec![vec![None; k]; active_blocks];
    for fold in 0..active_blocks {
        let mut sum_in = vec![vec![0.0; p]; k];
        let mut sum_out = vec![vec![0.0; p]; k];
        let mut cnt_in = vec![0usize; k];
        let mut cnt_out = vec![0usize; k];
        for i in 0..n {
            let c = ds.y[i];
            if blocks[i] == fold {
                cnt_in[c] += 1;
                for j in 0..p {
                    sum_in[c][j] += full_z[i][j];
                }
            } else {
                cnt_out[c] += 1;
                for j in 0..p {
                    sum_out[c][j] += full_z[i][j];
                }
            }
        }
        for c in 0..k {
            if cnt_in[c] > 0 && cnt_out[c] > 0 {
                let ci = cnt_in[c] as f64;
                let co = cnt_out[c] as f64;
                for j in 0..p {
                    sum_in[c][j] /= ci;
                    sum_out[c][j] /= co;
                }
                w_in[fold][c] = Some(lw_prec.solve_lower(&sum_in[c]));
                w_out[fold][c] = Some(lw_prec.solve_lower(&sum_out[c]));
            }
        }
    }

    let mut rdm = vec![vec![0.0; k]; k];
    let mut pairwise_list = Vec::new();

    for a in 0..k {
        for b in (a + 1)..k {
            let mut d2_sum = 0.0;
            let mut d2_cnt = 0usize;
            for fold in 0..active_blocks {
                if let (Some(wa_i), Some(wb_i), Some(wa_o), Some(wb_o)) = (
                    &w_in[fold][a],
                    &w_in[fold][b],
                    &w_out[fold][a],
                    &w_out[fold][b],
                ) {
                    let mut dot = 0.0;
                    for j in 0..p {
                        dot += (wa_i[j] - wb_i[j]) * (wa_o[j] - wb_o[j]);
                    }
                    d2_sum += dot;
                    d2_cnt += 1;
                }
            }
            let mean_d2 = if d2_cnt == 0 {
                0.0
            } else {
                d2_sum / (d2_cnt as f64)
            };
            let crossnobis = if mean_d2 >= 0.0 {
                mean_d2.sqrt()
            } else {
                -(-mean_d2).sqrt()
            };
            let non_neg_d = mean_d2.max(0.0).sqrt();
            rdm[a][b] = non_neg_d;
            rdm[b][a] = non_neg_d;

            let mut sq_shift = 0.0;
            let mut sum_abs_g = 0.0;
            let mut p_vals = Vec::with_capacity(p);
            for j in 0..p {
                let mut va = Vec::new();
                let mut vb = Vec::new();
                for i in 0..n {
                    if ds.y[i] == a {
                        va.push(full_z[i][j]);
                    } else if ds.y[i] == b {
                        vb.push(full_z[i][j]);
                    }
                }
                let ma = if va.is_empty() {
                    0.0
                } else {
                    va.iter().sum::<f64>() / va.len() as f64
                };
                let mb = if vb.is_empty() {
                    0.0
                } else {
                    vb.iter().sum::<f64>() / vb.len() as f64
                };
                let diff = ma - mb;
                sq_shift += diff * diff;
                let var_a = if va.len() > 1 {
                    va.iter().map(|&v| (v - ma) * (v - ma)).sum::<f64>() / (va.len() - 1) as f64
                } else {
                    1.0
                };
                let var_b = if vb.len() > 1 {
                    vb.iter().map(|&v| (v - mb) * (v - mb)).sum::<f64>() / (vb.len() - 1) as f64
                } else {
                    1.0
                };
                let pooled_sd = ((((va.len().saturating_sub(1)) as f64 * var_a
                    + (vb.len().saturating_sub(1)) as f64 * var_b)
                    / (va.len() + vb.len()).saturating_sub(2).max(1) as f64)
                    .max(1e-9))
                .sqrt();
                let n_tot = va.len() + vb.len();
                let corr = if n_tot > 3 {
                    1.0 - 3.0 / (4.0 * n_tot as f64 - 9.0)
                } else {
                    1.0
                };
                sum_abs_g += ((diff / pooled_sd) * corr).abs();
                let se = (var_a / va.len().max(1) as f64 + var_b / vb.len().max(1) as f64)
                    .max(1e-12)
                    .sqrt();
                p_vals.push(normal_survival((diff / se).abs()));
            }
            let q_vals = bh_fdr(&p_vals);
            let n_fdr_sig = q_vals.iter().filter(|&&q| q <= 0.05).count();

            let mut pair_y = Vec::new();
            let mut pair_sc = Vec::new();
            for i in 0..n {
                if ds.y[i] == a || ds.y[i] == b {
                    pair_y.push(usize::from(ds.y[i] == a));
                    let den = (oof_rf[i][a] + oof_rf[i][b]).max(1e-9);
                    pair_sc.push(oof_rf[i][a] / den);
                }
            }
            let pair_auc = if pair_y.len() >= 4 {
                binary_roc_auc(&pair_y, &pair_sc, 1)
            } else {
                0.5
            };

            pairwise_list.push(MlPairwiseContrast {
                state_a: ds.state_names[a].clone(),
                state_b: ds.state_names[b].clone(),
                rms_z_shift: finite_or((sq_shift / p.max(1) as f64).sqrt(), 0.0),
                crossnobis_d: finite_or(crossnobis, 0.0),
                sum_abs_g: finite_or(sum_abs_g, 0.0),
                pairwise_auc_mean: finite_or(pair_auc, 0.5),
                n_fdr_sig,
            });
        }
    }

    let mds = classical_mds_2d(&rdm);
    let (mds_r2, mds_stress1) = mds_goodness_of_fit(&rdm, &mds);

    // Per-state signed TreeSHAP & Hedges' g (returns ALL p features)
    let mut top_markers = HashMap::new();
    for s in 0..k {
        let mut p_vals = vec![1.0; p];
        let mut hedges = vec![0.0; p];
        let mut signed_shaps = vec![0.0; p];
        let mut abs_shaps = vec![0.0; p];

        for j in 0..p {
            let mut v_state = Vec::new();
            let mut v_rest = Vec::new();
            let mut shap_abs = 0.0;
            for i in 0..n {
                shap_abs += oof_shap[i][s][j].abs();
                if ds.y[i] == s {
                    v_state.push(full_z[i][j]);
                } else {
                    v_rest.push(full_z[i][j]);
                }
            }
            let c1 = v_state.len().max(1) as f64;
            let c0 = v_rest.len().max(1) as f64;
            let m1 = v_state.iter().sum::<f64>() / c1;
            let m0 = v_rest.iter().sum::<f64>() / c0;
            let var1 = if v_state.len() > 1 {
                v_state.iter().map(|&v| (v - m1) * (v - m1)).sum::<f64>() / (v_state.len() - 1) as f64
            } else {
                1.0
            };
            let var0 = if v_rest.len() > 1 {
                v_rest.iter().map(|&v| (v - m0) * (v - m0)).sum::<f64>() / (v_rest.len() - 1) as f64
            } else {
                1.0
            };
            let pooled = ((((v_state.len().saturating_sub(1)) as f64 * var1
                + (v_rest.len().saturating_sub(1)) as f64 * var0)
                / (v_state.len() + v_rest.len()).saturating_sub(2).max(1) as f64)
                .max(1e-9))
            .sqrt();
            let corr = if n > 3 { 1.0 - 3.0 / (4.0 * n as f64 - 9.0) } else { 1.0 };
            hedges[j] = finite_or(((m1 - m0) / pooled) * corr, 0.0);
            let se = (var1 / c1 + var0 / c0).max(1e-12).sqrt();
            p_vals[j] = finite_or(normal_survival(((m1 - m0) / se).abs()), 1.0);
            let m_abs = finite_or(shap_abs / n.max(1) as f64, 0.0);
            abs_shaps[j] = m_abs;
            let sign_eff = if hedges[j] > 0.0 {
                1.0
            } else if hedges[j] < 0.0 {
                -1.0
            } else {
                0.0
            };
            signed_shaps[j] = finite_or(m_abs * sign_eff, 0.0);
        }

        let q_vals = bh_fdr(&p_vals);
        let mut sigs: Vec<MlFeatureSignature> = (0..p)
            .map(|j| MlFeatureSignature {
                feature: ds.feature_names[j].clone(),
                region: ds.feature_regions[j].clone(),
                family: ds.feature_families[j].clone(),
                hedges_g: hedges[j],
                signed_shap_rf: signed_shaps[j],
                abs_shap: abs_shaps[j],
                p_value: p_vals[j],
                q_value: q_vals[j],
            })
            .collect();
        sigs.sort_by(|a, b| {
            b.abs_shap
                .partial_cmp(&a.abs_shap)
                .unwrap_or(std::cmp::Ordering::Equal)
                .then_with(|| {
                    b.hedges_g
                        .abs()
                        .partial_cmp(&a.hedges_g.abs())
                        .unwrap_or(std::cmp::Ordering::Equal)
                })
        });
        top_markers.insert(ds.state_names[s].clone(), sigs);
    }

    // Pairwise Binary Block-CV RF TreeSHAP transition markers across all state pairs (parallelized)
    let mut pair_indices: Vec<(usize, usize)> = Vec::new();
    for a in 0..k {
        for b in (a + 1)..k {
            pair_indices.push((a, b));
        }
    }
    let total_pairs = pair_indices.len();
    let n_pair_trees = if total_pairs > 15 { 24 } else { 40 };
    let pair_step = (total_pairs / 15).max(1);
    let done_pairs = AtomicUsize::new(0);
    if total_pairs > 0 {
        emit_progress(
            base_p + span_p * 0.88,
            &format!("{}: Pairwise transition TreeSHAP 0/{total_pairs}…", ds.sub_id),
        );
    }
    let pairwise_results: Vec<(String, Vec<MlFeatureSignature>)> = pair_indices
        .into_par_iter()
        .map(|(a, b)| {
            let key = format!("{}__vs__{}", ds.state_names[a], ds.state_names[b]);
            let sub_idx: Vec<usize> = (0..n).filter(|&i| ds.y[i] == a || ds.y[i] == b).collect();
            let np = sub_idx.len();
            let mut bin_shap = vec![vec![vec![0.0; p]; 2]; np];

            if np >= 4 {
                let mut y_bin_full = vec![0usize; n];
                for &gi in &sub_idx {
                    if ds.y[gi] == a {
                        y_bin_full[gi] = 1;
                    }
                }
                let mut prng = StdRng::seed_from_u64(50_000 + (a as u64) * 97 + (b as u64));
                for fold in 0..active_blocks {
                    let mut tr_global = Vec::with_capacity(np);
                    let mut te_pairs = Vec::new();
                    for (pi, &gi) in sub_idx.iter().enumerate() {
                        if blocks[gi] == fold {
                            te_pairs.push((pi, gi));
                        } else {
                            tr_global.push(gi);
                        }
                    }
                    if tr_global.is_empty() || te_pairs.is_empty() {
                        continue;
                    }
                    let rf_bin = CartForest::fit_indexed(
                        &full_col,
                        &y_bin_full,
                        &tr_global,
                        2,
                        n_pair_trees,
                        5,
                        3,
                        false,
                        &mut prng,
                    );
                    for (pi, gi) in te_pairs {
                        rf_bin.accumulate_tree_shap(&full_z[gi], &mut bin_shap[pi]);
                    }
                }
            }

            let done = done_pairs.fetch_add(1, Ordering::Relaxed) + 1;
            if total_pairs > 0 && (done % pair_step == 0 || done == total_pairs) {
                emit_progress(
                    base_p + span_p * (0.88 + 0.09 * (done as f64 / total_pairs as f64)),
                    &format!("{}: Pairwise transition TreeSHAP {done}/{total_pairs}…", ds.sub_id),
                );
            }

            let mut p_vals = vec![1.0; p];
            let mut hedges = vec![0.0; p];
            let mut abs_shaps = vec![0.0; p];
            let mut signed_shaps = vec![0.0; p];

            for j in 0..p {
                let mut va = Vec::new();
                let mut vb = Vec::new();
                let mut sh_abs = 0.0;
                for (pi, &gi) in sub_idx.iter().enumerate() {
                    if np >= 4 {
                        sh_abs += bin_shap[pi][1][j].abs();
                    } else {
                        sh_abs += 0.5 * (oof_shap[gi][a][j].abs() + oof_shap[gi][b][j].abs());
                    }
                    if ds.y[gi] == a {
                        va.push(full_z[gi][j]);
                    } else {
                        vb.push(full_z[gi][j]);
                    }
                }
                let ca = va.len().max(1) as f64;
                let cb = vb.len().max(1) as f64;
                let ma = va.iter().sum::<f64>() / ca;
                let mb = vb.iter().sum::<f64>() / cb;
                let vara = if va.len() > 1 {
                    va.iter().map(|&v| (v - ma) * (v - ma)).sum::<f64>() / (va.len() - 1) as f64
                } else {
                    1.0
                };
                let varb = if vb.len() > 1 {
                    vb.iter().map(|&v| (v - mb) * (v - mb)).sum::<f64>() / (vb.len() - 1) as f64
                } else {
                    1.0
                };
                let pooled = ((((va.len().saturating_sub(1)) as f64 * vara
                    + (vb.len().saturating_sub(1)) as f64 * varb)
                    / (va.len() + vb.len()).saturating_sub(2).max(1) as f64)
                    .max(1e-9))
                .sqrt();
                let corr = if np > 3 { 1.0 - 3.0 / (4.0 * np as f64 - 9.0) } else { 1.0 };
                hedges[j] = finite_or(((ma - mb) / pooled) * corr, 0.0);
                let se = (vara / ca + varb / cb).max(1e-12).sqrt();
                p_vals[j] = finite_or(normal_survival(((ma - mb) / se).abs()), 1.0);
                let m_abs = finite_or(sh_abs / np.max(1) as f64, 0.0);
                abs_shaps[j] = m_abs;
                let sign_eff = if hedges[j] > 0.0 {
                    1.0
                } else if hedges[j] < 0.0 {
                    -1.0
                } else {
                    0.0
                };
                signed_shaps[j] = finite_or(m_abs * sign_eff, 0.0);
            }

            let q_vals = bh_fdr(&p_vals);
            let mut sigs: Vec<MlFeatureSignature> = (0..p)
                .map(|j| MlFeatureSignature {
                    feature: ds.feature_names[j].clone(),
                    region: ds.feature_regions[j].clone(),
                    family: ds.feature_families[j].clone(),
                    hedges_g: hedges[j],
                    signed_shap_rf: signed_shaps[j],
                    abs_shap: abs_shaps[j],
                    p_value: p_vals[j],
                    q_value: q_vals[j],
                })
                .collect();
            sigs.sort_by(|u, v| {
                v.abs_shap
                    .partial_cmp(&u.abs_shap)
                    .unwrap_or(std::cmp::Ordering::Equal)
                    .then_with(|| {
                        v.hedges_g
                            .abs()
                            .partial_cmp(&u.hedges_g.abs())
                            .unwrap_or(std::cmp::Ordering::Equal)
                    })
            });
            (key, sigs)
        })
        .collect();
    let pairwise_markers: HashMap<String, Vec<MlFeatureSignature>> =
        pairwise_results.into_iter().collect();

    // Region × Family matrix
    let ordered_std = ["Frontal", "Central", "Parietal", "Occipital"];
    let reg_set: HashSet<&str> = ds.feature_regions.iter().map(String::as_str).collect();
    let mut regions: Vec<String> = ordered_std
        .iter()
        .filter(|&&r| reg_set.contains(r))
        .map(|&r| r.to_string())
        .collect();
    let mut extra_regs: Vec<String> = reg_set
        .iter()
        .filter(|&&r| !ordered_std.contains(&r))
        .map(|&r| r.to_string())
        .collect();
    extra_regs.sort();
    regions.extend(extra_regs);

    let mut families: Vec<String> = ds
        .feature_families
        .iter()
        .cloned()
        .collect::<HashSet<_>>()
        .into_iter()
        .collect();
    families.sort();

    let mut rf_sum = vec![vec![0.0; families.len()]; regions.len()];
    let mut rf_cnt = vec![vec![0usize; families.len()]; regions.len()];
    for j in 0..p {
        if let (Some(ri), Some(fi)) = (
            regions.iter().position(|r| r == &ds.feature_regions[j]),
            families.iter().position(|f| f == &ds.feature_families[j]),
        ) {
            let mut sum_abs = 0.0;
            for i in 0..n {
                for s in 0..k {
                    sum_abs += oof_shap[i][s][j].abs();
                }
            }
            rf_sum[ri][fi] += sum_abs / ((n * k).max(1) as f64);
            rf_cnt[ri][fi] += 1;
        }
    }
    let rf_mat: Vec<Vec<f64>> = (0..regions.len())
        .map(|ri| {
            (0..families.len())
                .map(|fi| {
                    if rf_cnt[ri][fi] > 0 {
                        finite_or(rf_sum[ri][fi] / rf_cnt[ri][fi] as f64, 0.0)
                    } else {
                        0.0
                    }
                })
                .collect()
        })
        .collect();

    let mut epoch_counts = HashMap::new();
    for (s, name) in ds.state_names.iter().enumerate() {
        epoch_counts.insert(name.clone(), ds.y.iter().filter(|&&v| v == s).count());
    }
    let chance = 1.0 / (k.max(1) as f64);

    MlSubjectResult {
        sub_id: ds.sub_id.clone(),
        n_epochs: n,
        n_features: p,
        states: ds.state_names.clone(),
        epoch_counts,
        models: vec![
            MlModelMetrics {
                model: "RandomForest".to_string(),
                balanced_accuracy: finite_or(rf_acc, 0.0),
                macro_f1: finite_or(rf_f1, 0.0),
                macro_ovr_auc: finite_or(rf_auc, 0.5),
                block_perm_p: rf_perm_p,
                chance_level: chance,
                confusion_matrix: rf_cm,
            },
            MlModelMetrics {
                model: "ExtraTrees".to_string(),
                balanced_accuracy: finite_or(et_acc, 0.0),
                macro_f1: finite_or(et_f1, 0.0),
                macro_ovr_auc: finite_or(et_auc, 0.5),
                block_perm_p: et_perm_p,
                chance_level: chance,
                confusion_matrix: et_cm,
            },
            MlModelMetrics {
                model: "LogReg_L2".to_string(),
                balanced_accuracy: finite_or(lr_acc, 0.0),
                macro_f1: finite_or(lr_f1, 0.0),
                macro_ovr_auc: finite_or(lr_auc, 0.5),
                block_perm_p: lr_perm_p,
                chance_level: chance,
                confusion_matrix: lr_cm,
            },
            MlModelMetrics {
                model: "LinearSVM".to_string(),
                balanced_accuracy: finite_or(svm_acc, 0.0),
                macro_f1: finite_or(svm_f1, 0.0),
                macro_ovr_auc: finite_or(svm_auc, 0.5),
                block_perm_p: svm_perm_p,
                chance_level: chance,
                confusion_matrix: svm_cm,
            },
        ],
        pairwise: pairwise_list,
        rdm_matrix: rdm,
        mds_coords: mds,
        mds_r2,
        mds_stress1,
        top_markers,
        pairwise_markers,
        region_labels: regions,
        family_labels: families,
        region_family_shap: rf_mat,
    }
}

pub fn run_ml_shap(job: &MlShapJob) -> Result<MlShapResult, String> {
    let start = Instant::now();
    if job.subjects.is_empty() {
        return Err("No subjects/recordings provided for ML & SHAP analysis.".into());
    }
    fs::create_dir_all(&job.output_dir)
        .map_err(|e| format!("Failed creating output dir {}: {e}", job.output_dir))?;

    emit_progress(0.05, "Extracting segmented epoch features in Rust engine…");
    let mut datasets = Vec::with_capacity(job.subjects.len());
    for (i, sub) in job.subjects.iter().enumerate() {
        let ds = extract_subject_dataset(sub, &job.spatial_mode)?;
        emit_progress(
            0.05 + 0.15 * ((i + 1) as f64 / job.subjects.len() as f64),
            &format!(
                "Loaded {}: {} epochs × {} features",
                ds.sub_id,
                ds.x.len(),
                ds.feature_names.len()
            ),
        );
        datasets.push(ds);
    }

    let mut union_states = Vec::new();
    let mut seen_states = HashSet::new();
    for ds in &datasets {
        for st in &ds.state_names {
            if seen_states.insert(st.clone()) {
                union_states.push(st.clone());
            }
        }
    }

    let mut sub_results = Vec::with_capacity(datasets.len());
    for (i, ds) in datasets.iter().enumerate() {
        let base_p = 0.20 + 0.72 * (i as f64 / datasets.len() as f64);
        let span_p = 0.72 / (datasets.len() as f64);
        sub_results.push(analyze_single_subject(
            ds,
            job.n_blocks.max(2),
            job.n_perms,
            base_p,
            span_p,
        ));
    }

    let k = union_states.len();
    let mut group_rdm = vec![vec![0.0; k]; k];
    if sub_results.len() >= 2 {
        for i in 0..k {
            for j in 0..k {
                if i == j {
                    continue;
                }
                let mut sum = 0.0;
                let mut cnt = 0usize;
                for sub in &sub_results {
                    if let (Some(si), Some(sj)) = (
                        sub.states.iter().position(|s| s == &union_states[i]),
                        sub.states.iter().position(|s| s == &union_states[j]),
                    ) {
                        sum += sub.rdm_matrix[si][sj];
                        cnt += 1;
                    }
                }
                if cnt > 0 {
                    group_rdm[i][j] = sum / (cnt as f64);
                }
            }
        }
    } else if let Some(first) = sub_results.first() {
        for i in 0..k.min(first.rdm_matrix.len()) {
            for j in 0..k.min(first.rdm_matrix[i].len()) {
                group_rdm[i][j] = first.rdm_matrix[i][j];
            }
        }
    }
    let group_mds_coords = classical_mds_2d(&group_rdm);
    let (group_mds_r2, group_mds_stress1) = mds_goodness_of_fit(&group_rdm, &group_mds_coords);
    for sub in &mut sub_results {
        align_mds_orientation(
            &mut sub.mds_coords,
            &sub.states,
            &group_mds_coords,
            &union_states,
        );
    }

    emit_progress(0.95, "Writing summary JSON, CSV tables & Markdown report…");
    let mut exported = Vec::new();
    let mut model_csv = String::from(
        "subject,model,balanced_accuracy,macro_f1,macro_ovr_auc,block_perm_p,chance_level\n",
    );
    let mut sig_csv = String::from(
        "subject,state,feature,region,family,hedges_g,signed_shap_rf,abs_shap,p_value,q_value\n",
    );
    let mut pair_marker_csv = String::from(
        "subject,contrast,feature,region,family,hedges_g,signed_shap_rf,abs_shap,p_value,q_value\n",
    );
    let mut pair_csv = String::from(
        "subject,state_A,state_B,crossnobis_d,rms_z_shift,sum_abs_g,pairwise_auc,n_fdr_sig\n",
    );
    let mut md = format!(
        "# CCS_EEGStudio ML & Out-of-Sample TreeSHAP Report (Rust Engine)\n- **Mode**: `{}` | **Spatial Scope**: `{}` | **CV Folds**: {} | **Permutations**: {}\n- **States**: {}\n\n",
        job.analysis_mode,
        job.spatial_mode,
        job.n_blocks,
        job.n_perms,
        union_states.join(", ")
    );

    for sub in &sub_results {
        md.push_str(&format!(
            "## {} ({} epochs × {} features)\n| Model | BalAcc | Macro-F1 | Macro-AUC | Block Perm p |\n|---|---:|---:|---:|---:|\n",
            sub.sub_id, sub.n_epochs, sub.n_features
        ));
        for m in &sub.models {
            let p_str = m
                .block_perm_p
                .map(|p| format!("{p:.4}"))
                .unwrap_or_default();
            model_csv.push_str(&format!(
                "{},{},{:.4},{:.4},{:.4},{},{:.4}\n",
                sub.sub_id,
                m.model,
                m.balanced_accuracy,
                m.macro_f1,
                m.macro_ovr_auc,
                p_str,
                m.chance_level
            ));
            md.push_str(&format!(
                "| {} | {:.3} | {:.3} | {:.3} | {} |\n",
                m.model,
                m.balanced_accuracy,
                m.macro_f1,
                m.macro_ovr_auc,
                if p_str.is_empty() { "n/a" } else { &p_str }
            ));
        }
        md.push('\n');
        for pc in &sub.pairwise {
            pair_csv.push_str(&format!(
                "{},{},{},{:.4},{:.4},{:.4},{:.4},{}\n",
                sub.sub_id,
                pc.state_a,
                pc.state_b,
                pc.crossnobis_d,
                pc.rms_z_shift,
                pc.sum_abs_g,
                pc.pairwise_auc_mean,
                pc.n_fdr_sig
            ));
        }
        for (st, sigs) in &sub.top_markers {
            for s in sigs {
                sig_csv.push_str(&format!(
                    "{},{},\"{}\",{},{},{:.4},{:.6},{:.6},{:.6},{:.6}\n",
                    sub.sub_id,
                    st,
                    s.feature,
                    s.region,
                    s.family,
                    s.hedges_g,
                    s.signed_shap_rf,
                    s.abs_shap,
                    s.p_value,
                    s.q_value
                ));
            }
        }
        for (cname, sigs) in &sub.pairwise_markers {
            for s in sigs {
                pair_marker_csv.push_str(&format!(
                    "{},{},\"{}\",{},{},{:.4},{:.6},{:.6},{:.6},{:.6}\n",
                    sub.sub_id,
                    cname,
                    s.feature,
                    s.region,
                    s.family,
                    s.hedges_g,
                    s.signed_shap_rf,
                    s.abs_shap,
                    s.p_value,
                    s.q_value
                ));
            }
        }
    }

    let out_root = Path::new(&job.output_dir);
    for (name, body) in [
        ("model_consensus.csv", &model_csv),
        ("pairwise_contrasts.csv", &pair_csv),
        ("feature_signatures.csv", &sig_csv),
        ("pairwise_transition_markers.csv", &pair_marker_csv),
        ("report.md", &md),
    ] {
        let p = out_root.join(name);
        fs::write(&p, body).map_err(|e| format!("Failed writing {}: {e}", p.display()))?;
        exported.push(p.to_string_lossy().to_string());
    }

    let summary_path = out_root.join("summary.json");
    let mut exported_all = exported;
    exported_all.push(summary_path.to_string_lossy().to_string());

    let res = MlShapResult {
        engine: "rust_ccs_eeg_engine".to_string(),
        analysis_mode: job.analysis_mode.clone(),
        spatial_mode: job.spatial_mode.clone(),
        n_blocks: job.n_blocks,
        n_perms: job.n_perms,
        states: union_states,
        n_subjects: sub_results.len(),
        elapsed_s: start.elapsed().as_secs_f64(),
        output_dir: job.output_dir.clone(),
        subjects: sub_results,
        group_rdm,
        group_mds_coords,
        group_mds_r2,
        group_mds_stress1,
        exported_files: exported_all,
    };

    let json_text =
        serde_json::to_string_pretty(&res).map_err(|e| format!("JSON serialize error: {e}"))?;
    fs::write(&summary_path, &json_text)
        .map_err(|e| format!("Failed writing {}: {e}", summary_path.display()))?;
    emit_progress(
        1.0,
        &format!(
            "Rust ML & TreeSHAP complete in {:.2}s ({} subject(s)).",
            res.elapsed_s, res.n_subjects
        ),
    );
    Ok(res)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_rust_ml_shap_3state_trees_shap_crossnobis() {
        let tmp = std::env::temp_dir().join(format!("ccs_rust_ml_test_{}", std::process::id()));
        let _ = fs::remove_dir_all(&tmp);
        fs::create_dir_all(&tmp).unwrap();
        let csv_path = tmp.join("Sub01.features.csv");
        let out_dir = tmp.join("out");

        let mut csv = String::from(
            "Chan,Epoch,epoch_start_s,epoch_end_s,Alpha_PSD,Beta1_PSD,Gamma1_Irasa\n",
        );
        let chans = ["Fp1", "C3", "P3", "O1"];
        for ep in 0..60 {
            let t0 = ep as f64 * 2.0;
            let t1 = t0 + 2.0;
            let st = ep / 20;
            for (ci, ch) in chans.iter().enumerate() {
                let alpha = match st {
                    1 => 2.5,
                    2 => 0.3,
                    _ => 1.0,
                } + 0.05 * ((ep + ci) % 4) as f64;
                let beta = if st == 2 { 2.6 } else { 0.7 } + 0.04 * ((ep + ci) % 3) as f64;
                let gamma = if st == 1 { 0.8 } else { 0.2 } + 0.02 * (ep % 5) as f64;
                csv.push_str(&format!("{ch},{ep},{t0},{t1},{alpha},{beta},{gamma}\n"));
            }
        }
        fs::write(&csv_path, csv).unwrap();

        let job = MlShapJob {
            analysis_mode: "single_subject".into(),
            output_dir: out_dir.to_string_lossy().into(),
            spatial_mode: "4_region".into(),
            n_blocks: 4,
            n_perms: 20,
            subjects: vec![SubjectInput {
                sub_id: "Sub01".into(),
                recordings: vec![RecordingInput {
                    csv_path: csv_path.to_string_lossy().into(),
                    markers: vec![MarkerInput {
                        description: "MarkB".into(),
                        r#type: "Comment".into(),
                        start_seconds: 40.0,
                    }],
                    segments: vec![
                        SegmentInput {
                            state: "StateA".into(),
                            mode: "manual".into(),
                            start_s: Some(0.0),
                            end_s: Some(38.0),
                            marker_desc: None,
                            offset_start_s: None,
                            offset_end_s: None,
                            occurrence: None,
                        },
                        SegmentInput {
                            state: "StateB".into(),
                            mode: "relative_to_marker".into(),
                            start_s: None,
                            end_s: None,
                            marker_desc: Some("MarkB".into()),
                            offset_start_s: Some(0.0),
                            offset_end_s: Some(38.0),
                            occurrence: Some(0),
                        },
                        SegmentInput {
                            state: "StateC".into(),
                            mode: "manual".into(),
                            start_s: Some(80.0),
                            end_s: Some(118.0),
                            marker_desc: None,
                            offset_start_s: None,
                            offset_end_s: None,
                            occurrence: None,
                        },
                    ],
                }],
            }],
        };

        let res = run_ml_shap(&job).expect("rust ml_shap failed");
        assert_eq!(res.engine, "rust_ccs_eeg_engine");
        assert_eq!(res.subjects.len(), 1);
        let sub = &res.subjects[0];
        assert_eq!(sub.states, vec!["StateA", "StateB", "StateC"]);
        assert_eq!(sub.models.len(), 4);
        assert!(sub.models[0].balanced_accuracy > 0.65);
        assert!(sub.rdm_matrix.len() == 3);
        assert!(sub.mds_coords.len() == 3);
        let sigs = sub.top_markers.get("StateB").unwrap();
        assert_eq!(sigs.len(), sub.n_features);
        assert!(sigs.iter().any(|s| s.signed_shap_rf.abs() > 0.0));
        assert!(sigs.iter().any(|s| s.family == "Oscillatory_PSD"));
        assert!(sigs.iter().any(|s| s.family == "Oscillatory_IRASA"));
        assert!(sub.pairwise_markers.contains_key("StateA__vs__StateB"));
        assert!(sub.pairwise_markers.contains_key("StateA__vs__StateC"));
        assert!(sub.pairwise_markers.contains_key("StateB__vs__StateC"));
        assert_eq!(
            sub.pairwise_markers.get("StateA__vs__StateB").unwrap().len(),
            sub.n_features
        );
        assert!(sub.mds_r2.is_finite() && sub.mds_stress1.is_finite());
        assert!(res.group_mds_r2.is_finite() && res.group_mds_stress1.is_finite());
        for f in &res.exported_files {
            assert!(Path::new(f).exists());
        }
        let _ = fs::remove_dir_all(&tmp);
    }

    #[test]
    fn test_rust_ml_shap_multi_window_uses_all_windows_as_features() {
        let tmp = std::env::temp_dir().join(format!("ccs_rust_ml_mw_{}", std::process::id()));
        let _ = fs::remove_dir_all(&tmp);
        fs::create_dir_all(&tmp).unwrap();
        let csv_path = tmp.join("SubMW.features.csv");
        let out_dir = tmp.join("out");

        let mut csv = String::from(
            "Chan,Epoch,epoch_start_s,epoch_end_s,Analysis_Window_s,Alpha_PSD,Delta_DFA_short\n",
        );
        let chans = ["Fp1", "C3"];
        // State A: [0..64s), State B: [64..128s) across windows 1s, 2s, 4s
        for (w, n_ep, has_dfa) in [(1.0_f64, 128usize, false), (2.0_f64, 64usize, false), (4.0_f64, 32usize, true)] {
            for ep in 0..n_ep {
                let t0 = ep as f64 * w;
                let t1 = t0 + w;
                let st = if t0 + 0.5 * w < 64.0 { 0 } else { 1 };
                for (ci, ch) in chans.iter().enumerate() {
                    let alpha = (if st == 1 { 3.0 } else { 1.0 }) + 0.05 * ((ep + ci) % 4) as f64;
                    let dfa = if has_dfa {
                        format!("{:.4}", if st == 1 { 0.85 } else { 0.55 } + 0.01 * ci as f64)
                    } else {
                        String::new()
                    };
                    csv.push_str(&format!("{ch},{},{t0:.2},{t1:.2},{w:.1},{alpha:.4},{dfa}\n", ep + 1));
                }
            }
        }
        fs::write(&csv_path, csv).unwrap();

        let job = MlShapJob {
            analysis_mode: "single_subject".into(),
            output_dir: out_dir.to_string_lossy().into(),
            spatial_mode: "4_region".into(),
            n_blocks: 4,
            n_perms: 10,
            subjects: vec![SubjectInput {
                sub_id: "SubMW".into(),
                recordings: vec![RecordingInput {
                    csv_path: csv_path.to_string_lossy().into(),
                    markers: vec![],
                    segments: vec![
                        SegmentInput {
                            state: "StateA".into(),
                            mode: "manual".into(),
                            start_s: Some(0.0),
                            end_s: Some(64.0),
                            marker_desc: None,
                            offset_start_s: None,
                            offset_end_s: None,
                            occurrence: None,
                        },
                        SegmentInput {
                            state: "StateB".into(),
                            mode: "manual".into(),
                            start_s: Some(64.0),
                            end_s: Some(128.0),
                            marker_desc: None,
                            offset_start_s: None,
                            offset_end_s: None,
                            occurrence: None,
                        },
                    ],
                }],
            }],
        };

        let res = run_ml_shap(&job).expect("rust multi-window ml_shap failed");
        let sub = &res.subjects[0];
        let sigs = sub.top_markers.get("StateB").unwrap();
        let names: HashSet<&str> = sigs.iter().map(|s| s.feature.as_str()).collect();
        assert!(!names.contains("Analysis_Window_s"));
        assert!(names.contains("Alpha_PSD [1s]"));
        assert!(names.contains("Alpha_PSD [2s]"));
        assert!(names.contains("Alpha_PSD [4s]"));
        assert!(names.contains("Delta_DFA_short [4s]"));
        assert!(!names.contains("Delta_DFA_short [1s]"));
        assert!(!names.contains("Delta_DFA_short [2s]"));
        assert_eq!(sub.n_features, 8); // 3 windows * 2 regions (Alpha) + 1 window * 2 regions (DFA)
        assert!(sub.models[0].balanced_accuracy > 0.85);
        let _ = fs::remove_dir_all(&tmp);
    }

    #[test]
    fn test_rust_ml_shap_high_dim_many_states_fast_perms() {
        // Simulates P=600, N=600, K=10 states, 200 permutations in single-subject dataset
        let p = 600usize;
        let k = 10usize;
        let per_state = 60usize;
        let n = k * per_state;
        let mut x = Vec::with_capacity(n);
        let mut y = Vec::with_capacity(n);
        let mut rng = StdRng::seed_from_u64(777);

        for s in 0..k {
            for _ in 0..per_state {
                let mut row = Vec::with_capacity(p);
                for j in 0..p {
                    let signal = if j / 6 == s { 1.4 } else { 0.0 };
                    row.push(signal + (rng.gen::<f64>() - 0.5) * 0.8);
                }
                x.push(row);
                y.push(s);
            }
        }

        let ds = ExtractedDataset {
            sub_id: "HighDim10".to_string(),
            x,
            y,
            state_names: (0..k).map(|s| format!("State{s:02}")).collect(),
            feature_names: (0..p).map(|j| format!("Feat_{j:03}")).collect(),
            feature_regions: (0..p)
                .map(|j| ["Frontal", "Central", "Parietal", "Occipital"][j % 4].to_string())
                .collect(),
            feature_families: vec!["Oscillatory_PSD".to_string(); p],
        };

        let t0 = Instant::now();
        let res = analyze_single_subject(&ds, 5, 200, 0.2, 0.72);
        let dt = t0.elapsed().as_secs_f64();

        assert!(dt < 15.0, "High-dim 200-perm test took {dt:.2}s (expected < 15s)");
        assert_eq!(res.n_epochs, n);
        assert_eq!(res.n_features, p);
        assert_eq!(res.models.len(), 4);
        for m in &res.models {
            assert!(m.balanced_accuracy.is_finite() && m.balanced_accuracy > 0.70);
            assert!(m.macro_ovr_auc.is_finite() && m.macro_ovr_auc > 0.85);
            let pv = m.block_perm_p.expect("block_perm_p present");
            assert!(pv.is_finite() && pv > 0.0 && pv <= 0.05, "{} perm p={pv}", m.model);
        }
    }
}

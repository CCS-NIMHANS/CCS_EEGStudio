// bridge/src/feature_csv.rs
//
// Rayon-parallel single-pass feature CSV & event_markers parser for CCS_EEGStudio
// (`job_type: "parse_feature_csvs"`). Extracts requested (feature, channel)
// matrices, epoch timestamps, and deduplicated event markers in one pass per file.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs::File;
use std::io::{BufRead, BufReader};

use rayon::prelude::*;
use serde::{Deserialize, Serialize};
use serde_json::Value;

#[derive(Debug, Clone, Deserialize)]
pub struct ParseFeatureCsvsJob {
    pub files: Vec<String>,
    pub features: Vec<String>,
    pub channels: Vec<String>,
    #[serde(default)]
    pub analysis_window_seconds: Option<f64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ParsedSessionOut {
    pub path: String,
    pub epochs: HashMap<String, Vec<i64>>,
    pub values: HashMap<String, Vec<Option<f64>>>,
    pub epoch_end_seconds: HashMap<String, f64>,
    pub events: Vec<Value>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ParseFeatureCsvsResult {
    pub sessions: Vec<ParsedSessionOut>,
}

fn split_csv_line(line: &str) -> Vec<String> {
    if !line.contains('"') {
        return line.split(',').map(|s| s.to_string()).collect();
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
            fields.push(std::mem::take(&mut cur));
        } else {
            cur.push(ch);
        }
    }
    fields.push(cur);
    fields
}

fn parse_numeric(raw: &str) -> Option<f64> {
    let t = raw.trim();
    if t.is_empty() {
        return None;
    }
    if let Ok(v) = t.parse::<f64>() {
        return if v.is_finite() { Some(v) } else { None };
    }
    None
}

fn parse_one_file(
    path: &str,
    features: &[String],
    ch_index: &HashMap<String, usize>,
    n_ch: usize,
    requested_window: Option<f64>,
) -> Result<ParsedSessionOut, String> {
    let file = File::open(path).map_err(|e| format!("Failed opening {path}: {e}"))?;
    let mut reader = BufReader::with_capacity(512 * 1024, file);
    let mut header_line = String::new();
    if reader.read_line(&mut header_line).map_err(|e| e.to_string())? == 0 {
        return Err(format!("Empty CSV: {path}"));
    }
    let header: Vec<String> = split_csv_line(header_line.trim_end_matches(['\r', '\n']))
        .into_iter()
        .map(|h| h.trim().to_string())
        .collect();

    let i_chan = header
        .iter()
        .position(|h| h == "Chan")
        .ok_or_else(|| format!("CSV missing Chan column: {path}"))?;
    let i_epoch = header
        .iter()
        .position(|h| h == "Epoch")
        .ok_or_else(|| format!("CSV missing Epoch column: {path}"))?;
    let i_time = header.iter().position(|h| h == "epoch_end_s");
    let i_window = header.iter().position(|h| h == "Analysis_Window_s");
    let i_events = header.iter().position(|h| h == "event_markers");

    let mut feat_names = Vec::new();
    let mut feat_cols = Vec::new();
    for f in features {
        if let Some(col) = header.iter().position(|h| h == f) {
            feat_names.push(f.clone());
            feat_cols.push(col);
        }
    }

    // If Analysis_Window_s is present and caller left window = None, buffer initial rows
    // to pick the minimum finite positive window length (matching Dart firstOrNull after sort).
    let mut buffered_lines: Vec<String> = Vec::new();
    let selected_window: Option<f64> = match (i_window, requested_window) {
        (Some(_), Some(w)) => Some(w),
        (Some(iw), None) => {
            let mut min_w: Option<f64> = None;
            let mut line = String::new();
            for _ in 0..400 {
                line.clear();
                if reader.read_line(&mut line).map_err(|e| e.to_string())? == 0 {
                    break;
                }
                let trimmed = line.trim_end_matches(['\r', '\n']).to_string();
                if trimmed.is_empty() {
                    continue;
                }
                let cols = split_csv_line(&trimmed);
                if let Some(raw_w) = cols.get(iw) {
                    if let Some(w) = parse_numeric(raw_w) {
                        if w > 0.0 {
                            min_w = Some(min_w.map_or(w, |cur| cur.min(w)));
                        }
                    }
                }
                buffered_lines.push(trimmed);
            }
            if min_w.is_none() {
                return Err(format!("No valid extraction window lengths in {path}"));
            }
            min_w
        }
        (None, _) => None,
    };

    let n_feats = feat_names.len();
    let mut sums: Vec<BTreeMap<i64, Vec<f64>>> = vec![BTreeMap::new(); n_feats];
    let mut cnts: Vec<BTreeMap<i64, Vec<u32>>> = vec![BTreeMap::new(); n_feats];
    let mut epoch_end_seconds: HashMap<String, f64> = HashMap::new();
    let mut events_map: HashMap<String, Value> = HashMap::new();
    let mut seen_event_raw: HashSet<String> = HashSet::new();

    let mut process_line = |line: &str| {
        if line.is_empty() {
            return;
        }
        let fields = split_csv_line(line);

        // Extract events first regardless of channel filter so no events on unplotted channels drop.
        if let Some(ie) = i_events {
            if let Some(raw_ev) = fields.get(ie) {
                let t = raw_ev.trim();
                if !t.is_empty() && t != "[]" && seen_event_raw.insert(t.to_string()) {
                    if let Ok(Value::Array(arr)) = serde_json::from_str::<Value>(t) {
                        for item in arr {
                            if let Ok(key) = serde_json::to_string(&item) {
                                events_map.entry(key).or_insert(item);
                            }
                        }
                    }
                }
            }
        }

        if fields.len() <= i_chan || fields.len() <= i_epoch {
            return;
        }
        if let (Some(iw), Some(sel_w)) = (i_window, selected_window) {
            let ok = fields
                .get(iw)
                .and_then(|s| parse_numeric(s))
                .is_some_and(|w| (w - sel_w).abs() < 1e-3);
            if !ok {
                return;
            }
        }
        let ch = fields[i_chan].trim();
        let ci = match ch_index.get(ch) {
            Some(&idx) => idx,
            None => return,
        };
        let ep_f = match fields[i_epoch].trim().parse::<f64>() {
            Ok(v) if v.is_finite() => v,
            _ => return,
        };
        let ep = ep_f.round() as i64;
        if let Some(it) = i_time {
            if let Some(t_val) = fields.get(it).and_then(|s| parse_numeric(s)) {
                epoch_end_seconds.insert(ep.to_string(), t_val);
            }
        }
        for fi in 0..n_feats {
            let col = feat_cols[fi];
            if let Some(raw_v) = fields.get(col) {
                if let Some(v) = parse_numeric(raw_v) {
                    let sm = sums[fi].entry(ep).or_insert_with(|| vec![0.0; n_ch]);
                    let ct = cnts[fi].entry(ep).or_insert_with(|| vec![0; n_ch]);
                    sm[ci] += v;
                    ct[ci] += 1;
                }
            }
        }
    };

    for line in &buffered_lines {
        process_line(line);
    }
    let mut line_buf = String::new();
    while reader.read_line(&mut line_buf).map_err(|e| e.to_string())? > 0 {
        let trimmed = line_buf.trim_end_matches(['\r', '\n']);
        process_line(trimmed);
        line_buf.clear();
    }

    let mut epochs_out: HashMap<String, Vec<i64>> = HashMap::new();
    let mut values_out: HashMap<String, Vec<Option<f64>>> = HashMap::new();
    let any_epochs = sums.iter().any(|m| !m.is_empty());
    if !any_epochs && i_window.is_some() && requested_window.is_some() {
        return parse_one_file(path, features, ch_index, n_ch, None);
    }
    for fi in 0..n_feats {
        let ep_keys: Vec<i64> = sums[fi].keys().copied().collect();
        let mut mat = Vec::with_capacity(ep_keys.len() * n_ch);
        for &ep in &ep_keys {
            let sm = &sums[fi][&ep];
            let ct = &cnts[fi][&ep];
            for ch in 0..n_ch {
                mat.push(if ct[ch] == 0 {
                    None
                } else {
                    Some(sm[ch] / (ct[ch] as f64))
                });
            }
        }
        epochs_out.insert(feat_names[fi].clone(), ep_keys);
        values_out.insert(feat_names[fi].clone(), mat);
    }

    let mut events: Vec<Value> = events_map.into_values().collect();
    events.sort_by(|a, b| {
        let oa = a.get("onset_s").and_then(|v| v.as_f64()).unwrap_or(0.0);
        let ob = b.get("onset_s").and_then(|v| v.as_f64()).unwrap_or(0.0);
        oa.partial_cmp(&ob).unwrap_or(std::cmp::Ordering::Equal)
    });

    Ok(ParsedSessionOut {
        path: path.to_string(),
        epochs: epochs_out,
        values: values_out,
        epoch_end_seconds,
        events,
    })
}

pub fn run_parse_feature_csvs(job: &ParseFeatureCsvsJob) -> Result<ParseFeatureCsvsResult, String> {
    let ch_index: HashMap<String, usize> = job
        .channels
        .iter()
        .enumerate()
        .map(|(i, c)| (c.clone(), i))
        .collect();
    let n_ch = job.channels.len();

    let sessions: Result<Vec<ParsedSessionOut>, String> = job
        .files
        .par_iter()
        .map(|p| parse_one_file(p, &job.features, &ch_index, n_ch, job.analysis_window_seconds))
        .collect();

    Ok(ParseFeatureCsvsResult {
        sessions: sessions?,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[test]
    fn test_single_pass_parse_feature_csvs_and_events() {
        let tmp = std::env::temp_dir().join(format!("ccs_feat_csv_test_{}", std::process::id()));
        let _ = fs::remove_dir_all(&tmp);
        fs::create_dir_all(&tmp).unwrap();
        let csv_path = tmp.join("sess.features.csv");

        let ev1 = r#""[{""type"":""Comment"",""label"":""C1"",""onset_s"":1.0,""duration_s"":0.0}]""#;
        let ev0 = r#""[{""type"":""Stimulus"",""label"":""S1"",""onset_s"":0.2,""duration_s"":0.0}]""#;
        let csv = format!(
            "Chan,Epoch,epoch_end_s,Gamma1_Irasa,event_markers\n\
             Fp1,1,4.0,0.42,{ev1}\n\
             Fp2,1,4.0,0.58,{ev1}\n\
             Fp1,0,2.0,0.10,{ev0}\n\
             Fp2,0,2.0,0.30,[]\n"
        );
        fs::write(&csv_path, csv).unwrap();

        let job = ParseFeatureCsvsJob {
            files: vec![csv_path.to_string_lossy().into()],
            features: vec!["Gamma1_Irasa".into()],
            channels: vec!["Fp1".into(), "Fp2".into()],
            analysis_window_seconds: None,
        };
        let res = run_parse_feature_csvs(&job).unwrap();
        assert_eq!(res.sessions.len(), 1);
        let s = &res.sessions[0];
        assert_eq!(s.epochs["Gamma1_Irasa"], vec![0, 1]);
        assert_eq!(
            s.values["Gamma1_Irasa"],
            vec![Some(0.10), Some(0.30), Some(0.42), Some(0.58)]
        );
        assert_eq!(s.epoch_end_seconds.get("0").copied(), Some(2.0));
        assert_eq!(s.events.len(), 2);
        assert_eq!(s.events[0]["label"], "S1");
        assert_eq!(s.events[1]["label"], "C1");

        let _ = fs::remove_dir_all(&tmp);
    }
}

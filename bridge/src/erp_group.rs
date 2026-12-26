//! Guided group ERP comparison: scan → build → compare.
//!
//! * `erp_group_scan`  reads headers and markers only, never samples.
//! * `erp_group_build` turns each recording into a small binary file of condition averages
//!   (`.erpavg`). Unchanged recordings are reused, so reopening or adding files is quick.
//! * `erp_group_compare` works only on those averages. Including or excluding a participant
//!   therefore never re-reads EEG.
//!
//! Inference is at participant level. Nothing here excludes a participant automatically:
//! quality flags are suggestions for a reviewer. Methods: docs/erp_group_comparison.md.
use crate::{erp_math as math, erp_overlap as overlap, erp_workbench as wb, neuroscan, Recording};
use ccs_algorithm::eeg::{montage::lookup_electrode_pos, ransac::make_interpolation_matrix};
use nalgebra::{DMatrix, DVector};
use rand::{rngs::StdRng, seq::SliceRandom, Rng, SeedableRng};
use rayon::prelude::*;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use statrs::distribution::{ContinuousCDF, StudentsT};
use std::{
    collections::{BTreeMap, HashSet},
    fs,
    hash::{Hash, Hasher},
    io::Write,
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicUsize, Ordering},
        Mutex,
    },
};

const MAGIC: &[u8; 8] = b"ERPAVG01";
/// Bump when the numbers produced from identical settings change.
/// Condition membership, first sample, left and right exchanged, source event.
type Trial = (Vec<bool>, i64, bool, usize);

const PIPELINE_VERSION: u32 = 1;
/// Raised when events taken from E-Prime logs change, so that only those averages are redone.
const LOG_VERSION: u32 = 2;
/// Default smallest number of accepted trials per condition in a comparison.
const MIN_TRIALS: usize = 8;

fn text<E: std::fmt::Display>(e: E) -> String {
    e.to_string()
}

// ───────────────────────────── settings ─────────────────────────────

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct Cleaning {
    /// Hz; 0 disables.
    pub high_pass: f64,
    pub low_pass: f64,
    /// Integer decimation to at least this rate; 0 keeps the native rate.
    pub target_rate: f64,
    /// "average", "none", or comma-separated channel names.
    pub reference: String,
    /// Online reference to restore as a channel before re-referencing (for example FCz).
    pub online_reference: String,
    pub interpolate_bad: bool,
    pub remove_blinks: bool,
    /// Baseline-corrected absolute threshold, µV; 0 disables.
    pub reject_uv: f64,
}
impl Default for Cleaning {
    fn default() -> Self {
        Self {
            high_pass: 0.1,
            low_pass: 30.,
            target_rate: 250.,
            reference: "average".into(),
            online_reference: String::new(),
            interpolate_bad: true,
            remove_blinks: true,
            reject_uv: 100.,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Comparison {
    pub name: String,
    pub a: String,
    pub b: String,
    #[serde(default)]
    pub components: Vec<wb::ComponentSpec>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Condition {
    pub name: String,
    pub codes: Vec<String>,
    /// The stimulus reached the participant this long after its trigger (milliseconds).
    #[serde(default)]
    pub delay_ms: f64,
    /// Events averaged with left and right electrodes exchanged, for lateralised components.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub mirror_codes: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub rule: Option<ResponseRule>,
    /// Time the event by the logged onset of this E-Prime object instead of the EEG marker, for
    /// markers that are not sent when the stimulus appears. The codes then select log entries.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub log_onset: String,
    /// Extra delay of single codes, for sounds that start at different points of their files.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub code_delays: BTreeMap<String, f64>,
}
impl Condition {
    /// Delay of an event with this (normalised) code, in seconds.
    fn delay(&self, c: &str) -> f64 {
        let own = self.code_delays.iter().find(|(k, _)| c == code(k) || c.ends_with(&format!(" {}", code(k))));
        (self.delay_ms + own.map_or(0., |v| *v.1)) / 1e3
    }
    /// The event is one of this condition's, straight or with left and right exchanged.
    fn takes(&self, c: &str, mirror: bool) -> bool {
        let timed = self.log_onset.trim();
        let list = if mirror { &self.mirror_codes } else { &self.codes };
        list.iter().any(|q| if timed.is_empty() { code(q) == c } else { code(&format!("{timed} {}", code(q))) == c })
    }
    fn needs_log(&self) -> bool {
        let rule = self.rule.iter().flat_map(|r| r.next.iter().chain(&r.not_next).chain(&r.previous));
        !self.log_onset.trim().is_empty() || self.codes.iter().chain(&self.mirror_codes).chain(rule).any(|q| is_response(q))
    }
}

/// Keeps an event only when the neighbouring response or stimulus fits.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct ResponseRule {
    /// The first of `next` or `not_next` after the event must be one of `next`.
    pub next: Vec<String>,
    pub not_next: Vec<String>,
    /// One of these must precede the event.
    pub previous: Vec<String>,
    /// Allowed distance in milliseconds, for both directions.
    pub within_ms: [f64; 2],
}
impl ResponseRule {
    fn keeps(&self, events: &[wb::Event], at: usize) -> bool {
        let has = |list: &[String], e: &wb::Event| list.iter().any(|c| code(c) == code(&e.label));
        let [lo, hi] = self.within_ms.map(|v| v / 1e3);
        let onset = events[at].onset;
        let ok = |gap: f64| gap >= lo - 1e-9 && gap <= hi + 1e-9;
        let after = self.next.is_empty()
            || events[at + 1..]
                .iter()
                .take_while(|e| e.onset - onset <= hi + 1e-9)
                .find(|e| has(&self.next, e) || has(&self.not_next, e))
                .is_some_and(|e| has(&self.next, e) && ok(e.onset - onset));
        let before = self.previous.is_empty()
            || events[..at]
                .iter()
                .rev()
                .take_while(|e| onset - e.onset <= hi + 1e-9)
                .find(|e| has(&self.previous, e))
                .is_some_and(|e| ok(onset - e.onset));
        after && before
    }
}

/// PO7 ↔ PO8, C3 ↔ C4; midline electrodes and those without a partner stay.
fn mirrored(labels: &[String]) -> Vec<usize> {
    labels
        .iter()
        .enumerate()
        .map(|(i, l)| {
            let up = l.to_uppercase();
            let at = up.find(|c: char| c.is_ascii_digit()).unwrap_or(up.len());
            let Ok(n) = up[at..].parse::<usize>() else { return i };
            let other = format!("{}{}", &up[..at], if n % 2 == 1 { n + 1 } else { n.saturating_sub(1) });
            labels.iter().position(|m| m.to_uppercase() == other).unwrap_or(i)
        })
        .collect()
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Session {
    pub name: String,
    pub conditions: Vec<Condition>,
    pub epoch: [f64; 2],
    pub baseline: [f64; 2],
    /// Ignore events before the last pause longer than this (seconds) in the first fifth of
    /// the events: a practice block. 0 disables.
    #[serde(default)]
    pub practice_gap: f64,
    /// Leave out the trials that the E-Prime log calls practice.
    #[serde(default)]
    pub practice_from_log: bool,
    #[serde(default)]
    pub comparisons: Vec<Comparison>,
    /// Present: also make an average corrected for overlapping responses.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub overlap: Option<Overlap>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct Overlap {
    /// Further events of the same recordings that evoke responses, besides the conditions of
    /// the session itself: key presses, tones, distractors.
    pub also: Vec<Condition>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Input {
    pub path: String,
    #[serde(default)]
    pub subject: String,
    #[serde(default)]
    pub group: String,
    #[serde(default)]
    pub session: String,
    /// Marker file to use in place of the one named in the header.
    #[serde(default)]
    pub marker_path: String,
    /// E-Prime log of this recording; empty: a log of the same name beside it, if any.
    #[serde(default)]
    pub log_path: String,
}

#[derive(Deserialize)]
pub struct ScanJob {
    #[serde(default)]
    pub folders: Vec<String>,
    #[serde(default)]
    pub inputs: Vec<Input>,
}

#[derive(Deserialize)]
pub struct BuildJob {
    pub inputs: Vec<Input>,
    pub sessions: Vec<Session>,
    #[serde(default)]
    pub cleaning: Cleaning,
    pub cache: String,
    #[serde(default)]
    pub force: bool,
    #[serde(default)]
    pub workers: usize,
}

// ───────────────────────────── loading ─────────────────────────────

struct Header {
    data: PathBuf,
    marker: PathBuf,
    channels: usize,
    rate: f64,
    labels: Vec<String>,
    scale: Vec<f32>,
    format: String,
    vectorized: bool,
}

fn vhdr(path: &Path) -> Result<Header, String> {
    let bytes = fs::read(path).map_err(|e| format!("Cannot read {}: {e}", path.display()))?;
    let body = String::from_utf8_lossy(&bytes);
    let (mut section, mut data, mut marker) = (String::new(), String::new(), String::new());
    let (mut channels, mut interval, mut format, mut vectorized) =
        (0usize, 0f64, "IEEE_FLOAT_32".to_string(), false);
    let mut names = BTreeMap::new();
    for line in body.lines().map(str::trim) {
        if line.starts_with('[') && line.ends_with(']') {
            section = line[1..line.len() - 1].to_lowercase();
            if section == "comment" {
                break;
            }
            continue;
        }
        if line.starts_with(';') {
            continue;
        }
        let Some((k, v)) = line.split_once('=') else {
            continue;
        };
        let (k, v) = (k.trim().to_lowercase(), v.trim());
        match (section.as_str(), k.as_str()) {
            ("common infos", "datafile") => data = v.into(),
            ("common infos", "markerfile") => marker = v.into(),
            ("common infos", "numberofchannels") => channels = v.parse().unwrap_or(0),
            ("common infos", "samplinginterval") => interval = v.parse().unwrap_or(0.),
            ("common infos", "dataorientation") => {
                vectorized = v.to_uppercase().starts_with("VECTORIZED")
            }
            ("binary infos", "binaryformat") => format = v.to_uppercase(),
            ("channel infos", key) if key.starts_with("ch") => {
                if let Ok(i) = key[2..].parse::<usize>() {
                    let p: Vec<&str> = v.split(',').collect();
                    let unit = p.get(3).map(|u| u.trim().to_lowercase()).unwrap_or_default();
                    let factor = match unit.as_str() {
                        "v" => 1e6,
                        "mv" => 1e3,
                        "nv" => 1e-3,
                        _ => 1.,
                    };
                    let res = p
                        .get(2)
                        .and_then(|r| r.trim().parse::<f32>().ok())
                        .unwrap_or(1.);
                    names.insert(i, (p[0].trim().replace("\\1", ","), res * factor));
                }
            }
            _ => {}
        }
    }
    if channels == 0 || interval <= 0. {
        return Err("The .vhdr header has no channel count or sampling interval".into());
    }
    let dir = path.parent().unwrap_or(Path::new(""));
    let stem = path.file_stem().unwrap_or_default().to_string_lossy();
    // Renamed recordings keep the old name inside the header; the sibling with the header's own
    // name is then the right companion.
    let companion = |declared: &str, ext: &str| {
        let name = declared
            .rsplit(['/', '\\'])
            .next()
            .unwrap_or("")
            .replace("$b", &stem);
        let direct = dir.join(&name);
        if !name.is_empty() && direct.is_file() {
            direct
        } else {
            dir.join(format!("{stem}.{ext}"))
        }
    };
    let get = |i: usize| {
        names
            .get(&i)
            .cloned()
            .unwrap_or_else(|| (format!("Ch{i}"), 1.))
    };
    Ok(Header {
        data: companion(&data, "eeg"),
        marker: companion(&marker, "vmrk"),
        channels,
        rate: 1e6 / interval,
        labels: (1..=channels).map(|i| get(i).0).collect(),
        scale: (1..=channels).map(|i| get(i).1).collect(),
        format,
        vectorized,
    })
}

/// BrainVision markers as events in seconds. Position 1 is the first sample.
pub fn read_vmrk(path: &Path, rate: f64) -> Result<Vec<wb::Event>, String> {
    let bytes = fs::read(path).map_err(|_| {
        format!(
            "Marker file {} is missing",
            path.file_name().unwrap_or_default().to_string_lossy()
        )
    })?;
    let body = String::from_utf8_lossy(&bytes);
    let mut out = Vec::new();
    for line in body.lines() {
        let Some(rest) = line.trim().strip_prefix("Mk") else {
            continue;
        };
        let Some((_, v)) = rest.split_once('=') else {
            continue;
        };
        let p: Vec<&str> = v.split(',').collect();
        let Some(pos) = p.get(2).and_then(|s| s.trim().parse::<f64>().ok()) else {
            continue;
        };
        if p[0] == "New Segment" || p[1].trim().is_empty() {
            continue;
        }
        out.push(wb::Event {
            label: p[1].trim().into(),
            onset: (pos - 1.).max(0.) / rate,
            duration: p
                .get(3)
                .and_then(|s| s.trim().parse::<f64>().ok())
                .unwrap_or(0.)
                / rate,
            index: out.len() + 1,
        });
    }
    out.sort_by(|a, b| a.onset.total_cmp(&b.onset));
    Ok(out)
}

/// Events of a BrainVision recording, located through its header.
/// Events of a recording whose marker file was chosen by hand.
pub(crate) fn marker_file_events(i: &Input) -> Result<Vec<wb::Event>, String> {
    read_vmrk(Path::new(&i.marker_path), vhdr(Path::new(&i.path))?.rate)
}
pub fn vhdr_events(path: &Path) -> Result<Vec<wb::Event>, String> {
    let h = vhdr(path)?;
    read_vmrk(&h.marker, h.rate)
}

fn is_vhdr(path: &str) -> bool {
    path.to_lowercase().ends_with(".vhdr")
}

/// Every natively readable recording format, with app metadata applied.
pub fn load_any(path: &str) -> Result<Recording, String> {
    let p = Path::new(path);
    let low = path.to_lowercase();
    let mut rec = if low.ends_with(".edf") || low.ends_with(".bdf") {
        crate::load_edf(p)?
    } else if low.ends_with(".fif") {
        crate::mne_fif::load_fif(p)?
    } else if low.ends_with(".xdf") {
        crate::xdf_loader::load_xdf(p)?.recording
    } else if low.ends_with(".cnt") {
        neuroscan::load(p)?
    } else if low.ends_with(".vhdr") {
        ccs_algorithm::eeg::vhdr_loader::load_vhdr(p)?
    } else {
        ccs_algorithm::eeg::preprocessing::load_portable(p)?
    };
    crate::recording_metadata::apply(&mut rec, p)?;
    Ok(rec)
}

fn is_scalp(label: &str) -> bool {
    let up = label.to_uppercase();
    ![
        "EOG", "ECG", "EKG", "EMG", "GSR", "RESP", "STATUS", "TRIG", "PPG", "AUX", "X_DIR",
        "Y_DIR", "Z_DIR",
    ]
    .iter()
    .any(|s| up.contains(s))
        && !["HEO", "VEO"].contains(&up.trim())
}

pub(crate) fn code(label: &str) -> String {
    let compact: String = label.chars().filter(|c| !c.is_whitespace()).collect();
    let tail = compact.rsplit('/').next().unwrap_or("").to_uppercase();
    let digits = tail.strip_prefix('S').unwrap_or(&tail);
    match digits.parse::<i64>() {
        Ok(n) => n.to_string(),
        Err(_) => label.trim().to_uppercase(),
    }
}

// ───────────────────────────── key presses from E-Prime ─────────────────────────────

/// E-Prime log next to a recording. Its key presses are often missing from the EEG markers.
pub(crate) fn eprime_log(input: &Input) -> Option<PathBuf> {
    if !input.log_path.is_empty() {
        return Some(PathBuf::from(&input.log_path));
    }
    let p = Path::new(&input.path);
    let stem = p.file_stem()?.to_string_lossy().to_string();
    [format!("{stem}.txt"), format!("{stem}_EPrime.txt")]
        .iter()
        .map(|n| p.with_file_name(n))
        .find(|f| f.is_file())
}

pub(crate) fn eprime_text(path: &Path) -> Option<String> {
    let b = fs::read(path).ok()?;
    let wide = |f: fn([u8; 2]) -> u16| {
        String::from_utf16_lossy(&b[2..].chunks_exact(2).map(|c| f([c[0], c[1]])).collect::<Vec<_>>())
    };
    let t = match b.get(..2)? {
        [0xFF, 0xFE] => wide(u16::from_le_bytes),
        [0xFE, 0xFF] => wide(u16::from_be_bytes),
        _ => String::from_utf8_lossy(&b).into_owned(),
    };
    t.trim_start_matches('\u{feff}').trim_start().starts_with("*** Header Start").then_some(t)
}

pub(crate) type Frame<'a> = BTreeMap<&'a str, &'a str>;

pub(crate) fn eprime_frames(text: &str) -> Vec<Frame<'_>> {
    let mut frames: Vec<Frame> = Vec::new();
    let mut open = false;
    for line in text.lines().map(str::trim) {
        if line.contains("LogFrame Start") {
            frames.push(BTreeMap::new());
            open = true;
        } else if line.contains("LogFrame End") {
            open = false;
        } else if open {
            if let (Some((k, v)), Some(f)) = (line.split_once(':'), frames.last_mut()) {
                f.insert(k.trim(), v.trim());
            }
        }
    }
    frames
}
pub(crate) fn logged(f: &Frame, k: &str) -> f64 {
    f.get(k).and_then(|v| v.parse::<f64>().ok()).unwrap_or(0.)
}
pub(crate) fn marker_columns<'a>(frames: &[Frame<'a>]) -> Vec<&'a str> {
    let keys: HashSet<&str> = frames.iter().flat_map(|f| f.keys().copied()).collect();
    let mut out: Vec<&str> = keys
        .into_iter()
        .filter(|k| {
            let l = k.to_lowercase();
            !k.contains('.') && ["marker", "trigger", "code"].iter().any(|w| l.contains(w))
        })
        .collect();
    out.sort_unstable();
    out
}

/// How well the values of one column tell the values of another, 0 to 1.
pub(crate) fn tells(pairs: &[(String, &str)]) -> f64 {
    let mut by: BTreeMap<&str, BTreeMap<&str, usize>> = BTreeMap::new();
    let mut all: BTreeMap<&str, usize> = BTreeMap::new();
    for (a, b) in pairs {
        *by.entry(a).or_default().entry(b).or_insert(0) += 1;
        *all.entry(b).or_insert(0) += 1;
    }
    let n = pairs.len() as f64;
    let chance = all.values().copied().max().unwrap_or(0) as f64 / n;
    let known = by.values().map(|m| *m.values().max().unwrap()).sum::<usize>() as f64 / n;
    if chance >= 1. { 0. } else { (known - chance) / (1. - chance) }
}

/// Lag between the EEG and the log, in milliseconds, per log frame of one display.
///
/// Several markers may follow the display regularly. The one that belongs to it is the one that
/// tells the correct answer: a tone marker is regular too, but says nothing about the picture.
/// The most regular marker then tracks drift between the two clocks.
fn eprime_lags(frames: &[Frame], object: &str, events: &[wb::Event]) -> Vec<(usize, f64)> {
    let (onset, cresp) = (format!("{object}.OnsetTime"), format!("{object}.CRESP"));
    let mut by_code: BTreeMap<String, Vec<f64>> = BTreeMap::new();
    for e in events {
        by_code.entry(code(&e.label)).or_default().push(e.onset * 1e3);
    }
    struct Fit {
        rough: f64,
        middle: f64,
        tells: f64,
        smooth: Vec<(usize, f64)>,
    }
    let mut fits: Vec<Fit> = Vec::new();
    for marker in marker_columns(frames) {
        let trials: Vec<(usize, f64, &Vec<f64>)> = frames
            .iter()
            .enumerate()
            .filter_map(|(i, f)| {
                let o = logged(f, &onset);
                let times = by_code.get(&code(f.get(marker)?))?;
                (o > 0.).then_some((i, o, times))
            })
            .collect();
        if trials.len() < 10 {
            continue;
        }
        let mut bins: BTreeMap<i64, usize> = BTreeMap::new();
        for (_, o, times) in &trials {
            for t in *times {
                *bins.entry(((t - o) / 100.).round() as i64).or_insert(0) += 1;
            }
        }
        // Neighbouring bins together: the true lag may sit on a border.
        let near = |b: i64| (-1..=1).map(|d| bins.get(&(b + d)).copied().unwrap_or(0)).sum::<usize>();
        let Some(top) = bins.keys().copied().max_by_key(|b| (near(*b), bins[b], -b)) else {
            continue;
        };
        let mut lag = top as f64 * 100.;
        let mut found: Vec<(usize, f64)> = Vec::new();
        for (i, o, times) in &trials {
            let nearest = times.iter().map(|t| t - o).min_by(|a, b| (a - lag).abs().total_cmp(&(b - lag).abs()));
            if let Some(d) = nearest.filter(|d| (d - lag).abs() < 400.) {
                found.push((*i, d));
                let from = found.len().saturating_sub(15);
                lag = median(&mut found[from..].iter().map(|x| x.1).collect::<Vec<_>>());
            }
        }
        if found.len() * 10 < trials.len() * 6 {
            continue;
        }
        let smooth: Vec<(usize, f64)> = (0..found.len())
            .map(|k| {
                let part = &found[k.saturating_sub(7)..(k + 8).min(found.len())];
                (found[k].0, median(&mut part.iter().map(|x| x.1).collect::<Vec<_>>()))
            })
            .collect();
        let answers: Vec<(String, &str)> = frames
            .iter()
            .filter_map(|f| {
                let c = f.get(cresp.as_str()).filter(|c| !c.is_empty())?;
                Some((code(f.get(marker)?), *c))
            })
            .collect();
        let rough = median(&mut found.iter().zip(&smooth).map(|(a, b)| (a.1 - b.1).abs()).collect::<Vec<_>>());
        if rough > 60. {
            continue;
        }
        fits.push(Fit {
            rough,
            middle: median(&mut smooth.iter().map(|x| x.1).collect::<Vec<_>>()),
            tells: if answers.is_empty() { 0. } else { tells(&answers) },
            smooth,
        });
    }
    let most = fits.iter().map(|f| f.tells).fold(0., f64::max);
    let finest = |v: &[&Fit]| v.iter().map(|f| f.rough).fold(f64::INFINITY, f64::min);
    let own: Vec<&Fit> = fits.iter().filter(|f| f.tells >= most - 0.05).collect();
    let limit = finest(&own) + 2.;
    // Equally regular markers of one display: the last one sent.
    let Some(own) = own.into_iter().filter(|f| f.rough <= limit).max_by(|a, b| a.middle.total_cmp(&b.middle)) else {
        return Vec::new();
    };
    let clock = fits
        .iter()
        .filter(|f| f.smooth.len() * 10 >= own.smooth.len() * 9)
        .min_by(|a, b| a.rough.total_cmp(&b.rough))
        .unwrap_or(own);
    clock.smooth.iter().map(|&(i, lag)| (i, lag - clock.middle + own.middle)).collect()
}

/// Objects of a log that collected key presses.
fn eprime_answered(frames: &[Frame]) -> Vec<String> {
    let mut out: Vec<String> = frames
        .iter()
        .flat_map(|f| {
            f.iter().filter_map(|(k, v)| {
                let o = k.strip_suffix(".RESP").filter(|_| !v.is_empty())?;
                (logged(f, &format!("{o}.RT")) > 0. && logged(f, &format!("{o}.OnsetTime")) > 0.).then(|| o.to_string())
            })
        })
        .collect();
    out.sort();
    out.dedup();
    out
}

/// Key presses of an E-Prime log on the clock of the EEG: `PRESS <key>`, and `CORRECT` or `WRONG`.
fn eprime_responses(text: &str, events: &[wb::Event]) -> Vec<wb::Event> {
    let frames = eprime_frames(text);
    let mut out = Vec::new();
    for object in eprime_answered(&frames) {
        let field = |n: &str| format!("{object}.{n}");
        for (i, lag) in eprime_lags(&frames, &object, events) {
            let f = &frames[i];
            let text = |n: &str| f.get(field(n).as_str()).copied().unwrap_or("");
            let rt = logged(f, &field("RT"));
            if rt <= 0. || text("RESP").is_empty() {
                continue;
            }
            let at = (logged(f, &field("OnsetTime")) + rt + lag) / 1e3;
            let mut add = |label: String| out.push(wb::Event { label, onset: at, duration: 0., index: 0 });
            add(format!("PRESS {}", text("RESP")));
            if !text("CRESP").is_empty() {
                add(if logged(f, &field("ACC")) > 0. { "CORRECT" } else { "WRONG" }.into());
            }
        }
    }
    out
}

/// Logged onsets of one object on the clock of the EEG, labelled with each marker value of its
/// trial: `<object> 8`. The clock comes from the display that was answered.
fn eprime_onsets(text: &str, object: &str, events: &[wb::Event]) -> Vec<wb::Event> {
    let frames = eprime_frames(text);
    let columns = marker_columns(&frames);
    let mut out: Vec<wb::Event> = Vec::new();
    for answered in eprime_answered(&frames) {
        let lags = eprime_lags(&frames, &answered, events);
        if lags.is_empty() {
            continue;
        }
        for i in 0..frames.len() {
            let at = logged(&frames[i], &format!("{object}.OnsetTime"));
            if at <= 0. {
                continue;
            }
            // Trials without an answer, such as passive viewing, borrow the lag of the nearest one.
            let k = lags.partition_point(|l| l.0 < i);
            let lag = [k.checked_sub(1), Some(k)]
                .into_iter()
                .flatten()
                .filter_map(|k| lags.get(k))
                .min_by_key(|l| l.0.abs_diff(i))
                .unwrap()
                .1;
            let codes: HashSet<String> = columns.iter().filter_map(|c| frames[i].get(c)).map(|v| code(v)).collect();
            for c in codes {
                out.push(wb::Event { label: format!("{object} {c}"), onset: (at + lag) / 1e3, duration: 0., index: 0 });
            }
        }
    }
    out
}

pub(crate) fn responses_of(input: &Input, events: &[wb::Event]) -> Vec<wb::Event> {
    eprime_log(input)
        .and_then(|p| eprime_text(&p))
        .map(|t| eprime_responses(&t, events))
        .unwrap_or_default()
}
fn is_response(c: &str) -> bool {
    let c = c.to_uppercase();
    c.starts_with("PRESS ") || c == "CORRECT" || c == "WRONG"
}

// ───────────────────────────── scan ─────────────────────────────

fn recordings_in(folder: &str) -> Vec<String> {
    let mut found = Vec::new();
    let mut stack = vec![(PathBuf::from(folder), 0)];
    while let Some((dir, depth)) = stack.pop() {
        for e in fs::read_dir(&dir).into_iter().flatten().flatten() {
            let p = e.path();
            let name = e.file_name().to_string_lossy().to_lowercase();
            if name.starts_with('.') || name.starts_with('~') {
                continue;
            }
            if p.is_dir() {
                if depth < 5 {
                    stack.push((p, depth + 1));
                }
            } else if [".vhdr", ".edf", ".bdf", ".fif", ".xdf", ".ccseeg", ".ccseeg.json", ".cnt"]
                .iter()
                .any(|x| name.ends_with(x))
            {
                found.push(p.to_string_lossy().to_string());
            }
        }
    }
    if found.is_empty() {
        // No recordings: the averages of an earlier ERP batch can still be compared.
        found = saved_averages_in(Path::new(folder), 0);
    }
    found.sort();
    found
}

fn saved_averages_in(dir: &Path, depth: usize) -> Vec<String> {
    let mut out = Vec::new();
    for e in fs::read_dir(dir).into_iter().flatten().flatten() {
        let (p, name) = (e.path(), e.file_name().to_string_lossy().to_lowercase());
        if name.starts_with('.') {
            continue;
        }
        if p.is_dir() && depth < 4 {
            out.extend(saved_averages_in(&p, depth + 1));
        } else if name.ends_with(".ccserp") && name != "erp_results.ccserp" {
            out.push(p.to_string_lossy().to_string());
        }
    }
    out
}

/// Session label from a folder or file name: "DataL2for…", "Level 2", "ses-02", "session2".
pub fn guess_session(path: &str) -> String {
    let p = Path::new(path);
    let stem = p.file_stem().unwrap_or_default().to_string_lossy().to_string();
    let dir = p
        .parent()
        .and_then(|d| d.file_name())
        .unwrap_or_default()
        .to_string_lossy()
        .to_string();
    let level = regex::Regex::new(r"(?:^|[^A-Z])L(?:evel|EVEL)?[ _-]?(\d{1,2})(?:\D|$)").unwrap();
    let ses = regex::Regex::new(r"(?i)(?:^|[_\W])ses(?:sion)?[ _-]?0*(\w+?)(?:[_\W]|$)").unwrap();
    for s in [&dir, &stem] {
        if let Some(c) = level.captures(s) {
            return format!("L{}", &c[1]);
        }
    }
    for s in [&stem, &dir] {
        if let Some(c) = ses.captures(s) {
            return format!("S{}", &c[1]);
        }
    }
    // Datasets with several tasks, such as ERP CORE: the task is the session.
    wb::detect_task(path).unwrap_or_else(|| "All".into())
}

pub fn guess_group(path: &str) -> String {
    let dir = Path::new(path)
        .parent()
        .and_then(|d| d.file_name())
        .unwrap_or_default()
        .to_string_lossy()
        .to_string();
    let first = dir.split(['_', '-', ' ']).next().unwrap_or("").to_string();
    // The recording's own folder wins over folders further up. A short upper-case prefix such as
    // CP_ or NC_ is a cohort code; long words and file-type words are not.
    let generic = ["EEG", "ERP", "RAW", "DATA", "EDF", "BDF", "FIF", "SET", "TASK", "REST"];
    let cohort = |s: &str| {
        (2..=4).contains(&s.len())
            && wb::detect_task(s).is_none()
            && s.chars().all(|c| c.is_ascii_uppercase())
            && !generic.contains(&s)
    };
    if cohort(&first) && first.len() < dir.len() {
        return first;
    }
    if let Some(g) = bids_group(path) {
        return g;
    }
    let known = wb::extract_group(path);
    if !known.is_empty() {
        return known;
    }
    // Every recording in one folder, named HC01_…, PT_02_….
    let stem = Path::new(path).file_stem().unwrap_or_default().to_string_lossy().to_string();
    let prefix: String = stem.chars().take_while(|c| c.is_ascii_uppercase()).collect();
    let next = stem[prefix.len()..].chars().next().unwrap_or(' ');
    let person = ["SUB", "SUBJ", "ID", "PID", "REC", "FILE", "TEST"];
    if cohort(&prefix) && !person.contains(&prefix.as_str()) && (next.is_ascii_digit() || "_- ".contains(next)) {
        prefix
    } else {
        String::new()
    }
}

/// `group` column of the nearest BIDS participants.tsv, if there is one.
fn bids_group(path: &str) -> Option<String> {
    let sub = regex::Regex::new(r"sub-[A-Za-z0-9]+").unwrap().find(path)?.as_str().to_string();
    let table = Path::new(path)
        .ancestors()
        .skip(1)
        .take(5)
        .map(|d| d.join("participants.tsv"))
        .find(|p| p.is_file())?;
    let text = fs::read_to_string(table).ok()?;
    let mut rows = text.trim_start_matches('\u{feff}').lines().map(|l| l.split('\t').map(str::trim).collect::<Vec<_>>());
    let head = rows.next()?;
    let id = head.iter().position(|h| *h == "participant_id")?;
    let group = head.iter().position(|h| h.eq_ignore_ascii_case("group"))?;
    let row = rows.find(|r| r.get(id) == Some(&sub.as_str()))?;
    row.get(group).filter(|g| !g.is_empty() && **g != "n/a").map(|g| g.to_string())
}

fn guess_subject(path: &str) -> String {
    let name = wb::participant(path);
    let tail =
        regex::Regex::new(r"(?i)[_-](?:[a-z]*\d{1,3}[a-c]?|task.*|level.*|l\d+)$").unwrap();
    let cut = tail.replace(&name, "").to_string();
    if cut.len() >= 2 {
        cut
    } else {
        name
    }
}

fn stem_of(path: &str) -> String {
    let name = path.rsplit(['/', '\\']).next().unwrap_or("");
    let ext = regex::Regex::new(r"(?i)(\.ccseeg)?\.(cnt|vhdr|edf|bdf|fif|xdf|ccseeg|json|ccserp)$").unwrap();
    let done = regex::Regex::new(
        r"(?i)([-_ .](cleaned|clean|epo|epoched|reviewed|preprocessed|filtered|raw|erp_results))+$",
    )
    .unwrap();
    done.replace(&ext.replace(name, ""), "").to_string()
}

/// Splits a name into the pieces a person would read: separators, and run-together codes such as
/// SAMPLE013SESSION03. BIDS pairs (sub-01) stay whole.
fn pieces(name: &str) -> Vec<String> {
    let glued = regex::Regex::new(r"^(?:[A-Za-z]+\d+){2,}[A-Za-z]?$").unwrap();
    let unit = regex::Regex::new(r"[A-Za-z]+\d+[A-Za-z]?$|[A-Za-z]+\d+").unwrap();
    let pair = regex::Regex::new(r"(?i)^(sub|ses|task|run|acq|group|desc|rec)-[A-Za-z0-9]+$").unwrap();
    name.split(['_', ' ', '.'])
        .flat_map(|t| {
            if pair.is_match(t) {
                vec![t.to_string()]
            } else {
                t.split('-').map(String::from).collect()
            }
        })
        .filter(|t| !t.is_empty())
        .flat_map(|t| {
            if glued.is_match(&t) {
                unit.find_iter(&t).map(|m| m.as_str().to_string()).collect()
            } else {
                vec![t]
            }
        })
        .collect()
}

fn is_date(s: &str) -> bool {
    let n = |a: usize, b: usize| s.get(a..b).and_then(|v| v.parse::<u32>().ok()).unwrap_or(0);
    let ok = |d: u32, m: u32, y: u32| (1..=31).contains(&d) && (1..=12).contains(&m) && (1950..=2100).contains(&y);
    s.chars().all(|c| c.is_ascii_digit())
        && match s.len() {
            8 => ok(n(0, 2), n(2, 4), n(4, 8)) || ok(n(2, 4), n(0, 2), n(4, 8)) || ok(n(6, 8), n(4, 6), n(0, 4)),
            6 => ok(n(0, 2), n(2, 4), 2000 + n(4, 6)) || ok(n(4, 6), n(2, 4), 2000 + n(0, 2)),
            _ => false,
        }
}

/// Name pieces of every recording, and what each position means. The meaning comes from how the
/// values are distributed over the data set, not from any particular naming scheme:
/// participant = the position with most different values; session = few values, most participants
/// have several; group = few values, each participant has exactly one.
fn infer_names(paths: &[String]) -> (Vec<Vec<String>>, Vec<String>) {
    let folders: Vec<Vec<&str>> = paths
        .iter()
        .map(|p| {
            let mut v: Vec<&str> = p.split(['/', '\\']).collect();
            v.pop();
            v
        })
        .collect();
    let mut shared = folders.first().map_or(0, Vec::len);
    for f in &folders {
        shared = shared.min(f.iter().zip(&folders[0]).take_while(|(a, b)| a == b).count());
    }
    let parts: Vec<Vec<String>> = paths
        .iter()
        .zip(&folders)
        .map(|(p, f)| {
            let mut v = pieces(&stem_of(p));
            // Folder pieces go last, so file-name positions stay put when folder depth differs.
            v.extend(f[shared..].iter().flat_map(|d| pieces(d)));
            v
        })
        .collect();
    let mut lengths: BTreeMap<usize, usize> = BTreeMap::new();
    for p in &parts {
        *lengths.entry(p.len()).or_default() += 1;
    }
    let width = lengths.iter().max_by_key(|(_, n)| **n).map_or(0, |(w, _)| *w);
    let mut roles = vec!["ignore".to_string(); width];
    let rows: Vec<&Vec<String>> = parts.iter().filter(|p| p.len() == width).collect();
    let values = |c: usize| rows.iter().map(|r| r[c].as_str()).collect::<HashSet<_>>();
    let varied: Vec<usize> = (0..width)
        .filter(|&c| values(c).len() > 1 && !rows.iter().all(|r| is_date(&r[c])))
        .collect();
    if rows.len() < 3 {
        return (parts, roles);
    }
    let bids = |key: &str| (0..width).find(|&c| rows.iter().all(|r| r[c].to_lowercase().starts_with(key)));
    let Some(person) = bids("sub-").or_else(|| {
        varied.iter().copied().max_by(|a, b| values(*a).len().cmp(&values(*b).len()).then(b.cmp(a)))
    }) else {
        return (parts, roles);
    };
    roles[person] = "participant".into();
    let people = values(person).len();
    let mut used: Vec<HashSet<(String, String)>> = Vec::new();
    for &c in varied.iter().filter(|c| **c != person) {
        let kinds = values(c).len();
        let mut per: BTreeMap<&str, HashSet<&str>> = BTreeMap::new();
        let mut members: BTreeMap<&str, HashSet<&str>> = BTreeMap::new();
        for r in &rows {
            per.entry(&r[person]).or_default().insert(&r[c]);
            members.entry(&r[c]).or_default().insert(&r[person]);
        }
        let several = per.values().filter(|v| v.len() > 1).count();
        // The same grouping under another name (folder MMN, file 1_MMN) adds nothing.
        let pattern: HashSet<(String, String)> = rows
            .iter()
            .map(|r| (r[person].clone(), members[r[c].as_str()].len().to_string() + &r[c].to_uppercase()))
            .collect();
        let role = if several * 5 >= people * 2 && kinds <= 20 {
            "session"
        } else if several == 0 && kinds <= 8 && members.values().all(|m| m.len() > 1) && kinds * 2 <= people {
            "group"
        } else {
            continue;
        };
        if used.contains(&pattern) || (role == "group" && roles.iter().any(|r| r == "group")) {
            continue;
        }
        used.push(pattern);
        roles[c] = role.into();
    }
    (parts, roles)
}

fn named(parts: &[String], roles: &[String], role: &str) -> String {
    if parts.len() != roles.len() {
        return String::new();
    }
    let v: Vec<&str> = parts.iter().zip(roles).filter(|(_, r)| *r == role).map(|(p, _)| p.as_str()).collect();
    v.join(" ").trim_start_matches("sub-").to_string()
}

/// Identity written by the app next to batch outputs.
fn recorded_subject(path: &str) -> Option<String> {
    let v: Value = serde_json::from_slice(&fs::read(format!("{path}.subject.json")).ok()?).ok()?;
    v["subject_id"].as_str().map(str::trim).filter(|s| !s.is_empty()).map(String::from)
}

/// The recording to use when one folder holds several versions of it: a cleaned file rather than
/// its raw original, and one file format rather than all of them.
fn superseded(paths: &[String]) -> HashSet<usize> {
    let rank = |p: &str| {
        let low = p.to_lowercase();
        let clean = low.contains("clean") || low.contains("preprocessed");
        let epoched = low.contains("epo.") || low.contains("-epo") || low.contains("_epo");
        let native = low.ends_with(".vhdr") || low.ends_with(".edf") || low.ends_with(".bdf") || low.ends_with(".fif");
        (clean, !epoched, native)
    };
    let mut best: BTreeMap<(String, String), usize> = BTreeMap::new();
    let mut out = HashSet::new();
    for (i, p) in paths.iter().enumerate() {
        let dir = p.rsplit_once(['/', '\\']).map_or("", |d| d.0).to_string();
        match best.entry((dir, stem_of(p).to_lowercase())) {
            std::collections::btree_map::Entry::Vacant(e) => {
                e.insert(i);
            }
            std::collections::btree_map::Entry::Occupied(mut e) => {
                if rank(p) > rank(&paths[*e.get()]) {
                    out.insert(e.insert(i));
                } else {
                    out.insert(i);
                }
            }
        }
    }
    out
}

fn is_saved_average(path: &str) -> bool {
    path.to_lowercase().ends_with(".ccserp")
}

/// Condition averages of one recording from an earlier ERP batch.
fn saved_average(path: &str) -> Result<Value, String> {
    let v: Value = serde_json::from_slice(&fs::read(path).map_err(text)?).map_err(text)?;
    let files = v["files"].as_array().filter(|f| !f.is_empty()).ok_or("No averages in this file")?;
    if files.len() > 1 {
        return Err("This file holds a whole batch: add the folder with one result per recording (Details/Recordings)".into());
    }
    Ok(files[0].clone())
}

fn scan_one(input: &Input) -> Value {
    let mut i = input.clone();
    if i.subject.is_empty() {
        i.subject = guess_subject(&i.path);
    }
    if i.group.is_empty() {
        i.group = guess_group(&i.path);
    }
    if i.session.is_empty() {
        i.session = guess_session(&i.path);
    }
    let mut out = json!({"path":i.path,"subject":i.subject,"group":i.group,"session":i.session,
        "marker_path":i.marker_path,"log_path":i.log_path,"epoched":false});
    let mut issue = None;
    let mut counts: BTreeMap<String, usize> = BTreeMap::new();
    fn tally(counts: &mut BTreeMap<String, usize>, events: &[wb::Event]) {
        for e in events {
            *counts.entry(code(&e.label)).or_insert(0) += 1;
        }
    }
    if is_saved_average(&i.path) {
        out["epoched"] = json!(true);
        out["averaged"] = json!(true);
        match saved_average(&i.path) {
            Err(e) => issue = Some(e),
            Ok(f) => {
                let n = f["condition_counts"].as_array().cloned().unwrap_or_default();
                for (k, name) in f["condition_names"].as_array().into_iter().flatten().enumerate() {
                    counts.insert(name.as_str().unwrap_or("").into(),
                        n.get(k).and_then(Value::as_u64).unwrap_or(0) as usize);
                }
                let t = f["times"].as_array().cloned().unwrap_or_default();
                out["epoch_tmin"] = t.first().cloned().unwrap_or(Value::Null);
                out["epoch_tmax"] = t.last().cloned().unwrap_or(Value::Null);
                if counts.is_empty() {
                    issue = Some("This older result has no named conditions".into());
                }
            }
        }
    } else if is_vhdr(&i.path) {
        match vhdr(Path::new(&i.path)) {
            Err(e) => issue = Some(e),
            Ok(h) => {
                let width = if h.format.contains("16") { 2 } else { 4 };
                let size = fs::metadata(&h.data).map(|m| m.len()).unwrap_or(0);
                let n = size as usize / width / h.channels;
                out["channels"] = json!(h.labels.iter().filter(|l| is_scalp(l)).count());
                out["rate"] = json!(h.rate);
                out["minutes"] = json!(n as f64 / h.rate / 60.);
                if n == 0 {
                    issue = Some("The .eeg data file is missing or empty".into());
                }
                let marker = if i.marker_path.is_empty() {
                    h.marker.clone()
                } else {
                    PathBuf::from(&i.marker_path)
                };
                match read_vmrk(&marker, h.rate) {
                    Ok(ev) if ev.is_empty() => {
                        issue = issue.or(Some("No event markers were recorded".into()))
                    }
                    Ok(ev) => {
                        if n > 0 && ev.last().unwrap().onset * h.rate > n as f64 {
                            issue = Some("Markers run past the end of the data: check that the marker file belongs to this recording".into());
                        }
                        tally(&mut counts, &ev);
                        tally(&mut counts, &responses_of(&i, &ev));
                    }
                    Err(e) => issue = issue.or(Some(e)),
                }
            }
        }
    } else if neuroscan::is_cnt(&i.path) {
        let p = Path::new(&i.path);
        match neuroscan::header(p).and_then(|h| Ok((neuroscan::events(p)?, h))) {
            Err(e) => issue = Some(e),
            Ok((ev, h)) => {
                out["channels"] = json!(h.labels.iter().filter(|l| is_scalp(l)).count());
                out["rate"] = json!(h.rate);
                out["minutes"] = json!(h.samples as f64 / h.rate / 60.);
                if ev.is_empty() {
                    issue = Some("No event markers were recorded".into());
                }
                tally(&mut counts, &ev);
                tally(&mut counts, &responses_of(&i, &ev));
            }
        }
    } else {
        let info = wb::inspect(
            &[wb::Input {
                path: i.path.clone(),
                subject: String::new(),
                group: String::new(),
            }],
            &wb::Options::default(),
        );
        let f = &info["files"][0];
        if let Some(e) = f["error"].as_str() {
            issue = Some(e.into());
        }
        out["epoched"] = json!(f["is_epoched"] == true);
        if f["is_epoched"] == true {
            out["epoch_tmin"] = f["epoch_tmin"].clone();
            out["epoch_tmax"] = f["epoch_tmax"].clone();
        }
        for (k, v) in f["marker_counts"].as_object().into_iter().flatten() {
            *counts.entry(code(k)).or_insert(0) += v.as_u64().unwrap_or(0) as usize;
        }
        if counts.is_empty() && issue.is_none() {
            issue = Some("No event markers were recorded".into());
        }
        if eprime_log(&i).is_some() && !counts.is_empty() {
            if let Ok((ev, _)) = wb::read_events(Path::new(&i.path)) {
                tally(&mut counts, &responses_of(&i, &ev));
            }
        }
    }
    // Which E-Prime program ran, so that a template for another one is noticed.
    out["experiment"] = json!(eprime_log(&i).and_then(|p| eprime_text(&p)).and_then(|t| crate::erp_protocol::head(&t).remove("Experiment")));
    out["markers"] = json!(counts);
    out["issue"] = json!(issue);
    out
}

pub fn scan(job: &ScanJob) -> Value {
    let mut inputs = job.inputs.clone();
    let mut seen: HashSet<String> = inputs.iter().map(|i| i.path.clone()).collect();
    for folder in &job.folders {
        for path in recordings_in(folder) {
            if seen.insert(path.clone()) {
                inputs.push(Input {
                    path,
                    subject: String::new(),
                    group: String::new(),
                    session: String::new(),
                    marker_path: String::new(),
                    log_path: String::new(),
                });
            }
        }
    }
    let paths: Vec<String> = inputs.iter().map(|i| i.path.clone()).collect();
    let other = superseded(&paths);
    let (parts, roles) = infer_names(&paths);
    // A prefix that every file shares (a project code) says nothing about the group.
    let guesses: HashSet<String> = paths.iter().map(|p| guess_group(p)).collect();
    let shared = guesses.len() == 1 && paths.len() > 1;
    for (i, p) in inputs.iter_mut().zip(&parts) {
        if i.subject.is_empty() {
            i.subject = recorded_subject(&i.path).unwrap_or_else(|| named(p, &roles, "participant"));
        }
        // Explicit marks (ses-02, Level 2, participants.tsv, CP_ folders) beat statistics.
        if i.session.is_empty() && guess_session(&i.path) == "All" {
            i.session = named(p, &roles, "session");
        }
        if i.group.is_empty() && (shared || guess_group(&i.path).is_empty()) {
            i.group = named(p, &roles, "group");
        }
    }
    let done = AtomicUsize::new(0);
    let mut files: Vec<Value> = inputs
        .par_iter()
        .enumerate()
        .map(|(k, i)| {
            // Another version of this recording is used: no need to open this one.
            let mut v = if other.contains(&k) {
                json!({"path":i.path,"subject":i.subject,"group":i.group,"session":i.session,
                    "marker_path":"","epoched":false,"markers":{},"issue":null,"superseded":true})
            } else {
                scan_one(i)
            };
            v["parts"] = json!(parts[k]);
            let d = done.fetch_add(1, Ordering::SeqCst) + 1;
            eprintln!("PROGRESS {} {d} of {}: {}", d * 100 / inputs.len(), inputs.len(),
                i.path.rsplit(['/', '\\']).next().unwrap_or(""));
            v
        })
        .collect();
    // Two usable recordings of one participant in one session are averaged later: say so now.
    let mut per: BTreeMap<(String, String, String), Vec<usize>> = BTreeMap::new();
    for (i, f) in files.iter().enumerate() {
        if f["issue"].is_null() && f["superseded"] != true {
            let k = |n: &str| f[n].as_str().unwrap_or("").to_string();
            per.entry((k("group"), k("subject"), k("session")))
                .or_default()
                .push(i);
        }
    }
    for list in per.values().filter(|l| l.len() > 1) {
        for &i in list {
            files[i]["note"] = json!(format!(
                "{} recordings of this participant in this session: remove any incomplete run, otherwise they are averaged",
                list.len()
            ));
        }
    }
    json!({ "files": files, "roles": roles })
}

// ───────────────────────────── signal processing ─────────────────────────────

#[derive(Clone, Copy)]
struct Biquad {
    b: [f64; 3],
    a: [f64; 2],
}

fn butterworth(high_pass: bool, cutoff: f64, rate: f64, order: usize) -> Vec<Biquad> {
    (0..order / 2)
        .map(|s| {
            let q = 1.
                / (2. * ((2 * s + 1) as f64 * std::f64::consts::PI / (2 * order) as f64).cos());
            let w = 2. * std::f64::consts::PI * cutoff / rate;
            let (c, alpha) = (w.cos(), w.sin() / (2. * q));
            let a0 = 1. + alpha;
            let b = if high_pass {
                [(1. + c) / 2., -(1. + c), (1. + c) / 2.]
            } else {
                [(1. - c) / 2., 1. - c, (1. - c) / 2.]
            };
            Biquad {
                b: b.map(|v| v / a0),
                a: [-2. * c / a0, (1. - alpha) / a0],
            }
        })
        .collect()
}

fn run_sections(sos: &[Biquad], x: &mut [f64]) {
    let mut level = x[0];
    for s in sos {
        let gain = s.b.iter().sum::<f64>() / (1. + s.a[0] + s.a[1]);
        let settled = gain * level;
        let mut z2 = s.b[2] * level - s.a[1] * settled;
        let mut z1 = s.b[1] * level - s.a[0] * settled + z2;
        for v in x.iter_mut() {
            let y = s.b[0] * *v + z1;
            z1 = s.b[1] * *v - s.a[0] * y + z2;
            z2 = s.b[2] * *v - s.a[1] * y;
            *v = y;
        }
        level = settled;
    }
}

/// Zero-phase filtering with odd reflection at both ends.
fn filtfilt(sos: &[Biquad], x: &mut Vec<f64>, pad: usize) {
    if sos.is_empty() || x.len() < 3 {
        return;
    }
    let n = x.len();
    let pad = pad.min(n - 1);
    let mut y = Vec::with_capacity(n + 2 * pad);
    y.extend((1..=pad).rev().map(|i| 2. * x[0] - x[i]));
    y.extend_from_slice(x);
    y.extend((1..=pad).map(|i| 2. * x[n - 1] - x[n - 1 - i]));
    run_sections(sos, &mut y);
    y.reverse();
    run_sections(sos, &mut y);
    y.reverse();
    x.copy_from_slice(&y[pad..pad + n]);
}

/// Linear-phase FIR low-pass, evaluated only at the retained samples.
struct Decimator {
    factor: usize,
    taps: Vec<f32>,
}
impl Decimator {
    fn new(rate: f64, target: f64, low_pass: f64) -> Self {
        let factor = if target > 0. {
            (rate / target + 1e-6).floor().max(1.) as usize
        } else {
            1
        };
        if factor == 1 {
            return Self {
                factor,
                taps: vec![1.],
            };
        }
        let out = rate / factor as f64;
        // Aliasing may only fold into frequencies that the later low-pass removes.
        let pass = if low_pass > 0. {
            (low_pass * 1.5).min(0.42 * out)
        } else {
            0.42 * out
        };
        let stop = out - pass;
        let half = (2.75 * rate / (stop - pass)).ceil() as isize;
        let fc = 0.5 * (pass + stop) / rate;
        let mut taps: Vec<f64> = (-half..=half)
            .map(|k| {
                let x = k as f64;
                let sinc = if k == 0 {
                    2. * fc
                } else {
                    (2. * std::f64::consts::PI * fc * x).sin() / (std::f64::consts::PI * x)
                };
                let p = std::f64::consts::PI * (x + half as f64) / half as f64;
                sinc * (0.42 - 0.5 * p.cos() + 0.08 * (2. * p).cos())
            })
            .collect();
        let sum: f64 = taps.iter().sum();
        taps.iter_mut().for_each(|t| *t /= sum);
        Self {
            factor,
            taps: taps.into_iter().map(|v| v as f32).collect(),
        }
    }
    fn apply(&self, x: &[f32]) -> Vec<f64> {
        // Remove the electrode offset first: float32 products then keep microvolt precision.
        let offset = x.iter().map(|&v| v as f64).sum::<f64>() / x.len().max(1) as f64;
        let centred: Vec<f32> = x.iter().map(|&v| (v as f64 - offset) as f32).collect();
        if self.factor == 1 {
            return centred.into_iter().map(f64::from).collect();
        }
        let half = self.taps.len() / 2;
        let n = centred.len();
        (0..n.div_ceil(self.factor))
            .map(|k| {
                let c = k * self.factor;
                if c >= half && c + half < n {
                    let w = &centred[c - half..=c + half];
                    // Eight lanes let the compiler vectorise this reduction.
                    let mut acc = [0f32; 8];
                    let (xs, ts) = (w.chunks_exact(8), self.taps.chunks_exact(8));
                    let tail: f32 = xs
                        .remainder()
                        .iter()
                        .zip(ts.remainder())
                        .map(|(a, b)| a * b)
                        .sum();
                    for (a, b) in xs.zip(ts) {
                        for l in 0..8 {
                            acc[l] += a[l] * b[l];
                        }
                    }
                    (acc.iter().sum::<f32>() + tail) as f64
                } else {
                    (0..self.taps.len())
                        .map(|t| {
                            let i = (c + t) as isize - half as isize;
                            centred[i.clamp(0, n as isize - 1) as usize] as f64
                                * self.taps[t] as f64
                        })
                        .sum()
                }
            })
            .collect()
    }
}

pub(crate) fn median(v: &mut [f64]) -> f64 {
    if v.is_empty() {
        return 0.;
    }
    let m = v.len() / 2;
    *v.select_nth_unstable_by(m, |a, b| a.total_cmp(b)).1
}

fn robust_sd(x: &[f64]) -> f64 {
    let step = (x.len() / 20_000).max(1);
    let mut v: Vec<f64> = x.iter().step_by(step).copied().collect();
    let m = median(&mut v);
    v.iter_mut().for_each(|a| *a = (*a - m).abs());
    1.4826 * median(&mut v)
}

/// Flat, unusually strong/weak, or uncorrelated with every other electrode.
fn bad_channels(x: &[Vec<f64>], labels: &[String], rate: f64) -> Vec<usize> {
    let amp: Vec<f64> = x
        .par_iter()
        .map(|c| robust_sd(c).max(1e-9).ln())
        .collect();
    let mut tmp = amp.clone();
    let centre = median(&mut tmp);
    let mut dev: Vec<f64> = amp.iter().map(|a| (a - centre).abs()).collect();
    let spread = (1.4826 * median(&mut dev)).max(0.1);
    let win = rate.round().max(8.) as usize;
    let count = x[0].len() / win;
    let step = (count / 150).max(1);
    let weak: Vec<Vec<bool>> = (0..count)
        .step_by(step)
        .collect::<Vec<_>>()
        .par_iter()
        .map(|&w| {
            let rows: Vec<Vec<f64>> = x
                .iter()
                .map(|c| {
                    let s = &c[w * win..(w + 1) * win];
                    let m = s.iter().sum::<f64>() / win as f64;
                    let n = s.iter().map(|v| (v - m).powi(2)).sum::<f64>().sqrt().max(1e-12);
                    s.iter().map(|v| (v - m) / n).collect()
                })
                .collect();
            let mut best = vec![0f64; x.len()];
            for i in 0..x.len() {
                for j in 0..i {
                    let r: f64 = rows[i]
                        .iter()
                        .zip(&rows[j])
                        .map(|(a, b)| a * b)
                        .sum::<f64>()
                        .abs();
                    best[i] = best[i].max(r);
                    best[j] = best[j].max(r);
                }
            }
            best.into_iter().map(|b| b < 0.4).collect()
        })
        .collect();
    (0..x.len())
        .filter(|&c| {
            let z = (amp[c] - centre) / spread;
            // Eye activity makes frontal-pole electrodes legitimately large.
            let frontal = frontal_pole(&labels[c]);
            let lone = weak.iter().filter(|w| w[c]).count() as f64 / weak.len().max(1) as f64;
            amp[c].exp() < 0.1 || z < -5. || (z > 5. && !frontal) || z > 9. || lone > 0.4
        })
        .collect()
}

fn frontal_pole(label: &str) -> bool {
    ["FP1", "FP2", "FPZ", "AF7", "AF8"].contains(&label.to_uppercase().as_str())
}

fn positions(labels: &[String]) -> Vec<Option<[f64; 3]>> {
    labels
        .iter()
        .map(|l| lookup_electrode_pos(l, labels))
        .collect()
}

fn interpolate(x: &mut [Vec<f64>], labels: &[String], bad: &[usize]) -> Vec<usize> {
    let pos = positions(labels);
    let good: Vec<usize> = (0..x.len())
        .filter(|i| !bad.contains(i) && pos[*i].is_some())
        .collect();
    let fix: Vec<usize> = bad.iter().copied().filter(|&i| pos[i].is_some()).collect();
    if fix.is_empty() || good.len() < 8 {
        return Vec::new();
    }
    let from = DMatrix::from_fn(good.len(), 3, |r, c| pos[good[r]].unwrap()[c]);
    let to = DMatrix::from_fn(fix.len(), 3, |r, c| pos[fix[r]].unwrap()[c]);
    let w = make_interpolation_matrix(&from, &to);
    let made: Vec<Vec<f64>> = (0..fix.len())
        .into_par_iter()
        .map(|k| {
            let mut y = vec![0.; x[0].len()];
            for (g, &i) in good.iter().enumerate() {
                let f = w[(g, k)];
                y.iter_mut().zip(&x[i]).for_each(|(o, v)| *o += f * v);
            }
            y
        })
        .collect();
    for (k, y) in made.into_iter().enumerate() {
        x[fix[k]] = y;
    }
    fix
}

/// Finds blinks on the frontal poles, estimates their scalp map and subtracts the one source
/// with that map using a minimum-variance spatial filter. Activity that is uncorrelated with
/// the blink source is preserved, unlike plain regression on a frontal channel.
fn remove_blinks(
    x: &mut [Vec<f64>],
    labels: &[String],
    good: &[usize],
    rate: f64,
) -> (usize, Option<String>) {
    let frontal: Vec<usize> = good
        .iter()
        .copied()
        .filter(|&i| ["FP1", "FP2", "FPZ"].contains(&labels[i].to_uppercase().as_str()))
        .collect();
    if frontal.is_empty() || good.len() < 8 {
        return (0, Some("Blink correction needs Fp1, Fp2 or Fpz".into()));
    }
    let n = x[0].len();
    let mut eye = vec![0.; n];
    for &c in &frontal {
        eye.iter_mut()
            .zip(&x[c])
            .for_each(|(o, v)| *o += v / frontal.len() as f64);
    }
    let mut band = butterworth(true, 1., rate, 2);
    band.extend(butterworth(false, 10f64.min(rate * 0.4), rate, 2));
    filtfilt(&band, &mut eye, (3. * rate) as usize);
    let threshold = (5. * robust_sd(&eye)).clamp(50., 150.);
    let gap = (0.3 * rate) as usize;
    let edge = (0.3 * rate) as usize;
    let mut peaks: Vec<usize> = Vec::new();
    for i in edge..n.saturating_sub(edge + 1) {
        if eye[i] > threshold && eye[i] >= eye[i - 1] && eye[i] > eye[i + 1] {
            match peaks.last_mut() {
                Some(p) if i - *p < gap => {
                    if eye[i] > eye[*p] {
                        *p = i
                    }
                }
                _ => peaks.push(i),
            }
        }
    }
    if peaks.len() < 8 {
        return (peaks.len(), None);
    }
    let near = (0.04 * rate).round() as usize;
    // Peak minus the shoulders 250–300 ms away, so slow drift does not enter the map.
    let map: Vec<f64> = good
        .par_iter()
        .map(|&c| {
            let mut v: Vec<f64> = peaks
                .iter()
                .map(|&p| {
                    let top = x[c][p - near..=p + near].iter().sum::<f64>() / (2 * near + 1) as f64;
                    top - 0.5 * (x[c][p - edge] + x[c][p + edge])
                })
                .collect();
            median(&mut v)
        })
        .collect();
    let mean_abs = |front: bool| {
        let v: Vec<f64> = good
            .iter()
            .zip(&map)
            .filter(|(i, _)| frontal.contains(i) == front)
            .map(|(_, m)| m.abs())
            .collect();
        v.iter().sum::<f64>() / v.len().max(1) as f64
    };
    if mean_abs(true) < 2. * mean_abs(false) {
        return (
            0,
            Some("Large frontal deflections do not have a blink-like scalp map; no blink correction applied".into()),
        );
    }
    let step = (n / 60_000).max(1);
    let samples: Vec<usize> = (0..n).step_by(step).collect();
    let m = good.len();
    let rows: Vec<Vec<f64>> = good
        .par_iter()
        .map(|&c| {
            let v: Vec<f64> = samples.iter().map(|&s| x[c][s]).collect();
            let mean = v.iter().sum::<f64>() / v.len() as f64;
            v.into_iter().map(|a| a - mean).collect()
        })
        .collect();
    let cov: Vec<Vec<f64>> = (0..m)
        .into_par_iter()
        .map(|i| {
            (0..m)
                .map(|j| {
                    rows[i].iter().zip(&rows[j]).map(|(a, b)| a * b).sum::<f64>()
                        / samples.len() as f64
                })
                .collect()
        })
        .collect();
    let mut c = DMatrix::from_fn(m, m, |i, j| cov[i][j]);
    let ridge = 1e-3 * c.trace() / m as f64;
    for i in 0..m {
        c[(i, i)] += ridge;
    }
    let a = DVector::from_vec(map);
    let Some(ca) = c.cholesky().map(|ch| ch.solve(&a)) else {
        return (0, Some("Blink correction could not be estimated".into()));
    };
    let w = &ca / a.dot(&ca);
    let mut source = vec![0.; n];
    for (k, &i) in good.iter().enumerate() {
        source.iter_mut().zip(&x[i]).for_each(|(o, v)| *o += w[k] * v);
    }
    for (k, &i) in good.iter().enumerate() {
        let f = a[k];
        x[i].iter_mut().zip(&source).for_each(|(v, s)| *v -= f * s);
    }
    (peaks.len(), None)
}

// ───────────────────────────── averages file ─────────────────────────────

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AverageHeader {
    pub path: String,
    pub subject: String,
    pub group: String,
    pub session: String,
    pub rate: f64,
    pub start_sample: i64,
    pub points: usize,
    pub labels: Vec<String>,
    pub conditions: Vec<String>,
    pub accepted: Vec<usize>,
    pub total: Vec<usize>,
    pub bad_channels: Vec<String>,
    pub blinks: usize,
    /// Correlation of odd- and even-trial averages, all trials pooled, after the baseline.
    #[serde(default)]
    pub split_half: Option<f64>,
    /// RMS of the average over RMS of the odd-minus-even noise estimate.
    pub snr: f64,
    pub rms_uv: f64,
    pub practice_events_ignored: usize,
    pub warnings: Vec<String>,
    pub key: String,
    /// The file also holds the averages corrected for overlap.
    #[serde(default)]
    pub corrected: bool,
}
#[derive(Clone)]
pub struct Average {
    pub head: AverageHeader,
    /// condition × channel × time, µV.
    pub mean: Vec<f32>,
    /// Standard error across trials, same layout.
    pub sem: Vec<f32>,
    /// Mean and standard error after overlap correction, same layout.
    pub corrected: Option<(Vec<f32>, Vec<f32>)>,
}
impl Average {
    pub fn times(&self) -> Vec<f64> {
        (0..self.head.points)
            .map(|i| (self.head.start_sample + i as i64) as f64 / self.head.rate)
            .collect()
    }
    fn write(&self, path: &Path) -> Result<(), String> {
        let head = serde_json::to_vec(&self.head).map_err(text)?;
        let mut out = Vec::with_capacity(16 + head.len() + 8 * self.mean.len());
        out.extend_from_slice(MAGIC);
        // Pad the header so the samples start on a 4-byte boundary (Dart Float32List view).
        let pad = (4 - head.len() % 4) % 4;
        out.extend_from_slice(&((head.len() + pad) as u32).to_le_bytes());
        out.extend_from_slice(&head);
        out.extend(std::iter::repeat_n(b' ', pad));
        let more = self.corrected.iter().flat_map(|(m, s)| m.iter().chain(s));
        for v in self.mean.iter().chain(&self.sem).chain(more) {
            out.extend_from_slice(&v.to_le_bytes());
        }
        let part = path.with_extension("part");
        fs::File::create(&part)
            .and_then(|mut f| f.write_all(&out))
            .and_then(|_| fs::rename(&part, path))
            .map_err(|e| format!("Cannot write {}: {e}", path.display()))
    }
    pub fn read(path: &Path) -> Result<Self, String> {
        let b = fs::read(path).map_err(|e| format!("Cannot read {}: {e}", path.display()))?;
        if b.len() < 12 || &b[..8] != MAGIC {
            return Err(format!("{} is not an ERP averages file", path.display()));
        }
        let h = u32::from_le_bytes(b[8..12].try_into().unwrap()) as usize;
        let head: AverageHeader =
            serde_json::from_slice(b.get(12..12 + h).ok_or("Truncated averages file")?)
                .map_err(text)?;
        let n = head.conditions.len() * head.labels.len() * head.points;
        let body = &b[12 + h..];
        if body.len() != n * if head.corrected { 16 } else { 8 } {
            return Err(format!("{} is truncated; rebuild it", path.display()));
        }
        let v: Vec<f32> = body
            .chunks_exact(4)
            .map(|c| f32::from_le_bytes(c.try_into().unwrap()))
            .collect();
        Ok(Self {
            corrected: head.corrected.then(|| (v[2 * n..3 * n].to_vec(), v[3 * n..].to_vec())),
            head,
            sem: v[n..2 * n].to_vec(),
            mean: v[..n].to_vec(),
        })
    }
    /// The requested version of the averages.
    /// None: this recording has no overlap correction.
    fn version(path: &Path, corrected: bool) -> Result<Option<Self>, String> {
        let mut a = Self::read(path)?;
        if corrected {
            match a.corrected.take() {
                Some(c) => (a.mean, a.sem) = c,
                None => return Ok(None),
            }
        }
        Ok(Some(a))
    }
}

fn cache_key(input: &Input, session: &Session, cleaning: &Cleaning) -> String {
    let mut h = std::collections::hash_map::DefaultHasher::new();
    PIPELINE_VERSION.hash(&mut h);
    let mut stamp = |p: &Path| {
        // File name, size and date, not the folder: a study keeps working when its drive is
        // renamed or opened on another computer.
        p.file_name().map(|n| n.to_string_lossy().to_string()).hash(&mut h);
        if let Ok(m) = fs::metadata(p) {
            m.len().hash(&mut h);
            m.modified()
                .ok()
                .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
                .map(|d| d.as_secs())
                .hash(&mut h);
        }
    };
    stamp(Path::new(&input.path));
    if is_vhdr(&input.path) {
        if let Ok(v) = vhdr(Path::new(&input.path)) {
            stamp(&v.data);
            stamp(&v.marker);
        }
    } else {
        stamp(Path::new(&format!("{}.ccsmeta", input.path)));
        stamp(&Path::new(&input.path).with_extension("evt"));
    }
    if !input.marker_path.is_empty() {
        stamp(Path::new(&input.marker_path));
    }
    let also = session.overlap.iter().flat_map(|o| &o.also);
    if session.practice_from_log || session.conditions.iter().chain(also).any(Condition::needs_log) {
        if let Some(log) = eprime_log(input) {
            stamp(&log);
        }
    }
    if session.conditions.iter().any(Condition::needs_log) {
        LOG_VERSION.hash(&mut h);
    }
    serde_json::to_string(&(
        &session.conditions,
        session.epoch,
        session.baseline,
        session.practice_gap,
        cleaning,
    ))
    .unwrap()
    .hash(&mut h);
    if session.practice_from_log {
        "practice from log".hash(&mut h);
    }
    if let Some(o) = &session.overlap {
        ("overlap 1", serde_json::to_string(o).unwrap()).hash(&mut h);
    }
    format!("{:016x}", h.finish())
}

/// First event index after a practice block, see `Session::practice_gap`.
fn practice_end(events: &[wb::Event], gap: f64) -> usize {
    if gap <= 0. {
        return 0;
    }
    (1..=events.len() / 5)
        .rev()
        .find(|&i| events[i].onset - events[i - 1].onset > gap)
        .unwrap_or(0)
}

/// Reuses the averages of an earlier batch: conditions are combined by trial count, the baseline
/// is applied again, and nothing that needs single trials is available.
fn from_saved_average(input: &Input, session: &Session, io: &Mutex<()>, key: String) -> Result<Average, String> {
    let f = {
        let _turn = io.lock().unwrap();
        saved_average(&input.path)?
    };
    let strings = |v: &Value| -> Vec<String> {
        v.as_array().into_iter().flatten().map(|x| x.as_str().unwrap_or("").to_string()).collect()
    };
    let labels = strings(&f["labels"]);
    let names = strings(&f["condition_names"]);
    let counts: Vec<usize> = f["condition_counts"].as_array().into_iter().flatten()
        .map(|n| n.as_u64().unwrap_or(0) as usize).collect();
    let all: Vec<f64> = f["times"].as_array().into_iter().flatten().filter_map(Value::as_f64).collect();
    if all.len() < 3 || labels.is_empty() || counts.len() != names.len() {
        return Err("This older result lacks channel averages".into());
    }
    let rate = (all.len() - 1) as f64 / (all[all.len() - 1] - all[0]);
    let keep: Vec<usize> = (0..all.len())
        .filter(|&i| all[i] >= session.epoch[0] - 0.5 / rate && all[i] <= session.epoch[1] + 0.5 / rate)
        .collect();
    let base: Vec<usize> = (0..keep.len())
        .filter(|&i| all[keep[i]] >= session.baseline[0] - 1e-9 && all[keep[i]] <= session.baseline[1] + 1e-9)
        .collect();
    if keep.len() < 3 || base.is_empty() {
        return Err("The epoch or baseline lies outside the saved averages".into());
    }
    let (nc, np) = (labels.len(), keep.len());
    let mut mean = vec![0f32; session.conditions.len() * nc * np];
    let mut accepted = Vec::new();
    for (k, c) in session.conditions.iter().enumerate() {
        let from: Vec<usize> = (0..names.len())
            .filter(|&i| c.codes.iter().any(|q| code(q) == code(&names[i])))
            .collect();
        let n: usize = from.iter().map(|&i| counts[i]).sum();
        accepted.push(n);
        for ch in 0..nc {
            let mut y = vec![0f64; np];
            for &i in &from {
                let w = &f["channel_conditions"][&names[i]][ch];
                for (o, &t) in y.iter_mut().zip(&keep) {
                    *o += w[t].as_f64().ok_or("This older result lacks channel averages")? * counts[i] as f64 / n.max(1) as f64;
                }
            }
            let b = base.iter().map(|&i| y[i]).sum::<f64>() / base.len() as f64;
            for (t, v) in y.iter().enumerate() {
                mean[(k * nc + ch) * np + t] = (v - b) as f32;
            }
        }
    }
    if accepted.iter().all(|n| *n == 0) {
        return Err("None of the chosen conditions occur in this result".into());
    }
    let power = mean.iter().map(|v| (*v as f64).powi(2)).sum::<f64>() / mean.len() as f64;
    Ok(Average {
        sem: vec![0.; mean.len()],
        corrected: None,
        mean,
        head: AverageHeader {
            path: input.path.clone(), subject: input.subject.clone(), group: input.group.clone(),
            session: input.session.clone(), rate, start_sample: (all[keep[0]] * rate).round() as i64,
            points: np, labels, conditions: session.conditions.iter().map(|c| c.name.clone()).collect(),
            total: accepted.clone(), accepted, bad_channels: Vec::new(), blinks: 0, split_half: None,
            snr: 0., rms_uv: power.sqrt(), practice_events_ignored: 0,
            warnings: vec!["Averages of an earlier analysis: cleaning, reference and trial selection are as they were then".into()],
            key, corrected: false,
        },
    })
}

fn build_one(
    input: &Input,
    session: &Session,
    o: &Cleaning,
    io: &Mutex<()>,
    key: String,
    keep_trials: Option<&mut Trials>,
) -> Result<Average, String> {
    if session.epoch[0] >= session.epoch[1]
        || session.baseline[0] >= session.baseline[1]
        || session.baseline[0] < session.epoch[0] - 1e-9
        || session.baseline[1] > session.epoch[1] + 1e-9
    {
        return Err("The baseline must lie inside the epoch".into());
    }
    if is_saved_average(&input.path) {
        return from_saved_average(input, session, io, key);
    }
    let mut warnings = Vec::new();
    let (labels, mut x, rate, events, epoched);
    if is_vhdr(&input.path) {
        let h = vhdr(Path::new(&input.path))?;
        let marker = if input.marker_path.is_empty() {
            h.marker.clone()
        } else {
            PathBuf::from(&input.marker_path)
        };
        events = read_vmrk(&marker, h.rate)?;
        let bytes = {
            // One reader at a time: external drives slow down badly with parallel reads.
            let _turn = io.lock().unwrap();
            fs::read(&h.data).map_err(|e| format!("Cannot read {}: {e}", h.data.display()))?
        };
        let width = if h.format.contains("16") { 2 } else { 4 };
        let n = bytes.len() / width / h.channels;
        if n < 100 {
            return Err("The data file holds too few samples".into());
        }
        let keep: Vec<usize> = (0..h.channels).filter(|&c| is_scalp(&h.labels[c])).collect();
        let dec = Decimator::new(h.rate, o.target_rate, o.low_pass);
        rate = h.rate / dec.factor as f64;
        x = keep
            .par_iter()
            .map(|&c| {
                let (first, stride) = if h.vectorized {
                    (c * n, 1)
                } else {
                    (c, h.channels)
                };
                let at = |s: usize| (first + s * stride) * width;
                let k = h.scale[c];
                let raw: Vec<f32> = match h.format.as_str() {
                    "INT_16" => (0..n)
                        .map(|s| {
                            let i = at(s);
                            i16::from_le_bytes([bytes[i], bytes[i + 1]]) as f32 * k
                        })
                        .collect(),
                    "UINT_16" => (0..n)
                        .map(|s| {
                            let i = at(s);
                            u16::from_le_bytes([bytes[i], bytes[i + 1]]) as f32 * k
                        })
                        .collect(),
                    "INT_32" => (0..n)
                        .map(|s| {
                            let i = at(s);
                            i32::from_le_bytes(bytes[i..i + 4].try_into().unwrap()) as f32 * k
                        })
                        .collect(),
                    _ => (0..n)
                        .map(|s| {
                            let i = at(s);
                            f32::from_le_bytes(bytes[i..i + 4].try_into().unwrap()) * k
                        })
                        .collect(),
                };
                dec.apply(&raw)
            })
            .collect::<Vec<_>>();
        labels = keep.iter().map(|&c| h.labels[c].clone()).collect::<Vec<_>>();
        epoched = None;
    } else if neuroscan::is_cnt(&input.path) {
        let p = Path::new(&input.path);
        let h = neuroscan::header(p)?;
        events = neuroscan::events(p)?;
        let bytes = {
            let _turn = io.lock().unwrap();
            h.read(p)?
        };
        let keep: Vec<usize> = (0..h.labels.len()).filter(|&c| is_scalp(&h.labels[c])).collect();
        let dec = Decimator::new(h.rate, o.target_rate, o.low_pass);
        rate = h.rate / dec.factor as f64;
        x = keep.par_iter().map(|&c| dec.apply(&h.channel(&bytes, c))).collect::<Vec<_>>();
        labels = keep.iter().map(|&c| h.labels[c].clone()).collect::<Vec<_>>();
        epoched = None;
    } else {
        let rec = {
            let _turn = io.lock().unwrap();
            load_any(&input.path)?
        };
        let keep: Vec<usize> = (0..rec.labels.len())
            .filter(|&c| is_scalp(&rec.labels[c]))
            .collect();
        labels = keep
            .iter()
            .map(|&c| rec.labels[c].clone())
            .collect::<Vec<_>>();
        if let Some(points) = rec.source_epoch_samples {
            let names = rec
                .epoch_labels
                .clone()
                .ok_or("Saved epochs have no condition labels")?;
            let (tmin, _) = wb::saved_epoch_range(&input.path)
                .ok_or("Saved epochs do not record where time zero is")?;
            rate = rec.rate;
            x = keep
                .par_iter()
                .map(|&c| rec.channels[c].iter().map(|&v| v as f64).collect())
                .collect();
            events = Vec::new();
            epoched = Some((points, names, (tmin * rate).round() as i64));
            warnings
                .push("Saved epochs: filtering and blink correction are not repeated".to_string());
        } else {
            events = wb::read_events(Path::new(&input.path))?.0;
            let dec = Decimator::new(rec.rate, o.target_rate, o.low_pass);
            rate = rec.rate / dec.factor as f64;
            x = keep.par_iter().map(|&c| dec.apply(&rec.channels[c])).collect();
            epoched = None;
        }
    }
    let mut labels: Vec<String> = labels;
    if labels.len() < 2 {
        return Err("At least two EEG channels are needed".into());
    }
    if o.low_pass > 0. && o.high_pass >= o.low_pass {
        return Err("The high-pass must be below the low-pass".into());
    }

    if epoched.is_none() {
        let mut sos = Vec::new();
        if o.high_pass > 0. {
            sos.extend(butterworth(true, o.high_pass, rate, 2));
        }
        if o.low_pass > 0. && o.low_pass < 0.45 * rate {
            sos.extend(butterworth(false, o.low_pass, rate, 4));
        }
        let pad = if o.high_pass > 0. {
            2. / o.high_pass * rate
        } else {
            rate
        } as usize;
        x.par_iter_mut().for_each(|c| filtfilt(&sos, c, pad));
    }

    // Cleaning order: find bad electrodes, correct blinks on the good ones, interpolate, reference.
    let mut bad = Vec::new();
    if o.interpolate_bad {
        bad = bad_channels(&x, &labels, rate);
        if bad.len() * 3 > labels.len() {
            return Err(format!(
                "{} of {} electrodes look unusable",
                bad.len(),
                labels.len()
            ));
        }
    }
    let good: Vec<usize> = (0..labels.len()).filter(|i| !bad.contains(i)).collect();
    let mut blinks = 0;
    if o.remove_blinks && epoched.is_none() {
        let (n, w) = remove_blinks(&mut x, &labels, &good, rate);
        blinks = n;
        warnings.extend(w);
    }
    let fixed = interpolate(&mut x, &labels, &bad);
    let lost: Vec<usize> = bad.iter().copied().filter(|i| !fixed.contains(i)).collect();
    let bad_names: Vec<String> = bad.iter().map(|&i| labels[i].clone()).collect();
    for &i in lost.iter().rev() {
        warnings.push(format!("{} could not be interpolated and was dropped", labels[i]));
        labels.remove(i);
        x.remove(i);
    }
    let online = o.online_reference.trim();
    if !online.is_empty() && !labels.iter().any(|l| l.eq_ignore_ascii_case(online)) {
        labels.push(online.to_string());
        x.push(vec![0.; x[0].len()]);
    }
    let reference: Vec<usize> = match o.reference.trim().to_lowercase().as_str() {
        "" | "none" => Vec::new(),
        "average" => (0..labels.len()).collect(),
        list => list
            .split(',')
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(|s| {
                labels
                    .iter()
                    .position(|l| l.eq_ignore_ascii_case(s))
                    .ok_or(format!("Reference channel {s} is not in this recording"))
            })
            .collect::<Result<_, _>>()?,
    };
    if !reference.is_empty() {
        let mut m = vec![0.; x[0].len()];
        for &i in &reference {
            m.iter_mut().zip(&x[i]).for_each(|(o, v)| *o += v);
        }
        let k = 1. / reference.len() as f64;
        x.par_iter_mut()
            .for_each(|c| c.iter_mut().zip(&m).for_each(|(v, r)| *v -= r * k));
    }

    // Trials: (condition, first sample, left and right exchanged, source event).
    let class = |label: &str, mirror: bool| {
        let c = code(label);
        session.conditions.iter().map(|d| d.takes(&c, mirror)).collect::<Vec<bool>>()
    };
    let (start, points);
    let mut trials: Vec<Trial> = Vec::new();
    let mut uncorrected = false;
    let mut model_events: Vec<overlap::ModelEvent> = Vec::new();
    let mut ignored = 0;
    if let Some((n, names, zero)) = &epoched {
        let lo = (session.epoch[0] * rate).round() as i64;
        let hi = (session.epoch[1] * rate).round() as i64;
        start = lo.max(*zero);
        let stop = hi.min(zero + *n as i64 - 1);
        if stop <= start {
            return Err("The epoch window lies outside the saved trials".into());
        }
        if start > lo || stop < hi {
            warnings.push(format!(
                "Epoch shortened to the saved trials: {:.0} to {:.0} ms",
                start as f64 / rate * 1e3,
                stop as f64 / rate * 1e3
            ));
        }
        points = (stop - start + 1) as usize;
        for (i, name) in names.iter().enumerate() {
            for mirror in [false, true] {
                trials.push((class(name, mirror), (i * n) as i64 + start - zero, mirror, i));
            }
        }
    } else {
        start = (session.epoch[0] * rate).round() as i64;
        points = ((session.epoch[1] * rate).round() as i64 - start + 1) as usize;
        // Practice ends by the EEG markers alone, so adding key presses never moves it.
        ignored = practice_end(&events, session.practice_gap);
        let mut practice = events.get(ignored).map_or(f64::NEG_INFINITY, |e| e.onset);
        let mut events = events;
        let also = session.overlap.iter().flat_map(|o| &o.also);
        let own = session.conditions.iter().any(Condition::needs_log);
        let log = if own || session.practice_from_log || also.clone().any(Condition::needs_log) {
            eprime_log(input).and_then(|p| eprime_text(&p))
        } else {
            None
        };
        if own && log.is_none() {
            return Err("Needs the E-Prime log: put the .txt next to the recording with the same name, or use Create from E-Prime logs".into());
        }
        if session.practice_from_log {
            match log.as_deref().and_then(|t| crate::erp_protocol::practice_until(t, &events)) {
                Some(t) => {
                    practice = t;
                    ignored = events.partition_point(|e| e.onset < practice);
                }
                None => warnings.push("Practice trials could not be recognised without a matching E-Prime log".into()),
            }
        }
        // Without the presses the model would hand their responses to the stimuli.
        uncorrected = log.is_none() && also.clone().any(Condition::needs_log);
        if let Some(log) = log.filter(|_| own || also.clone().any(Condition::needs_log)) {
            let mut added = eprime_responses(&log, &events);
            let objects: HashSet<&str> =
                session.conditions.iter().chain(also.clone()).map(|c| c.log_onset.trim()).filter(|o| !o.is_empty()).collect();
            for o in objects {
                added.extend(eprime_onsets(&log, o, &events));
            }
            uncorrected |= added.is_empty();
            if added.is_empty() && own {
                return Err("The E-Prime log does not fit the markers of this recording".into());
            }
            events.extend(added);
            events.sort_by(|a, b| a.onset.total_cmp(&b.onset));
            ignored = events.partition_point(|e| e.onset < practice);
        }
        if session.overlap.is_some() {
            for (i, e) in events.iter().enumerate() {
                let c = code(&e.label);
                let (mut kinds, mut delays, mut press) = (Vec::new(), Vec::new(), false);
                for (k, d) in session.conditions.iter().chain(also.clone()).enumerate() {
                    for mirror in [false, true] {
                        if d.takes(&c, mirror) && d.rule.as_ref().is_none_or(|r| r.keeps(&events, i)) {
                            kinds.push(2 * k + mirror as usize);
                            delays.push(d.delay(&c));
                            press |= is_response(&c);
                        }
                    }
                }
                if !kinds.is_empty() {
                    let at = delays.iter().copied().fold(f64::INFINITY, f64::min);
                    let last = delays.iter().copied().fold(f64::NEG_INFINITY, f64::max);
                    model_events.push(overlap::ModelEvent {
                        onset: e.onset + at,
                        signature: kinds,
                        sources: vec![i],
                        // A press is prepared before it happens; a stimulus acts only afterwards.
                        window: if press { [-0.504, 0.504] } else { [0., ((1. + last - at) / 0.008).round() * 0.008] },
                    });
                }
            }
        }
        for (i, e) in events.iter().enumerate().skip(ignored) {
            let c = code(&e.label);
            for mirror in [false, true] {
                let mut member = class(&e.label, mirror);
                for (m, c) in member.iter_mut().zip(&session.conditions) {
                    *m = *m && c.rule.as_ref().is_none_or(|r| r.keeps(&events, i));
                }
                // Conditions with different delays need separate cuts of the same event.
                let mut delays: Vec<f64> = (0..member.len())
                    .filter(|&k| member[k])
                    .map(|k| session.conditions[k].delay(&c))
                    .collect();
                delays.sort_by(f64::total_cmp);
                delays.dedup();
                for d in delays {
                    let mine = member
                        .iter()
                        .zip(&session.conditions)
                        .map(|(m, q)| *m && q.delay(&c) == d)
                        .collect();
                    let at = ((e.onset + d) * rate).round() as i64 + start;
                    trials.push((mine, at, mirror, i));
                }
            }
        }
    }
    trials.retain(|t| t.0.iter().any(|&v| v));
    if trials.is_empty() {
        return Err("None of the chosen event codes occur in this recording".into());
    }
    let times: Vec<f64> = (0..points)
        .map(|i| (start + i as i64) as f64 / rate)
        .collect();
    let base: Vec<usize> = (0..points)
        .filter(|&i| {
            times[i] >= session.baseline[0] - 1e-9 && times[i] <= session.baseline[1] + 1e-9
        })
        .collect();
    if base.is_empty() {
        return Err("The baseline holds no samples".into());
    }
    let (nc, nk) = (labels.len(), session.conditions.len());
    let total: Vec<usize> = (0..nk)
        .map(|k| trials.iter().filter(|t| t.0[k]).count())
        .collect();
    let len = x[0].len() as i64;
    let partner = mirrored(&labels);
    if let Some(out) = keep_trials {
        out.fill(&trials, &x, &labels, &partner, &base, points, start, rate, o.reject_uv,
            epoched.is_some());
        out.conditions = session.conditions.iter().map(|c| c.name.clone()).collect();
    }
    let kept: Vec<Trial> = trials
        .into_par_iter()
        .filter(|(_, a, _, _)| {
            if *a < 0 || a + points as i64 > len {
                return false;
            }
            let a = *a as usize;
            x.iter().all(|c| {
                let s = &c[a..a + points];
                let b = base.iter().map(|&i| s[i]).sum::<f64>() / base.len() as f64;
                s.iter()
                    .all(|v| v.is_finite() && (o.reject_uv <= 0. || (v - b).abs() <= o.reject_uv))
            })
        })
        .collect();
    let accepted: Vec<usize> = (0..nk)
        .map(|k| kept.iter().filter(|t| t.0[k]).count())
        .collect();
    if kept.len() < 4 {
        return Err(format!(
            "Only {} usable trials remained after artifact rejection",
            kept.len()
        ));
    }
    // Odd and even halves alternate by event: both cuts of a lateralised event stay together.
    let mut half_of = Vec::with_capacity(kept.len());
    let mut halves = [0usize; 2];
    for (t, k) in kept.iter().enumerate() {
        let h = match t {
            0 => 0,
            _ if kept[t - 1].1 == k.1 => half_of[t - 1],
            _ => 1 - half_of[t - 1],
        };
        half_of.push(h);
        halves[h] += 1;
    }
    // Overlap correction: the same trials, minus what other events contribute to them.
    let mut warnings = warnings;
    let mut model = None;
    if session.overlap.is_some() {
        let limit = if o.reject_uv > 0. { 1.5 * o.reject_uv } else { 0. };
        let fitted = if epoched.is_some() {
            Err("it needs a continuous recording, not saved epochs".to_string())
        } else if uncorrected {
            Err("the key presses are not known, because no E-Prime log fits this recording".to_string())
        } else {
            overlap::fit(&x, rate, model_events, limit)
        };
        match fitted {
            Err(e) => warnings.push(format!("No overlap correction: {e}")),
            Ok(m) => {
                let mut event_of: BTreeMap<usize, usize> = BTreeMap::new();
                for (i, e) in m.events.iter().enumerate() {
                    e.sources.iter().for_each(|&q| {
                        event_of.insert(q, i);
                    });
                }
                if m.rows_used < 0.8 {
                    warnings.push(format!("Overlap correction left out {:.0}% of the recording as artifact", 100. * (1. - m.rows_used)));
                }
                let rest = m.residual(&x, rate);
                model = Some((m, rest, event_of));
            }
        }
    }
    // Per channel: mean and SEM for each condition, plus odd and even averages of all trials.
    type Row = (Vec<f32>, Vec<f32>, Vec<f64>, Vec<f64>);
    let average = |corrected: bool| -> Vec<Row> { (0..x.len())
        .into_par_iter()
        .map(|channel| {
            let mut sum = vec![0f64; nk * points];
            let mut square = vec![0f64; nk * points];
            let mut half = [vec![0f64; points], vec![0f64; points]];
            let mut own = vec![0f64; points];
            for (t, (member, a, mirror, source)) in kept.iter().enumerate() {
                let c = if *mirror { partner[channel] } else { channel };
                let mut s = &x[c][*a as usize..*a as usize + points];
                if let Some((m, rest, event_of)) = model.as_ref().filter(|_| corrected) {
                    own.copy_from_slice(&rest[c][*a as usize..*a as usize + points]);
                    let e = event_of[source];
                    for j in std::iter::once(e).chain(m.partners[e].iter().copied()) {
                        for (i, v) in own.iter_mut().enumerate() {
                            *v += m.value(j, c, (*a as usize + i) as f64 / rate);
                        }
                    }
                    s = &own;
                }
                let b = base.iter().map(|&i| s[i]).sum::<f64>() / base.len() as f64;
                half[half_of[t]].iter_mut().zip(s).for_each(|(o, v)| *o += v - b);
                for k in (0..nk).filter(|&k| member[k]) {
                    let r = k * points..(k + 1) * points;
                    for ((m, q), v) in sum[r.clone()].iter_mut().zip(&mut square[r]).zip(s) {
                        *m += v - b;
                        *q += (v - b) * (v - b);
                    }
                }
            }
            let (mut mean, mut sem) = (vec![0f32; nk * points], vec![0f32; nk * points]);
            for k in 0..nk {
                let n = accepted[k] as f64;
                for i in k * points..(k + 1) * points {
                    if n > 0. {
                        let m = sum[i] / n;
                        mean[i] = m as f32;
                        if n > 1. {
                            sem[i] = ((square[i] / n - m * m).max(0.) / (n - 1.)).sqrt() as f32;
                        }
                    }
                }
            }
            let [mut odd, mut even] = half;
            odd.iter_mut().for_each(|v| *v /= halves[0].max(1) as f64);
            even.iter_mut().for_each(|v| *v /= halves[1].max(1) as f64);
            (mean, sem, odd, even)
        })
        .collect()
    };
    let rows = average(false);
    let corrected = model.as_ref().map(|_| {
        let rows = average(true);
        let mut mean = vec![0f32; nk * nc * points];
        let mut sem = mean.clone();
        for (c, (m, s, _, _)) in rows.iter().enumerate() {
            for k in 0..nk {
                let to = (k * nc + c) * points;
                mean[to..to + points].copy_from_slice(&m[k * points..(k + 1) * points]);
                sem[to..to + points].copy_from_slice(&s[k * points..(k + 1) * points]);
            }
        }
        (mean, sem)
    });
    let mut mean = vec![0f32; nk * nc * points];
    let mut sem = mean.clone();
    let from = times.iter().position(|t| *t >= session.baseline[1] - 1e-9).unwrap_or(0);
    let (mut oo, mut ee, mut oe, mut noise, mut signal, mut count) = (0., 0., 0., 0., 0., 0.);
    for (c, (m, s, odd, even)) in rows.iter().enumerate() {
        for k in 0..nk {
            let to = (k * nc + c) * points;
            mean[to..to + points].copy_from_slice(&m[k * points..(k + 1) * points]);
            sem[to..to + points].copy_from_slice(&s[k * points..(k + 1) * points]);
        }
        for i in from..points {
            let (a, b) = (odd[i], even[i]);
            oo += a * a;
            ee += b * b;
            oe += a * b;
            noise += (0.5 * (a - b)).powi(2);
            signal += (0.5 * (a + b)).powi(2);
            count += 1.;
        }
    }
    Ok(Average {
        head: AverageHeader {
            path: input.path.clone(),
            subject: input.subject.clone(),
            group: input.group.clone(),
            session: input.session.clone(),
            rate,
            start_sample: start,
            points,
            labels,
            conditions: session.conditions.iter().map(|c| c.name.clone()).collect(),
            accepted,
            total,
            bad_channels: bad_names,
            blinks,
            split_half: Some(oe / (oo * ee).sqrt().max(1e-12)),
            snr: (signal / noise.max(1e-12)).sqrt(),
            rms_uv: (signal / f64::max(count, 1.)).sqrt(),
            practice_events_ignored: ignored,
            warnings,
            key,
            corrected: corrected.is_some(),
        },
        mean,
        sem,
        corrected,
    })
}

// ───────────────────────────── single trials ─────────────────────────────

const TRIAL_MAGIC: &[u8; 8] = b"ERPTRL01";

/// Every trial of one recording, rejected ones included, so that a quality flag can be checked
/// by eye. Stored as 0.1 µV steps: trial × channel × time.
#[derive(Default)]
struct Trials {
    conditions: Vec<String>,
    labels: Vec<String>,
    rate: f64,
    start: i64,
    points: usize,
    rows: Vec<Value>,
    data: Vec<i16>,
}
impl Trials {
    #[allow(clippy::too_many_arguments)]
    fn fill(&mut self, trials: &[Trial], x: &[Vec<f64>], labels: &[String],
        partner: &[usize], base: &[usize], points: usize, start: i64, rate: f64, limit: f64, epoched: bool) {
        self.labels = labels.to_vec();
        (self.rate, self.start, self.points) = (rate, start, points);
        let len = x[0].len() as i64;
        // Trials cut off by the start or end of the recording have nothing to show.
        let inside: Vec<_> = trials.iter().filter(|t| t.1 >= 0 && t.1 + points as i64 <= len).collect();
        let cut: Vec<(Vec<i16>, f64, usize)> = inside
            .par_iter()
            .map(|(_, a, mirror, _)| {
                let a = *a as usize;
                let mut out = Vec::with_capacity(x.len() * points);
                let (mut peak, mut worst) = (0f64, 0);
                for c in 0..x.len() {
                    let s = &x[if *mirror { partner[c] } else { c }][a..a + points];
                    let b = base.iter().map(|&i| s[i]).sum::<f64>() / base.len() as f64;
                    for v in s {
                        let v = v - b;
                        let size = if v.is_finite() { v.abs() } else { f64::INFINITY };
                        if size > peak {
                            (peak, worst) = (size, if *mirror { partner[c] } else { c });
                        }
                        out.push((v * 10.).round().clamp(-32767., 32767.) as i16);
                    }
                }
                (out, peak, worst)
            })
            .collect();
        // Same alternation as the odd and even halves behind the quality flag.
        let (mut half, mut last) = (1usize, None);
        for ((member, a, mirror, _), (samples, peak, worst)) in inside.into_iter().zip(cut) {
            let kept = peak.is_finite() && (limit <= 0. || peak <= limit);
            if kept && last != Some(*a) {
                half = 1 - half;
                last = Some(*a);
            }
            self.rows.push(json!({
                "conditions": (0..member.len()).filter(|&k| member[k]).collect::<Vec<_>>(),
                "seconds": if epoched { Value::Null } else { json!((a - start) as f64 / rate) },
                "kept": kept, "mirrored": mirror, "half": if kept { json!(half) } else { Value::Null },
                "peak_uv": if peak.is_finite() { json!((peak * 10.).round() / 10.) } else { Value::Null },
                "worst": labels[worst]}));
            self.data.extend(samples);
        }
    }
    fn write(&self, path: &Path) -> Result<(), String> {
        let mut head = serde_json::to_vec(&json!({"conditions":self.conditions,"labels":self.labels,
            "rate":self.rate,"start_sample":self.start,"points":self.points,"trials":self.rows}))
        .map_err(text)?;
        while head.len() % 4 != 0 {
            head.push(b' ');
        }
        let mut out = Vec::with_capacity(12 + head.len() + 2 * self.data.len());
        out.extend_from_slice(TRIAL_MAGIC);
        out.extend_from_slice(&(head.len() as u32).to_le_bytes());
        out.extend_from_slice(&head);
        self.data.iter().for_each(|v| out.extend_from_slice(&v.to_le_bytes()));
        let part = path.with_extension("part");
        fs::write(&part, &out)
            .and_then(|_| fs::rename(&part, path))
            .map_err(|e| format!("Cannot write {}: {e}", path.display()))
    }
}

/// Single trials of one recording, processed exactly as for its average.
#[derive(Deserialize)]
pub struct TrialsJob {
    pub input: Input,
    pub session: Session,
    #[serde(default)]
    pub cleaning: Cleaning,
    pub cache: String,
}
pub fn single_trials(job: &TrialsJob) -> Result<Value, String> {
    if is_saved_average(&job.input.path) {
        return Err("The earlier analysis saved only averages, so there are no single trials to show".into());
    }
    let key = cache_key(&job.input, &job.session, &job.cleaning);
    let stem = Path::new(&job.input.path).file_stem().unwrap_or_default().to_string_lossy().to_string();
    let cache = Path::new(&job.cache);
    let file = cache.join(format!("{stem}.{key}.erptrl"));
    if !file.exists() {
        fs::create_dir_all(cache).map_err(|e| format!("Cannot create {}: {e}", cache.display()))?;
        let mut trials = Trials::default();
        let made = build_one(&job.input, &job.session, &job.cleaning, &Mutex::new(()), key, Some(&mut trials));
        // Too few usable trials is an error for an average, but exactly what one wants to look at.
        if trials.rows.is_empty() {
            made?;
            return Err("No trial lies completely inside the recording".into());
        }
        trials.write(&file)?;
    }
    Ok(json!({"file":file.to_string_lossy()}))
}

/// Window means at every electrode: the difference wave in each group, and between groups.
/// q values correct for the number of electrodes of that map.
fn scalp_tests(groups: &[String], pairs: &[(usize, usize)], values: &[Vec<Vec<f64>>], nc: usize) -> Vec<Value> {
    let at = |g: usize, c: usize| -> Vec<f64> { values[g].iter().map(|p| p[c]).collect() };
    let map = |name: String, kind: &str, one: &dyn Fn(usize) -> (f64, Option<Value>)| {
        let (mut mean, mut tests) = (Vec::new(), Vec::new());
        for c in 0..nc {
            let (m, t) = one(c);
            mean.push(m);
            tests.push(t.unwrap_or(Value::Null));
        }
        add_fdr(&mut tests);
        let pick = |k: &str| tests.iter().map(|t| t[k].clone()).collect::<Vec<_>>();
        json!({"name":name,"kind":kind,"mean":round(&mean),"t":pick("t"),"p":pick("p"),"q":pick("q")})
    };
    let mut out = Vec::new();
    for (g, name) in groups.iter().enumerate().filter(|(g, _)| !values[*g].is_empty()) {
        out.push(map(name.clone(), "condition", &|c| (moments(&at(g, c)).1, paired(&at(g, c)))));
    }
    for &(a, b) in pairs.iter().filter(|(a, b)| !values[*a].is_empty() && !values[*b].is_empty()) {
        out.push(map(format!("{} minus {}", groups[b], groups[a]), "interaction", &|c| {
            let (x, y) = (at(a, c), at(b, c));
            (moments(&y).1 - moments(&x).1, welch(&x, &y))
        }));
    }
    out
}

pub fn build(job: &BuildJob) -> Result<Value, String> {
    if job.inputs.is_empty() {
        return Err("Add recordings first".into());
    }
    let cache = Path::new(&job.cache);
    fs::create_dir_all(cache).map_err(|e| format!("Cannot create {}: {e}", cache.display()))?;
    let total = job.inputs.len();
    let (next, done) = (AtomicUsize::new(0), AtomicUsize::new(0));
    let (io, results) = (Mutex::new(()), Mutex::new(vec![Value::Null; total]));
    let cores = std::thread::available_parallelism().map_or(4, |n| n.get());
    // One worker reads while others compute; channel loops inside also use every core.
    let workers = if job.workers > 0 {
        job.workers
    } else {
        (cores / 2).clamp(2, 4)
    }
    .min(total);
    eprintln!("PROGRESS 0 Preparing {total} recordings");
    std::thread::scope(|scope| {
        for _ in 0..workers {
            scope.spawn(|| loop {
                let i = next.fetch_add(1, Ordering::SeqCst);
                if i >= total {
                    break;
                }
                let input = &job.inputs[i];
                let outcome = job
                    .sessions
                    .iter()
                    .find(|s| s.name == input.session)
                    .ok_or(format!("Session {} has no conditions yet", input.session))
                    .and_then(|session| {
                        let key = cache_key(input, session, &job.cleaning);
                        let stem = Path::new(&input.path)
                            .file_stem()
                            .unwrap_or_default()
                            .to_string_lossy()
                            .to_string();
                        let file = cache.join(format!("{stem}.{key}.erpavg"));
                        if !job.force && file.exists() {
                            if let Ok(mut a) = Average::read(&file) {
                                // Relabelling a participant or group must not recompute the signal.
                                a.head.path = input.path.clone();
                                a.head.session = input.session.clone();
                                a.head.subject = input.subject.clone();
                                a.head.group = input.group.clone();
                                return Ok((a.head, file, true));
                            }
                        }
                        let a = build_one(input, session, &job.cleaning, &io, key, None)?;
                        a.write(&file)?;
                        Ok((a.head, file, false))
                    });
                results.lock().unwrap()[i] = match outcome {
                    Ok((head, file, reused)) => {
                        let mut v = serde_json::to_value(&head).unwrap();
                        v["file"] = json!(file.to_string_lossy());
                        v["reused"] = json!(reused);
                        v
                    }
                    Err(e) => json!({"path":input.path,"subject":input.subject,
                        "group":input.group,"session":input.session,"error":e}),
                };
                let d = done.fetch_add(1, Ordering::SeqCst) + 1;
                eprintln!(
                    "PROGRESS {} {d} of {total}: {}",
                    d * 100 / total,
                    Path::new(&input.path)
                        .file_name()
                        .unwrap_or_default()
                        .to_string_lossy()
                );
            });
        }
    });
    let mut recordings = results.into_inner().unwrap();
    flag_quality(&mut recordings);
    Ok(json!({"schema":"ccs-erp-group-averages-v1","recordings":recordings}))
}

/// Suggestions for the reviewer. Thresholds never use the group label.
fn flag_quality(rows: &mut [Value]) {
    let mut by: BTreeMap<String, Vec<f64>> = BTreeMap::new();
    for r in rows.iter().filter(|r| r["error"].is_null()) {
        by.entry(r["session"].as_str().unwrap_or("").into())
            .or_default()
            .push(r["rms_uv"].as_f64().unwrap_or(0.).max(1e-6).ln());
    }
    for r in rows.iter_mut() {
        if !r["error"].is_null() {
            continue;
        }
        let mut flags = Vec::new();
        let num = |v: &Value| v.as_f64().unwrap_or(0.);
        let list = |k: &str| -> Vec<f64> {
            r[k].as_array().into_iter().flatten().map(num).collect()
        };
        let (kept, all) = (list("accepted"), list("total"));
        let few: Vec<String> = kept
            .iter()
            .zip(&all)
            .enumerate()
            .filter(|(_, (k, t))| **t > 0. && **k < MIN_TRIALS as f64)
            .map(|(i, (k, _))| format!("{} {k:.0}", r["conditions"][i].as_str().unwrap_or("")))
            .collect();
        if !few.is_empty() {
            flags.push(format!("Few trials left: {}", few.join(", ")));
        }
        let lost = 1. - kept.iter().sum::<f64>() / all.iter().sum::<f64>().max(1.);
        if lost > 0.4 {
            flags.push(format!("{:.0}% of trials rejected", lost * 100.));
        }
        if r["split_half"].as_f64().is_some_and(|r| r < 0.5) {
            flags.push(format!(
                "Odd and even trials disagree (r = {:.2})",
                num(&r["split_half"])
            ));
        }
        let bad = r["bad_channels"].as_array().map_or(0, Vec::len);
        let n = r["labels"].as_array().map_or(1, Vec::len);
        if bad * 100 > n * 15 {
            flags.push(format!("{bad} bad electrodes"));
        }
        let mut v = by[r["session"].as_str().unwrap_or("")].clone();
        if v.len() >= 6 {
            let me = num(&r["rms_uv"]).max(1e-6).ln();
            let m = median(&mut v);
            v.iter_mut().for_each(|a| *a = (*a - m).abs());
            let z = (me - m) / (1.4826 * median(&mut v)).max(0.05);
            if z.abs() > 3.5 {
                flags.push(format!(
                    "ERP unusually {} ({:.1} µV RMS)",
                    if z > 0. { "large" } else { "small" },
                    num(&r["rms_uv"])
                ));
            }
        }
        r["flags"] = json!(flags);
    }
}

// ───────────────────────────── group comparison ─────────────────────────────

#[derive(Deserialize)]
pub struct CompareRow {
    pub file: String,
    pub subject: String,
    pub group: String,
    pub session: String,
    #[serde(default = "yes")]
    pub include: bool,
    #[serde(default)]
    pub reason: String,
    #[serde(default)]
    pub flags: Vec<String>,
}
fn yes() -> bool {
    true
}
#[derive(Deserialize)]
pub struct CompareJob {
    pub recordings: Vec<CompareRow>,
    pub sessions: Vec<Session>,
    /// One name: conditions and sessions within that group. More: every later group minus every
    /// earlier one, plus an overall test from three groups on.
    pub groups: Vec<String>,
    #[serde(default = "two_thousand")]
    pub permutations: usize,
    #[serde(default = "seed")]
    pub seed: u64,
    /// A participant with fewer accepted trials in either condition sits out that comparison.
    #[serde(default = "min_trials")]
    pub min_trials: usize,
    #[serde(default)]
    pub cleaning: Cleaning,
    /// Folder for tables and the report; empty returns the result only.
    #[serde(default)]
    pub output: String,
    #[serde(default)]
    pub title: String,
    /// Use the averages corrected for overlapping responses.
    #[serde(default)]
    pub corrected: bool,
}
fn two_thousand() -> usize {
    2000
}
fn min_trials() -> usize {
    MIN_TRIALS
}
fn seed() -> u64 {
    42
}

/// Participant-level data on a shared channel list and time axis.
pub struct Person {
    pub subject: String,
    pub group: String,
    /// condition name → channel × time
    pub waves: BTreeMap<String, Vec<f64>>,
    pub trials: BTreeMap<String, usize>,
}
pub struct Cohort {
    pub labels: Vec<String>,
    pub times: Vec<f64>,
    pub people: Vec<Person>,
}

fn resample(times: &[f64], y: &[f32], target: &[f64]) -> Vec<f64> {
    if times == target {
        return y.iter().map(|&v| v as f64).collect();
    }
    target
        .iter()
        .map(|t| {
            let hi = times.partition_point(|v| v < t).min(times.len() - 1);
            let lo = hi.saturating_sub(1);
            if hi == lo {
                return y[hi] as f64;
            }
            let f = ((t - times[lo]) / (times[hi] - times[lo])).clamp(0., 1.);
            y[lo] as f64 * (1. - f) + y[hi] as f64 * f
        })
        .collect()
}

fn cohort(rows: &[(&CompareRow, Average)]) -> Result<Cohort, String> {
    let first = &rows.first().ok_or("No included recordings")?.1;
    let labels: Vec<String> = first
        .head
        .labels
        .iter()
        .filter(|l| {
            rows.iter()
                .all(|(_, a)| a.head.labels.iter().any(|m| m.eq_ignore_ascii_case(l)))
        })
        .cloned()
        .collect();
    if labels.is_empty() {
        return Err("The included recordings share no channel names".into());
    }
    // Common time span on the coarsest grid.
    let slow = rows
        .iter()
        .map(|(_, a)| a)
        .min_by(|a, b| a.head.rate.total_cmp(&b.head.rate))
        .unwrap();
    let (mut lo, mut hi) = (f64::NEG_INFINITY, f64::INFINITY);
    for (_, a) in rows {
        let t = a.times();
        lo = lo.max(t[0]);
        hi = hi.min(*t.last().unwrap());
    }
    let times: Vec<f64> = slow
        .times()
        .into_iter()
        .filter(|t| *t >= lo - 1e-9 && *t <= hi + 1e-9)
        .collect();
    if times.len() < 3 {
        return Err("The included recordings have no common epoch".into());
    }
    let mut people: BTreeMap<(String, String), Vec<&Average>> = BTreeMap::new();
    for (r, a) in rows {
        people
            .entry((r.group.clone(), r.subject.clone()))
            .or_default()
            .push(a);
    }
    let people = people
        .into_iter()
        .map(|((group, subject), list)| {
            let mut sums: BTreeMap<String, (Vec<f64>, usize)> = BTreeMap::new();
            let mut trials = BTreeMap::new();
            for a in list {
                let t = a.times();
                let (nc, np) = (a.head.labels.len(), a.head.points);
                for (k, name) in a.head.conditions.iter().enumerate() {
                    if a.head.accepted[k] == 0 {
                        continue;
                    }
                    let e = sums
                        .entry(name.clone())
                        .or_insert_with(|| (vec![0.; labels.len() * times.len()], 0));
                    e.1 += 1;
                    *trials.entry(name.clone()).or_insert(0) += a.head.accepted[k];
                    for (c, l) in labels.iter().enumerate() {
                        let from = a
                            .head
                            .labels
                            .iter()
                            .position(|m| m.eq_ignore_ascii_case(l))
                            .unwrap();
                        let s = (k * nc + from) * np;
                        for (o, v) in e.0[c * times.len()..(c + 1) * times.len()]
                            .iter_mut()
                            .zip(resample(&t, &a.mean[s..s + np], &times))
                        {
                            *o += v;
                        }
                    }
                }
            }
            Person {
                subject,
                group,
                trials,
                waves: sums
                    .into_iter()
                    .map(|(k, (mut v, n))| {
                        v.iter_mut().for_each(|a| *a /= n as f64);
                        (k, v)
                    })
                    .collect(),
            }
        })
        .collect();
    Ok(Cohort {
        labels,
        times,
        people,
    })
}

fn moments(x: &[f64]) -> (f64, f64, f64) {
    let n = x.len() as f64;
    let m = x.iter().sum::<f64>() / n.max(1.);
    let v = if n > 1. {
        x.iter().map(|a| (a - m).powi(2)).sum::<f64>() / (n - 1.)
    } else {
        f64::NAN
    };
    (n, m, v)
}

/// Welch test of b − a with 95% CI and Hedges' g.
pub fn welch(a: &[f64], b: &[f64]) -> Option<Value> {
    if a.len() < 2 || b.len() < 2 {
        return None;
    }
    let ((na, ma, va), (nb, mb, vb)) = (moments(a), moments(b));
    let (sa, sb) = (va / na, vb / nb);
    let se = (sa + sb).sqrt();
    if se <= 1e-14 {
        return None;
    }
    let df = (sa + sb).powi(2) / (sa * sa / (na - 1.) + sb * sb / (nb - 1.));
    let d = StudentsT::new(0., 1., df).ok()?;
    let t = (mb - ma) / se;
    let half = d.inverse_cdf(0.975) * se;
    let pooled = (((na - 1.) * va + (nb - 1.) * vb) / (na + nb - 2.)).sqrt();
    let g = (mb - ma) / pooled * (1. - 3. / (4. * (na + nb) - 9.));
    Some(json!({"estimate":mb-ma,"ci_low":mb-ma-half,"ci_high":mb-ma+half,"t":t,"df":df,
        "p":2.*d.sf(t.abs()),"effect":g,"effect_name":"Hedges g","n":[a.len(),b.len()]}))
}

/// Welch's one-way ANOVA: do any of the groups differ, without assuming equal variances?
pub fn welch_anova(groups: &[Vec<f64>]) -> Option<Value> {
    let k = groups.len() as f64;
    let m: Vec<(f64, f64, f64)> = groups.iter().map(|g| moments(g)).collect();
    if groups.len() < 2 || m.iter().any(|(n, _, v)| *n < 2. || *v <= 1e-28) {
        return None;
    }
    let w: Vec<f64> = m.iter().map(|(n, _, v)| n / v).collect();
    let sum: f64 = w.iter().sum();
    let grand = w.iter().zip(&m).map(|(w, g)| w * g.1).sum::<f64>() / sum;
    let between = w.iter().zip(&m).map(|(w, g)| w * (g.1 - grand).powi(2)).sum::<f64>() / (k - 1.);
    let h: f64 = w.iter().zip(&m).map(|(w, g)| (1. - w / sum).powi(2) / (g.0 - 1.)).sum();
    let f = between / (1. + 2. * (k - 2.) / (k * k - 1.) * h);
    let (d1, d2) = (k - 1., (k * k - 1.) / (3. * h));
    let p = statrs::distribution::FisherSnedecor::new(d1, d2).ok()?.sf(f);
    Some(json!({"f":f,"df1":d1,"df":d2,"p":p,"n":groups.iter().map(Vec::len).collect::<Vec<_>>()}))
}

/// One-sample test of paired differences with 95% CI and Cohen's dz.
pub fn paired(d: &[f64]) -> Option<Value> {
    let (n, m, v) = moments(d);
    if n < 2. || v <= 1e-28 {
        return None;
    }
    let se = (v / n).sqrt();
    let dist = StudentsT::new(0., 1., n - 1.).ok()?;
    let half = dist.inverse_cdf(0.975) * se;
    Some(json!({"estimate":m,"ci_low":m-half,"ci_high":m+half,"t":m/se,"df":n-1.,
        "p":2.*dist.sf((m/se).abs()),"effect":m/v.sqrt(),"effect_name":"Cohen dz","n":[d.len()]}))
}

/// Electrodes closer than about 40° on the sphere are neighbours.
fn neighbours(labels: &[String]) -> Vec<Vec<usize>> {
    let unit: Vec<Option<[f64; 3]>> = positions(labels)
        .into_iter()
        .map(|p| {
            p.map(|p| {
                let n = p.iter().map(|v| v * v).sum::<f64>().sqrt();
                p.map(|v| v / n)
            })
        })
        .collect();
    // Dense caps have closer neighbours, so follow the median nearest distance.
    let dot = |a: [f64; 3], b: [f64; 3]| (a[0] * b[0] + a[1] * b[1] + a[2] * b[2]).clamp(-1., 1.);
    let mut nearest: Vec<f64> = unit
        .iter()
        .enumerate()
        .filter_map(|(i, a)| {
            let a = (*a)?;
            unit.iter()
                .enumerate()
                .filter(|(j, _)| *j != i)
                .filter_map(|(_, b)| b.map(|b| dot(a, b).acos()))
                .min_by(f64::total_cmp)
        })
        .collect();
    let limit = (1.6 * median(&mut nearest)).clamp(0.15, 0.9);
    (0..labels.len())
        .map(|i| {
            (0..labels.len())
                .filter(|&j| {
                    i != j
                        && matches!((unit[i], unit[j]), (Some(a), Some(b)) if dot(a, b).acos() <= limit)
                })
                .collect()
        })
        .collect()
}

struct Cluster {
    mass: f64,
    cells: Vec<usize>,
}

fn clusters(t: &[f64], threshold: f64, near: &[Vec<usize>], nt: usize) -> Vec<Cluster> {
    let mut seen = vec![false; t.len()];
    let mut out = Vec::new();
    let mut stack = Vec::new();
    for s in 0..t.len() {
        if seen[s] || t[s].abs() < threshold {
            continue;
        }
        let sign = t[s].signum();
        seen[s] = true;
        stack.push(s);
        let mut c = Cluster {
            mass: 0.,
            cells: Vec::new(),
        };
        while let Some(i) = stack.pop() {
            c.mass += t[i];
            c.cells.push(i);
            let (ch, k) = (i / nt, i % nt);
            let mut visit = |j: usize| {
                if !seen[j] && t[j] * sign >= threshold {
                    seen[j] = true;
                    stack.push(j);
                }
            };
            if k > 0 {
                visit(i - 1);
            }
            if k + 1 < nt {
                visit(i + 1);
            }
            for &n in &near[ch] {
                visit(n * nt + k);
            }
        }
        out.push(c);
    }
    out
}

/// t map and clusters as (mass, p, cells); `None` with too few participants.
type ClusterResult = Option<(Vec<f64>, Vec<(f64, f64, Vec<usize>)>)>;

/// Two-sided maximum-cluster-mass permutation test over channel × time.
/// `split` = Some(n): rows[..n] versus rows[n..] by relabelling (pooled-variance t).
/// `split` = None: rows against zero by random sign flips.
pub fn cluster_test(
    rows: &[Vec<f64>],
    split: Option<usize>,
    near: &[Vec<usize>],
    nt: usize,
    permutations: usize,
    seed: u64,
) -> ClusterResult {
    let n = rows.len();
    let m = rows.first()?.len();
    let df = match split {
        Some(a) if a >= 2 && n - a >= 2 => n - 2,
        None if n >= 3 => n - 1,
        _ => return None,
    } as f64;
    let threshold = StudentsT::new(0., 1., df).ok()?.inverse_cdf(0.975);
    let mut total = vec![0f64; m];
    let mut square = vec![0f64; m];
    for r in rows {
        for i in 0..m {
            total[i] += r[i];
            square[i] += r[i] * r[i];
        }
    }
    // Sums of squares do not change under relabelling or sign flips, so each permutation only
    // needs one pass over the rows.
    let map = |weights: &[f64]| -> Vec<f64> {
        let mut s = vec![0f64; m];
        for (r, w) in rows.iter().zip(weights) {
            if *w != 0. {
                s.iter_mut().zip(r).for_each(|(o, v)| *o += w * v);
            }
        }
        match split {
            Some(a) => {
                let (na, nb) = (a as f64, (n - a) as f64);
                (0..m)
                    .map(|i| {
                        let (ma, mb) = (s[i] / na, (total[i] - s[i]) / nb);
                        let ss = square[i] - na * ma * ma - nb * mb * mb;
                        let se = (ss / df * (1. / na + 1. / nb)).max(0.).sqrt();
                        if se > 1e-12 {
                            (mb - ma) / se
                        } else {
                            0.
                        }
                    })
                    .collect()
            }
            None => (0..m)
                .map(|i| {
                    let mean = s[i] / n as f64;
                    let se = ((square[i] - n as f64 * mean * mean) / df / n as f64)
                        .max(0.)
                        .sqrt();
                    if se > 1e-12 {
                        mean / se
                    } else {
                        0.
                    }
                })
                .collect(),
        }
    };
    let observed: Vec<f64> = match split {
        Some(a) => (0..n).map(|i| if i < a { 1. } else { 0. }).collect(),
        None => vec![1.; n],
    };
    let t = map(&observed);
    let found = clusters(&t, threshold, near, nt);
    if found.is_empty() {
        return Some((t, Vec::new()));
    }
    let null: Vec<f64> = (0..permutations)
        .into_par_iter()
        .map(|p| {
            let mut rng = StdRng::seed_from_u64(seed.wrapping_add(p as u64 * 0x9E37_79B9));
            let mut w = observed.clone();
            if split.is_some() {
                w.shuffle(&mut rng);
            } else {
                w.iter_mut()
                    .for_each(|v| *v = if rng.gen::<bool>() { 1. } else { -1. });
            }
            clusters(&map(&w), threshold, near, nt)
                .iter()
                .map(|c| c.mass.abs())
                .fold(0., f64::max)
        })
        .collect();
    let mut out: Vec<(f64, f64, Vec<usize>)> = found
        .into_iter()
        .map(|c| {
            let over = null.iter().filter(|v| **v >= c.mass.abs() - 1e-9).count();
            (
                c.mass,
                (over + 1) as f64 / (permutations + 1) as f64,
                c.cells,
            )
        })
        .collect();
    out.sort_by(|a, b| a.1.total_cmp(&b.1).then(b.0.abs().total_cmp(&a.0.abs())));
    Some((t, out))
}

fn describe_clusters(
    found: &[(f64, f64, Vec<usize>)],
    labels: &[String],
    times: &[f64],
    first: usize,
    nt: usize,
) -> Vec<Value> {
    found
        .iter()
        .take(5)
        .map(|(mass, p, cells)| {
            let mut per = vec![0usize; labels.len()];
            let (mut lo, mut hi) = (nt, 0);
            for &c in cells {
                per[c / nt] += 1;
                lo = lo.min(c % nt);
                hi = hi.max(c % nt);
            }
            let mut order: Vec<usize> = (0..labels.len()).filter(|&c| per[c] > 0).collect();
            order.sort_by_key(|&c| std::cmp::Reverse(per[c]));
            json!({"p":p,"mass":mass,"direction":if *mass>0.{"positive"}else{"negative"},
                "start_ms":times[first+lo]*1e3,"end_ms":times[first+hi]*1e3,
                "channels":order.iter().map(|&c|labels[c].clone()).collect::<Vec<_>>()})
        })
        .collect()
}

fn mean_sem(rows: &[Vec<f64>]) -> (Vec<f64>, Vec<f64>) {
    let n = rows.len() as f64;
    let len = rows.first().map_or(0, Vec::len);
    let mut m = vec![0.; len];
    for r in rows {
        m.iter_mut().zip(r).for_each(|(o, v)| *o += v / n);
    }
    let mut s = vec![0.; len];
    if rows.len() > 1 {
        for r in rows {
            s.iter_mut()
                .zip(r)
                .zip(&m)
                .for_each(|((o, v), m)| *o += (v - m).powi(2));
        }
        s.iter_mut().for_each(|v| *v = (*v / (n - 1.) / n).sqrt());
    }
    (m, s)
}

fn round(v: &[f64]) -> Vec<f64> {
    v.iter().map(|x| (x * 1e4).round() / 1e4).collect()
}

fn csv(s: &str) -> String {
    if s.contains([',', '"', '\n']) {
        format!("\"{}\"", s.replace('"', "\"\""))
    } else {
        s.into()
    }
}

fn stats_rows(out: &mut String, session: &str, comparison: &str, component: &Value) {
    for t in component["tests"].as_array().into_iter().flatten() {
        let f = |k: &str| t[k].as_f64().map(|v| format!("{v:.5}")).unwrap_or_default();
        let n: Vec<String> = t["n"].as_array().into_iter().flatten().map(|v| v.to_string()).collect();
        let cells = [
            csv(session),
            csv(comparison),
            csv(component["name"].as_str().unwrap_or("")),
            csv(t["test"].as_str().unwrap_or("")),
            n.join("+"),
            f("estimate"), f("ci_low"), f("ci_high"), f("t"), f("f"), f("df1"), f("df"), f("p"),
            f("q"), f("effect"),
            t["effect_name"].as_str().unwrap_or("").into(),
        ];
        out.push_str(&(cells.join(",") + "\n"));
    }
}

/// Benjamini–Hochberg q values over every test in the list.
fn add_fdr(tests: &mut [Value]) {
    let mut order: Vec<(usize, f64)> = tests
        .iter()
        .enumerate()
        .filter_map(|(i, t)| t["p"].as_f64().map(|p| (i, p)))
        .collect();
    order.sort_by(|a, b| a.1.total_cmp(&b.1));
    let (n, mut q) = (order.len() as f64, 1f64);
    for (rank, (i, p)) in order.iter().enumerate().rev() {
        q = q.min(p * n / (rank + 1) as f64);
        tests[*i]["q"] = json!(q);
    }
}

/// Repeated-measures comparisons between sessions or levels. Only comparisons that have the same
/// name, conditions and measurement in two or more sessions are meaningful here, and only people
/// recorded in both sessions of a pair enter its test.
fn across_sessions(sessions: &[Value], groups: &[String]) -> Vec<Value> {
    // (comparison, a, b, component) → session → (group, participant) → (difference, average)
    type Values = BTreeMap<(String, String), (f64, f64)>;
    let mut found: Vec<((String, String, String, String), Vec<(String, Values)>)> = Vec::new();
    let text = |v: &Value| v.as_str().unwrap_or("").to_string();
    let list = |v: &Value| v.as_array().cloned().unwrap_or_default();
    for s in sessions {
        for c in list(&s["comparisons"]) {
            for k in list(&c["components"]) {
                let mut values = Values::new();
                for g in list(&k["groups"]) {
                    for p in list(&g["participants"]) {
                        let n = |x: &str| p[x].as_f64().unwrap_or(f64::NAN);
                        values.insert((text(&g["group"]), text(&p["subject"])),
                            (n("difference"), 0.5 * (n("a") + n("b"))));
                    }
                }
                if values.is_empty() {
                    continue;
                }
                let key = (text(&c["name"]), text(&c["a"]), text(&c["b"]), text(&k["name"]));
                match found.iter_mut().find(|f| f.0 == key) {
                    Some(f) => f.1.push((text(&s["name"]), values)),
                    None => found.push((key, vec![(text(&s["name"]), values)])),
                }
            }
        }
    }
    found.retain(|f| f.1.len() > 1);
    found
        .into_iter()
        .map(|((name, a, b, component), levels)| {
            let mut tests = Vec::new();
            for j in 1..levels.len() {
                for i in 0..j {
                    let label = format!("{} vs {}", levels[j].0, levels[i].0);
                    for (what, pick) in [
                        ("difference wave", (|v: &(f64, f64)| v.0) as fn(&(f64, f64)) -> f64),
                        ("average of both conditions", |v| v.1),
                    ] {
                        let change: Vec<Vec<f64>> = groups
                            .iter()
                            .map(|g| {
                                levels[i].1.iter()
                                    .filter(|(k, _)| &k.0 == g)
                                    .filter_map(|(k, v)| Some(pick(levels[j].1.get(k)?) - pick(v)))
                                    .collect()
                            })
                            .collect();
                        let mut add = |test: String, r: Option<Value>| {
                            let mut v = r.unwrap_or(json!({"error":"Too few participants in both"}));
                            v["test"] = json!(test);
                            tests.push(v);
                        };
                        for (g, d) in groups.iter().zip(&change) {
                            add(format!("{label} within {g}: {what}"), paired(d));
                        }
                        for y in 1..groups.len() {
                            for x in 0..y {
                                add(format!("{} vs {}: change from {} to {}, {what}", groups[y], groups[x],
                                    levels[i].0, levels[j].0), welch(&change[x], &change[y]));
                            }
                        }
                    }
                }
            }
            add_fdr(&mut tests);
            let means: Vec<Value> = groups
                .iter()
                .map(|g| {
                    let points: Vec<Value> = levels
                        .iter()
                        .map(|(s, v)| {
                            let d: Vec<Vec<f64>> = v.iter().filter(|(k, _)| &k.0 == g)
                                .map(|(_, x)| vec![x.0, x.1]).collect();
                            if d.is_empty() {
                                return json!({"session":s,"n":0});
                            }
                            let (m, e) = mean_sem(&d);
                            json!({"session":s,"n":d.len(),"difference":m[0],"difference_sem":e[0],
                                "average":m[1],"average_sem":e[1]})
                        })
                        .collect();
                    json!({"group":g,"levels":points})
                })
                .collect();
            json!({"comparison":name,"a":a,"b":b,"name":component,
                "sessions":levels.iter().map(|l|l.0.clone()).collect::<Vec<_>>(),
                "groups":means,"tests":tests})
        })
        .collect()
}

/// Everything the results screen, the tables and the report need.
pub fn compare(job: &CompareJob) -> Result<Value, String> {
    if job.groups.is_empty() || job.groups.len() > 6 {
        return Err("Choose between one and six groups".into());
    }
    let pairs: Vec<(usize, usize)> = (1..job.groups.len())
        .flat_map(|b| (0..b).map(move |a| (a, b)))
        .collect();
    let mut sessions = Vec::new();
    let mut missing = Vec::new();
    let mut table = String::from("session,group,participant,comparison,component,channels,window_start_ms,window_end_ms,condition,trials,mean_uv,peak_uv,peak_latency_ms\n");
    let mut stats_csv = String::from("session,comparison,component,test,n,estimate_uv,ci_low,ci_high,t,f,df1,df,p,q_fdr,effect_size,effect_name\n");
    let mut waves_csv = String::from("session,comparison,component,group,condition,time_ms,mean_uv,sem_uv\n");
    for session in &job.sessions {
        let read: Vec<(&CompareRow, Option<Average>)> = job
            .recordings
            .par_iter()
            .filter(|r| r.include && r.session == session.name && job.groups.contains(&r.group))
            .map(|r| Average::version(Path::new(&r.file), job.corrected).map(|a| (r, a)))
            .collect::<Result<_, _>>()?;
        let uncorrected: Vec<&str> =
            read.iter().filter(|(_, a)| a.is_none()).map(|(r, _)| r.subject.as_str()).collect();
        if !uncorrected.is_empty() {
            missing.push(json!({"session":session.name,"subjects":uncorrected}));
        }
        let rows: Vec<(&CompareRow, Average)> = read.into_iter().filter_map(|(r, a)| a.map(|a| (r, a))).collect();
        if rows.is_empty() {
            continue;
        }
        let co = cohort(&rows)?;
        let (nc, nt) = (co.labels.len(), co.times.len());
        let near = neighbours(&co.labels);
        // Everything after the baseline: from 0 ms after a stimulus, earlier around a key press.
        let after = co.times.iter().position(|t| *t >= session.baseline[1] - 1e-9).unwrap_or(0);
        let post = nt - after;
        let mut comparisons = Vec::new();
        for cmp in &session.comparisons {
            // Only participants with enough trials in both conditions enter a comparison.
            let enough = |p: &Person, c: &String| {
                p.trials.get(c).is_some_and(|n| *n >= job.min_trials.max(1))
            };
            let left_out: Vec<Value> = co
                .people
                .iter()
                .filter(|p| !(enough(p, &cmp.a) && enough(p, &cmp.b)))
                .map(|p| json!({"subject":p.subject,"group":p.group}))
                .collect();
            let mut by_group: Vec<Vec<&Person>> = Vec::new();
            for g in &job.groups {
                by_group.push(
                    co.people
                        .iter()
                        .filter(|p| {
                            &p.group == g
                                && enough(p, &cmp.a)
                                && enough(p, &cmp.b)
                        })
                        .collect(),
                );
            }
            if by_group.iter().all(Vec::is_empty) {
                comparisons.push(json!({"name":cmp.name,"a":cmp.a,"b":cmp.b,
                    "too_few_trials":left_out,"error":"No included participant has enough trials in both conditions"}));
                continue;
            }
            let diff = |p: &Person| -> Vec<f64> {
                p.waves[&cmp.b]
                    .iter()
                    .zip(&p.waves[&cmp.a])
                    .map(|(b, a)| b - a)
                    .collect()
            };
            let cut = |v: &[f64]| -> Vec<f64> {
                (0..nc)
                    .flat_map(|c| v[c * nt + after..(c + 1) * nt].to_vec())
                    .collect()
            };
            let mut components = Vec::new();
            let mut raw_p: Vec<(usize, usize, f64)> = Vec::new();
            for spec in &cmp.components {
                let roi: Vec<usize> = spec
                    .roi
                    .iter()
                    .filter_map(|r| co.labels.iter().position(|l| l.eq_ignore_ascii_case(r.trim())))
                    .collect();
                let inside = |t: &f64| *t >= spec.window[0] - 1e-9 && *t <= spec.window[1] + 1e-9;
                if roi.is_empty() || co.times.iter().filter(|t| inside(t)).count() < 2 {
                    components.push(json!({"name":spec.name,"error":
                        if roi.is_empty(){"None of these channels are in every included recording"}
                        else{"The measurement window lies outside the epoch"}}));
                    continue;
                }
                let names: Vec<&str> = roi.iter().map(|&c| co.labels[c].as_str()).collect();
                let wave = |full: &[f64]| -> Vec<f64> {
                    (0..nt)
                        .map(|t| roi.iter().map(|&c| full[c * nt + t]).sum::<f64>() / roi.len() as f64)
                        .collect()
                };
                let mut groups_json = Vec::new();
                let (mut value_diff, mut value_mean): (Vec<Vec<f64>>, Vec<Vec<f64>>) = (vec![], vec![]);
                for (g, people) in job.groups.iter().zip(&by_group) {
                    let mut waves: [Vec<Vec<f64>>; 3] = Default::default();
                    let mut points = Vec::new();
                    let (mut ds, mut ms) = (Vec::new(), Vec::new());
                    for p in people {
                        let a = wave(&p.waves[&cmp.a]);
                        let b = wave(&p.waves[&cmp.b]);
                        let d: Vec<f64> = b.iter().zip(&a).map(|(b, a)| b - a).collect();
                        let mut vals = Vec::new();
                        for (label, w, n) in [
                            (cmp.a.as_str(), &a, p.trials[&cmp.a]),
                            (cmp.b.as_str(), &b, p.trials[&cmp.b]),
                            ("Difference", &d, p.trials[&cmp.a].min(p.trials[&cmp.b])),
                        ] {
                            let m = math::measure(&co.times, w, spec.window, spec.polarity)?;
                            table.push_str(&format!(
                                "{},{},{},{},{},{},{:.0},{:.0},{},{},{:.4},{:.4},{:.1}\n",
                                csv(&session.name), csv(g), csv(&p.subject), csv(&cmp.name),
                                csv(&spec.name), names.join(" "), spec.window[0] * 1e3,
                                spec.window[1] * 1e3, csv(label), n, m.mean, m.peak_amplitude,
                                m.peak_latency * 1e3
                            ));
                            vals.push(m.mean);
                        }
                        ds.push(vals[2]);
                        ms.push(0.5 * (vals[0] + vals[1]));
                        points.push(json!({"subject":p.subject,"a":vals[0],"b":vals[1],"difference":vals[2]}));
                        for (store, w) in waves.iter_mut().zip([a, b, d]) {
                            store.push(w);
                        }
                    }
                    let mut entry = json!({"group":g,"n":people.len(),"participants":points});
                    for (key, label, w) in [
                        ("a", cmp.a.as_str(), &waves[0]),
                        ("b", cmp.b.as_str(), &waves[1]),
                        ("difference", "Difference", &waves[2]),
                    ] {
                        let (m, s) = mean_sem(w);
                        for i in 0..m.len() {
                            waves_csv.push_str(&format!(
                                "{},{},{},{},{},{:.1},{:.4},{:.4}\n",
                                csv(&session.name), csv(&cmp.name), csv(&spec.name), csv(g),
                                csv(label), co.times[i] * 1e3, m[i], s[i]
                            ));
                        }
                        entry[key] = json!({"mean":round(&m),"sem":round(&s)});
                    }
                    groups_json.push(entry);
                    value_diff.push(ds);
                    value_mean.push(ms);
                }
                let mut tests = Vec::new();
                for (g, d) in job.groups.iter().zip(&value_diff) {
                    tests.push((format!("{} vs {} within {g}", cmp.b, cmp.a), "condition", paired(d)));
                }
                if job.groups.len() > 2 {
                    tests.push(("All groups: difference wave (group × condition)".into(),
                        "interaction", welch_anova(&value_diff)));
                    tests.push(("All groups: average of both conditions".into(),
                        "group", welch_anova(&value_mean)));
                }
                for &(a, b) in &pairs {
                    let (g0, g1) = (&job.groups[a], &job.groups[b]);
                    tests.push((format!("{g1} vs {g0}: difference wave (group × condition)"),
                        "interaction", welch(&value_diff[a], &value_diff[b])));
                    tests.push((format!("{g1} vs {g0}: average of both conditions"),
                        "group", welch(&value_mean[a], &value_mean[b])));
                }
                let tests: Vec<Value> = tests
                    .into_iter()
                    .map(|(name, kind, r)| {
                        let mut v = r.unwrap_or(json!({"error":"Too few participants"}));
                        v["test"] = json!(name);
                        v["kind"] = json!(kind);
                        v
                    })
                    .collect();
                for (i, t) in tests.iter().enumerate() {
                    if let Some(p) = t["p"].as_f64() {
                        raw_p.push((components.len(), i, p));
                    }
                }
                let within: Vec<usize> = (0..nt).filter(|&t| inside(&co.times[t])).collect();
                let electrodes: Vec<Vec<Vec<f64>>> = by_group
                    .iter()
                    .map(|g| {
                        g.iter()
                            .map(|p| {
                                let d = diff(p);
                                (0..nc)
                                    .map(|c| within.iter().map(|&t| d[c * nt + t]).sum::<f64>() / within.len() as f64)
                                    .collect()
                            })
                            .collect()
                    })
                    .collect();
                components.push(json!({"name":spec.name,"channels":names,
                    "scalp":scalp_tests(&job.groups, &pairs, &electrodes, nc),
                    "window_ms":[spec.window[0]*1e3,spec.window[1]*1e3],"polarity":spec.polarity,
                    "groups":groups_json,"tests":tests}));
            }
            // Benjamini–Hochberg across every component test of this comparison.
            raw_p.sort_by(|a, b| a.2.total_cmp(&b.2));
            let mut q = 1f64;
            for (rank, (c, i, p)) in raw_p.iter().enumerate().rev() {
                q = q.min(p * raw_p.len() as f64 / (rank + 1) as f64);
                components[*c]["tests"][*i]["q"] = json!(q);
            }
            for c in &components {
                stats_rows(&mut stats_csv, &session.name, &cmp.name, c);
            }
            // Whole scalp, all times after the baseline. Each test controls its own family-wise error.
            let diffs: Vec<Vec<Vec<f64>>> = by_group
                .iter()
                .map(|g| g.iter().map(|p| cut(&diff(p))).collect())
                .collect();
            let mut whole = Vec::new();
            let mut add = |name: String, kind: &str, r: ClusterResult| {
                whole.push(match r {
                    None => json!({"test":name,"kind":kind,"error":"Too few participants"}),
                    Some((_, found)) => json!({"test":name,"kind":kind,
                        "clusters":describe_clusters(&found,&co.labels,&co.times,after,post)}),
                });
            };
            for (g, d) in job.groups.iter().zip(&diffs) {
                add(format!("{} vs {} within {g}", cmp.b, cmp.a), "condition",
                    cluster_test(d, None, &near, post, job.permutations, job.seed));
            }
            // With several group pairs, cluster p values are multiplied by their number (Bonferroni).
            let several = |r: ClusterResult| {
                r.map(|(t, found)| {
                    let k = pairs.len() as f64;
                    (t, found.into_iter().map(|(m, p, c)| (m, (p * k).min(1.), c)).collect())
                })
            };
            let level: Vec<Vec<Vec<f64>>> = by_group
                .iter()
                .map(|g| {
                    g.iter()
                        .map(|p| {
                            cut(&p.waves[&cmp.a]
                                .iter()
                                .zip(&p.waves[&cmp.b])
                                .map(|(a, b)| 0.5 * (a + b))
                                .collect::<Vec<_>>())
                        })
                        .collect()
                })
                .collect();
            for &(a, b) in &pairs {
                for (rows, what, kind) in [
                    (&diffs, "difference wave (group × condition)", "interaction"),
                    (&level, "average of both conditions", "group"),
                ] {
                    let all: Vec<Vec<f64>> = rows[a].iter().chain(&rows[b]).cloned().collect();
                    add(format!("{} vs {}: {what}", job.groups[b], job.groups[a]), kind,
                        several(cluster_test(&all, Some(rows[a].len()), &near, post, job.permutations, job.seed)));
                }
            }
            comparisons.push(json!({"name":cmp.name,"a":cmp.a,"b":cmp.b,"components":components,
                "clusters":whole,"too_few_trials":left_out}));
        }
        let pos: Vec<Value> = positions(&co.labels).iter().map(|p| json!(p)).collect();
        sessions.push(json!({"name":session.name,"labels":co.labels,"positions":pos,
            "times_ms":co.times.iter().map(|t|t*1e3).collect::<Vec<_>>(),
            "comparisons":comparisons}));
    }
    if sessions.is_empty() {
        return Err("No included recordings belong to the chosen groups".into());
    }
    let levels = across_sessions(&sessions, &job.groups);
    for l in &levels {
        stats_rows(&mut stats_csv, "Across sessions", l["comparison"].as_str().unwrap_or(""), l);
    }
    let excluded: Vec<Value> = job
        .recordings
        .iter()
        .filter(|r| !r.include)
        .map(|r| json!({"subject":r.subject,"group":r.group,"session":r.session,"reason":r.reason}))
        .collect();
    let result = json!({"schema":"ccs-erp-group-results-v1","title":job.title,"groups":job.groups,
        "permutations":job.permutations,"min_trials":job.min_trials,"seed":job.seed,"cleaning":job.cleaning,
        "session_settings":job.sessions,"sessions":sessions,"across_sessions":levels,"excluded":excluded,
        "corrected":job.corrected,"not_corrected":missing});
    if !job.output.is_empty() {
        let out = Path::new(&job.output);
        fs::create_dir_all(out).map_err(|e| format!("Cannot create {}: {e}", out.display()))?;
        let mut people = String::from("session,group,participant,included,exclusion_reason,accepted_trials,total_trials,bad_electrodes,blinks,split_half_r,snr,quality_flags,recording\n");
        for r in &job.recordings {
            let Ok(a) = Average::read(Path::new(&r.file)) else {
                continue;
            };
            let h = &a.head;
            people.push_str(&format!(
                "{},{},{},{},{},{},{},{},{},{},{:.2},{},{}\n",
                csv(&r.session), csv(&r.group), csv(&r.subject),
                if r.include { "yes" } else { "no" }, csv(&r.reason),
                csv(&h.conditions.iter().zip(&h.accepted).map(|(c, n)| format!("{c}={n}")).collect::<Vec<_>>().join("; ")),
                csv(&h.conditions.iter().zip(&h.total).map(|(c, n)| format!("{c}={n}")).collect::<Vec<_>>().join("; ")),
                csv(&h.bad_channels.join(" ")), h.blinks, h.split_half.map(|r| format!("{r:.3}")).unwrap_or_default(), h.snr,
                csv(&r.flags.join("; ")), csv(&r.path_name(h))
            ));
        }
        for (name, body) in [
            ("Report.html", crate::erp_group_report::html(&result, job)),
            ("Statistics.csv", stats_csv),
            ("Measurements.csv", table),
            ("Participants.csv", people),
            ("Group waveforms.csv", waves_csv),
        ] {
            fs::write(out.join(name), body)
                .map_err(|e| format!("Cannot write {name} (is it open elsewhere?): {e}"))?;
        }
    }
    Ok(result)
}
impl CompareRow {
    fn path_name(&self, h: &AverageHeader) -> String {
        Path::new(&h.path)
            .file_name()
            .unwrap_or_default()
            .to_string_lossy()
            .to_string()
    }
}

/// Entry point used by main.rs. `None` when the job belongs to another module.
pub fn dispatch(job: &Value) -> Option<Result<Value, String>> {
    fn parse<T: serde::de::DeserializeOwned>(v: &Value) -> Result<T, String> {
        serde_json::from_value(v.clone()).map_err(text)
    }
    Some(match job["job_type"].as_str()? {
        "erp_group_scan" => parse::<ScanJob>(job).map(|j| scan(&j)),
        "erp_group_build" => parse::<BuildJob>(job).and_then(|j| build(&j)),
        "erp_group_protocol" => parse::<crate::erp_protocol::Job>(job).and_then(|j| crate::erp_protocol::run(&j)),
        "erp_group_trials" => parse::<TrialsJob>(job).and_then(|j| single_trials(&j)),
        "erp_group_compare" => parse::<CompareJob>(job).and_then(|j| compare(&j)),
        _ => return None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn marker_codes_ignore_brainvision_padding() {
        for s in ["S 84", "S84", "84", "Stimulus/S 84", "s  84"] {
            assert_eq!(code(s), "84");
        }
        assert_eq!(code("Standard"), "STANDARD");
        assert_eq!(code("S1std"), "S1STD");
    }

    #[test]
    fn key_presses_come_from_the_eprime_log_on_the_eeg_clock() {
        // A drifting clock, a lost marker, an unanswered trial. The tone marker follows the picture
        // more regularly than the picture's own marker, and the tone plays at another time.
        let mut log = String::from("*** Header Start ***\r\nSubject: 1\r\n*** Header End ***\r\n");
        let (mut events, mut truth, mut tones) = (Vec::new(), Vec::new(), Vec::new());
        for k in 0..60usize {
            let onset = 40_000. + 2700. * k as f64 + (k * k % 7) as f64 * 40.;
            let eeg = onset * 1.0001 - 31_234.;
            let (stim, tone) = (if k % 2 == 0 { 84 } else { 92 }, if k % 3 == 0 { 9 } else { 8 });
            let rt = if k == 9 { 0. } else { 300. + (k * 37 % 200) as f64 };
            let mut mark = |label: String, ms: f64| events.push(wb::Event { label, onset: ms / 1e3, duration: 0., index: 0 });
            if k != 20 {
                mark(format!("S {stim}"), eeg + (k * 11 % 25) as f64);
            }
            mark(format!("S {tone}"), eeg + 1171.);
            let play = 1500. + (k * 53 % 300) as f64;
            tones.push((eeg + 12. + play) / 1e3);
            let (right, wrong) = if k % 2 == 0 { ("1", "5") } else { ("5", "1") };
            let press = if k % 5 == 0 { wrong } else { right };
            log += &format!("\t*** LogFrame Start ***\r\n\tstimmarker: {stim}\r\n\ttonemarker: {tone}\r\n\tProbe.OnsetTime: {onset:.0}\r\n\tTone.OnsetTime: {:.0}\r\n\tProbe.RT: {rt:.0}\r\n\tProbe.RESP: {}\r\n\tProbe.CRESP: {right}\r\n\tProbe.ACC: {}\r\n\t*** LogFrame End ***\r\n",
                onset + play, if rt == 0. { "" } else { press }, if k % 5 == 0 { 0 } else { 1 });
            if rt > 0. {
                truth.push(((eeg + 12. + rt) / 1e3, press, k % 5 == 0));
            }
        }
        let found = eprime_responses(&log, &events);
        assert_eq!(found.len(), 2 * truth.len());
        for (pair, (at, press, wrong)) in found.chunks(2).zip(truth) {
            assert!((pair[0].onset - at).abs() < 0.004, "{} {at}", pair[0].onset);
            assert_eq!(pair[0].label, format!("PRESS {press}"));
            assert_eq!(pair[1].label, if wrong { "WRONG" } else { "CORRECT" });
        }
        let played = eprime_onsets(&log, "Tone", &events);
        let deviant: Vec<_> = played.iter().filter(|e| e.label == "Tone 9").collect();
        assert_eq!(deviant.len(), 20);
        for (e, k) in deviant.iter().zip((0..60).step_by(3)) {
            assert!((e.onset - tones[k]).abs() < 0.004);
        }
        assert_eq!(code("PRESS 5"), "PRESS 5");
        // Markers of another recording must not produce presses.
        let other: Vec<wb::Event> = (0..60).map(|k| wb::Event { label: "S 7".into(), onset: k as f64, duration: 0., index: 0 }).collect();
        assert!(eprime_responses(&log, &other).is_empty());
    }

    #[test]
    fn names_from_folders() {
        let p = "/x/CP_EEGTaskDataL2forAnalysis/Person_EMOANGEL02_01012022.vhdr";
        assert_eq!(guess_session(p), "L2");
        assert_eq!(guess_group(p), "CP");
        assert_eq!(guess_subject(p), "Person");
        assert_eq!(guess_subject("/x/CP_L1/Someone_EMOANGEL01b_02012022.vhdr"), "Someone");
        assert_eq!(guess_session("/study/sub-01_ses-02_task-x.edf"), "S2");
        assert_eq!(guess_session("/study/a.edf"), "All");
        assert_eq!(guess_group("/study/recordings/a.edf"), "");
        assert_eq!(guess_group("/group-x/NC_L1/a.edf"), "NC");
        assert_eq!(guess_group("/study/patients/EEG_data/a.edf"), "patients");
        assert_eq!(guess_group("/study/all/HC01_rest.edf"), "HC");
        assert_eq!(guess_group("/study/all/SUB01_rest.edf"), "");
    }

    #[test]
    fn filter_and_decimation_keep_erp_band_and_remove_offset_drift_and_line_noise() {
        let rate = 1000.;
        let n = 60_000;
        let tone = |f: f64, i: usize, r: f64| (2. * std::f64::consts::PI * f * i as f64 / r).sin();
        let x: Vec<f32> = (0..n)
            .map(|i| (20_000. + i as f64 * 0.001 + 5. * tone(8., i, rate) + 40. * tone(230., i, rate) + 20. * tone(50., i, rate)) as f32)
            .collect();
        let d = Decimator::new(rate, 250., 30.);
        assert_eq!(d.factor, 4);
        let mut y = d.apply(&x);
        assert_eq!(y.len(), n / 4);
        let mut sos = butterworth(true, 0.1, 250., 2);
        sos.extend(butterworth(false, 30., 250., 4));
        filtfilt(&sos, &mut y, 5000);
        let worst = (2500..12_500)
            .map(|i| (y[i] - 5. * tone(8., i, 250.)).abs())
            .fold(0., f64::max);
        assert!(worst < 0.35, "{worst}");
    }

    #[test]
    fn names_come_from_the_data_set_not_from_a_scheme() {
        let check = |paths: Vec<String>, want: &[(&str, &str, &str)]| {
            let (parts, roles) = infer_names(&paths);
            for (p, w) in parts.iter().zip(want) {
                let got = (named(p, &roles, "participant"), named(p, &roles, "session"), named(p, &roles, "group"));
                assert_eq!((got.0.as_str(), got.1.as_str(), got.2.as_str()), *w, "{p:?} {roles:?}");
            }
        };
        let grid = |f: &dyn Fn(usize, usize) -> String, n: usize, m: usize| -> Vec<String> {
            (1..=n).flat_map(|a| (1..=m).map(move |b| (a, b))).map(|(a, b)| f(a, b)).collect()
        };
        check(grid(&|a, b| format!("/n/SAMPLE{:03}SESSION{:02}_clean.edf", a + 12, b * 2 + 1), 5, 3),
            &[("SAMPLE013", "SESSION03", ""), ("SAMPLE013", "SESSION05", "")]);
        let task = ["ERN", "MMN", "P3"];
        check(grid(&|a, b| format!("/core/{0}/{a}_{0}_cleaned.edf", task[b - 1]), 12, 3),
            &[("1", "ERN", ""), ("1", "MMN", "")]);
        check(grid(&|a, _| format!("/core/MMN/{a}_MMN_cleaned.edf"), 12, 1), &[("1", "", "")]);
        check(grid(&|a, b| format!("/s/{}/Name{a}_v{b}_0{b}012024.edf", if a > 4 { "patients" } else { "healthy" }), 8, 2),
            &[("Name1", "v1", "healthy"), ("Name1", "v2", "healthy")]);
        check(grid(&|a, _| format!("/s/person{a}/rest.edf"), 5, 1), &[("person1", "", "")]);
        check(grid(&|a, _| format!("/x/Asha{a}_TASK01{}_28022022.vhdr", if a == 3 { "a" } else { "" }), 9, 1), &[("Asha1", "", "")]);
        assert_eq!(guess_group("/core/MMN/1_MMN.edf"), "");
        assert!(is_date("28022022") && is_date("20240225") && !is_date("100000001") && !is_date("99999999"));
    }

    #[test]
    fn one_version_per_recording() {
        let p: Vec<String> = ["1_ERN.edf", "1_ERN_cleaned.edf", "1_ERN_cleaned-epo.ccseeg", "2_ERN.edf"]
            .iter().map(|s| format!("/d/{s}")).collect();
        let mut s: Vec<usize> = superseded(&p).into_iter().collect();
        s.sort();
        assert_eq!(s, [0, 2]);
    }

    #[test]
    fn response_rules_follow_the_first_answer() {
        let ev: Vec<wb::Event> = [("11", 0.), ("201", 0.5), ("11", 2.), ("202", 2.4), ("201", 2.8), ("11", 4.), ("201", 4.1), ("11", 6.)]
            .iter()
            .map(|(l, t)| wb::Event { label: l.to_string(), onset: *t, duration: 0., index: 0 })
            .collect();
        let r = ResponseRule { next: vec!["201".into()], not_next: vec!["202".into()], previous: vec![], within_ms: [200., 1000.] };
        // correct, wrong first, too fast, no answer
        assert_eq!([0, 2, 5, 7].map(|i| r.keeps(&ev, i)), [true, false, false, false]);
        let r = ResponseRule { previous: vec!["11".into()], within_ms: [200., 1000.], ..Default::default() };
        assert_eq!([1, 6].map(|i| r.keeps(&ev, i)), [true, false]);
    }

    #[test]
    fn mirror_pairs() {
        let l = ["PO7", "PO8", "Cz", "C3", "FT10"].map(String::from);
        assert_eq!(mirrored(&l), [1, 0, 2, 3, 4]);
    }

    #[test]
    fn practice_block_is_found_only_at_the_start() {
        let ev = |t: f64| wb::Event { label: "1".into(), onset: t, duration: 0., index: 0 };
        let mut e: Vec<_> = (0..5).map(|i| ev(i as f64)).collect();
        e.extend((0..50).map(|i| ev(30. + i as f64)));
        e.extend((0..50).map(|i| ev(200. + i as f64)));
        assert_eq!(practice_end(&e, 10.), 5);
        assert_eq!(practice_end(&e, 0.), 0);
        assert_eq!(practice_end(&e, 40.), 0);
    }

    #[test]
    fn welch_and_paired_match_scipy() {
        // scipy.stats.ttest_ind(b, a, equal_var=False), ttest_1samp(a, 0)
        let a = [1.2, 0.4, 2.2, 1.9, 0.7, 1.1];
        let b = [2.4, 3.1, 1.8, 2.9, 3.5];
        let w = welch(&a, &b).unwrap();
        assert!((w["t"].as_f64().unwrap() - REF_WELCH.0).abs() < 1e-6, "{w}");
        assert!((w["p"].as_f64().unwrap() - REF_WELCH.1).abs() < 1e-6, "{w}");
        let p = paired(&a).unwrap();
        assert!((p["t"].as_f64().unwrap() - REF_PAIRED.0).abs() < 1e-6, "{p}");
        assert!((p["p"].as_f64().unwrap() - REF_PAIRED.1).abs() < 1e-6, "{p}");
        // statsmodels anova_oneway(use_var="unequal"); with two groups F equals t squared.
        let f = welch_anova(&[a.to_vec(), b.to_vec(), vec![0.2, 1.4, -0.5, 0.9]]).unwrap();
        assert!((f["f"].as_f64().unwrap() - REF_ANOVA.0).abs() < 1e-6, "{f}");
        assert!((f["p"].as_f64().unwrap() - REF_ANOVA.1).abs() < 1e-6, "{f}");
        let f = welch_anova(&[a.to_vec(), b.to_vec()]).unwrap();
        assert!((f["f"].as_f64().unwrap() - REF_WELCH.0.powi(2)).abs() < 1e-6);
        assert!((f["p"].as_f64().unwrap() - REF_WELCH.1).abs() < 1e-6);
    }
    const REF_WELCH: (f64, f64) = (3.65963410433325, 0.005458845571200581);
    const REF_ANOVA: (f64, f64) = (10.699170349584556, 0.007310785729109023);
    const REF_PAIRED: (f64, f64) = (4.4426165831931925, 0.006748438223748891);

    fn noise(rows: usize, cells: usize, seed: u64) -> Vec<Vec<f64>> {
        let mut r = StdRng::seed_from_u64(seed);
        (0..rows)
            .map(|_| (0..cells).map(|_| (0..12).map(|_| r.gen::<f64>()).sum::<f64>() - 6.).collect())
            .collect()
    }

    #[test]
    fn cluster_test_finds_an_effect_and_controls_false_positives() {
        let near = vec![vec![1], vec![0, 2], vec![1]];
        let mut x = noise(24, 3 * 40, 1);
        for r in &mut x[12..] {
            for c in 0..2 {
                for t in 10..20 {
                    r[c * 40 + t] += 2.;
                }
            }
        }
        let (_, c) = cluster_test(&x, Some(12), &near, 40, 500, 1).unwrap();
        assert!(c[0].1 < 0.01 && c[0].0 > 0.);
        assert!(c[0].2.iter().any(|i| i % 40 == 15));
        let hits = (0..200)
            .filter(|s| {
                let x = noise(20, 3 * 20, 100 + s);
                let (_, c) = cluster_test(&x, Some(9), &near, 20, 199, *s).unwrap();
                c.first().is_some_and(|c| c.1 <= 0.05)
            })
            .count();
        assert!((2..=20).contains(&hits), "{hits} of 200 null data sets");
    }

    #[test]
    fn averages_file_round_trips() {
        let head = AverageHeader {
            path: "µ.vhdr".into(), subject: "s".into(), group: "g".into(), session: "L1".into(),
            rate: 250., start_sample: -1, points: 3, labels: vec!["Cz".into()],
            conditions: vec!["A".into(), "B".into()], accepted: vec![4, 5], total: vec![5, 5],
            bad_channels: vec![], blinks: 0, split_half: Some(0.9), snr: 3., rms_uv: 1.,
            practice_events_ignored: 0, warnings: vec![], key: "k".into(), corrected: true,
        };
        let a = Average { head, mean: vec![1., 2., 3., 4., 5., 6.], sem: vec![0.5; 6], corrected: Some((vec![7.; 6], vec![0.25; 6])) };
        let f = std::env::temp_dir().join(format!("ccs-{}.erpavg", std::process::id()));
        a.write(&f).unwrap();
        let bytes = fs::read(&f).unwrap();
        assert_eq!((bytes.len() - 48) % 4, 0);
        let b = Average::read(&f).unwrap();
        assert_eq!(b.times(), vec![-0.004, 0., 0.004]);
        assert_eq!((b.mean, b.sem, b.corrected), (a.mean, a.sem, a.corrected));
        fs::remove_file(f).unwrap();
    }

    /// One or several groups, one or several levels: the same call must handle all of them.
    #[test]
    fn every_study_layout_gives_the_tests_it_should() {
        let dir = std::env::temp_dir().join(format!("ccs-layout-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let mut rng = StdRng::seed_from_u64(5);
        for (ng, ns) in [(1, 1), (1, 3), (2, 1), (3, 1), (3, 2)] {
            let groups: Vec<String> = (0..ng).map(|g| format!("G{g}")).collect();
            let mut rows = Vec::new();
            for g in 0..ng {
                for s in 0..ns {
                    for p in 0..8 {
                        // Condition B exceeds A by 1 µV, plus 2 per group step and 1 per level step.
                        let effect = 1. + 2. * g as f64 + s as f64;
                        let mut mean = Vec::new();
                        for k in 0..2 {
                            for _ in 0..4 {
                                let person = (rng.gen::<f64>() - 0.5) * 0.4;
                                mean.extend((0..20).map(|_| (person + k as f64 * effect) as f32));
                            }
                        }
                        let labels = ["Cz", "Pz", "P3", "P4"].map(String::from).to_vec();
                        let head = AverageHeader {
                            path: "x.edf".into(), subject: format!("g{g}p{p}"), group: groups[g].clone(),
                            session: format!("L{s}"), rate: 100., start_sample: -5, points: 20, labels,
                            conditions: vec!["A".into(), "B".into()], accepted: vec![20, 20], total: vec![20, 20],
                            bad_channels: vec![], blinks: 0, split_half: Some(0.9), snr: 3., rms_uv: 1.,
                            practice_events_ignored: 0, warnings: vec![], key: String::new(), corrected: false,
                        };
                        let file = dir.join(format!("{ng}{ns}{g}{s}{p}.erpavg"));
                        Average { head, sem: vec![0.; mean.len()], mean, corrected: None }.write(&file).unwrap();
                        rows.push(json!({"file":file,"subject":format!("g{g}p{p}"),"group":groups[g],"session":format!("L{s}")}));
                    }
                }
            }
            let sessions: Vec<Value> = (0..ns).map(|s| json!({"name":format!("L{s}"),"epoch":[-0.05,0.14],
                "baseline":[-0.05,0.0],"conditions":[{"name":"A","codes":["1"]},{"name":"B","codes":["2"]}],
                "comparisons":[{"name":"C","a":"A","b":"B","components":[{"name":"W","window":[0.0,0.1],"polarity":1.0,"roi":["Pz"]}]}]})).collect();
            let out = dir.join("out");
            let r = compare(&serde_json::from_value(json!({"recordings":rows,"sessions":sessions,
                "groups":groups,"permutations":50,"output":out})).unwrap()).unwrap();
            let c = &r["sessions"][0]["comparisons"][0];
            let tests = c["components"][0]["tests"].as_array().unwrap();
            let pairs = ng * (ng - 1) / 2;
            assert_eq!(tests.len(), ng + 2 * pairs + if ng > 2 { 2 } else { 0 }, "{ng}x{ns}");
            assert_eq!(c["clusters"].as_array().unwrap().len(), ng + 2 * pairs);
            assert!(tests.iter().all(|t| t["error"].is_null() && t["q"].is_number()));
            if ng == 3 {
                let get = |n: &str| tests.iter().find(|t| t["test"].as_str().unwrap().starts_with(n)).unwrap();
                assert!((get("G2 vs G0")["estimate"].as_f64().unwrap() - 4.).abs() < 0.3);
                assert!(get("All groups")["p"].as_f64().unwrap() < 1e-6);
            }
            let levels = r["across_sessions"].as_array().unwrap();
            assert_eq!(levels.len(), usize::from(ns > 1), "{ng}x{ns}");
            if ns > 1 {
                let t = levels[0]["tests"].as_array().unwrap();
                assert_eq!(t.len(), ns * (ns - 1) / 2 * 2 * (ng + pairs));
                assert!((t[0]["estimate"].as_f64().unwrap() - 1.).abs() < 0.3, "{}", t[0]);
            }
            let html = fs::read_to_string(out.join("Report.html")).unwrap();
            assert!(!html.contains("NaN"), "{ng}x{ns}");
            assert_eq!(html.contains("Across sessions"), ns > 1);
        }
        fs::remove_dir_all(dir).unwrap();
    }

    /// Whole path on a synthetic BrainVision study: known effects must come back.
    #[test]
    fn synthetic_study_recovers_known_group_and_condition_effects() {
        let dir = std::env::temp_dir().join(format!("ccs-group-{}", std::process::id()));
        let labels = ["Fp1", "Fp2", "Fz", "Cz", "Pz", "P3", "P4", "O1", "O2", "C3", "C4", "F3"];
        let mut rng = StdRng::seed_from_u64(9);
        for (g, gain) in [("NC", 6.), ("CP", 2.)] {
            let d = dir.join(format!("{g}_DataL1x"));
            fs::create_dir_all(&d).unwrap();
            for s in 0..6 {
                let n = 90_000usize;
                let mut data = vec![0f32; n * labels.len()];
                let mut drift = 0f64;
                for t in 0..n {
                    drift += (rng.gen::<f64>() - 0.5) * 0.2;
                    for c in 0..labels.len() {
                        data[t * labels.len() + c] =
                            (300. * c as f64 + drift + (rng.gen::<f64>() - 0.5) * 6.) as f32;
                    }
                }
                let mut mk = String::from("Mk1=New Segment,,1,1,0\n");
                for k in 0..80 {
                    let at = 2000 + k * 1050;
                    let target = k % 2 == 1;
                    mk += &format!("Mk{}=Stimulus,S{:3},{},1,0\n", k + 2, 1 + k % 2, at + 1);
                    let amp = 2. + if target { gain } else { 0. } + s as f64 * 0.1;
                    for t in 0..200 {
                        let w = (std::f64::consts::PI * t as f64 / 200.).sin().powi(2) * amp;
                        for c in [4, 5, 6] {
                            data[(at + 300 + t) * labels.len() + c] += w as f32;
                        }
                    }
                }
                let stem = format!("{g}subj{s}_x");
                let ch: String = labels.iter().enumerate()
                    .map(|(i, l)| format!("Ch{}={l},,1,µV\n", i + 1)).collect();
                fs::write(d.join(format!("{stem}.vhdr")), format!("BrainVision\n[Common Infos]\nDataFile=old.eeg\nMarkerFile={stem}.vmrk\nDataOrientation=MULTIPLEXED\nNumberOfChannels={}\nSamplingInterval=1000\n[Binary Infos]\nBinaryFormat=IEEE_FLOAT_32\n[Channel Infos]\n{ch}[Comment]\nCh1=junk\n", labels.len())).unwrap();
                fs::write(d.join(format!("{stem}.vmrk")), mk).unwrap();
                fs::write(d.join(format!("{stem}.eeg")), data.iter().flat_map(|v| v.to_le_bytes()).collect::<Vec<_>>()).unwrap();
            }
        }
        let s = scan(&serde_json::from_value(json!({"folders":[dir.to_string_lossy()]})).unwrap());
        assert_eq!(s["files"].as_array().unwrap().len(), 12);
        assert_eq!(s["files"][0]["markers"]["1"], 40);
        assert!(s["files"][0]["issue"].is_null(), "{}", s["files"][0]);
        let sessions = json!([{"name":"L1","epoch":[-0.2,0.8],"baseline":[-0.2,0.0],
            "conditions":[{"name":"Standard","codes":["1"]},{"name":"Target","codes":["2"]}],
            "comparisons":[{"name":"P3","a":"Standard","b":"Target","components":[
                {"name":"P3","window":[0.3,0.5],"polarity":1.0,"roi":["Pz","P3","P4"]}]}]}]);
        let cleaning = json!({"reference":"none"});
        let job: BuildJob = serde_json::from_value(json!({"inputs":s["files"],"sessions":sessions,
            "cleaning":cleaning,"cache":dir.join("cache")})).unwrap();
        let built = build(&job).unwrap();
        let mut rec = built["recordings"].clone();
        for r in rec.as_array_mut().unwrap() {
            assert!(r["error"].is_null(), "{r}");
            assert_eq!(r["accepted"], json!([40, 40]));
        }
        assert!(build(&job).unwrap()["recordings"].as_array().unwrap().iter().all(|r| r["reused"] == true));
        // Single trials average back to the saved average, and a rejected trial is still there.
        let one = |reject: f64| -> (Value, Vec<i16>) {
            let r = single_trials(&serde_json::from_value(json!({"input":s["files"][0],"session":sessions[0],
                "cleaning":{"reference":"none","reject_uv":reject},"cache":dir.join("cache")})).unwrap()).unwrap();
            let b = fs::read(r["file"].as_str().unwrap()).unwrap();
            let h = u32::from_le_bytes(b[8..12].try_into().unwrap()) as usize;
            (serde_json::from_slice(&b[12..12 + h]).unwrap(),
                b[12 + h..].chunks_exact(2).map(|c| i16::from_le_bytes([c[0], c[1]])).collect())
        };
        let (head, data) = one(100.);
        let rows = head["trials"].as_array().unwrap();
        let (nc, np) = (head["labels"].as_array().unwrap().len(), head["points"].as_u64().unwrap() as usize);
        assert_eq!((rows.len(), data.len()), (80, 80 * nc * np));
        assert_eq!(rows.iter().filter(|r| r["half"] == 0).count(), 40);
        let a = Average::read(Path::new(rec[0]["file"].as_str().unwrap())).unwrap();
        for i in 0..nc * np {
            let m = (0..80).filter(|&t| rows[t]["conditions"] == json!([1]))
                .map(|t| data[t * nc * np + i] as f64 / 10.).sum::<f64>() / 40.;
            assert!((m - a.mean[nc * np + i] as f64).abs() < 0.06);
        }
        let (strict, _) = one(6.);
        let rows = strict["trials"].as_array().unwrap();
        let kept = rows.iter().filter(|r| r["kept"] == true).count();
        assert!(rows.len() == 80 && kept < 80);
        assert!(rows.iter().all(|r| (r["kept"] == true) == (r["peak_uv"].as_f64().unwrap() < 6.05)));

        rec[0]["include"] = json!(false);
        rec[0]["reason"] = json!("test");
        let out = dir.join("out");
        let r = compare(&serde_json::from_value(json!({"recordings":rec,"sessions":sessions,
            "groups":["NC","CP"],"permutations":300,"output":out})).unwrap()).unwrap();
        let c = &r["sessions"][0]["comparisons"][0];
        assert_eq!(c["components"][0]["groups"][0]["n"], 6);
        assert_eq!(c["components"][0]["groups"][1]["n"], 5);
        // Scalp statistics: the effect sits at Pz, P3, P4 and nowhere else.
        let scalp = c["components"][0]["scalp"].as_array().unwrap();
        assert_eq!(scalp.iter().map(|m| m["name"].as_str().unwrap()).collect::<Vec<_>>(), ["NC", "CP", "CP minus NC"]);
        for m in scalp {
            for (i, l) in r["sessions"][0]["labels"].as_array().unwrap().iter().enumerate() {
                let sure = m["q"][i].as_f64().unwrap() < 0.01;
                assert_eq!(sure, ["Pz", "P3", "P4"].contains(&l.as_str().unwrap()), "{} {l}", m["name"]);
            }
        }
        let t = c["components"][0]["tests"].as_array().unwrap();
        // sin² has mean 0.5 over the window: 6→3 µV in NC, 2→1 µV in CP.
        assert!((t[0]["estimate"].as_f64().unwrap() - 3.).abs() < 0.3, "{}", t[0]);
        assert!((t[1]["estimate"].as_f64().unwrap() - 1.).abs() < 0.3, "{}", t[1]);
        assert!((t[2]["estimate"].as_f64().unwrap() + 2.).abs() < 0.4, "{}", t[2]);
        assert!(t[2]["p"].as_f64().unwrap() < 1e-4);
        let k = &c["clusters"][2]["clusters"][0];
        assert!(k["p"].as_f64().unwrap() < 0.02 && k["direction"] == "negative", "{k}");
        for f in ["Report.html", "Statistics.csv", "Measurements.csv", "Participants.csv", "Group waveforms.csv"] {
            assert!(out.join(f).is_file(), "{f}");
        }
        fs::remove_dir_all(dir).unwrap();
    }
}

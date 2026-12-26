//! Reads how an experiment was built from its E-Prime logs: which log belongs to which recording,
//! what each marker code stands for, and when stimuli appear relative to their markers.
//!
//! The result is a proposal. Logs do not say when the marker was sent, so the timing is worked out
//! from what the markers and the logged onsets have in common, and marked as unsure otherwise.
use crate::erp_group::{code, eprime_frames, eprime_log, eprime_text, logged, marker_columns, median, responses_of, Frame, Input};
use crate::erp_workbench::{self as wb, Event};
use rayon::prelude::*;
use serde::Deserialize;
use serde_json::{json, Value};
use std::{
    collections::{BTreeMap, BTreeSet, HashMap},
    fs,
    path::{Path, PathBuf},
    sync::atomic::{AtomicUsize, Ordering},
};

#[derive(Deserialize)]
pub struct Job {
    pub inputs: Vec<Input>,
    /// Folders with E-Prime logs. Empty: logs beside the recordings.
    #[serde(default)]
    pub logs: Vec<String>,
}

struct Log {
    path: PathBuf,
    text: String,
    head: BTreeMap<String, String>,
    /// First time of each trial that is not left over from an earlier one, and its marker codes.
    trials: Vec<(f64, Vec<String>)>,
    codes: BTreeSet<String>,
}

pub(crate) fn head(text: &str) -> BTreeMap<String, String> {
    text.lines()
        .skip_while(|l| !l.contains("Header Start"))
        .skip(1)
        .take_while(|l| !l.contains("Header End"))
        .filter_map(|l| l.split_once(':'))
        .map(|(k, v)| (k.trim().to_string(), v.trim().to_string()))
        .collect()
}

/// Onsets of one display per frame. A value that repeats was left over from an earlier trial.
fn onsets(frames: &[Frame], object: &str) -> Vec<Option<f64>> {
    let key = format!("{object}.OnsetTime");
    let mut seen: HashMap<&str, usize> = HashMap::new();
    for v in frames.iter().filter_map(|f| f.get(key.as_str())) {
        *seen.entry(v).or_insert(0) += 1;
    }
    frames
        .iter()
        .map(|f| f.get(key.as_str()).filter(|v| seen[*v] == 1).map(|_| logged(f, &key)).filter(|t| *t > 0.))
        .collect()
}
fn objects(frames: &[Frame]) -> Vec<String> {
    let names: BTreeSet<&str> =
        frames.iter().flat_map(|f| f.keys()).filter_map(|k| k.strip_suffix(".OnsetTime")).collect();
    names
        .into_iter()
        .filter(|o| {
            let n = onsets(frames, o).iter().flatten().count();
            n >= 10 && n * 10 >= frames.len()
        })
        .map(String::from)
        .collect()
}

fn read_log(path: &Path) -> Option<Log> {
    parse_log(path, eprime_text(path)?)
}
fn parse_log(path: &Path, text: String) -> Option<Log> {
    let frames = eprime_frames(&text);
    let columns = marker_columns(&frames);
    if columns.is_empty() {
        return None;
    }
    let times: Vec<Vec<Option<f64>>> = objects(&frames).iter().map(|o| onsets(&frames, o)).collect();
    // The display that most trials have.
    let main = times.iter().max_by_key(|t| t.iter().flatten().count())?;
    let trials: Vec<(f64, Vec<String>)> = frames
        .iter()
        .zip(main)
        .filter_map(|(f, t)| {
            let codes: BTreeSet<String> =
                columns.iter().filter_map(|c| f.get(c)).filter(|v| v.parse::<i64>().is_ok()).map(|v| code(v)).collect();
            Some(((*t)?, codes.into_iter().collect::<Vec<_>>())).filter(|v| !v.1.is_empty())
        })
        .collect();
    let codes = trials.iter().flat_map(|t| t.1.iter().cloned()).collect();
    let head = head(&text);
    (trials.len() >= 10).then_some(Log { path: path.into(), head, trials, codes, text })
}

fn logs_in(folder: &Path, depth: usize, out: &mut Vec<PathBuf>) {
    for e in fs::read_dir(folder).into_iter().flatten().flatten() {
        let (p, name) = (e.path(), e.file_name().to_string_lossy().to_lowercase());
        if name.starts_with('.') || name.starts_with('~') {
            continue;
        }
        if p.is_dir() {
            if depth < 5 {
                logs_in(&p, depth + 1, out);
            }
        } else if name.ends_with(".txt") {
            out.push(p);
        }
    }
}

type Times = BTreeMap<String, Vec<f64>>;
fn by_code(events: &[Event]) -> Times {
    let mut out = Times::new();
    for e in events {
        out.entry(code(&e.label)).or_default().push(e.onset * 1e3);
    }
    out
}

/// Trials of the log that are found in the recording at one common time shift, and that shift.
fn agreement(log: &Log, times: &Times) -> (usize, usize, f64) {
    let pairs: Vec<(f64, Vec<&Vec<f64>>)> = log
        .trials
        .iter()
        .map(|(t, codes)| {
            // Rare codes say most about the order of trials: the two rarest of each trial.
            let mut at: Vec<&Vec<f64>> = codes.iter().filter_map(|c| times.get(c)).collect();
            at.sort_by_key(|v| v.len());
            at.truncate(2);
            (*t, at)
        })
        .filter(|p| !p.1.is_empty())
        .collect();
    if pairs.len() < 10 {
        return (0, log.trials.len(), 0.);
    }
    let step = |x: f64, t: f64| ((x - t) / 100.).round() as i64;
    let low = pairs.iter().flat_map(|(t, c)| c.iter().map(|at| step(at[0], *t))).min().unwrap() - 1;
    let high = pairs.iter().flat_map(|(t, c)| c.iter().map(|at| step(at[at.len() - 1], *t))).max().unwrap() + 1;
    if high - low > 2_000_000 {
        return (0, log.trials.len(), 0.);
    }
    let mut bins = vec![0f32; (high - low + 1) as usize];
    for (t, codes) in &pairs {
        for at in codes {
            for x in *at {
                bins[(step(*x, *t) - low) as usize] += 1. / at.len() as f32;
            }
        }
    }
    let near = |b: usize| bins[b - 1] + bins[b] + bins[b + 1];
    let top = (1..bins.len() - 1).max_by(|a, b| near(*a).total_cmp(&near(*b)).then(b.cmp(a))).unwrap();
    let top = (top as i64 + low) as f64 * 100.;
    let found = pairs.iter().filter(|(t, codes)| codes.iter().any(|at| at.iter().any(|x| (x - t - top).abs() <= 200.))).count();
    (found, log.trials.len(), top)
}

/// Best log for a recording. Order and spacing of the trials decide, not the file names.
fn best<'a>(logs: &'a [Log], times: &Times) -> Option<(&'a Log, usize, f64, bool)> {
    let have: BTreeSet<&str> = times.keys().map(String::as_str).collect();
    let mut found: Vec<(&Log, usize, f64)> = logs
        .iter()
        .filter(|l| {
            // Cheap test first: the log's own codes must occur here.
            l.codes.iter().filter(|c| have.contains(c.as_str())).count() * 10 >= l.codes.len() * 6
        })
        .map(|l| {
            let (n, of, shift) = agreement(l, times);
            (l, n, of, shift)
        })
        .filter(|(_, n, of, _)| *n >= 10 && n * 10 >= of * 6)
        .map(|(l, n, _, shift)| (l, n, shift))
        .collect();
    found.sort_by_key(|f| std::cmp::Reverse(f.1));
    let first = found.first()?;
    // A task with one fixed order of trials fits everybody's log equally well.
    let alone = found.get(1).is_none_or(|s| s.1 * 10 < first.1 * 8);
    Some((first.0, first.1, first.2, alone))
}

/// Logged end of the practice trials and start of the real ones, over all displays.
fn practice_and_first(frames: &[Frame], objects: &[String]) -> Option<(f64, f64)> {
    let (mut last, mut first) = (f64::NAN, f64::NAN);
    for o in objects {
        for (f, t) in frames.iter().zip(onsets(frames, o)).filter_map(|(f, t)| Some((f, t?))) {
            if is_practice(f) { last = last.max(t) } else { first = first.min(t) }
        }
    }
    (last.is_finite() && first > last).then_some((last, first))
}

/// Moment in the recording, in seconds, at which the practice trials of its log are over: 0 when
/// there were none. None when the log does not belong to the recording.
pub(crate) fn practice_until(text: &str, events: &[Event]) -> Option<f64> {
    let log = parse_log(Path::new(""), text.to_string())?;
    let (found, of, shift) = agreement(&log, &by_code(events));
    if found < 10 || found * 10 < of * 6 {
        return None;
    }
    let frames = eprime_frames(text);
    Some(practice_and_first(&frames, &objects(&frames)).map_or(0., |(a, b)| ((0.5 * (a + b) + shift) / 1e3).max(0.)))
}

// ───────────────────────────── timing ─────────────────────────────

/// Lag of a marker behind a display, in milliseconds, with its scatter.
#[derive(Clone, Copy)]
struct Lag {
    middle: f64,
    scatter: f64,
    drift: f64,
}

/// `at`: logged time of the display and possible marker times of the same trial.
fn lag(at: &[(f64, &Vec<f64>)], shift: f64, drift: Option<f64>) -> Option<Lag> {
    let mut bins: BTreeMap<i64, usize> = BTreeMap::new();
    for (t, times) in at {
        for d in times.iter().map(|x| x - t).filter(|d| (d - shift).abs() < 4000.) {
            *bins.entry((d / 50.).round() as i64).or_insert(0) += 1;
        }
    }
    let near = |b: i64| (-2..=2).map(|d| bins.get(&(b + d)).copied().unwrap_or(0)).sum::<usize>();
    let top = bins.keys().copied().max_by_key(|b| (near(*b), -b))? as f64 * 50.;
    let first = at.iter().map(|a| a.0).fold(f64::INFINITY, f64::min);
    let mut d: Vec<(f64, f64)> = at
        .iter()
        .filter_map(|(t, times)| {
            let x = times.iter().map(|x| x - t).min_by(|a, b| (a - top).abs().total_cmp(&(b - top).abs()))?;
            ((x - top).abs() < 300.).then_some((t - first, x))
        })
        .collect();
    if d.len() < 10 || d.len() * 10 < at.len() * 7 {
        return None;
    }
    // Drift between the clocks: median slope between the two halves of the recording.
    let drift = drift.unwrap_or_else(|| {
        d.sort_by(|a, b| a.0.total_cmp(&b.0));
        let mut s: Vec<f64> = (0..d.len() / 2)
            .map(|i| (d[i], d[i + d.len() / 2]))
            .filter(|(a, b)| b.0 > a.0)
            .map(|(a, b)| (b.1 - a.1) / (b.0 - a.0))
            .collect();
        if s.is_empty() { 0. } else { median(&mut s) }
    });
    let mut flat: Vec<f64> = d.iter().map(|(t, x)| x - drift * t).collect();
    let middle = median(&mut flat);
    let mut off: Vec<f64> = flat.iter().map(|x| (x - middle).abs()).collect();
    Some(Lag { middle, scatter: median(&mut off), drift })
}

/// Marker column → display → lag, for one recording. `KEY` holds presses recorded in the EEG
/// against presses in the log, which show the shift between the clocks directly.
type Lags = BTreeMap<String, BTreeMap<String, Lag>>;
const KEY: &str = "key press";

fn lags(frames: &[Frame], columns: &[String], objects: &[String], times: &Times, shift: f64) -> Lags {
    let starts: Vec<Vec<Option<f64>>> = objects.iter().map(|o| onsets(frames, o)).collect();
    let all = |drift: Option<f64>| -> Lags {
        let mut out = Lags::new();
        for c in columns {
            for (o, start) in objects.iter().zip(&starts) {
                let at: Vec<(f64, &Vec<f64>)> = frames
                    .iter()
                    .zip(start)
                    .filter_map(|(f, t)| Some(((*t)?, times.get(&code(f.get(c.as_str())?))?)))
                    .collect();
                if at.len() >= 10 {
                    if let Some(l) = lag(&at, shift, drift) {
                        out.entry(c.clone()).or_default().insert(o.clone(), l);
                    }
                }
            }
        }
        for (o, start) in objects.iter().zip(&starts) {
            let (resp, rt) = (format!("{o}.RESP"), format!("{o}.RT"));
            let at: Vec<(f64, &Vec<f64>)> = frames
                .iter()
                .zip(start)
                .filter_map(|(f, t)| {
                    let key = f.get(resp.as_str()).filter(|v| !v.is_empty())?;
                    let r = logged(f, &rt);
                    Some(((*t)? + r, times.get(&code(key)).or_else(|| times.get(&format!("KEY {key}")))?)).filter(|_| r > 0.)
                })
                .collect();
            if at.len() >= 10 {
                if let Some(l) = lag(&at, shift, drift).filter(|l| l.scatter < 15.) {
                    out.entry(KEY.into()).or_default().insert(o.clone(), l);
                }
            }
        }
        out
    };
    let first = all(None);
    let drift = first
        .values()
        .flat_map(|m| m.values())
        .min_by(|a, b| a.scatter.total_cmp(&b.scatter))
        .map(|l| l.drift);
    drift.map_or(first, |d| all(Some(d)))
}

/// Marker and display that go together most exactly in every recording: the common ruler.
fn ruler(all: &[Lags]) -> Option<(String, String)> {
    let mut score: BTreeMap<(String, String), Vec<f64>> = BTreeMap::new();
    for l in all {
        for (c, m) in l.iter().filter(|(c, _)| *c != KEY) {
            for (o, v) in m {
                score.entry((c.clone(), o.clone())).or_default().push(v.scatter);
            }
        }
    }
    let most = score.values().map(Vec::len).max()?;
    score
        .into_iter()
        .filter(|(_, v)| v.len() == most)
        .min_by(|(_, a), (_, b)| {
            (a.iter().sum::<f64>() / a.len() as f64).total_cmp(&(b.iter().sum::<f64>() / b.len() as f64))
        })
        .map(|(k, _)| k)
}

struct Shared {
    lag: f64,
    scatter: f64,
    /// Difference between recordings.
    spread: f64,
}

/// Lags on the ruler, over recordings.
fn shared(all: &[Lags], ruler: &(String, String)) -> BTreeMap<String, BTreeMap<String, Shared>> {
    let mut v: BTreeMap<(String, String), (Vec<f64>, Vec<f64>)> = BTreeMap::new();
    for l in all {
        let Some(zero) = l.get(&ruler.0).and_then(|m| m.get(&ruler.1)).map(|l| l.middle) else {
            continue;
        };
        for (c, m) in l {
            for (o, x) in m {
                let e = v.entry((c.clone(), o.clone())).or_default();
                e.0.push(x.middle - zero);
                e.1.push(x.scatter);
            }
        }
    }
    let mut out: BTreeMap<String, BTreeMap<String, Shared>> = BTreeMap::new();
    for ((c, o), (mut l, mut s)) in v {
        let lag = median(&mut l);
        let spread = l.iter().map(|x| (x - lag).abs()).fold(0., f64::max);
        out.entry(c).or_default().insert(o, Shared { lag, scatter: median(&mut s), spread });
    }
    out
}

/// Where the log clock stands on the ruler: a marker sent at the start of its display has this lag.
/// Returns candidates, best first, and whether the first is well founded.
fn clock(t: &BTreeMap<String, BTreeMap<String, Shared>>) -> (Vec<(f64, String)>, bool) {
    let exact: Vec<(&String, &String, f64)> = t
        .iter()
        .filter(|(c, _)| *c != KEY)
        .flat_map(|(c, m)| m.iter().filter(|(_, l)| l.scatter <= 2.).map(move |(o, l)| (c, o, l.lag)))
        .collect();
    let name = |c: &str, o: &str| format!("{c} is sent when {o} starts");
    // Two different markers that start together with two different displays, to within 4 ms, are
    // hardly a coincidence.
    let mut agree: Vec<(f64, f64, String)> = Vec::new();
    for (i, a) in exact.iter().enumerate() {
        for b in &exact[i + 1..] {
            if a.0 != b.0 && a.1 != b.1 && (a.2 - b.2).abs() <= 4. {
                agree.push(((a.2 - b.2).abs(), 0.5 * (a.2 + b.2), format!("{}, and {}", name(a.0, a.1), name(b.0, b.1))));
            }
        }
    }
    agree.sort_by(|a, b| a.0.total_cmp(&b.0));
    let mut out: Vec<(f64, String)> = Vec::new();
    let add = |at: f64, why: String, out: &mut Vec<(f64, String)>| {
        if !out.iter().any(|(x, _)| (x - at).abs() <= 6.) {
            out.push((at, why));
        }
    };
    for a in &agree {
        add(a.1, a.2.clone(), &mut out);
    }
    // Presses reach the EEG and the log at nearly the same moment.
    let press = t.get(KEY).and_then(|m| m.values().min_by(|a, b| a.scatter.total_cmp(&b.scatter))).map(|l| l.lag);
    if let Some(p) = press {
        out.sort_by(|a, b| (a.0 - p).abs().total_cmp(&(b.0 - p).abs()));
        if out.first().is_none_or(|f| (f.0 - p).abs() > 40.) {
            out.insert(0, (p, "the key presses are in the EEG and in the log".into()));
        }
        return (out, true);
    }
    let sure = out.len() == 1;
    // Markers are sent when a display starts or while it is being prepared, hardly later: the
    // earliest clock with which no marker comes after all its displays.
    let mut single: Vec<_> = exact.iter().collect();
    single.sort_by(|a, b| a.2.total_cmp(&b.2));
    let columns: Vec<f64> = t
        .iter()
        .filter(|(c, _)| *c != KEY)
        .filter_map(|(_, m)| {
            let least = m.values().map(|l| l.scatter).fold(f64::INFINITY, f64::min);
            m.values().filter(|l| l.scatter <= least + 3.).map(|l| l.lag).min_by(f64::total_cmp)
        })
        .collect();
    let fits = |at: f64| columns.iter().all(|l| at >= l - 20.);
    for s in single.iter().filter(|s| fits(s.2)).chain(single.iter().filter(|s| !fits(s.2))) {
        add(s.2, name(s.0, s.1), &mut out);
    }
    (out, sure)
}

// ───────────────────────────── names ─────────────────────────────

/// CamelCase, digits and separators: "LeftFacePresentRare" → Left, Face, Present, Rare.
fn words(label: &str) -> Vec<String> {
    let mut out: Vec<String> = vec![String::new()];
    let c: Vec<char> = label.chars().collect();
    for i in 0..c.len() {
        if !c[i].is_alphanumeric() {
            out.push(String::new());
            continue;
        }
        let before = i.checked_sub(1).map(|j| c[j]);
        let new = before.is_some_and(|b| {
            (c[i].is_uppercase() && (b.is_lowercase() || c.get(i + 1).is_some_and(|n| n.is_lowercase() && b.is_uppercase())))
                || c[i].is_ascii_digit() != b.is_ascii_digit()
        });
        if new {
            out.push(String::new());
        }
        out.last_mut().unwrap().push(c[i]);
    }
    out.retain(|w| !w.is_empty());
    // "CDOn" reads better whole than as "CD", "On"; short capitals join the next word.
    let mut joined: Vec<String> = Vec::new();
    for w in out {
        match joined.last_mut() {
            Some(l) if l.len() <= 3 && l.chars().all(|c| c.is_ascii_uppercase()) && w.starts_with(|c: char| c.is_alphabetic()) => l.push_str(&w),
            _ => joined.push(w),
        }
    }
    joined
}

fn is_practice(f: &Frame) -> bool {
    f.get("Procedure").is_some_and(|p| p.to_lowercase().contains("prac"))
}

struct Factor {
    name: String,
    /// Column of the log that says the same.
    column: Option<String>,
    /// Level → codes.
    levels: BTreeMap<String, BTreeSet<String>>,
}

fn is_blank(label: &str) -> bool {
    let l = label.to_lowercase();
    l.is_empty() || ["blank", "none", "null", "no", "nosound", "blank.wav"].contains(&l.as_str())
}

/// What one column says about each code: values with their number of trials, commonest first.
type Told = BTreeMap<String, Vec<(String, usize)>>;

struct Meaning {
    from: Option<String>,
    labels: BTreeMap<String, String>,
    factors: Vec<Factor>,
    /// Codes that the experiment used for two different things.
    mixed: Vec<(String, Vec<String>)>,
}

/// Names of a column's codes, and the ways they fall into conditions.
fn meaning(frames: &[Frame], column: &str) -> Meaning {
    // Practice trials often share one code for everything.
    let real: Vec<Frame> = frames.iter().filter(|f| !is_practice(f)).cloned().collect();
    let frames = if real.is_empty() { frames } else { &real };
    let keys: BTreeSet<&str> = frames.iter().flat_map(|f| f.keys().copied()).filter(|k| !k.contains('.')).collect();
    let markers = marker_columns(frames);
    let mut told: Vec<(&str, Told)> = Vec::new();
    for k in keys.into_iter().filter(|k| !markers.contains(k) && !["Procedure", "Running", "Block", "Trial"].contains(k)) {
        let mut count: BTreeMap<String, BTreeMap<String, usize>> = BTreeMap::new();
        for f in frames {
            if let (Some(c), Some(v)) = (f.get(column), f.get(k)) {
                *count.entry(code(c)).or_default().entry(v.to_string()).or_insert(0) += 1;
            }
        }
        let map: Told = count
            .into_iter()
            .map(|(c, m)| {
                let n: usize = m.values().sum();
                let mut v: Vec<(String, usize)> = m.into_iter().filter(|(_, k)| k * 50 >= n).collect();
                v.sort_by_key(|x| std::cmp::Reverse(x.1));
                (c, v)
            })
            .collect();
        // The column belongs to the marker when nearly every code has one value.
        let single = map.values().filter(|v| v.len() == 1).count();
        let named = map.values().filter(|v| v.iter().any(|x| x.0.chars().any(char::is_alphabetic))).count();
        let kinds: BTreeSet<&String> = map.values().flatten().map(|v| &v.0).collect();
        let slips = map.len() - single;
        if (slips * 10 <= map.len() || (slips == 1 && map.len() >= 4)) && named * 2 > map.len() && kinds.len() > 1 {
            told.push((k, map));
        }
    }
    let kinds = |m: &Told| m.values().flatten().map(|v| &v.0).collect::<BTreeSet<_>>().len();
    // The fullest name; among equals the shorter one, which is rarely a file name.
    let label = told
        .iter()
        .max_by_key(|(k, m)| {
            let files = m.values().flatten().filter(|v| v.0.contains('.')).count();
            (kinds(m), std::cmp::Reverse(files), std::cmp::Reverse(k.len()))
        })
        .map(|(k, m)| (k.to_string(), m.clone()));
    let mut factors: Vec<Factor> = Vec::new();
    let mut add = |name: String, column: Option<&str>, of: Vec<(String, String)>| {
        let mut levels: BTreeMap<String, BTreeSet<String>> = BTreeMap::new();
        for (c, l) in of.into_iter().filter(|(_, l)| !is_blank(l)) {
            levels.entry(l).or_default().insert(c);
        }
        let split = |x: &BTreeMap<String, BTreeSet<String>>| x.values().cloned().collect::<BTreeSet<_>>();
        let several = (2..=6).contains(&levels.len()) && levels.keys().any(|k| k.parse::<f64>().is_err());
        if !several {
            return;
        }
        match factors.iter_mut().find(|f| split(&f.levels) == split(&levels)) {
            Some(f) => f.column = f.column.take().or(column.map(String::from)),
            None => factors.push(Factor { name, column: column.map(String::from), levels }),
        }
    };
    // Codes whose names have the usual number of parts. Others, such as "baseline", stand apart.
    let mut regular: Option<BTreeSet<String>> = None;
    if let Some((k, map)) = &label {
        let parts: Vec<(&String, Vec<Vec<String>>)> =
            map.iter().map(|(c, v)| (c, v.iter().map(|x| words(&x.0)).collect())).collect();
        let mut lengths: BTreeMap<usize, usize> = BTreeMap::new();
        parts.iter().flat_map(|p| &p.1).for_each(|w| *lengths.entry(w.len()).or_insert(0) += 1);
        let usual = lengths.iter().max_by_key(|(l, n)| (**n, **l)).map_or(0, |(l, _)| *l);
        let shaped: Vec<_> = parts.iter().filter(|p| p.1.iter().all(|w| w.len() == usual)).collect();
        for i in 0..usual {
            // A code with two names keeps the parts that both names share.
            let of: Vec<(String, String)> = shaped
                .iter()
                .filter(|p| p.1.iter().all(|w| w[i] == p.1[0][i]))
                .map(|p| (p.0.clone(), p.1[0][i].clone()))
                .collect();
            let values: BTreeSet<&String> = of.iter().map(|x| &x.1).filter(|l| !is_blank(l)).collect();
            add(values.into_iter().map(String::as_str).collect::<Vec<_>>().join(" / "), None, of);
        }
        if usual > 1 && shaped.len() > 2 {
            regular = Some(shaped.iter().map(|p| p.0.clone()).collect());
        }
        add(k.clone(), Some(k), map.iter().filter(|(_, v)| v.len() == 1).map(|(c, v)| (c.clone(), v[0].0.clone())).collect());
    }
    for (k, m) in &told {
        add(
            k.to_string(),
            Some(k),
            m.iter()
                .filter(|(c, v)| v.len() == 1 && regular.as_ref().is_none_or(|r| r.contains(*c)))
                .map(|(c, v)| (c.clone(), v[0].0.clone()))
                .collect(),
        );
    }
    let names = |v: &[(String, usize)]| v.iter().map(|x| x.0.clone()).collect::<Vec<_>>();
    Meaning {
        mixed: label.iter().flat_map(|l| &l.1).filter(|(_, v)| v.len() > 1).map(|(c, v)| (c.clone(), names(v))).collect(),
        labels: label.iter().flat_map(|l| &l.1).map(|(c, v)| (c.clone(), names(v).join(" or "))).collect(),
        from: label.map(|l| l.0),
        factors,
    }
}

// ───────────────────────────── job ─────────────────────────────

pub fn run(job: &Job) -> Result<Value, String> {
    eprintln!("PROGRESS 0 Looking for E-Prime logs");
    if job.inputs.is_empty() {
        return Err("Add recordings first".into());
    }
    let mut paths = Vec::new();
    for l in &job.logs {
        let p = Path::new(l);
        if p.is_dir() { logs_in(p, 0, &mut paths) } else { paths.push(p.into()) }
    }
    if job.logs.is_empty() {
        paths = job.inputs.iter().filter_map(eprime_log).collect();
    }
    paths.sort();
    paths.dedup();
    if paths.is_empty() {
        return Err("No E-Prime log was found. E-Prime writes one .txt file per run next to its .edat file; choose the folder that holds them.".into());
    }
    let total = paths.len() + job.inputs.len();
    let done = AtomicUsize::new(0);
    let tick = |name: &Path| {
        let d = done.fetch_add(1, Ordering::SeqCst) + 1;
        eprintln!("PROGRESS {} {}", d * 100 / total, name.file_name().unwrap_or_default().to_string_lossy());
    };
    let logs: Vec<Log> = paths
        .par_iter()
        .filter_map(|p| {
            let l = read_log(p);
            tick(p);
            l
        })
        .collect();
    if logs.is_empty() {
        return Err("None of the text files there is an E-Prime log with trials and marker codes".into());
    }

    struct Found<'a> {
        log: &'a Log,
        events: Vec<Event>,
        times: Times,
        shift: f64,
    }
    let read: Vec<(Value, Option<Found>)> = job
        .inputs
        .par_iter()
        .map(|i| {
            let p = Path::new(&i.path);
            let events = if i.marker_path.is_empty() {
                wb::read_events(p).map(|e| e.0)
            } else {
                crate::erp_group::marker_file_events(i)
            };
            tick(p);
            let base = json!({"path":i.path,"session":i.session,"subject":i.subject});
            let with = |more: Value| {
                let mut v = base.clone();
                v.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
                v
            };
            let events = match events {
                Ok(e) => e,
                Err(e) => return (with(json!({"note":e})), None),
            };
            let times = by_code(&events);
            let Some((log, n, shift, alone)) = best(&logs, &times) else {
                return (with(json!({"note":"No log matches this recording"})), None);
            };
            let mut own = i.clone();
            own.log_path = log.path.to_string_lossy().into();
            let mut added: BTreeMap<String, usize> = BTreeMap::new();
            for e in responses_of(&own, &events) {
                *added.entry(code(&e.label)).or_insert(0) += 1;
            }
            let v = with(json!({"log":own.log_path,"matched":n,"trials":log.trials.len(),
                "experiment":log.head.get("Experiment"),"log_name":log.head.get("Name").or(log.head.get("Subject")),
                "responses":added,
                "note":if alone {None} else {Some("Several logs fit equally well: check that this is the right one")}}));
            (v, Some(Found { log, events, times, shift }))
        })
        .collect();

    let mut names: Vec<&str> = job.inputs.iter().map(|i| i.session.as_str()).collect();
    names.sort_unstable();
    names.dedup();
    let sessions: Vec<Value> = names
        .par_iter()
        .map(|name| {
            let all: Vec<&Found> = job.inputs.iter().zip(&read).filter(|(i, _)| i.session == *name).filter_map(|(_, r)| r.1.as_ref()).collect();
            session(name, &all.iter().map(|f| (f.log, f.events.as_slice(), &f.times, f.shift)).collect::<Vec<_>>())
        })
        .collect();
    Ok(json!({"schema":"ccs-erp-eprime-protocol-v1","logs":logs.len(),
        "recordings":read.into_iter().map(|r| r.0).collect::<Vec<_>>(),"sessions":sessions}))
}

fn session(name: &str, all: &[(&Log, &[Event], &Times, f64)]) -> Value {
    if all.is_empty() {
        return json!({"name":name,"recordings":0,"note":"No recording of this session matches a log"});
    }
    let mut kinds: BTreeMap<String, usize> = BTreeMap::new();
    for a in all {
        *kinds.entry(a.0.head.get("Experiment").cloned().unwrap_or_default()).or_insert(0) += 1;
    }
    let main = kinds.iter().max_by_key(|(_, n)| **n).unwrap().0.clone();
    // Twelve recordings say enough about the design.
    let some: Vec<_> = all.iter().filter(|a| a.0.head.get("Experiment").map_or("", |s| s) == main).take(12).collect();
    let frames: Vec<Vec<Frame>> = some.iter().map(|a| eprime_frames(&a.0.text)).collect();
    let together: Vec<Frame> = frames.iter().flatten().cloned().collect();
    let columns: Vec<String> = marker_columns(&together)
        .into_iter()
        .filter(|c| {
            // Really sent: most of the logged codes occur in the EEG.
            let (mut n, mut hit) = (0, 0);
            for (f, a) in frames.iter().zip(&some) {
                for v in f.iter().filter_map(|f| f.get(c)).filter(|v| v.parse::<i64>().is_ok()) {
                    n += 1;
                    hit += a.2.contains_key(&code(v)) as usize;
                }
            }
            n > 0 && hit * 10 >= n * 7
        })
        .map(String::from)
        .collect();
    let mut shown: BTreeMap<String, usize> = BTreeMap::new();
    for o in frames.iter().flat_map(|f| objects(f)) {
        *shown.entry(o).or_insert(0) += 1;
    }
    let objects: Vec<String> = shown.into_iter().filter(|(_, n)| n * 2 >= frames.len()).map(|(o, _)| o).collect();
    let timing: Vec<Lags> = frames.par_iter().zip(&some).map(|(f, a)| lags(f, &columns, &objects, a.2, a.3)).collect();
    let table = ruler(&timing).map(|r| shared(&timing, &r)).unwrap_or_default();
    let (clocks, sure) = clock(&table);

    // Answers: which display is answered, and how far presses are from the marker clock.
    let answered: Vec<&String> = objects
        .iter()
        .filter(|o| together.iter().any(|f| f.get(format!("{o}.RESP").as_str()).is_some_and(|v| !v.is_empty())))
        .collect();
    let mut keys: BTreeMap<String, usize> = BTreeMap::new();
    let (mut right, mut wrong) = (0usize, 0usize);
    for (f, o) in together.iter().flat_map(|f| answered.iter().map(move |o| (f, o))) {
        if let Some(k) = f.get(format!("{o}.RESP").as_str()).filter(|v| !v.is_empty()) {
            *keys.entry(k.to_string()).or_insert(0) += 1;
            if f.get(format!("{o}.CRESP").as_str()).is_some_and(|c| !c.is_empty()) {
                if logged(f, &format!("{o}.ACC")) > 0. { right += 1 } else { wrong += 1 }
            }
        }
    }
    // The marker that tells the correct answer sets the clock of the presses (see `eprime_lags`).
    let mut tells: BTreeMap<&str, f64> = BTreeMap::new();
    for c in &columns {
        let pairs: Vec<(String, &str)> = together
            .iter()
            .flat_map(|f| answered.iter().filter_map(move |o| Some((code(f.get(c.as_str())?), *f.get(format!("{o}.CRESP").as_str()).filter(|v| !v.is_empty())?))))
            .collect();
        tells.insert(c, if pairs.is_empty() { 0. } else { crate::erp_group::tells(&pairs) });
    }
    let n = some.len() as f64;
    let described: Vec<Value> = columns
        .iter()
        .map(|c| {
            let Meaning { from, labels, factors, mixed } = meaning(&together, c);
            let mut logged_n: BTreeMap<String, usize> = BTreeMap::new();
            for f in &together {
                if let Some(v) = f.get(c.as_str()).filter(|v| v.parse::<i64>().is_ok()) {
                    *logged_n.entry(code(v)).or_insert(0) += 1;
                }
            }
            let eeg = |k: &str| some.iter().map(|a| a.2.get(k).map_or(0, Vec::len)).sum::<usize>() as f64 / n;
            let codes: Vec<Value> = logged_n
                .iter()
                .map(|(k, m)| json!({"code":k,"label":labels.get(k),"logged":*m as f64 / n,"eeg":eeg(k)}))
                .collect();
            let times: BTreeMap<&String, Value> = table
                .get(c)
                .into_iter()
                .flatten()
                .map(|(o, l)| (o, json!({"lag":round(l.lag),"scatter":round(l.scatter),"spread":round(l.spread)})))
                .collect();
            let factors: Vec<Value> = factors
                .iter()
                .map(|f| json!({"name":f.name,"column":f.column,"levels":f.levels.iter().map(|(l, c)| json!({"name":l,"codes":c,
                    "count":c.iter().map(|k| logged_n.get(k).copied().unwrap_or(0)).sum::<usize>() as f64 / n})).collect::<Vec<_>>()}))
                .collect();
            json!({"name":c,"label_from":from,"codes":codes,"times":times,"factors":factors,
                "mixed":mixed.iter().map(|(c, n)| json!({"code":c,"names":n})).collect::<Vec<_>>(),"tells_answer":tells[c.as_str()]})
        })
        .collect();

    // Practice trials that are in the EEG too.
    let practice = frames
        .iter()
        .zip(&some)
        .filter(|(f, a)| practice_and_first(f, &objects).is_some_and(|(last, _)| last + a.3 > 0.))
        .count();
    let versions: BTreeSet<&String> = some.iter().filter_map(|a| a.0.head.get("ExperimentVersion")).collect();
    json!({"name":name,"recordings":all.len(),"studied":some.len(),"experiments":kinds,"experiment":main,"versions":versions,
        "columns":described,"objects":objects,"answered":answered,
        "key_lag":table.get(KEY).and_then(|m| m.values().min_by(|a, b| a.scatter.total_cmp(&b.scatter))).map(|l| json!([round(l.lag), round(l.scatter), round(l.spread)])),
        "clocks":clocks.iter().take(6).map(|(at, why)| json!({"at":round(*at),"why":why})).collect::<Vec<_>>(),"sure":sure,
        "keys":keys.iter().map(|(k, v)| json!({"key":k,"count":*v as f64 / n})).collect::<Vec<_>>(),
        "correct":right as f64 / n,"wrong":wrong as f64 / n,
        "practice":practice > 0})
}
fn round(v: f64) -> f64 {
    (v * 10.).round() / 10.
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_are_taken_apart() {
        let w = |s: &str| words(s).join(" ");
        assert_eq!(w("LeftFacePresentRare"), "Left Face Present Rare");
        assert_eq!(w("CDOnRightShapeAbsentFreq"), "CDOn Right Shape Absent Freq");
        assert_eq!(w("deviant2"), "deviant 2");
        assert_eq!(w("Neg-Pos"), "Neg Pos");
    }

    /// An invented experiment: a cue, a picture and a sound, the marker columns named freely, the
    /// EEG on another clock. Marker of the picture is sent when the cue starts, 300 ms early.
    #[test]
    fn an_unknown_experiment_is_described() {
        let mut text = String::from("*** Header Start ***\r\nExperiment: MyTask\r\nName: X\r\n*** Header End ***\r\n");
        let mut events = Vec::new();
        let (mut t, mut seed) = (5000., 11u64);
        for i in 0..120 {
            seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
            let r = (seed >> 40) as usize;
            let (side, kind) = (r % 2, r / 2 % 2);
            let sound = r / 4 % 4 == 0;
            t += 1500. + (r % 397) as f64;
            let c = 40 + 2 * side + kind;
            // A slip in the experiment: some trials of code 43 are named as the other object.
            let slip = c == 43 && i % 2 == 0;
            let name = format!("{}{}", ["Left", "Right"][side], ["House", "Tool"][if slip { 0 } else { kind }]);
            let late = 700. + (r % 211) as f64;
            text += &format!("*** LogFrame Start ***\r\nProcedure: {}\r\npictrigger: {c}\r\npicture: {name}\r\nsndtrigger: {}\r\nsnd: {}\r\nCue.OnsetTime: {t}\r\nPicture.OnsetTime: {}\r\nPicture.RESP: {}\r\nPicture.CRESP: {}\r\nPicture.RT: 400\r\nPicture.ACC: 1\r\nBeep.OnsetTime: {}\r\n*** LogFrame End ***\r\n",
                if i < 10 { "PracticeProc" } else { "TrialProc" }, 60 + sound as usize, ["low", "high"][sound as usize], t + 300., kind + 1, kind + 1, t + late);
            for (c, at) in [(c, t), (60 + sound as usize, t + late)] {
                events.push(Event { label: format!("S {c}"), onset: (at + 12345. + 2e-5 * t) / 1e3, duration: 0., index: i });
            }
        }
        let log = |text: String| {
            let frames = eprime_frames(&text);
            assert_eq!(objects(&frames), ["Beep", "Cue", "Picture"]);
            let p = std::env::temp_dir().join(format!("ccs-proto-{}.txt", std::process::id()));
            fs::write(&p, &text).unwrap();
            let l = read_log(&p).unwrap();
            fs::remove_file(p).unwrap();
            l
        };
        let end = practice_until(&text, &events).unwrap();
        assert!(events[19].onset < end && end < events[20].onset);
        let l = log(text);
        let times = by_code(&events);
        let logs = [l];
        let (found, n, shift, alone) = best(&logs, &times).unwrap();
        assert!(n == 120 && alone && (shift - 12345.).abs() < 1000.);
        let s = session("All", &[(found, &events, &times, shift)]);
        assert_eq!(s["experiment"], "MyTask");
        assert_eq!(s["sure"], true, "{}", s["clocks"]);
        let at = s["clocks"][0]["at"].as_f64().unwrap();
        let pic = s["columns"].as_array().unwrap().iter().find(|c| c["name"] == "pictrigger").unwrap();
        assert_eq!(pic["label_from"], "picture");
        let delay = at - pic["times"]["Picture"]["lag"].as_f64().unwrap();
        assert!((delay - 300.).abs() < 2., "{delay}");
        let names: Vec<&str> = pic["factors"].as_array().unwrap().iter().map(|f| f["name"].as_str().unwrap()).collect();
        assert_eq!(names[..2], ["Left / Right", "House / Tool"]);
        assert_eq!(pic["mixed"][0]["code"], "43");
        let codes = |f: usize, l: usize| pic["factors"][f]["levels"][l]["codes"].to_string();
        assert_eq!((codes(0, 1), codes(1, 1)), (r#"["42","43"]"#.into(), r#"["41"]"#.into()));
        assert_eq!(s["keys"].as_array().unwrap().len(), 2);

        // Somebody else's log of the same task does not fit.
        let other: Vec<Event> = events.iter().rev().enumerate().map(|(i, e)| Event { onset: i as f64 * 0.8, label: e.label.clone(), duration: 0., index: i }).collect();
        assert!(best(&logs, &by_code(&other)).is_none());
    }
}

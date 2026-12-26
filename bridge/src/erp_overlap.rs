//! Overlap correction in the manner of Unfold: every event of the task gets its own response
//! kernel, all kernels are estimated together from the continuous recording by least squares,
//! and what the *other* events contribute is then removed from each trial.
//!
//! The ordinary averaging runs on those trials afterwards, so the plain and the corrected
//! average use the same trials, baseline and rejection, and can be compared directly.
use rayon::prelude::*;
use std::collections::BTreeMap;

/// Spacing of the kernel knots; values between them are interpolated.
const STEP: f64 = 0.008;

pub struct ModelEvent {
    pub onset: f64,
    /// Which conditions the event belongs to. Equal signatures share a kernel.
    pub signature: Vec<usize>,
    /// Source events; simultaneous markers are one model event.
    pub sources: Vec<usize>,
    /// Seconds around the onset in which the event may have an effect.
    pub window: [f64; 2],
}

pub struct Model {
    pub events: Vec<ModelEvent>,
    class: Vec<usize>,
    windows: Vec<[f64; 2]>,
    /// class → channel → knots
    kernels: Vec<Vec<Vec<f64>>>,
    /// Events that always accompany an event at a fixed distance: they cannot be told apart.
    pub partners: Vec<Vec<usize>>,
    pub rows_used: f64,
}

fn knots(w: [f64; 2]) -> usize {
    ((w[1] - w[0]) / STEP).round() as usize + 1
}

/// Position of a time inside a kernel: first knot and the weight of the next one.
fn place(w: [f64; 2], lag: f64) -> Option<(usize, f64)> {
    let p = (lag - w[0]) / STEP;
    let last = (knots(w) - 1) as f64;
    if !(-1e-6..=last + 1e-6).contains(&p) {
        return None;
    }
    let k = (p.max(0.).floor() as usize).min(knots(w) - 2);
    Some((k, (p - k as f64).clamp(0., 1.)))
}

/// In-place Cholesky factor of a symmetric matrix, lower triangle, row-major.
fn cholesky(a: &mut [f64], n: usize) -> Result<(), String> {
    const B: usize = 48;
    let dot = |x: &[f64], y: &[f64]| x.iter().zip(y).map(|(a, b)| a * b).sum::<f64>();
    for k in (0..n).step_by(B) {
        let e = (k + B).min(n);
        for i in k..e {
            for j in k..=i {
                let s = dot(&a[i * n + k..i * n + j], &a[j * n + k..j * n + j]);
                let v = a[i * n + j] - s;
                a[i * n + j] = if i == j {
                    if v <= 0. {
                        return Err("The events overlap too regularly to be separated".into());
                    }
                    v.sqrt()
                } else {
                    v / a[j * n + j]
                };
            }
        }
        let (top, below) = a.split_at_mut(e * n);
        let head = &top[k * n..];
        below.par_chunks_mut(n).for_each(|row| {
            for j in k..e {
                let r = &head[(j - k) * n..(j - k + 1) * n];
                row[j] = (row[j] - dot(&row[k..j], &r[k..j])) / r[j];
            }
        });
        // Trailing update. The panel is copied so that rows can be changed independently.
        let panel: Vec<f64> = below.chunks(n).flat_map(|r| r[k..e].to_vec()).collect();
        let w = e - k;
        below.par_chunks_mut(n).enumerate().for_each(|(i, row)| {
            let mine = &panel[i * w..(i + 1) * w];
            for j in 0..=i {
                row[e + j] -= dot(mine, &panel[j * w..(j + 1) * w]);
            }
        });
    }
    Ok(())
}
fn solve(l: &[f64], n: usize, b: &mut [f64]) {
    for i in 0..n {
        let s: f64 = l[i * n..i * n + i].iter().zip(&b[..i]).map(|(a, b)| a * b).sum();
        b[i] = (b[i] - s) / l[i * n + i];
    }
    for i in (0..n).rev() {
        b[i] /= l[i * n + i];
        let v = b[i];
        for (x, a) in b[..i].iter_mut().zip(&l[i * n..i * n + i]) {
            *x -= v * a;
        }
    }
}

/// `limit`: voltage above which data are treated as artifact while fitting; 0 uses everything.
pub fn fit(x: &[Vec<f64>], rate: f64, mut events: Vec<ModelEvent>, limit: f64) -> Result<Model, String> {
    let samples = x[0].len();
    events.sort_by(|a, b| a.onset.total_cmp(&b.onset));
    // Simultaneous markers describe one event.
    let mut merged: Vec<ModelEvent> = Vec::new();
    for e in events {
        match merged.last_mut() {
            Some(l) if e.onset - l.onset < 0.002 => {
                l.signature.extend(e.signature);
                l.sources.extend(e.sources);
                l.window = [l.window[0].min(e.window[0]), l.window[1].max(e.window[1])];
            }
            _ => merged.push(e),
        }
    }
    let mut events = merged;
    for e in &mut events {
        e.signature.sort_unstable();
        e.signature.dedup();
    }
    // One kernel per signature. Rare ones join the most similar common one.
    let mut count: BTreeMap<Vec<usize>, usize> = BTreeMap::new();
    for e in &events {
        *count.entry(e.signature.clone()).or_insert(0) += 1;
    }
    let common: Vec<Vec<usize>> = count.iter().filter(|(_, n)| **n >= 8).map(|(s, _)| s.clone()).collect();
    if common.is_empty() {
        return Err("Too few events for overlap correction".into());
    }
    let class_of: BTreeMap<Vec<usize>, usize> = count
        .keys()
        .map(|s| {
            let like = |c: &Vec<usize>| {
                let both = c.iter().filter(|v| s.contains(v)).count() as f64;
                both / (c.len() + s.len()) as f64
            };
            let best = common
                .iter()
                .enumerate()
                .max_by(|(_, a), (_, b)| like(a).total_cmp(&like(b)).then(count[*a].cmp(&count[*b])))
                .unwrap();
            // Nothing in common: a kernel of its own, held small by the ridge.
            (s.clone(), if like(best.1) > 0. { best.0 } else { usize::MAX })
        })
        .collect();
    let mut classes = common.len();
    let mut own: BTreeMap<Vec<usize>, usize> = BTreeMap::new();
    let class: Vec<usize> = events
        .iter()
        .map(|e| match class_of[&e.signature] {
            usize::MAX => *own.entry(e.signature.clone()).or_insert_with(|| {
                classes += 1;
                classes - 1
            }),
            c => c,
        })
        .collect();
    let mut windows = vec![[f64::INFINITY, f64::NEG_INFINITY]; classes];
    for (e, &c) in events.iter().zip(&class) {
        windows[c] = [windows[c][0].min(e.window[0]), windows[c][1].max(e.window[1])];
    }
    let mut first = Vec::with_capacity(classes);
    let mut p = 1; // intercept
    for w in &windows {
        first.push(p);
        p += knots(*w);
    }
    if p > 6000 {
        return Err("Too many kinds of events for overlap correction; use fewer conditions".into());
    }

    // Rows at about 125 Hz: the data are low-passed far below that.
    let stride = ((rate * STEP).round() as usize).max(1);
    let n = samples / stride;
    let mut columns: Vec<Vec<(u32, f32)>> = vec![vec![(0, 1.)]; n];
    for (e, &c) in events.iter().zip(&class) {
        let w = windows[c];
        let a = (((e.onset + w[0]) * rate / stride as f64).ceil().max(0.)) as usize;
        let b = (((e.onset + w[1]) * rate / stride as f64).floor()).min(n as f64 - 1.);
        if b < a as f64 {
            continue;
        }
        for r in a..=b as usize {
            if let Some((k, f)) = place(w, (r * stride) as f64 / rate - e.onset) {
                columns[r].push(((first[c] + k) as u32, (1. - f) as f32));
                columns[r].push(((first[c] + k + 1) as u32, f as f32));
            }
        }
    }
    let good: Vec<bool> = (0..n)
        .into_par_iter()
        .map(|r| {
            let s = r * stride;
            let wild = x.iter().filter(|c| !c[s].is_finite() || (limit > 0. && c[s].abs() > limit)).count();
            wild * 10 <= x.len()
        })
        .collect();
    let used = good.iter().filter(|g| **g).count();
    if used < n / 3 {
        return Err("Too much of the recording is artifact for overlap correction".into());
    }
    // Normal equations, shared by all channels.
    let mut a = vec![0f64; p * p];
    for (row, _) in columns.iter().zip(&good).filter(|(_, g)| **g) {
        for &(i, v) in row {
            let line = &mut a[i as usize * p..(i as usize + 1) * p];
            for &(j, w) in row {
                if j <= i {
                    line[j as usize] += v as f64 * w as f64;
                }
            }
        }
    }
    // A light ridge (half an event) settles directions that the design leaves open.
    for i in 0..p {
        a[i * p + i] += if i == 0 { 1e-6 } else { 0.5 };
    }
    cholesky(&mut a, p)?;
    let weights: Vec<Vec<f64>> = x
        .par_iter()
        .map(|c| {
            let mut b = vec![0f64; p];
            for (r, row) in columns.iter().enumerate().filter(|(r, _)| good[*r]) {
                let v = c[r * stride];
                let v = if !v.is_finite() { 0. } else if limit > 0. { v.clamp(-limit, limit) } else { v };
                for &(i, w) in row {
                    b[i as usize] += w as f64 * v;
                }
            }
            solve(&a, p, &mut b);
            b
        })
        .collect();
    let kernels = (0..classes)
        .map(|c| weights.iter().map(|w| w[first[c]..first[c] + knots(windows[c])].to_vec()).collect())
        .collect();
    let partners = partners(&events, &class, classes);
    Ok(Model { events, class, windows, kernels, partners, rows_used: used as f64 / n as f64 })
}

/// Classes that accompany each other at a fixed distance, resolved per event.
fn partners(events: &[ModelEvent], class: &[usize], classes: usize) -> Vec<Vec<usize>> {
    let mut by: Vec<Vec<usize>> = vec![Vec::new(); classes];
    for (i, &c) in class.iter().enumerate() {
        by[c].push(i);
    }
    let mut out: Vec<Vec<usize>> = vec![Vec::new(); events.len()];
    for a in 0..classes {
        for b in (0..classes).filter(|b| *b != a) {
            let near: Vec<(usize, usize, f64)> = by[a]
                .iter()
                .filter_map(|&i| {
                    let t = events[i].onset;
                    let k = by[b].partition_point(|&j| events[j].onset < t);
                    [k.checked_sub(1), Some(k)]
                        .into_iter()
                        .flatten()
                        .filter_map(|k| by[b].get(k))
                        .map(|&j| (i, j, events[j].onset - t))
                        .min_by(|x, y| x.2.abs().total_cmp(&y.2.abs()))
                        .filter(|v| v.2.abs() < 1.)
                })
                .collect();
            if near.len() < 5 {
                continue;
            }
            let mut d: Vec<f64> = near.iter().map(|v| v.2).collect();
            d.sort_by(f64::total_cmp);
            let mid = d[d.len() / 2];
            let fixed: Vec<_> = near.iter().filter(|v| (v.2 - mid).abs() <= 0.025).collect();
            if fixed.len() * 10 >= near.len() * 8 {
                fixed.iter().for_each(|v| out[v.0].push(v.1));
            }
        }
    }
    out
}

impl Model {
    pub fn kinds(&self) -> usize {
        self.kernels.len()
    }
    /// Contribution of one event at a moment of the recording.
    pub fn value(&self, event: usize, channel: usize, time: f64) -> f64 {
        let c = self.class[event];
        place(self.windows[c], time - self.events[event].onset).map_or(0., |(k, f)| {
            let v = &self.kernels[c][channel];
            v[k] * (1. - f) + v[k + 1] * f
        })
    }
    /// The recording without the modelled responses.
    pub fn residual(&self, x: &[Vec<f64>], rate: f64) -> Vec<Vec<f64>> {
        x.par_iter()
            .enumerate()
            .map(|(channel, c)| {
                let mut out = c.clone();
                for (i, e) in self.events.iter().enumerate() {
                    let w = self.windows[self.class[i]];
                    let a = ((e.onset + w[0]) * rate).ceil().max(0.) as usize;
                    let b = ((e.onset + w[1]) * rate).floor().min(c.len() as f64 - 1.);
                    if b < a as f64 {
                        continue;
                    }
                    for s in a..=b as usize {
                        out[s] -= self.value(i, channel, s as f64 / rate);
                    }
                }
                out
            })
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn factor_and_solution_are_exact() {
        let n = 131;
        let g: Vec<f64> = (0..n * n).map(|i| ((i * 7919 % 1009) as f64 / 1009.) - 0.5).collect();
        let mut a = vec![0f64; n * n];
        for i in 0..n {
            for j in 0..n {
                a[i * n + j] = (0..n).map(|k| g[i * n + k] * g[j * n + k]).sum::<f64>() + if i == j { 1. } else { 0. };
            }
        }
        let truth: Vec<f64> = (0..n).map(|i| (i as f64).sin()).collect();
        let mut b: Vec<f64> = (0..n).map(|i| (0..n).map(|j| a[i * n + j] * truth[j]).sum()).collect();
        cholesky(&mut a, n).unwrap();
        solve(&a, n, &mut b);
        assert!(b.iter().zip(&truth).all(|(x, y)| (x - y).abs() < 1e-8));
    }

    #[test]
    fn overlapping_responses_are_told_apart() {
        let bump = |t: f64, m: f64, s: f64, a: f64| a * (-0.5 * ((t - m) / s).powi(2)).exp();
        let (a, b) = (|t: f64| bump(t, 0.3, 0.05, 4.), |t: f64| bump(t, 0.3, 0.05, 7.));
        let press = |t: f64| bump(t, 0.05, 0.04, -6.) + bump(t, 0.25, 0.08, 5.);
        let rate = 250.;
        let mut x = vec![vec![0f64; 250 * 400]];
        let (mut events, mut at, mut seed) = (Vec::new(), 2., 7u64);
        let mut random = || {
            seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
            (seed >> 33) as f64 / (1u64 << 31) as f64
        };
        while at < 397. {
            let rare = random() < 0.35;
            // The rare picture is answered faster: plain averages differ for that reason too.
            let answer = at + 0.25 + random() * if rare { 0.08 } else { 0.2 };
            for (onset, kind, w) in [(at, rare as usize, [0., 1.]), (answer, 2, [-0.504, 0.504])] {
                let first = ((onset - 0.5) * rate) as usize;
                for s in first..first + 400 {
                    let t = s as f64 / rate - onset;
                    x[0][s] += match kind { 0 => a(t), 1 => b(t), _ => press(t) };
                }
                events.push(ModelEvent { onset, signature: vec![kind], sources: vec![events.len()], window: w });
            }
            at += 0.7 + 0.5 * random();
        }
        let m = fit(&x, rate, events, 0.).unwrap();
        assert_eq!(m.kinds(), 3);
        let left = m.residual(&x, rate);
        let rms = |v: &[f64]| (v.iter().map(|x| x * x).sum::<f64>() / v.len() as f64).sqrt();
        assert!(rms(&left[0]) < 0.02 * rms(&x[0]), "{} of {}", rms(&left[0]), rms(&x[0]));
        for (i, e) in m.events.iter().enumerate().take(40) {
            for t in [0.1, 0.3, 0.45] {
                let truth = match e.signature[0] { 0 => a(t), 1 => b(t), _ => press(t) };
                let found = m.value(i, 0, e.onset + t);
                assert!((found - truth).abs() < 0.25, "kind {:?} at {t}: {found} not {truth}", e.signature);
            }
            assert!(m.partners[i].is_empty());
        }
    }

    /// Two events at a constant distance cannot be separated: they must be reported as such.
    #[test]
    fn a_fixed_distance_is_noticed() {
        let events: Vec<ModelEvent> = (0..80)
            .map(|i| ModelEvent {
                onset: 2. + (i / 2) as f64 * 1.3 + (i / 2 % 5) as f64 * 0.07 + (i % 2) as f64 * 0.5,
                signature: vec![i % 2],
                sources: vec![i],
                window: [0., 1.],
            })
            .collect();
        let m = fit(&[vec![0.; 250 * 70]], 250., events, 0.).unwrap();
        assert!((0..80).all(|i| m.partners[i] == vec![i ^ 1]));
    }
}

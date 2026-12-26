//! Self-contained HTML report for a group ERP comparison: no Python, no network, no extra files.
//! Waveforms are always drawn positive up.
use crate::erp_group::CompareJob;
use ccs_algorithm::eeg::{montage::lookup_electrode_pos, ransac::make_interpolation_matrix};
use nalgebra::DMatrix;
use serde_json::Value;
use std::fmt::Write;

const COLORS: [&str; 6] = ["#2563EB", "#C2410C", "#15803D", "#7E22CE", "#0E7490", "#BE185D"];

fn esc(s: &str) -> String {
    s.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
}
fn list(v: &Value) -> Vec<f64> {
    v.as_array()
        .into_iter()
        .flatten()
        .map(|x| x.as_f64().unwrap_or(f64::NAN))
        .collect()
}
fn arr(v: &Value) -> &[Value] {
    v.as_array().map_or(&[], Vec::as_slice)
}
fn s(v: &Value) -> &str {
    v.as_str().unwrap_or("")
}
fn p_text(p: f64) -> String {
    if p < 0.001 {
        "&lt; .001".into()
    } else {
        format!("{p:.3}").trim_start_matches('0').into()
    }
}

struct Line<'a> {
    name: String,
    mean: Vec<f64>,
    sem: Vec<f64>,
    color: &'a str,
    dash: bool,
}

/// Round axis step giving 3 to 6 ticks.
fn step(span: f64) -> f64 {
    let raw = span / 6.;
    let mag = 10f64.powf(raw.log10().floor());
    [1., 2., 5., 10.]
        .iter()
        .map(|m| m * mag)
        .find(|v| *v >= raw)
        .unwrap_or(raw)
}

/// Axis number with a true minus sign and no negative zero.
fn tick(v: f64, st: f64) -> String {
    let v = if v.abs() < st * 1e-6 { 0. } else { v };
    if st < 1. { format!("{v:.1}") } else { format!("{v:.0}") }.replace('-', "−")
}

fn waveform(title: &str, times: &[f64], lines: &[Line], window: &[f64], range: (f64, f64)) -> String {
    let (w, h, l, r, t, b) = (400., 250., 42., 10., 30., 34.);
    let (t0, t1) = (times[0], times[times.len() - 1]);
    let (lo, hi) = range;
    let x = |v: f64| l + (v - t0) / (t1 - t0) * (w - l - r);
    let y = |v: f64| t + (hi - v) / (hi - lo) * (h - t - b);
    let mut o = format!(
        "<svg viewBox='0 0 {w} {h}' role='img' aria-label='{0}'><text x='{l}' y='14' class='ttl'>{0}</text>",
        esc(title)
    );
    let _ = write!(
        o,
        "<rect x='{:.1}' y='{t}' width='{:.1}' height='{:.1}' fill='#FDE9C4'/>",
        x(window[0]),
        x(window[1]) - x(window[0]),
        h - t - b
    );
    let st = step(hi - lo);
    let mut v = (lo / st).ceil() * st;
    while v <= hi + 1e-9 {
        let _ = write!(
            o,
            "<line x1='{l}' x2='{:.1}' y1='{1:.1}' y2='{1:.1}' class='{2}'/><text x='{3}' y='{4:.1}' class='tk' text-anchor='end'>{5}</text>",
            w - r, y(v), if v.abs() < 1e-9 { "zero" } else { "grid" }, l - 5., y(v) + 3.5,
            tick(v, st)
        );
        v += st;
    }
    let ts = step(t1 - t0);
    let mut v = (t0 / ts).ceil() * ts;
    while v <= t1 + 1e-9 {
        let _ = write!(
            o,
            "<text x='{:.1}' y='{:.1}' class='tk' text-anchor='middle'>{}</text>",
            x(v), h - b + 14., tick(v, ts)
        );
        v += ts;
    }
    let _ = write!(
        o,
        "<line x1='{0:.1}' x2='{0:.1}' y1='{t}' y2='{1:.1}' class='zero'/><text x='{2:.1}' y='{3:.1}' class='tk' text-anchor='middle'>Time (ms)</text>",
        x(0.), h - b, (l + w - r) / 2., h - 5.
    );
    for q in lines.iter().filter(|q| q.mean.len() == times.len()) {
        let point = |i: usize, v: f64| format!("{:.1},{:.1}", x(times[i]), y(v.clamp(lo, hi)));
        let up: Vec<String> = (0..times.len()).map(|i| point(i, q.mean[i] + q.sem[i])).collect();
        let dn: Vec<String> = (0..times.len()).rev().map(|i| point(i, q.mean[i] - q.sem[i])).collect();
        let mid: Vec<String> = (0..times.len()).map(|i| point(i, q.mean[i])).collect();
        let _ = write!(
            o,
            "<polygon points='{} {}' fill='{2}' opacity='.15'/><polyline points='{3}' fill='none' stroke='{2}' stroke-width='1.8'{4}/>",
            up.join(" "), dn.join(" "), q.color, mid.join(" "),
            if q.dash { " stroke-dasharray='5 3'" } else { "" }
        );
    }
    let mut lx = l + 4.;
    for q in lines {
        let _ = write!(
            o,
            "<line x1='{lx:.0}' x2='{:.0}' y1='23' y2='23' stroke='{}' stroke-width='2'{}/><text x='{:.0}' y='26' class='tk'>{}</text>",
            lx + 16., q.color, if q.dash { " stroke-dasharray='5 3'" } else { "" }, lx + 20., esc(&q.name)
        );
        lx += 34. + 5.6 * q.name.chars().count() as f64;
    }
    o + "</svg>"
}

/// Weights from electrodes to a disc of map cells (azimuthal equidistant, nose up).
struct Scalp {
    cells: Vec<(f64, f64)>,
    used: Vec<usize>,
    spots: Vec<(f64, f64)>,
    weights: DMatrix<f64>,
    size: f64,
}
impl Scalp {
    fn new(labels: &[String]) -> Option<Self> {
        let pos: Vec<(usize, [f64; 3])> = labels
            .iter()
            .enumerate()
            .filter_map(|(i, l)| {
                let p = lookup_electrode_pos(l, labels)?;
                let n = p.iter().map(|v| v * v).sum::<f64>().sqrt();
                (n > 0.).then(|| (i, p.map(|v| v / n)))
            })
            .collect();
        if pos.len() < 8 {
            return None;
        }
        // Radius 1 on the page is the equator plus a little, so low electrodes still show.
        let reach = pos.iter().map(|(_, p)| p[2].clamp(-1., 1.).acos()).fold(1.6, f64::max);
        let spots = pos
            .iter()
            .map(|(_, p)| {
                let r = p[2].clamp(-1., 1.).acos() / reach;
                let a = p[1].atan2(p[0]);
                (r * a.cos(), r * a.sin())
            })
            .collect();
        let n = 34;
        let size = 2. / n as f64;
        let cells: Vec<(f64, f64)> = (0..n * n)
            .map(|i| (((i % n) as f64 + 0.5) * size - 1., 1. - ((i / n) as f64 + 0.5) * size))
            .filter(|(x, y)| x * x + y * y <= 1.)
            .collect();
        let from = DMatrix::from_fn(pos.len(), 3, |r, c| pos[r].1[c]);
        let to = DMatrix::from_fn(cells.len(), 3, |r, c| {
            let (x, y) = cells[r];
            let (theta, a) = ((x * x + y * y).sqrt() * reach, y.atan2(x));
            [theta.sin() * a.cos(), theta.sin() * a.sin(), theta.cos()][c]
        });
        Some(Self {
            weights: make_interpolation_matrix(&from, &to),
            used: pos.iter().map(|p| p.0).collect(),
            cells,
            spots,
            size,
        })
    }
    fn draw(&self, title: &str, values: &[f64], sure: &[bool], limit: f64) -> String {
        let mut o = format!("<svg viewBox='-1.15 -1.4 2.3 2.6' class='map' role='img' aria-label='{0}'><text x='0' y='-1.24' text-anchor='middle' class='mt'>{0}</text><path d='M-.12 -.99 L0 -1.13 L.12 -.99' class='head'/>", esc(title));
        for (k, (x, y)) in self.cells.iter().enumerate() {
            let v: f64 = self.used.iter().enumerate().map(|(r, &i)| self.weights[(r, k)] * values[i]).sum();
            let _ = write!(
                o,
                "<rect x='{:.3}' y='{:.3}' width='{:.3}' height='{:.3}' fill='{}'/>",
                x - self.size / 2., -y - self.size / 2., self.size * 1.06, self.size * 1.06,
                diverging(v / limit)
            );
        }
        for ((x, y), &i) in self.spots.iter().zip(&self.used) {
            let look = if sure.get(i) == Some(&true) {
                "r='.042' fill='#fff' stroke='#0F172A' stroke-width='.022'"
            } else {
                "r='.016' fill='#1E293B'"
            };
            let _ = write!(o, "<circle cx='{x:.3}' cy='{:.3}' {look}/>", -y);
        }
        o + "<circle r='1' class='head'/></svg>"
    }
}

/// Blue negative, white zero, red positive.
fn diverging(v: f64) -> String {
    // Seven steps read as contour bands.
    let v = (v.clamp(-1., 1.) * 6.).round() / 6.;
    let end = if v < 0. { [33., 102., 172.] } else { [178., 24., 43.] };
    let f = v.abs().powf(0.85);
    let c: Vec<u8> = end.iter().map(|e| (247. + (e - 247.) * f) as u8).collect();
    format!("#{:02X}{:02X}{:02X}", c[0], c[1], c[2])
}

fn dots(groups: &[Value], names: &[String]) -> String {
    let all: Vec<f64> = groups
        .iter()
        .flat_map(|g| arr(&g["participants"]).iter().map(|p| p["difference"].as_f64().unwrap_or(0.)))
        .collect();
    let (lo, hi) = padded(all.iter().copied().fold(0., f64::min), all.iter().copied().fold(0., f64::max));
    let y = |v: f64| 30. + (hi - v) / (hi - lo) * 186.;
    let mut o = String::from("<svg viewBox='0 0 210 250' role='img' aria-label='Participant differences'><text x='34' y='14' class='ttl'>Each participant (difference)</text>");
    let st = step(hi - lo);
    let mut v = (lo / st).ceil() * st;
    while v <= hi + 1e-9 {
        let _ = write!(o, "<line x1='34' x2='204' y1='{0:.1}' y2='{0:.1}' class='{1}'/><text x='30' y='{2:.1}' text-anchor='end' class='tk'>{3}</text>",
            y(v), if v.abs() < 1e-9 {"zero"} else {"grid"}, y(v)+3.5,
            tick(v, st));
        v += st;
    }
    for (g, group) in groups.iter().enumerate() {
        let cx = 34. + 170. * (g as f64 + 0.5) / groups.len() as f64;
        let d: Vec<(f64, &str)> = arr(&group["participants"])
            .iter()
            .map(|p| (p["difference"].as_f64().unwrap_or(0.), s(&p["subject"])))
            .collect();
        for (i, (v, name)) in d.iter().enumerate() {
            let _ = write!(o, "<circle cx='{:.1}' cy='{:.1}' r='3.4' fill='{}' opacity='.65'><title>{}: {v:.2} µV</title></circle>",
                cx + (((i * 7) % 9) as f64 - 4.) * (4f64).min(16. / groups.len() as f64), y(*v), COLORS[g % COLORS.len()], esc(name));
        }
        if !d.is_empty() {
            let m = d.iter().map(|x| x.0).sum::<f64>() / d.len() as f64;
            let _ = write!(o, "<line x1='{:.1}' x2='{:.1}' y1='{2:.1}' y2='{2:.1}' stroke='#0F172A' stroke-width='2'/>", cx - 52. / groups.len().max(2) as f64, cx + 52. / groups.len().max(2) as f64, y(m));
        }
        let _ = write!(o, "<text x='{cx:.1}' y='{}' text-anchor='middle' class='tk'>{} ({})</text>", if g % 2 == 1 && groups.len() > 2 { 246 } else { 234 }, esc(&names[g]), d.len());
    }
    o + "</svg>"
}

fn padded(lo: f64, hi: f64) -> (f64, f64) {
    let pad = ((hi - lo) * 0.08).max(0.1);
    (lo - pad, hi + pad)
}

fn test_table(title: &str, tests: &Value) -> String {
    let mut o = format!("<div class='scroll'><table><tr><th>{title}</th><th class='n'>Difference (µV)</th><th class='n'>95% CI</th><th class='n'>Statistic (df)</th><th class='n'>p</th><th class='n'>FDR q</th><th class='n'>Effect size</th></tr>");
    for t in arr(tests) {
        let f = |k: &str| t[k].as_f64().unwrap_or(f64::NAN);
        let name = esc(s(&t["test"]));
        let row = if f("q") < 0.05 { "<tr class='sig'>" } else { "<tr>" };
        if t["error"].is_string() {
            let _ = write!(o, "<tr><td>{name}</td><td colspan='6'>{}</td></tr>", esc(s(&t["error"])));
        } else if t["f"].is_number() {
            let _ = write!(o, "{row}<td>{name}</td><td></td><td></td><td class='n'>F = {:.2} ({:.0}, {:.1})</td><td class='n'>{}</td><td class='n'>{}</td><td></td></tr>",
                f("f"), f("df1"), f("df"), p_text(f("p")), p_text(f("q")));
        } else {
            let _ = write!(o, "{row}<td>{name}</td><td class='n'>{:.2}</td><td class='n'>{:.2} to {:.2}</td><td class='n'>t = {:.2} ({:.1})</td><td class='n'>{}</td><td class='n'>{}</td><td class='n'>{} = {:.2}</td></tr>",
                f("estimate"), f("ci_low"), f("ci_high"), f("t"), f("df"), p_text(f("p")), p_text(f("q")),
                s(&t["effect_name"]), f("effect"));
        }
    }
    o + "</table></div>"
}

pub fn html(result: &Value, job: &CompareJob) -> String {
    let groups: Vec<String> = job.groups.clone();
    let title = if job.title.is_empty() { "Group ERP comparison" } else { &job.title };
    let mut o = format!("<!doctype html><html lang='en'><meta charset='utf-8'><meta name='viewport' content='width=device-width'><title>{0}</title><style>\
body{{font:15px/1.5 system-ui,sans-serif;color:#1E293B;background:#fff;max-width:1120px;margin:0 auto;padding:28px 20px}}\
h1{{font-size:26px;margin:0 0 4px}}h2{{font-size:21px;margin:44px 0 6px;border-top:1px solid #CBD5E1;padding-top:22px}}h3{{font-size:17px;margin:28px 0 4px}}h4{{font-size:15px;margin:20px 0 6px}}\
p{{margin:6px 0;max-width:75ch}}.mut{{color:#475569}}.row{{display:grid;grid-template-columns:repeat(auto-fit,minmax(255px,1fr));gap:10px;align-items:end}}@media(max-width:800px){{.row{{grid-template-columns:1fr}}}}.maps{{display:flex;flex-wrap:wrap;gap:14px;align-items:center}}\
svg{{width:100%;height:auto}}.row svg:last-child{{max-height:190px}}svg.map{{width:150px}}.ttl{{font:600 12px system-ui}}.tk{{font:10.5px system-ui;fill:#475569}}.mt{{font:600 .15px system-ui}}\
.grid{{stroke:#E2E8F0}}.zero{{stroke:#475569;stroke-width:1.2}}.head{{fill:none;stroke:#334155;stroke-width:.022}}\
table{{border-collapse:collapse;width:100%;font-size:13.5px;font-variant-numeric:tabular-nums}}th,td{{text-align:left;padding:5px 9px;border-bottom:1px solid #E2E8F0}}td.n,th.n{{text-align:right}}tr.sig td{{font-weight:600}}.scroll{{overflow-x:auto}}\
@media print{{h2{{break-before:page}}.row,table{{break-inside:avoid}}}}</style><h1>{0}</h1>", esc(title));
    let included = job.recordings.iter().filter(|r| r.include && groups.contains(&r.group)).count();
    let _ = write!(
        o,
        "<p class='mut'>{} · {} recordings included, {} excluded after review · waveforms are positive up · shading is ±1 SEM across participants · the amber band is the measurement window{}</p>",
        groups.iter().map(|g| esc(g)).collect::<Vec<_>>().join(" vs "),
        included, arr(&result["excluded"]).len(),
        if job.corrected { " · averages corrected for overlapping responses" } else { "" }
    );
    for session in arr(&result["sessions"]) {
        let labels: Vec<String> = arr(&session["labels"]).iter().map(|l| s(l).into()).collect();
        let times = list(&session["times_ms"]);
        let scalp = Scalp::new(&labels);
        let _ = write!(o, "<h2>{}</h2>", esc(s(&session["name"])));
        for cmp in arr(&session["comparisons"]) {
            let (a, b) = (s(&cmp["a"]), s(&cmp["b"]));
            let _ = write!(o, "<h3>{}: {} vs {}</h3>", esc(s(&cmp["name"])), esc(b), esc(a));
            if let Some(e) = cmp["error"].as_str() {
                let _ = write!(o, "<p>{}</p>", esc(e));
                continue;
            }
            let few: Vec<String> = arr(&cmp["too_few_trials"])
                .iter()
                .map(|p| format!("{} ({})", esc(s(&p["subject"])), esc(s(&p["group"]))))
                .collect();
            if !few.is_empty() {
                let _ = write!(o, "<p class='mut'>Not in this comparison, fewer than {} accepted trials in a condition: {}.</p>", job.min_trials, few.join(", "));
            }
            for c in arr(&cmp["components"]) {
                if let Some(e) = c["error"].as_str() {
                    let _ = write!(o, "<h4>{}</h4><p>{}</p>", esc(s(&c["name"])), esc(e));
                    continue;
                }
                let window = list(&c["window_ms"]);
                let chans: Vec<&str> = arr(&c["channels"]).iter().map(s).collect();
                let _ = write!(
                    o,
                    "<h4>{} · {:.0} to {:.0} ms · {}</h4><div class='row'>",
                    esc(s(&c["name"])), window[0], window[1], esc(&chans.join(", "))
                );
                let gs = arr(&c["groups"]);
                let line = |g: &Value, key: &str, name: String, color, dash| Line {
                    name, mean: list(&g[key]["mean"]), sem: list(&g[key]["sem"]), color, dash,
                };
                // Every waveform panel of a component shares one voltage scale.
                let (mut lo, mut hi) = (0f64, 0f64);
                for g in gs {
                    for k in ["a", "b", "difference"] {
                        for (m, e) in list(&g[k]["mean"]).iter().zip(list(&g[k]["sem"])) {
                            lo = lo.min(m - e);
                            hi = hi.max(m + e);
                        }
                    }
                }
                let range = padded(lo, hi);
                for (i, g) in gs.iter().enumerate() {
                    o += &waveform(
                        &format!("{} (n = {})", s(&g["group"]), g["n"]), &times,
                        &[line(g, "a", a.into(), COLORS[i % COLORS.len()], true), line(g, "b", b.into(), COLORS[i % COLORS.len()], false)],
                        &window, range,
                    );
                }
                let lines: Vec<Line> = gs.iter().enumerate()
                    .map(|(i, g)| line(g, "difference", s(&g["group"]).into(), COLORS[i % COLORS.len()], false)).collect();
                o += &waveform(&format!("Difference: {b} minus {a}"), &times, &lines, &window, range);
                o += &dots(gs, &groups);
                o += "</div>";
                if let Some(scalp) = &scalp {
                    let maps = arr(&c["scalp"]);
                    let limit = maps.iter().flat_map(|m| list(&m["mean"])).fold(0.1f64, |a, v| a.max(v.abs()));
                    o += "<div class='maps'>";
                    for m in maps {
                        let sure: Vec<bool> = list(&m["q"]).iter().map(|q| *q < 0.05).collect();
                        o += &scalp.draw(s(&m["name"]), &list(&m["mean"]), &sure, limit);
                    }
                    let _ = write!(o, "<span class='mut'>{} minus {} in the window, limits ±{limit:.1} µV.<br>Red positive, blue negative.<br>White electrodes: FDR q &lt; .05 across electrodes.</span></div>", esc(b), esc(a));
                }
                o += &test_table("Mean amplitude in the window", &c["tests"]);
            }
            o += "<h4>Whole scalp, all time points (cluster permutation)</h4><ul>";
            for t in arr(&cmp["clusters"]) {
                let _ = write!(o, "<li>{}: ", esc(s(&t["test"])));
                let sig: Vec<&Value> = arr(&t["clusters"]).iter().filter(|c| c["p"].as_f64().unwrap_or(1.) < 0.05).collect();
                if let Some(e) = t["error"].as_str() {
                    o += &esc(e);
                } else if sig.is_empty() {
                    let best = arr(&t["clusters"]).first().and_then(|c| c["p"].as_f64());
                    let _ = write!(o, "no significant cluster{}", best.map(|p| format!(" (smallest p = {})", p_text(p))).unwrap_or_default());
                } else {
                    let parts: Vec<String> = sig.iter().map(|c| {
                        let ch: Vec<&str> = arr(&c["channels"]).iter().map(s).collect();
                        format!("{} cluster, about {:.0} to {:.0} ms, {} electrodes ({}{}), p = {}",
                            s(&c["direction"]), c["start_ms"].as_f64().unwrap_or(0.), c["end_ms"].as_f64().unwrap_or(0.),
                            ch.len(), esc(&ch.iter().take(6).copied().collect::<Vec<_>>().join(", ")),
                            if ch.len() > 6 { "…" } else { "" }, p_text(c["p"].as_f64().unwrap_or(1.)))
                    }).collect();
                    o += &parts.join("; ");
                }
                o += "</li>";
            }
            o += "</ul>";
        }
    }
    if !arr(&result["across_sessions"]).is_empty() {
        o += "<h2>Across sessions</h2><p>Only participants recorded in both sessions of a pair enter its test. Differences are later minus earlier.</p>";
        for l in arr(&result["across_sessions"]) {
            let _ = write!(o, "<h3>{}, {}: {} vs {}</h3><div class='scroll'><table><tr><th>Difference wave (µV, mean ± SEM)</th>",
                esc(s(&l["comparison"])), esc(s(&l["name"])), esc(s(&l["b"])), esc(s(&l["a"])));
            for n in arr(&l["sessions"]) {
                let _ = write!(o, "<th class='n'>{}</th>", esc(s(n)));
            }
            o += "</tr>";
            for g in arr(&l["groups"]) {
                let _ = write!(o, "<tr><td>{}</td>", esc(s(&g["group"])));
                for v in arr(&g["levels"]) {
                    match (v["difference"].as_f64(), v["difference_sem"].as_f64()) {
                        (Some(m), Some(e)) => { let _ = write!(o, "<td class='n'>{m:.2} ± {e:.2} (n = {})</td>", v["n"]); }
                        _ => o += "<td class='n'>no data</td>",
                    }
                }
                o += "</tr>";
            }
            o += "</table></div><br>";
            o += &test_table("Change between sessions", &l["tests"]);
        }
    }
    o += "<h2>Participants left out</h2>";
    if arr(&result["excluded"]).is_empty() {
        o += "<p>None.</p>";
    } else {
        o += "<div class='scroll'><table><tr><th>Session</th><th>Group</th><th>Participant</th><th>Reason</th></tr>";
        for e in arr(&result["excluded"]) {
            let _ = write!(o, "<tr><td>{}</td><td>{}</td><td>{}</td><td>{}</td></tr>",
                esc(s(&e["session"])), esc(s(&e["group"])), esc(s(&e["subject"])), esc(s(&e["reason"])));
        }
        o += "</table></div>";
    }
    let c = &job.cleaning;
    let on = |b: bool| if b { "on" } else { "off" };
    let _ = write!(o, "<h2>How this was computed</h2><p>Continuous recordings: zero-phase Butterworth filter, high-pass {} Hz and low-pass {} Hz; sampling rate reduced to about {} Hz; bad-electrode detection with spherical-spline interpolation {}; blink-source subtraction {}; reference: {}{}; trials with any electrode beyond ±{} µV after baseline correction rejected. Saved epochs are used as they are.</p>",
        c.high_pass, c.low_pass, c.target_rate, on(c.interpolate_bad), on(c.remove_blinks), esc(&c.reference),
        if c.online_reference.is_empty() { String::new() } else { format!(" ({} restored)", esc(&c.online_reference)) }, c.reject_uv);
    let _ = write!(o, "<p>Each participant counts once. Within-group tests are paired t tests. Between-group tests are Welch t tests, preceded by Welch's ANOVA when there are three or more groups; pairwise cluster p values are then multiplied by the number of group pairs. FDR q corrects for all window tests of one comparison, not across comparisons or sessions. Clusters: |t| above the two-sided 5% level, neighbouring electrodes and time points after the baseline, maximum cluster mass, {} permutations, seed {}. A cluster p value supports a difference somewhere in the epoch; it does not establish the exact onset, offset or electrodes.</p>", job.permutations, job.seed);
    if job.corrected {
        o += "<p>Overlap correction (regression-based, as in the Unfold toolbox): one response kernel per kind of event, every 8 ms, stimuli from 0 to 1 s and key presses from −0.5 to 0.5 s, estimated together from the continuous recording by least squares with a small ridge; artifact stretches left out. From each accepted trial the estimated responses to the other events were subtracted, then trials were averaged with the same baseline as the plain averages. Responses to events that always follow each other at the same interval cannot be separated and were left together.</p>";
        for m in arr(&result["not_corrected"]) {
            let names: Vec<String> = arr(&m["subjects"]).iter().map(|v| esc(s(v))).collect();
            let _ = write!(o, "<p>{}: no correction was possible for {}, who are not in these results.</p>", esc(s(&m["session"])), names.join(", "));
        }
    }
    for session in &job.sessions {
        let d: Vec<String> = session.conditions.iter().filter(|c| c.delay_ms != 0.)
            .map(|c| format!("{} {:.0} ms", esc(&c.name), c.delay_ms)).collect();
        if !d.is_empty() {
            let _ = write!(o, "<p>{}: time zero was moved after the trigger to match when the stimulus appeared ({}).</p>", esc(&session.name), d.join(", "));
        }
    }
    o += "<p>If exclusions were decided after seeing group results, report the analysis with all participants as well.</p></html>";
    o
}

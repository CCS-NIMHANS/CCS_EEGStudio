//! Naming of EEG microstate maps by template maps from a file of the user, and flat positions.
//!
//! Own code (MIT). **No template maps are bundled.** The app reads an EEGLAB `.set` file that the
//! user has downloaded, such as `MetaMaps_2023_06.set`, the averaged template maps of 40 sets from
//! published studies (Koenig et al. 2024, Brain Topography 37:218-231,
//! doi:10.1007/s10548-023-00993-6). That file belongs to MICROSTATELAB (GPL) and must never be
//! copied into this repository, a test, or an installer.
//!
//! * The template solution with as many maps as the analysis has states is used. With more states
//!   than the largest solution, that one is used and the extra states are U1, U2, ...
//! * The class letters come from the file.
//! * Electrodes that the template also has are taken as they are. Others are interpolated with the
//!   spherical splines of the app (Perrin et al. 1989).
//! * All classes are assigned together so that the sum of r^4 is largest. The fourth power makes one
//!   strong match (r = 0.95) outweigh several weak ones, so a map that clearly belongs to a class
//!   keeps its letter. Chosen on simulated maps with noise, extra maps and absent classes. Polarity
//!   is ignored.

use crate::mat_v5::{self, MatValue};
use ccs_algorithm::eeg::{montage::lookup_electrode_pos, ransac::make_interpolation_matrix};
use nalgebra::DMatrix;
use std::path::Path;

/// Smallest |r| at which a learned map is given a class letter.
pub const MIN_CORRELATION: f64 = 0.5;

/// Name and signed correlation for one learned map.
#[derive(Debug, Clone, PartialEq)]
pub struct Match {
    pub class: String,
    pub map: usize,
    pub r: f64,
}

struct Solution {
    classes: Vec<String>,
    /// One row per class, one value per template electrode.
    maps: Vec<Vec<f64>>,
}

/// Template maps read from a file.
pub struct Templates {
    /// Lower-case names of each electrode, such as `t7` and `t3` for "T7/T3".
    names: Vec<Vec<String>>,
    /// Unit vectors: x to the right, y to the front, z up.
    directions: Vec<[f64; 3]>,
    /// Ordered by number of classes.
    solutions: Vec<Solution>,
}

impl Templates {
    /// Read `chanlocs` and `msinfo.MSMaps` of an EEGLAB dataset saved by MICROSTATELAB.
    pub fn load(path: &Path) -> Result<Self, String> {
        let bad = |what: &str| format!("{}: not a microstate template file ({what})", path.display());
        let mut top = mat_v5::load(path).map_err(|e| bad(&e))?;
        let mut take = |name: &str| -> Option<MatValue> {
            top.remove(name).or_else(|| top.get_mut("EEG")?.fields.get_mut(name)?.pop())
        };
        let channels = take("chanlocs").ok_or_else(|| bad("no chanlocs"))?;
        let info = take("msinfo").ok_or_else(|| bad("no msinfo"))?;
        let column = |v: &MatValue, field: &str| v.fields.get(field).cloned().unwrap_or_default();

        let names: Vec<Vec<String>> = column(&channels, "labels")
            .iter()
            .map(|l| l.text.to_lowercase().split('/').map(|p| p.trim().to_string()).collect())
            .collect();
        let axis = |field: &str| -> Vec<f64> {
            column(&channels, field).iter().map(|v| v.numeric.first().copied().unwrap_or(f64::NAN)).collect()
        };
        // EEGLAB: X to the nose, Y to the left ear, Z up.
        let (front, left, up) = (axis("X"), axis("Y"), axis("Z"));
        if names.len() < 4 || [&front, &left, &up].iter().any(|a| a.len() != names.len()) {
            return Err(bad("channel positions are missing"));
        }
        let mut directions = Vec::with_capacity(names.len());
        for i in 0..names.len() {
            let n = (front[i].powi(2) + left[i].powi(2) + up[i].powi(2)).sqrt();
            if !(n > 0.0) {
                return Err(bad("a channel has no position"));
            }
            directions.push([-left[i] / n, front[i] / n, up[i] / n]);
        }

        let mut solutions = Vec::new();
        for table in info.fields.get("MSMaps").into_iter().flatten() {
            let letters = table.fields.get("Labels");
            for (k, maps) in table.fields.get("Maps").into_iter().flatten().enumerate() {
                let count = maps.dims.first().copied().unwrap_or(0);
                if count == 0 || maps.numeric.len() != count * names.len() {
                    continue; // This number of classes has no solution.
                }
                let classes: Vec<String> = letters
                    .and_then(|l| l.get(k))
                    .and_then(|l| l.fields.get("cell"))
                    .map(|c| c.iter().map(|v| v.text.trim().to_string()).collect())
                    .unwrap_or_default();
                if classes.len() != count || classes.iter().any(String::is_empty) {
                    continue; // Maps without names cannot name others.
                }
                // MATLAB stores columns first: one column per electrode.
                let maps = (0..count)
                    .map(|c| (0..names.len()).map(|e| maps.numeric[e * count + c]).collect())
                    .collect();
                solutions.push(Solution { classes, maps });
            }
        }
        solutions.sort_by_key(|s| s.classes.len());
        if solutions.is_empty() {
            return Err(bad("no named maps"));
        }
        Ok(Self { names, directions, solutions })
    }

    fn solution_for(&self, states: usize) -> &Solution {
        self.solutions
            .iter()
            .find(|s| s.classes.len() >= states)
            .unwrap_or_else(|| self.solutions.last().unwrap())
    }

    /// Template values at the electrodes of a recording: which electrodes, and one row per class.
    fn at(&self, solution: &Solution, labels: &[String]) -> (Vec<usize>, Vec<Vec<f64>>) {
        let from = DMatrix::from_fn(self.directions.len(), 3, |r, c| self.directions[r][c]);
        let mut used = Vec::new();
        let mut rows = vec![Vec::new(); solution.maps.len()];
        for (i, label) in labels.iter().enumerate() {
            let name = label.trim().to_lowercase();
            if let Some(e) = self.names.iter().position(|n| n.contains(&name)) {
                rows.iter_mut().zip(&solution.maps).for_each(|(row, map)| row.push(map[e]));
            } else if let Some(d) = direction(label, labels) {
                let weights = make_interpolation_matrix(&from, &DMatrix::from_row_slice(1, 3, &d));
                for (row, map) in rows.iter_mut().zip(&solution.maps) {
                    row.push(map.iter().zip(weights.column(0).iter()).map(|(v, w)| v * w).sum());
                }
            } else {
                continue;
            }
            used.push(i);
        }
        (used, rows)
    }

    /// Give learned maps the class names of the templates. Pairs at or below [`MIN_CORRELATION`]
    /// stay unnamed. `None` when fewer than four electrodes have a position.
    pub fn name_maps(&self, maps: &[Vec<f64>], labels: &[String]) -> Option<Vec<Match>> {
        let solution = self.solution_for(maps.len());
        let (used, reference) = self.at(solution, labels);
        if used.len() < 4 || maps.iter().any(|m| m.len() != labels.len()) {
            return None;
        }
        let r: Vec<Vec<f64>> = reference
            .iter()
            .map(|t| {
                maps.iter()
                    .map(|m| correlation(t, &used.iter().map(|&i| m[i]).collect::<Vec<_>>()))
                    .collect()
            })
            .collect();
        let mut best = (-1.0, Vec::new());
        search(&r, &mut vec![false; maps.len()], &mut Vec::new(), 0.0, &mut best);
        Some(
            best.1
                .iter()
                .enumerate()
                .filter_map(|(c, m)| {
                    m.map(|m| Match { class: solution.classes[c].clone(), map: m, r: r[c][m] })
                })
                .collect(),
        )
    }
}

/// Weight of a pair in the assignment.
fn weight(r: f64) -> f64 {
    r.powi(4)
}

/// Try every assignment of classes (rows of `r`) to maps, leaving out branches that cannot win.
fn search(r: &[Vec<f64>], used: &mut [bool], now: &mut Vec<Option<usize>>, sum: f64, best: &mut (f64, Vec<Option<usize>>)) {
    let class = now.len();
    if class == r.len() {
        if sum > best.0 {
            *best = (sum, now.clone());
        }
        return;
    }
    let possible: f64 = r[class..].iter().map(|row| row.iter().fold(0.0, |m: f64, v| m.max(weight(*v)))).sum();
    if sum + possible <= best.0 {
        return;
    }
    let mut order: Vec<usize> = (0..used.len()).filter(|&m| !used[m] && r[class][m].abs() > MIN_CORRELATION).collect();
    order.sort_by(|a, b| r[class][*b].abs().total_cmp(&r[class][*a].abs()));
    for map in order {
        used[map] = true;
        now.push(Some(map));
        search(r, used, now, sum + weight(r[class][map]), best);
        now.pop();
        used[map] = false;
    }
    now.push(None);
    search(r, used, now, sum, best);
    now.pop();
}

/// Unit vector from the head centre to an electrode. The vertical axis runs through Cz, and the
/// centre lies at the height of the ring Fpz-T7-Oz-T8.
fn direction(label: &str, all: &[String]) -> Option<[f64; 3]> {
    let fixed = |l: &str| lookup_electrode_pos(l, &[]);
    let cz = fixed("Cz")?;
    let ring = ["Fpz", "T7", "Oz", "T8"];
    let mut height = 0.0;
    for l in ring {
        height += fixed(l)?[2] / ring.len() as f64;
    }
    let p = lookup_electrode_pos(label, all)?;
    let v = [p[0] - cz[0], p[1] - cz[1], p[2] - height];
    let n = (v[0] * v[0] + v[1] * v[1] + v[2] * v[2]).sqrt();
    (n > 1e-9).then(|| [v[0] / n, v[1] / n, v[2] / n])
}

/// Position in a flat head seen from above, nose up, right side on the right. Cz is (0, 0); the
/// ring Fpz-T7-Oz-T8 has radius 1. `None` for a label without a known position.
pub fn flat_position(label: &str, all: &[String]) -> Option<[f64; 2]> {
    let d = direction(label, all)?;
    let across = (d[0] * d[0] + d[1] * d[1]).sqrt();
    if across < 1e-9 {
        return Some([0.0, 0.0]);
    }
    let radius = across.atan2(d[2]) / std::f64::consts::FRAC_PI_2;
    Some([radius * d[0] / across, radius * d[1] / across])
}

fn correlation(a: &[f64], b: &[f64]) -> f64 {
    let n = a.len() as f64;
    let (ma, mb) = (a.iter().sum::<f64>() / n, b.iter().sum::<f64>() / n);
    let (mut ab, mut aa, mut bb) = (0.0, 0.0, 0.0);
    for (x, y) in a.iter().zip(b) {
        ab += (x - ma) * (y - mb);
        aa += (x - ma).powi(2);
        bb += (y - mb).powi(2);
    }
    if aa * bb > 0.0 { ab / (aa * bb).sqrt() } else { 0.0 }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn labels() -> Vec<String> {
        "Fp1 Fp2 F7 F3 Fz F4 F8 FC5 FC1 FC2 FC6 T7 C3 Cz C4 T8 CP5 CP1 CP2 CP6 P7 P3 Pz P4 P8 O1 Oz O2"
            .split(' ')
            .map(str::to_string)
            .collect()
    }

    /// Two poles on the flat head. Made up for these tests: no published template is used.
    fn poles(l: &[String], plus: [f64; 2], minus: [f64; 2]) -> Vec<f64> {
        l.iter()
            .map(|x| {
                let p = flat_position(x, l).unwrap();
                let g = |c: [f64; 2]| (-((p[0] - c[0]).powi(2) + (p[1] - c[1]).powi(2)) / 0.5).exp();
                g(plus) - g(minus)
            })
            .collect()
    }

    const POLES: [([f64; 2], [f64; 2]); 5] = [
        ([0.6, 0.6], [-0.6, -0.6]),
        ([-0.6, 0.6], [0.6, -0.6]),
        ([0.0, 0.9], [0.0, -0.7]),
        ([0.0, 0.1], [0.0, -1.0]),
        ([-0.8, 0.0], [0.8, 0.0]),
    ];

    fn templates(electrodes: &[String]) -> Templates {
        let solution = |n: usize| Solution {
            classes: ["K", "L", "M", "N", "P"][..n].iter().map(|s| s.to_string()).collect(),
            maps: POLES[..n].iter().map(|(a, b)| poles(electrodes, *a, *b)).collect(),
        };
        Templates {
            names: electrodes.iter().map(|l| vec![l.to_lowercase()]).collect(),
            directions: electrodes.iter().map(|l| direction(l, electrodes).unwrap()).collect(),
            solutions: vec![solution(4), solution(5)],
        }
    }

    #[test]
    fn classes_are_found_in_any_order_and_polarity() {
        let l = labels();
        let map = |k: usize, sign: f64| -> Vec<f64> { poles(&l, POLES[k].0, POLES[k].1).iter().map(|v| v * sign).collect() };
        let found = templates(&l).name_maps(&[map(3, 1.0), map(1, -1.0), map(2, 1.0), map(0, -1.0)], &l).unwrap();
        let got: Vec<(&str, usize, bool)> = found.iter().map(|m| (m.class.as_str(), m.map, m.r > 0.0)).collect();
        assert_eq!(got, vec![("K", 3, false), ("L", 1, false), ("M", 2, true), ("N", 0, true)]);
        assert!(found.iter().all(|m| m.r.abs() > 0.999));
    }

    #[test]
    fn missing_electrodes_are_interpolated() {
        // The template lacks every electrode that the recording has, apart from the outer ring.
        let own: Vec<String> = "Fp1 Fp2 F7 F8 T7 T8 P7 P8 O1 O2 AF3 AF4 F1 F2 F5 F6 FC3 FC4 C1 C2 C5 C6 CP3 CP4 P1 P2 P5 P6 PO3 PO4"
            .split(' ')
            .map(str::to_string)
            .collect();
        let l = labels();
        let maps: Vec<Vec<f64>> = POLES.iter().map(|(a, b)| poles(&l, *a, *b)).collect();
        let found = templates(&own).name_maps(&maps, &l).unwrap();
        assert_eq!(found.iter().map(|m| m.map).collect::<Vec<_>>(), vec![0, 1, 2, 3, 4]);
        assert!(found.iter().all(|m| m.r > 0.97), "{found:?}");
    }

    #[test]
    fn solution_follows_the_number_of_states() {
        let l = labels();
        let t = templates(&l);
        let maps = |n: usize| -> Vec<Vec<f64>> {
            let mut m: Vec<Vec<f64>> = POLES.iter().map(|(a, b)| poles(&l, *a, *b)).collect();
            m.resize(n, vec![0.0; l.len()]);
            m
        };
        assert!(t.name_maps(&maps(4), &l).unwrap().iter().all(|m| m.class != "P"));
        assert_eq!(t.name_maps(&maps(5), &l).unwrap().len(), 5);
        assert_eq!(t.name_maps(&maps(20), &l).unwrap().len(), 5);
    }

    /// Filling every class must not take a clear match away.
    #[test]
    fn a_clear_match_keeps_its_letter() {
        let assign = |r: &[Vec<f64>]| {
            let mut best = (-1.0, Vec::new());
            search(r, &mut vec![false; r[0].len()], &mut Vec::new(), 0.0, &mut best);
            best.1
        };
        // Map 0 is K (0.96) and map 1 is L (0.96). Shifting all by one would name three maps badly.
        let shifted = vec![vec![0.96, 0.30, 0.61], vec![0.76, 0.96, 0.20], vec![0.10, 0.78, 0.30]];
        assert_eq!(assign(&shifted), vec![Some(0), Some(1), None]);
        // A small loss for K gives M a clear match, so both are named.
        let shared = vec![vec![0.73, 0.66], vec![0.96, 0.10]];
        assert_eq!(assign(&shared), vec![Some(1), Some(0)]);
    }

    #[test]
    fn unusable_input_gives_no_names() {
        let l = labels();
        assert!(templates(&l).name_maps(&[vec![0.0; 3]], &["x".into(), "y".into(), "z".into()]).is_none());
        assert!(templates(&l).name_maps(&[vec![1.0; 28]], &l).unwrap().is_empty());
        let file = std::env::temp_dir().join(format!("no-template-{}.set", std::process::id()));
        std::fs::write(&file, b"not a template").unwrap();
        assert!(Templates::load(&file).is_err());
        let _ = std::fs::remove_file(file);
    }

    /// Runs only when CCS_METAMAPS names the file that the user has downloaded.
    #[test]
    fn reads_the_original_file() {
        let Some(path) = std::env::var_os("CCS_METAMAPS") else { return };
        let t = Templates::load(Path::new(&path)).unwrap();
        let letters: Vec<String> = t.solutions.iter().map(|s| s.classes.concat()).collect();
        assert_eq!(letters, vec!["ABCD", "ABCDE", "ABCDEG", "ABCDEFG"]);
        // Every map must find itself, on template electrodes and on a usual 28-channel cap.
        for s in &t.solutions {
            let (used, rows) = t.at(s, &labels());
            assert_eq!(used.len(), 28);
            let found = t.name_maps(&rows, &labels()).unwrap();
            assert_eq!(found.iter().map(|m| m.class.clone()).collect::<Vec<_>>(), s.classes);
            assert!(found.iter().all(|m| m.r > 0.999_999));
        }
        // Left and right, front and back are read correctly.
        let at = |name: &str| t.directions[t.names.iter().position(|n| n.contains(&name.to_string())).unwrap()];
        assert!(at("t7")[0] < -0.8 && at("t8")[0] > 0.8 && at("oz")[1] < -0.8 && at("cz")[2] > 0.99);
        for l in labels() {
            let (a, b) = (at(&l.to_lowercase()), direction(&l, &[]).unwrap());
            assert!(a[0] * b[0] + a[1] * b[1] + a[2] * b[2] > 0.97, "{l} is misplaced");
        }
    }

    #[test]
    fn landmarks_are_where_they_belong() {
        let at = |l: &str| flat_position(l, &[]).unwrap();
        assert!(at("Cz")[0].abs() < 1e-9 && at("Cz")[1].abs() < 1e-9);
        assert!(at("Fz")[0].abs() < 0.02 && at("Fz")[1] > 0.4);
        assert!(at("Oz")[0].abs() < 0.02 && at("Oz")[1] < -0.9);
        assert!(at("C3")[0] < -0.4 && at("C4")[0] > 0.4);
        assert!(at("Fp1")[0] < 0.0 && at("Fp2")[0] > 0.0 && at("Fp1")[1] > 0.85);
        assert_eq!(at("T3"), at("T7"));
        assert!(flat_position("EKG", &[]).is_none());
    }
}

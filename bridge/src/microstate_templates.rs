//! Reference topographies for naming EEG microstate classes A-D, and flat scalp positions.
//!
//! Own code (MIT). No template data are bundled: each class is calculated from the field
//! orientation that is described for it in the literature.
//!
//! * Class orientations: Michel & Koenig (2018), NeuroImage 180:577-593,
//!   doi:10.1016/j.neuroimage.2017.11.062; Antonova et al. (2022), Neuroimage: Reports 2:100089.
//!   A right-frontal to left-posterior, B left-frontal to right-posterior, C frontal to
//!   occipital, D fronto-central to occipital.
//! * Field: the scalp potential of a dipole at the centre of concentric shells is proportional
//!   to the cosine of the angle between electrode and dipole direction, for any shell
//!   conductivities (standard volume-conductor theory). One direction therefore defines a map.
//! * Polarity is ignored, as usual for microstates.
//!
//! Only A-D are named. Published descriptions of further classes do not agree with each other,
//! so extra states are reported as U1, U2, ... instead of a class letter.

use ccs_algorithm::eeg::montage::lookup_electrode_pos;

/// Dipole directions of classes A-D: x to the right, y to the front, z up.
const CLASS_DIRECTIONS: [(&str, [f64; 3]); 4] = [
    ("A", [1.0, 1.0, 0.0]),
    ("B", [-1.0, 1.0, 0.0]),
    ("C", [0.0, 1.0, 0.0]),
    ("D", [0.0, 1.0, 1.0]),
];

/// Smallest |r| at which a learned map is given a class letter.
pub const MIN_CORRELATION: f64 = 0.5;

/// Name and signed correlation for one learned map.
#[derive(Debug, Clone, PartialEq)]
pub struct Match {
    pub class: &'static str,
    pub map: usize,
    pub r: f64,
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

/// Give learned maps the letters A-D so that the summed |r| is as large as possible. Pairs at or
/// below [`MIN_CORRELATION`] stay unnamed. `None` when fewer than four electrodes have a position.
pub fn name_maps(maps: &[Vec<f64>], labels: &[String]) -> Option<Vec<Match>> {
    let located: Vec<(usize, [f64; 3])> = labels
        .iter()
        .enumerate()
        .filter_map(|(i, l)| direction(l, labels).map(|d| (i, d)))
        .collect();
    if located.len() < 4 || maps.iter().any(|m| m.len() != labels.len()) {
        return None;
    }
    let r: Vec<Vec<f64>> = CLASS_DIRECTIONS
        .iter()
        .map(|(_, q)| {
            let reference: Vec<f64> =
                located.iter().map(|(_, d)| d[0] * q[0] + d[1] * q[1] + d[2] * q[2]).collect();
            maps.iter()
                .map(|m| correlation(&reference, &located.iter().map(|(i, _)| m[*i]).collect::<Vec<_>>()))
                .collect()
        })
        .collect();

    fn search(r: &[Vec<f64>], class: usize, used: &mut [bool], now: &mut Vec<Option<usize>>, sum: f64, best: &mut (f64, Vec<Option<usize>>)) {
        if class == r.len() {
            if sum > best.0 {
                *best = (sum, now.clone());
            }
            return;
        }
        for map in 0..used.len() {
            let fit = r[class][map].abs();
            if !used[map] && fit > MIN_CORRELATION {
                used[map] = true;
                now.push(Some(map));
                search(r, class + 1, used, now, sum + fit, best);
                now.pop();
                used[map] = false;
            }
        }
        now.push(None);
        search(r, class + 1, used, now, sum, best);
        now.pop();
    }
    let mut best = (-1.0, Vec::new());
    search(&r, 0, &mut vec![false; maps.len()], &mut Vec::new(), 0.0, &mut best);
    Some(
        best.1
            .iter()
            .enumerate()
            .filter_map(|(c, m)| m.map(|m| Match { class: CLASS_DIRECTIONS[c].0, map: m, r: r[c][m] }))
            .collect(),
    )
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
    /// Two Gaussian poles on the flat head: a shape that is not built from the reference formula.
    fn poles(plus: [f64; 2], minus: [f64; 2]) -> Vec<f64> {
        let l = labels();
        l.iter()
            .map(|x| {
                let p = flat_position(x, &l).unwrap();
                let g = |c: [f64; 2]| (-((p[0] - c[0]).powi(2) + (p[1] - c[1]).powi(2)) / 0.5).exp();
                g(plus) - g(minus)
            })
            .collect()
    }

    #[test]
    fn classes_are_recognised_in_any_order_and_polarity() {
        let a = poles([0.6, 0.6], [-0.6, -0.6]);
        let b = poles([-0.6, 0.6], [0.6, -0.6]);
        let c = poles([0.0, 0.9], [0.0, -0.7]);
        let d = poles([0.0, 0.3], [0.0, -1.0]);
        let flip = |m: &Vec<f64>| m.iter().map(|v| -v).collect::<Vec<f64>>();
        let found = name_maps(&[d.clone(), flip(&b), c.clone(), flip(&a)], &labels()).unwrap();
        let names: Vec<(&str, usize)> = found.iter().map(|m| (m.class, m.map)).collect();
        assert_eq!(names, vec![("A", 3), ("B", 1), ("C", 2), ("D", 0)]);
        assert!(found.iter().all(|m| m.r.abs() > 0.8), "{found:?}");
        assert!(found[0].r < 0.0 && found[1].r < 0.0 && found[2].r > 0.0 && found[3].r > 0.0);
    }

    #[test]
    fn unlike_maps_stay_unnamed() {
        // Left against right, and centre against rim, resemble none of the four classes.
        let side = poles([-0.8, 0.0], [0.8, 0.0]);
        let found = name_maps(&[side.clone(), side], &labels()).unwrap();
        assert!(found.len() <= 2);
        assert!(found.iter().all(|m| m.class == "A" || m.class == "B"));
        assert!(name_maps(&[vec![0.0; 3]], &["x".into(), "y".into(), "z".into()]).is_none());
        assert!(name_maps(&[vec![1.0; 28]], &labels()).unwrap().is_empty());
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

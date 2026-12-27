//! Blind Source Separation by Canonical Correlation Analysis (BSS-CCA; De Clercq et al., 2006).
//!
//! Source: mne-denoise (BSD-3-Clause), https://github.com/mne-tools/mne-denoise

use crate::linalg::*;
use nalgebra::DMatrix;

pub type Chans = Vec<Vec<f64>>;

fn to_mat(x: &Chans) -> Mat {
    let (c, n) = (x.len(), x[0].len());
    DMatrix::from_fn(c, n, |i, j| x[i][j])
}

fn to_chans(m: &Mat) -> Chans {
    (0..m.nrows()).map(|i| m.row(i).iter().cloned().collect()).collect()
}

pub struct Cca {
    /// c x k canonical weights for X (unit-variance variates).
    pub a: Mat,
    pub b: Mat,
    /// Canonical correlations, descending.
    pub r: Vec<f64>,
}

/// Whitening basis W (n x k) with W' C W = I, dropping directions with eigenvalue < rel * max.
fn whitener(c: &Mat, rel: f64) -> Mat {
    let (vals, vecs) = sym_eig_sorted_asc(c);
    let n = vals.len();
    let mx = vals[n - 1].max(0.0);
    let keep: Vec<usize> = (0..n).filter(|&i| vals[i] > rel * mx && vals[i] > 0.0).rev().collect();
    DMatrix::from_fn(n, keep.len(), |r, k| vecs[(r, keep[k])] / vals[keep[k]].sqrt())
}

/// Canonical correlation analysis of X (c x n) and Y (d x n), columns are samples. Inputs are centred internally.
pub fn cca(x: &Mat, y: &Mat) -> Result<Cca, String> {
    if x.ncols() != y.ncols() || x.ncols() < 3 {
        return Err("cca: need the same number (>2) of samples".into());
    }
    let n = x.ncols() as f64;
    let xc = x - row_means(x) * DMatrix::from_element(1, x.ncols(), 1.0);
    let yc = y - row_means(y) * DMatrix::from_element(1, y.ncols(), 1.0);
    let cxx = &xc * xc.transpose() / (n - 1.0);
    let cyy = &yc * yc.transpose() / (n - 1.0);
    let cxy = &xc * yc.transpose() / (n - 1.0);
    let wx = whitener(&cxx, 1e-12);
    let wy = whitener(&cyy, 1e-12);
    if wx.ncols() == 0 || wy.ncols() == 0 {
        return Err("cca: degenerate (zero-variance) input".into());
    }
    let m = wx.transpose() * cxy * &wy;
    let svd = m.svd(true, true);
    let u = svd.u.unwrap();
    let vt = svd.v_t.unwrap();
    let k = wx.ncols().min(wy.ncols());
    let a = &wx * u.columns(0, k);
    let b = &wy * vt.transpose().columns(0, k);
    let r: Vec<f64> = (0..k).map(|i| svd.singular_values[i].min(1.0)).collect();
    Ok(Cca { a, b, r })
}

#[derive(Clone, Debug)]
pub struct BssCcaOpts {
    pub lag: usize,
    pub n_remove: Option<usize>,
    pub rho_threshold: Option<f64>,
}

impl Default for BssCcaOpts {
    fn default() -> Self {
        BssCcaOpts { lag: 1, n_remove: None, rho_threshold: Some(0.9) }
    }
}

pub struct BssCcaReport {
    pub rho: Vec<f64>,
    pub removed: usize,
    pub sources: Mat,
}

/// Muscle suppression by canonical correlation between x(t) and x(t-lag); low-autocorrelation sources are removed.
pub fn bss_cca(x: &Chans, o: &BssCcaOpts) -> Result<(Chans, BssCcaReport), String> {
    let m = to_mat(x);
    let (c, t) = (m.nrows(), m.ncols());
    if o.lag == 0 || t <= o.lag + c {
        return Err("bss_cca: lag must be >=1 and the recording longer than lag + channels".into());
    }
    if o.n_remove.is_none() == o.rho_threshold.is_none() {
        return Err("bss_cca: set exactly one of n_remove / rho_threshold".into());
    }
    let mean = row_means(&m);
    let xc = &m - &mean * DMatrix::from_element(1, t, 1.0);
    let x1 = xc.columns(o.lag, t - o.lag).into_owned();
    let x0 = xc.columns(0, t - o.lag).into_owned();
    let cc = cca(&x1, &x0)?;
    let k = cc.r.len();
    let s = cc.a.transpose() * &xc; // k x t
    let keep: Vec<usize> = if let Some(nr) = o.n_remove {
        (0..k.saturating_sub(nr)).collect()
    } else {
        let th = o.rho_threshold.unwrap();
        (0..k).filter(|&i| cc.r[i] >= th).collect()
    };
    let mixing = pinv(&cc.a.transpose()); // c x k
    let mut out: Mat = DMatrix::zeros(c, t);
    for &i in &keep {
        out += mixing.column(i) * s.row(i);
    }
    out += &mean * DMatrix::from_element(1, t, 1.0);
    Ok((to_chans(&out), BssCcaReport { rho: cc.r, removed: k - keep.len(), sources: s }))
}

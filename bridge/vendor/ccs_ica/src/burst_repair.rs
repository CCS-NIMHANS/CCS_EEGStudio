//! Clean-room implementation of standard (Euclidean) Artifact Subspace Reconstruction (ASR)
//! for multichannel EEG matrices shaped `channels x samples` (assumed high-passed at 1 Hz).
//!
//! # Literature Sources & Implementation Choices
//!
//! Every step cites the paper and section from which it is derived; details left unspecified
//! by the papers are explicitly marked **(own choice)**:
//!
//! 1. **Calibration clean-window selection**
//!    - *Sources*: Mullen et al. (2015), *IEEE Trans. Biomed. Eng.* 62(11):2553–2567, Section II.B
//!      (reference data `X_c` heuristically extracted from a longer recording); Miyakoshi (2023),
//!      *SLEEP* 46(12):zsad241, p. 2 (up to 7.5% of channels allowed to contain outlier values
//!      within a retained calibration window).
//!    - *(Own choice)*: Split each trial independently (never bridging trial boundaries) into
//!      50%-overlapping windows of length `window_sec` (default 0.5 s). For each channel, compute
//!      the window RMS amplitude, its median, and its Gaussian-consistent MAD
//!      (`1.482602218505602 * MAD`). Mark a channel-window as an outlier when its robust z-score
//!      falls outside `[calib_z_low, calib_z_high]` (default `[-3.5, 5.5]`, rejecting both
//!      dropouts and positive-skewed amplitude bursts). Retain windows with at most
//!      `floor(max_bad_channel_fraction * Q)` outlier channels (default `0.075`). If fewer than
//!      3 windows pass, fall back to the cleanest 25% of windows (at least 1) ranked by outlier
//!      channel count and then by max positive z-score. Channels whose MAD is zero (flat
//!      channels) contribute zero z-score unless their RMS deviates from the median.
//!
//! 2. **Robust reference covariance**
//!    - *Sources*: Mullen et al. (2015), Section II.B & Blum et al. (2019),
//!      *Front. Hum. Neurosci.* 13:141, Materials and Methods ("The Original ASR Algorithm...")
//!      ($l_1$-median / geometric median of covariance matrices).
//!    - *(Own choice)*: Compute uncentered window second-moment matrices
//!      `S_i = (1 / L_i) * X_i * X_i^T` (appropriate for 1 Hz high-passed EEG and directly
//!      consistent with window RMS^2). Compute the Frobenius-norm geometric median
//!      `C = argmin_U sum_i ||S_i - U||_F` via smoothed Weiszfeld iteration with weights
//!      `w_i = 1 / sqrt(||S_i - U||_F^2 + eps^2)`, `eps = 1e-12 * max(1, ||U_0||_F)`,
//!      `max_iter = 200`, and relative step tolerance `1e-6`. Because each iterate is a convex
//!      combination of symmetric positive semi-definite (PSD) matrices, `C` remains symmetric PSD.
//!      If fewer than 1 clean window exists (empty input), return an explicit error.
//!
//! 3. **Mixing matrix, component directions, and per-component thresholds**
//!    - *Sources*: Mullen et al. (2015), Section II.B & Fig. 3; Blum et al. (2019), Materials
//!      and Methods; Miyakoshi (2023), p. 1.
//!      From `C = W * diag(lambda) * W^T`, form the mixing matrix `M_bar = C^{1/2}`. Obtain
//!      reference component directions `W = [w_1, ..., w_Q]` (eigenvectors of `C`). For each
//!      component, estimate robust mean `m_k` and SD `s_k` of short-window RMS amplitudes, set
//!      `z_k = m_k + cutoff * s_k`, build threshold matrix `Z = diag(z) * W^T`, and evaluate
//!      the direction-dependent variance threshold `t(v) = ||Z * v||_2^2`.
//!    - *Note on cutoff*: Mullen et al. (2015) Section II.B reports `5..7`; Miyakoshi (2023)
//!      notes `10..30`; Chang et al. (2020) abstract recommends `20..30`. Default here is `20.0`
//!      **(own choice aligned with Chang et al. 2020)**.
//!    - *(Own choice)*: Zero eigenvalues of `C` satisfying `lambda_k <= 1e-12 * lambda_max`
//!      before taking `sqrt`, preventing `sqrt(eps_mach) ~ 1e-8` nullspace ghosts on rank-
//!      deficient data. Compute component window RMS directly from the clean-window covariances
//!      via `r_{k,i} = sqrt(max(0, w_k^T * S_i * w_k))`, and use median and Gaussian-consistent
//!      MAD (`1.482602218505602 * MAD`) across clean windows for `m_k` and `s_k` (rather than
//!      the unspecified truncated exponential power MAP estimator mentioned in Mullen et al.
//!      2015 Section II.B).
//!
//! 4. **Spectral reweighting filter**
//!    - *Source*: Mullen et al. (2015), Section II.B mentions an optional 8th-order IIR
//!      reweighting filter without publishing its coefficients.
//!    - *(Own choice)*: Omitted, because inputs are already high-passed at 1 Hz.
//!
//! 5. **Sliding-window PCA, artifact detection, and subspace reconstruction**
//!    - *Sources*: Mullen et al. (2015), Section II.B & Fig. 3; Blum et al. (2019), Materials
//!      and Methods p. 3–4 (`max_dims = 0.66`); Miyakoshi (2023), p. 1.
//!      In each short sliding window `X` of length `window_sec` (default 0.5 s), compute PCA
//!      eigenvectors `V = [v_1, ..., v_Q]` and component variances `sigma_k` (eigenvalues of the
//!      window covariance). Reject component `k` when `sigma_k > t(v_k)`. Form projected mixing
//!      matrix `M = V^T * M_bar`, mask out rejected rows of `M` via diagonal indicator `U`
//!      (written `M o U` in Mullen et al. 2015, i.e., retaining rows of clean components
//!      `V_clean^T * M_bar`), and apply the linear reconstruction operator:
//!      `R = M_bar * (M_clean)^+ * V_clean^T` (equivalently `M_bar * (M o U)^+ * V^T` when
//!      writing `M_bar = V * M`).
//!    - *Algebraic note*: Mullen et al. (2015) Section II.B defines `M = V^T * M_bar` and writes
//!      `R = V * M * (M o U)^+ * V^T`; since `V` is orthogonal (`V * V^T = I`),
//!      `V * M = V * V^T * M_bar = M_bar`, matching `X_clean = M_bar * (V_clean^T * M_bar)^+ * V_clean^T * X`
//!      in Blum et al. (2019) p. 3 and Miyakoshi (2023) p. 1.
//!    - *(Own choice)*: Evaluate windows centered at grid points spaced by `step_sec` (default
//!      0.1 s), always including `0` and `T - 1` and clamped strictly inside `[0, T)`. Compute
//!      each window covariance directly as `Sigma_g = (1 / N) * X_g * X_g^T` (no running-sum
//!      drift). Guard the threshold comparison with a relative tolerance and tiny variance floor:
//!      `sigma_k > t(v_k) * (1 + 1e-12) + 1e-24 * max(1, max_eig)` so flat/nullspace zero
//!      components never trigger false rejection. Cap the number of rejected components at
//!      `max_reject = floor(max_dims * Q).clamp(1, Q)`, choosing those with the largest excess
//!      ratio `sigma_k / max(t(v_k), var_floor)`. Use an SVD pseudoinverse with relative
//!      singular-value cutoff `1e-6 * smax` for low-rank stability. Return `I_Q` when no
//!      component is rejected and `0` when all components are rejected.
//!
//! 6. **Smooth blending between update operators**
//!    - *Source*: Mullen et al. (2015), Section II.B (raised-cosine blend `R_tilde` between
//!      consecutive operators `R_g` and `R_{g+1}`).
//!    - *(Own choice)*: For sample `t` in `[p_g, p_{g+1}]`, set
//!      `u = (t - p_g) / (p_{g+1} - p_g)` and `b = 0.5 * (1 - cos(pi * u))`, and output
//!      `(1 - b) * (R_g * x(t)) + b * (R_{g+1} * x(t))` (skipping matrix products when both
//!      operators are the identity).
//!
//! 7. **Reject mode**
//!    - *(Own choice)*: The papers describe continuous subspace reconstruction. For "reject"
//!      mode, evaluate every grid window without the `max_dims` cap and mark a window as
//!      contaminated if any component exceeds its threshold. Each grid point `p_g` owns its
//!      Voronoi span `[mid(p_{g-1}, p_g), mid(p_g, p_{g+1}))` clipped to `[0, T)`; all samples
//!      in the Voronoi span of a contaminated window are marked `true` (drop) in the returned
//!      boolean mask.
//!
//! 8. **Multi-trial handling**
//!    - Calibration collects clean windows strictly within each trial and never bridges two
//!      trials. Repair and rejection process each trial independently so bursts cannot bleed
//!      across trial boundaries.

use std::f64::consts::PI;

use nalgebra::{DMatrix, DVector};

use crate::linalg::{self, Mat};

/// Consistent scale factor converting Median Absolute Deviation (MAD) to Gaussian SD:
/// `1 / Phi^{-1}(0.75)`.
const MAD_TO_SD: f64 = 1.482_602_218_505_602;

/// Relative eigenvalue threshold below which reference covariance eigenvalues are treated as zero.
const EIG_ZERO_REL_TOL: f64 = 1e-12;

/// Relative singular-value threshold for the truncated Moore-Penrose pseudoinverse.
const PINV_REL_TOL: f64 = 1e-6;

/// Relative tolerance on variance threshold comparisons to suppress floating-point chatter.
const THRESH_REL_TOL: f64 = 1e-12;

/// Absolute variance floor factor multiplying `max(1.0, max_eig)` to ignore flat/nullspace noise.
const VAR_FLOOR_SCALE: f64 = 1e-24;

/// Maximum Weiszfeld iterations for the Frobenius geometric median of window covariances.
const GEOMED_MAX_ITER: usize = 200;

/// Relative Frobenius convergence tolerance for the geometric median iteration.
const GEOMED_REL_TOL: f64 = 1e-6;

/// Minimum number of windows passing the calibration z-score filter before fallback triggers.
const MIN_CLEAN_WINDOWS: usize = 3;

/// Operating mode for burst repair.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BurstMode {
    /// Reconstruct contaminated subspaces in place; output matches input length.
    Correct,
    /// Leave signal unmodified and return a per-sample boolean mask (`true` = drop).
    Reject,
}

/// Configuration parameters for standard (Euclidean) burst repair.
#[derive(Debug, Clone, PartialEq)]
pub struct BurstRepairConfig {
    /// Sampling rate in Hz.
    pub srate: f64,
    /// Component amplitude threshold multiplier in robust SD units (default `20.0`).
    pub cutoff: f64,
    /// Sliding analysis and calibration window length in seconds (default `0.5`).
    pub window_sec: f64,
    /// Update spacing between sliding-window operators in seconds (default `0.1`).
    pub step_sec: f64,
    /// Maximum fraction of channels reconstructed per window in `Correct` mode (default `0.66`).
    pub max_dims: f64,
    /// Maximum fraction of outlier channels allowed in a calibration window (default `0.075`).
    pub max_bad_channel_fraction: f64,
    /// Lower robust z-score bound for calibration channel-window RMS (default `-3.5`).
    pub calib_z_low: f64,
    /// Upper robust z-score bound for calibration channel-window RMS (default `5.5`).
    pub calib_z_high: f64,
    /// Output mode (`Correct` or `Reject`).
    pub mode: BurstMode,
}

impl BurstRepairConfig {
    /// Create a default configuration for the given sampling rate in Hz.
    pub fn new(srate: f64) -> Self {
        Self {
            srate,
            cutoff: 20.0,
            window_sec: 0.5,
            step_sec: 0.1,
            max_dims: 0.66,
            max_bad_channel_fraction: 0.075,
            calib_z_low: -3.5,
            calib_z_high: 5.5,
            mode: BurstMode::Correct,
        }
    }

    /// Validate configuration parameters.
    pub fn validate(&self) -> Result<(), String> {
        if !self.srate.is_finite() || self.srate <= 0.0 {
            return Err(format!("burst_repair: invalid srate {}", self.srate));
        }
        if !self.cutoff.is_finite() || self.cutoff <= 0.0 {
            return Err(format!("burst_repair: invalid cutoff {}", self.cutoff));
        }
        if !self.window_sec.is_finite() || self.window_sec <= 0.0 {
            return Err(format!(
                "burst_repair: invalid window_sec {}",
                self.window_sec
            ));
        }
        if !self.step_sec.is_finite() || self.step_sec <= 0.0 {
            return Err(format!("burst_repair: invalid step_sec {}", self.step_sec));
        }
        if !self.max_dims.is_finite() || self.max_dims <= 0.0 || self.max_dims > 1.0 {
            return Err(format!("burst_repair: invalid max_dims {}", self.max_dims));
        }
        if !self.max_bad_channel_fraction.is_finite()
            || self.max_bad_channel_fraction < 0.0
            || self.max_bad_channel_fraction >= 1.0
        {
            return Err(format!(
                "burst_repair: invalid max_bad_channel_fraction {}",
                self.max_bad_channel_fraction
            ));
        }
        if !self.calib_z_low.is_finite()
            || !self.calib_z_high.is_finite()
            || self.calib_z_low >= self.calib_z_high
        {
            return Err(format!(
                "burst_repair: invalid calibration z-bounds [{}, {}]",
                self.calib_z_low, self.calib_z_high
            ));
        }
        Ok(())
    }
}

/// Fitted reference model produced by calibration.
#[derive(Debug, Clone)]
pub struct BurstModel {
    /// Number of channels `Q`.
    pub n_channels: usize,
    /// Robust reference covariance matrix `C` (`Q x Q`, symmetric PSD).
    pub covariance: Mat,
    /// Reference mixing matrix `M_bar = C^{1/2}` (`Q x Q`, symmetric PSD).
    pub mixing: Mat,
    /// Reference PCA eigenvector matrix `W` (`Q x Q`, columns are component directions).
    pub components: Mat,
    /// Robust mean (median) of window RMS amplitude for each reference component.
    pub comp_mean: Vec<f64>,
    /// Robust SD (`1.482602218505602 * MAD`) of window RMS amplitude for each reference component.
    pub comp_sd: Vec<f64>,
    /// Threshold matrix `Z = diag(comp_mean + cutoff * comp_sd) * W^T` (`Q x Q`).
    pub threshold_matrix: Mat,
    /// Cutoff multiplier used to construct `threshold_matrix`.
    pub cutoff: f64,
    /// Largest eigenvalue of `covariance`.
    pub max_eig: f64,
    /// Number of calibration windows selected as clean.
    pub n_clean_windows: usize,
    /// Total number of calibration windows examined.
    pub n_total_windows: usize,
}

impl BurstModel {
    /// Return a copy of this model with `threshold_matrix` rebuilt for a new `cutoff`.
    pub fn with_cutoff(&self, cutoff: f64) -> Result<Self, String> {
        if !cutoff.is_finite() || cutoff <= 0.0 {
            return Err(format!("burst_repair: invalid cutoff {}", cutoff));
        }
        let mut cloned = self.clone();
        cloned.cutoff = cutoff;
        cloned.threshold_matrix =
            build_threshold_matrix(&self.components, &self.comp_mean, &self.comp_sd, cutoff);
        Ok(cloned)
    }
}

/// Output of [`apply_burst_repair`] on a single continuous segment.
#[derive(Debug, Clone)]
pub enum BurstRepairOutput {
    /// Reconstructed data with the same dimensions as the input.
    Corrected { data: Mat, model: BurstModel },
    /// Per-sample boolean drop mask (`true` = drop sample).
    Rejected {
        drop_mask: Vec<bool>,
        model: BurstModel,
    },
}

/// Output of [`apply_burst_repair_trials`] across multiple independent trials.
#[derive(Debug, Clone)]
pub enum TrialBurstRepairOutput {
    /// Reconstructed trials matching input dimensions and order.
    Corrected {
        trials: Vec<Mat>,
        model: BurstModel,
    },
    /// Per-trial boolean drop masks (`true` = drop sample).
    Rejected {
        drop_masks: Vec<Vec<bool>>,
        model: BurstModel,
    },
}

/// Fit a calibration reference model from a single `channels x samples` segment.
pub fn fit_reference(data: &Mat, cfg: &BurstRepairConfig) -> Result<BurstModel, String> {
    fit_reference_trials(&[data], cfg)
}

/// Fit a calibration reference model from one or more independent `channels x samples` trials.
///
/// Calibration windows are extracted strictly inside each trial and never bridge trial boundaries.
pub fn fit_reference_trials(trials: &[&Mat], cfg: &BurstRepairConfig) -> Result<BurstModel, String> {
    cfg.validate()?;
    if trials.is_empty() {
        return Err("burst_repair: cannot calibrate on zero trials".to_string());
    }
    let n_ch = trials[0].nrows();
    if n_ch == 0 {
        return Err("burst_repair: cannot calibrate with zero channels".to_string());
    }
    for (ti, trial) in trials.iter().enumerate() {
        if trial.nrows() != n_ch {
            return Err(format!(
                "burst_repair: trial {} has {} channels, expected {}",
                ti,
                trial.nrows(),
                n_ch
            ));
        }
        check_finite(trial, "calibration trial")?;
    }

    let win_len = (cfg.window_sec * cfg.srate).round().max(1.0) as usize;
    let step_len = (win_len / 2).max(1);

    // Collect per-trial non-bridging calibration windows.
    let mut windows: Vec<(&Mat, usize, usize)> = Vec::new();
    for trial in trials {
        let t_len = trial.ncols();
        if t_len == 0 {
            continue;
        }
        if t_len <= win_len {
            windows.push((trial, 0, t_len));
            continue;
        }
        let mut start = 0usize;
        while start + win_len <= t_len {
            windows.push((trial, start, start + win_len));
            start += step_len;
        }
        // Include a trailing window if the tail was not covered exactly.
        let last_end = windows.last().map(|w| w.2).unwrap_or(0);
        if last_end < t_len {
            windows.push((trial, t_len - win_len, t_len));
        }
    }

    let n_total = windows.len();
    if n_total == 0 {
        return Err("burst_repair: no samples available for calibration".to_string());
    }

    // Per-window, per-channel RMS amplitudes: rms_per_ch[ch][win].
    let mut rms_per_ch: Vec<Vec<f64>> = vec![Vec::with_capacity(n_total); n_ch];
    for &(trial, s, e) in &windows {
        let len = (e - s) as f64;
        for ch in 0..n_ch {
            let mut sum_sq = 0.0;
            for t in s..e {
                let v = trial[(ch, t)];
                sum_sq += v * v;
            }
            rms_per_ch[ch].push((sum_sq / len).sqrt());
        }
    }

    // Robust median and MAD per channel across all candidate windows.
    let mut ch_med = vec![0.0; n_ch];
    let mut ch_sd = vec![0.0; n_ch];
    for ch in 0..n_ch {
        let (m, s) = median_and_mad_sd(&rms_per_ch[ch]);
        ch_med[ch] = m;
        ch_sd[ch] = s;
    }

    let max_bad_ch = ((cfg.max_bad_channel_fraction * n_ch as f64).floor()) as usize;
    let mut bad_counts = vec![0usize; n_total];
    let mut max_pos_z = vec![0.0_f64; n_total];
    let mut clean_idx: Vec<usize> = Vec::new();

    for wi in 0..n_total {
        let mut bad = 0usize;
        let mut worst_z = 0.0_f64;
        for ch in 0..n_ch {
            let rms = rms_per_ch[ch][wi];
            let med = ch_med[ch];
            let sd = ch_sd[ch];
            let z = if sd > 0.0 {
                (rms - med) / sd
            } else if med > 0.0 {
                let rel = (rms - med) / med;
                if rel.abs() > 1e-9 {
                    if rel > 0.0 { f64::INFINITY } else { f64::NEG_INFINITY }
                } else {
                    0.0
                }
            } else if rms > 0.0 {
                f64::INFINITY
            } else {
                0.0
            };
            if z < cfg.calib_z_low || z > cfg.calib_z_high {
                bad += 1;
            }
            if z > worst_z {
                worst_z = z;
            }
        }
        bad_counts[wi] = bad;
        max_pos_z[wi] = worst_z;
        if bad <= max_bad_ch {
            clean_idx.push(wi);
        }
    }

    // Fallback: if fewer than MIN_CLEAN_WINDOWS passed, pick the cleanest 25% (at least 1).
    if clean_idx.len() < MIN_CLEAN_WINDOWS.min(n_total) {
        let mut order: Vec<usize> = (0..n_total).collect();
        order.sort_by(|&a, &b| {
            bad_counts[a]
                .cmp(&bad_counts[b])
                .then_with(|| max_pos_z[a].total_cmp(&max_pos_z[b]))
        });
        let keep = ((n_total as f64 * 0.25).ceil() as usize)
            .max(1)
            .min(n_total);
        clean_idx = order[..keep].to_vec();
    }

    // Compute uncentered second-moment matrices for selected clean windows.
    let mut covs: Vec<Mat> = Vec::with_capacity(clean_idx.len());
    for &wi in &clean_idx {
        let (trial, s, e) = windows[wi];
        covs.push(window_second_moment(trial, s, e));
    }

    // Robust reference covariance via Frobenius-norm geometric median (smoothed Weiszfeld).
    let cov = geometric_median_sym(&covs);

    // Symmetric eigendecomposition of reference covariance (ascending eigenvalues).
    let (mut vals, vecs) = linalg::sym_eig_sorted_asc(&cov);
    let max_eig = vals.iter().copied().fold(0.0_f64, f64::max);
    let eig_cut = EIG_ZERO_REL_TOL * max_eig;
    for v in &mut vals {
        if *v <= eig_cut {
            *v = 0.0;
        }
    }

    // Mixing matrix M_bar = W * diag(sqrt(lambda_+)) * W^T.
    let mut d_sqrt = Mat::zeros(n_ch, n_ch);
    for k in 0..n_ch {
        d_sqrt[(k, k)] = vals[k].sqrt();
    }
    let mixing = sym_part(&(&vecs * d_sqrt * vecs.transpose()));

    // Per-component RMS amplitudes across clean windows: r_{k,i} = sqrt(max(0, w_k^T * S_i * w_k)).
    let n_clean = covs.len();
    let mut comp_mean = vec![0.0_f64; n_ch];
    let mut comp_sd = vec![0.0_f64; n_ch];
    let mut comp_rms = vec![0.0_f64; n_clean];

    for k in 0..n_ch {
        let wk = vecs.column(k);
        for (i, s_mat) in covs.iter().enumerate() {
            let var = quad_form_col(s_mat, &wk);
            comp_rms[i] = var.max(0.0).sqrt();
        }
        let (m, s) = median_and_mad_sd(&comp_rms);
        comp_mean[k] = m;
        comp_sd[k] = s;
    }

    let threshold_matrix = build_threshold_matrix(&vecs, &comp_mean, &comp_sd, cfg.cutoff);

    Ok(BurstModel {
        n_channels: n_ch,
        covariance: cov,
        mixing,
        components: vecs,
        comp_mean,
        comp_sd,
        threshold_matrix,
        cutoff: cfg.cutoff,
        max_eig,
        n_clean_windows: n_clean,
        n_total_windows: n_total,
    })
}

/// Repair bursts in a single `channels x samples` segment using a fitted [`BurstModel`].
pub fn repair_segment(
    data: &Mat,
    model: &BurstModel,
    cfg: &BurstRepairConfig,
) -> Result<Mat, String> {
    cfg.validate()?;
    validate_data_against_model(data, model)?;

    let n_ch = data.nrows();
    let n_samp = data.ncols();
    if n_samp == 0 {
        return Ok(data.clone());
    }
    if model.max_eig == 0.0 {
        return Ok(data.clone());
    }

    let active_model;
    let model = if (model.cutoff - cfg.cutoff).abs() > 0.0 {
        active_model = model.with_cutoff(cfg.cutoff)?;
        &active_model
    } else {
        model
    };

    let win_len = (cfg.window_sec * cfg.srate).round().max(1.0) as usize;
    let step_len = (cfg.step_sec * cfg.srate).round().max(1.0) as usize;
    let max_reject = ((cfg.max_dims * n_ch as f64).floor() as usize)
        .max(1)
        .min(n_ch);
    let var_floor = VAR_FLOOR_SCALE * model.max_eig.max(1.0);

    let grid = build_grid_points(n_samp, step_len);
    let mut ops: Vec<Option<Mat>> = Vec::with_capacity(grid.len());

    for &center in &grid {
        let (s, e) = centered_window(center, win_len, n_samp);
        let sigma = window_second_moment(data, s, e);
        let (vals, v_mat) = linalg::sym_eig_sorted_asc(&sigma);

        // Compute excess ratio for components exceeding their directional threshold.
        let mut bad: Vec<(usize, f64)> = Vec::new();
        for k in 0..n_ch {
            let vk = v_mat.column(k);
            let thresh = dir_threshold_sq(&model.threshold_matrix, &vk);
            let limit = thresh * (1.0 + THRESH_REL_TOL) + var_floor;
            if vals[k] > limit {
                let ratio = vals[k] / thresh.max(var_floor);
                bad.push((k, ratio));
            }
        }

        if bad.is_empty() {
            ops.push(None); // Identity fast path.
            continue;
        }

        // Cap the number of rejected components at max_reject, prioritizing worst excess ratio.
        if bad.len() > max_reject {
            bad.sort_by(|a, b| b.1.total_cmp(&a.1));
            bad.truncate(max_reject);
        }

        let mut is_bad = vec![false; n_ch];
        for &(k, _) in &bad {
            is_bad[k] = true;
        }

        let n_keep = n_ch - bad.len();
        if n_keep == 0 {
            ops.push(Some(Mat::zeros(n_ch, n_ch)));
            continue;
        }

        // V_clean has shape (n_ch x n_keep).
        let mut v_clean = Mat::zeros(n_ch, n_keep);
        let mut col = 0usize;
        for k in 0..n_ch {
            if !is_bad[k] {
                v_clean.set_column(col, &v_mat.column(k));
                col += 1;
            }
        }

        // R = M_bar * (V_clean^T * M_bar)^+ * V_clean^T
        let vct = v_clean.transpose();
        let m_clean = &vct * &model.mixing;
        let m_clean_pinv = pinv_rel(&m_clean, PINV_REL_TOL);
        let r = &model.mixing * m_clean_pinv * vct;
        ops.push(Some(r));
    }

    // Apply raised-cosine blended reconstruction across consecutive grid points.
    let mut out = data.clone();
    let mut buf_a = DVector::<f64>::zeros(n_ch);
    let mut buf_b = DVector::<f64>::zeros(n_ch);
    let mut x_vec = DVector::<f64>::zeros(n_ch);

    if grid.len() == 1 {
        if let Some(ref r0) = ops[0] {
            for t in 0..n_samp {
                for i in 0..n_ch {
                    x_vec[i] = data[(i, t)];
                }
                buf_a.gemv(1.0, r0, &x_vec, 0.0);
                for i in 0..n_ch {
                    out[(i, t)] = buf_a[i];
                }
            }
        }
        return Ok(out);
    }

    for g in 0..(grid.len() - 1) {
        let p0 = grid[g];
        let p1 = grid[g + 1];
        let op0 = ops[g].as_ref();
        let op1 = ops[g + 1].as_ref();

        if op0.is_none() && op1.is_none() {
            continue;
        }

        let span = (p1 - p0) as f64;
        // Include p1 only on the final interval so every sample is written exactly once.
        let end_t = if g + 1 == grid.len() - 1 { p1 + 1 } else { p1 };
        for t in p0..end_t {
            let u = (t - p0) as f64 / span;
            let b = 0.5 * (1.0 - (PI * u).cos());
            let a = 1.0 - b;

            for i in 0..n_ch {
                x_vec[i] = data[(i, t)];
            }
            match op0 {
                Some(r0) => buf_a.gemv(1.0, r0, &x_vec, 0.0),
                None => buf_a.copy_from(&x_vec),
            }
            match op1 {
                Some(r1) => buf_b.gemv(1.0, r1, &x_vec, 0.0),
                None => buf_b.copy_from(&x_vec),
            }
            for i in 0..n_ch {
                out[(i, t)] = a * buf_a[i] + b * buf_b[i];
            }
        }
    }

    Ok(out)
}

/// Detect burst-contaminated samples in a single `channels x samples` segment.
///
/// Returns a boolean vector of length `data.ncols()` where `true` indicates a sample to drop.
pub fn detect_burst_mask(
    data: &Mat,
    model: &BurstModel,
    cfg: &BurstRepairConfig,
) -> Result<Vec<bool>, String> {
    cfg.validate()?;
    validate_data_against_model(data, model)?;

    let n_ch = data.nrows();
    let n_samp = data.ncols();
    if n_samp == 0 {
        return Ok(Vec::new());
    }
    if model.max_eig == 0.0 {
        return Ok(vec![false; n_samp]);
    }

    let active_model;
    let model = if (model.cutoff - cfg.cutoff).abs() > 0.0 {
        active_model = model.with_cutoff(cfg.cutoff)?;
        &active_model
    } else {
        model
    };

    let win_len = (cfg.window_sec * cfg.srate).round().max(1.0) as usize;
    let step_len = (cfg.step_sec * cfg.srate).round().max(1.0) as usize;
    let var_floor = VAR_FLOOR_SCALE * model.max_eig.max(1.0);

    let grid = build_grid_points(n_samp, step_len);
    let mut mask = vec![false; n_samp];

    for (gi, &center) in grid.iter().enumerate() {
        let (s, e) = centered_window(center, win_len, n_samp);
        let sigma = window_second_moment(data, s, e);
        let (vals, v_mat) = linalg::sym_eig_sorted_asc(&sigma);

        let mut is_bad = false;
        for k in 0..n_ch {
            let vk = v_mat.column(k);
            let thresh = dir_threshold_sq(&model.threshold_matrix, &vk);
            let limit = thresh * (1.0 + THRESH_REL_TOL) + var_floor;
            if vals[k] > limit {
                is_bad = true;
                break;
            }
        }

        if is_bad {
            let span_start = if gi == 0 {
                0
            } else {
                (grid[gi - 1] + center) / 2
            };
            let span_end = if gi + 1 == grid.len() {
                n_samp
            } else {
                ((center + grid[gi + 1]) / 2).min(n_samp)
            };
            for slot in &mut mask[span_start..span_end] {
                *slot = true;
            }
        }
    }

    Ok(mask)
}

/// Calibrate on a single continuous segment and apply burst repair according to `cfg.mode`.
pub fn apply_burst_repair(data: &Mat, cfg: &BurstRepairConfig) -> Result<BurstRepairOutput, String> {
    let model = fit_reference(data, cfg)?;
    match cfg.mode {
        BurstMode::Correct => {
            let repaired = repair_segment(data, &model, cfg)?;
            Ok(BurstRepairOutput::Corrected {
                data: repaired,
                model,
            })
        }
        BurstMode::Reject => {
            let drop_mask = detect_burst_mask(data, &model, cfg)?;
            Ok(BurstRepairOutput::Rejected { drop_mask, model })
        }
    }
}

/// Calibrate across multiple independent trials and apply burst repair strictly per trial.
///
/// Neither calibration windows nor sliding repair windows ever bridge two trials.
pub fn apply_burst_repair_trials(
    trials: &[&Mat],
    cfg: &BurstRepairConfig,
) -> Result<TrialBurstRepairOutput, String> {
    let model = fit_reference_trials(trials, cfg)?;
    match cfg.mode {
        BurstMode::Correct => {
            let mut repaired = Vec::with_capacity(trials.len());
            for trial in trials {
                repaired.push(repair_segment(trial, &model, cfg)?);
            }
            Ok(TrialBurstRepairOutput::Corrected {
                trials: repaired,
                model,
            })
        }
        BurstMode::Reject => {
            let mut drop_masks = Vec::with_capacity(trials.len());
            for trial in trials {
                drop_masks.push(detect_burst_mask(trial, &model, cfg)?);
            }
            Ok(TrialBurstRepairOutput::Rejected { drop_masks, model })
        }
    }
}

// ---------------------------------------------------------------------------
// Internal helpers
// ---------------------------------------------------------------------------

fn check_finite(data: &Mat, label: &str) -> Result<(), String> {
    if let Some(pos) = data.iter().position(|v| !v.is_finite()) {
        return Err(format!(
            "burst_repair: non-finite value in {} at flat index {}",
            label, pos
        ));
    }
    Ok(())
}

fn validate_data_against_model(data: &Mat, model: &BurstModel) -> Result<(), String> {
    if data.nrows() != model.n_channels {
        return Err(format!(
            "burst_repair: data has {} channels, model expects {}",
            data.nrows(),
            model.n_channels
        ));
    }
    check_finite(data, "input data")
}

fn sym_part(m: &Mat) -> Mat {
    (m + m.transpose()) * 0.5
}

fn median_sorted(sorted: &[f64]) -> f64 {
    let n = sorted.len();
    if n == 0 {
        return 0.0;
    }
    if n % 2 == 1 {
        sorted[n / 2]
    } else {
        0.5 * (sorted[n / 2 - 1] + sorted[n / 2])
    }
}

fn median_and_mad_sd(values: &[f64]) -> (f64, f64) {
    if values.is_empty() {
        return (0.0, 0.0);
    }
    let mut sorted = values.to_vec();
    sorted.sort_by(|a, b| a.total_cmp(b));
    let med = median_sorted(&sorted);
    let mut abs_dev: Vec<f64> = sorted.iter().map(|&v| (v - med).abs()).collect();
    abs_dev.sort_by(|a, b| a.total_cmp(b));
    let mad = median_sorted(&abs_dev);
    (med, MAD_TO_SD * mad)
}

/// Uncentered second-moment covariance matrix `(1 / (end - start)) * X[:, start..end] * X^T`.
fn window_second_moment(data: &Mat, start: usize, end: usize) -> Mat {
    let n_ch = data.nrows();
    let len = end - start;
    if len == 0 {
        return Mat::zeros(n_ch, n_ch);
    }
    let inv_len = 1.0 / len as f64;
    let mut cov = Mat::zeros(n_ch, n_ch);
    for t in start..end {
        for i in 0..n_ch {
            let xi = data[(i, t)];
            for j in i..n_ch {
                cov[(i, j)] += xi * data[(j, t)];
            }
        }
    }
    for i in 0..n_ch {
        cov[(i, i)] *= inv_len;
        for j in (i + 1)..n_ch {
            let v = cov[(i, j)] * inv_len;
            cov[(i, j)] = v;
            cov[(j, i)] = v;
        }
    }
    cov
}

/// Evaluate quadratic form `v^T * A * v` for a symmetric matrix `A` and column vector `v`.
fn quad_form_col(a: &Mat, v: &nalgebra::DVectorView<'_, f64>) -> f64 {
    let n = a.nrows();
    let mut acc = 0.0;
    for i in 0..n {
        let vi = v[i];
        let mut row_acc = 0.0;
        for j in 0..n {
            row_acc += a[(i, j)] * v[j];
        }
        acc += vi * row_acc;
    }
    acc
}

/// Frobenius norm of `a - b`.
fn frob_diff(a: &Mat, b: &Mat) -> f64 {
    let mut sum_sq = 0.0;
    for (x, y) in a.iter().zip(b.iter()) {
        let d = x - y;
        sum_sq += d * d;
    }
    sum_sq.sqrt()
}

/// Frobenius norm of `a`.
fn frob_norm(a: &Mat) -> f64 {
    a.iter().map(|v| v * v).sum::<f64>().sqrt()
}

/// Frobenius-norm geometric median (L1-median) of symmetric PSD matrices via smoothed Weiszfeld.
fn geometric_median_sym(mats: &[Mat]) -> Mat {
    let k = mats.len();
    assert!(k >= 1);
    if k == 1 {
        return sym_part(&mats[0]);
    }
    let n = mats[0].nrows();
    let mut cur = Mat::zeros(n, n);
    for m in mats {
        cur += m;
    }
    cur /= k as f64;
    if k == 2 {
        return sym_part(&cur);
    }

    let eps = 1e-12 * frob_norm(&cur).max(1.0);
    let eps_sq = eps * eps;
    let mut next = Mat::zeros(n, n);

    for _ in 0..GEOMED_MAX_ITER {
        next.fill(0.0);
        let mut w_sum = 0.0;
        for m in mats {
            let d = frob_diff(m, &cur);
            let w = 1.0 / (d * d + eps_sq).sqrt();
            for (dst, &src) in next.iter_mut().zip(m.iter()) {
                *dst += w * src;
            }
            w_sum += w;
        }
        if w_sum == 0.0 || !w_sum.is_finite() {
            break;
        }
        next /= w_sum;
        let step = frob_diff(&next, &cur);
        let scale = frob_norm(&cur).max(1e-30);
        cur.copy_from(&next);
        if step <= GEOMED_REL_TOL * scale {
            break;
        }
    }
    sym_part(&cur)
}

/// Construct threshold matrix `Z = diag(mean + cutoff * sd) * W^T`.
fn build_threshold_matrix(w: &Mat, mean: &[f64], sd: &[f64], cutoff: f64) -> Mat {
    let n = w.nrows();
    let mut z = DMatrix::zeros(n, n);
    for k in 0..n {
        let limit = mean[k] + cutoff * sd[k];
        for j in 0..n {
            z[(k, j)] = limit * w[(j, k)];
        }
    }
    z
}

/// Evaluate directional variance threshold `t(v) = ||Z * v||_2^2`.
fn dir_threshold_sq(z: &Mat, v: &nalgebra::DVectorView<'_, f64>) -> f64 {
    let n = z.nrows();
    let mut acc = 0.0;
    for k in 0..n {
        let mut s = 0.0;
        for j in 0..n {
            s += z[(k, j)] * v[j];
        }
        acc += s * s;
    }
    acc
}

/// Truncated Moore-Penrose pseudoinverse dropping singular values `<= rel_tol * smax`.
fn pinv_rel(a: &Mat, rel_tol: f64) -> Mat {
    let transposed = a.nrows() < a.ncols();
    let m = if transposed { a.transpose() } else { a.clone() };
    let svd = m.svd(true, true);
    let u = svd.u.expect("SVD U matrix requested");
    let vt = svd.v_t.expect("SVD V^T matrix requested");
    let s = svd.singular_values;
    let smax = s.iter().copied().fold(0.0_f64, f64::max);
    if smax == 0.0 {
        return Mat::zeros(a.ncols(), a.nrows());
    }
    let tol = rel_tol * smax;
    let mut vs = vt.transpose();
    for (j, &sj) in s.iter().enumerate() {
        let inv_s = if sj > tol { 1.0 / sj } else { 0.0 };
        for i in 0..vs.nrows() {
            vs[(i, j)] *= inv_s;
        }
    }
    let p = vs * u.transpose();
    if transposed {
        p.transpose()
    } else {
        p
    }
}

/// Construct sliding-window update grid points spaced by `step_len`, always including `0` and `n_samp - 1`.
fn build_grid_points(n_samp: usize, step_len: usize) -> Vec<usize> {
    if n_samp <= 1 {
        return vec![0; n_samp];
    }
    let last = n_samp - 1;
    let mut grid = Vec::new();
    let mut p = 0usize;
    while p < last {
        grid.push(p);
        p += step_len;
    }
    grid.push(last);
    grid
}

/// Centered window `[start, end)` around `center`, clamped strictly within `[0, n_samp)`.
fn centered_window(center: usize, win_len: usize, n_samp: usize) -> (usize, usize) {
    if win_len >= n_samp {
        return (0, n_samp);
    }
    let half = win_len / 2;
    let mut start = center.saturating_sub(half);
    if start + win_len > n_samp {
        start = n_samp - win_len;
    }
    (start, start + win_len)
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

#[cfg(test)]
mod tests {
    use super::*;
    use crate::rng::Mt19937;

    fn next_normal(rng: &mut Mt19937) -> f64 {
        let u1 = rng.next_f64().max(1e-12);
        let u2 = rng.next_f64();
        (-2.0 * u1.ln()).sqrt() * (2.0 * PI * u2).cos()
    }

    /// Generate a zero-mean spatially correlated multi-channel EEG-like clean signal.
    fn synth_clean_eeg(n_ch: usize, n_samp: usize, srate: f64, seed: u32) -> Mat {
        let mut rng = Mt19937::new(seed);
        let n_src = n_ch;
        let mut mix = Mat::zeros(n_ch, n_src);
        for i in 0..n_ch {
            for j in 0..n_src {
                mix[(i, j)] = if i == j { 1.0 } else { 0.35 * next_normal(&mut rng) };
            }
        }
        // Normalize rows so every channel has comparable clean amplitude.
        for i in 0..n_ch {
            let norm = mix.row(i).iter().map(|v| v * v).sum::<f64>().sqrt();
            for j in 0..n_src {
                mix[(i, j)] /= norm;
            }
        }

        let freqs = [2.5, 5.2, 8.7, 10.4, 13.1, 17.8, 22.3, 28.1];
        let mut src = Mat::zeros(n_src, n_samp);
        for s in 0..n_src {
            let f1 = freqs[s % freqs.len()];
            let f2 = freqs[(s + 3) % freqs.len()] * 1.13;
            let ph1 = rng.next_f64() * 2.0 * PI;
            let ph2 = rng.next_f64() * 2.0 * PI;
            let mut ar = 0.0;
            for t in 0..n_samp {
                let ts = t as f64 / srate;
                ar = 0.85 * ar + 0.52 * next_normal(&mut rng);
                src[(s, t)] = 0.9 * (2.0 * PI * f1 * ts + ph1).sin()
                    + 0.45 * (2.0 * PI * f2 * ts + ph2).sin()
                    + 0.55 * ar;
            }
        }

        let mut x = &mix * src;
        // Remove per-channel mean to emulate 1 Hz high-passed input.
        for i in 0..n_ch {
            let mean = x.row(i).sum() / n_samp as f64;
            for t in 0..n_samp {
                x[(i, t)] -= mean;
            }
        }
        x
    }

    /// Inject a spatially localized sinusoidal + noise burst over `[start, end)`.
    fn inject_burst(
        data: &mut Mat,
        start: usize,
        end: usize,
        spatial: &[f64],
        amp: f64,
        freq_hz: f64,
        srate: f64,
        rng: &mut Mt19937,
    ) {
        let len = (end - start) as f64;
        for t in start..end {
            let env = 0.5 * (1.0 - (2.0 * PI * (t - start) as f64 / len).cos());
            let ts = t as f64 / srate;
            let drive = amp * env * ((2.0 * PI * freq_hz * ts).sin() + 0.5 * next_normal(rng));
            for (ch, &w) in spatial.iter().enumerate() {
                data[(ch, t)] += w * drive;
            }
        }
    }

    fn rms_range(a: &Mat, start: usize, end: usize) -> f64 {
        let n_ch = a.nrows();
        let n = n_ch * (end - start);
        let mut s = 0.0;
        for t in start..end {
            for ch in 0..n_ch {
                let v = a[(ch, t)];
                s += v * v;
            }
        }
        (s / n as f64).sqrt()
    }

    fn rmse_range(a: &Mat, b: &Mat, start: usize, end: usize) -> f64 {
        let n_ch = a.nrows();
        let n = n_ch * (end - start);
        let mut s = 0.0;
        for t in start..end {
            for ch in 0..n_ch {
                let d = a[(ch, t)] - b[(ch, t)];
                s += d * d;
            }
        }
        (s / n as f64).sqrt()
    }

    fn frob_diff_mat(a: &Mat, b: &Mat) -> f64 {
        frob_diff(a, b)
    }

    fn all_finite(a: &Mat) -> bool {
        a.iter().all(|v| v.is_finite())
    }

    #[test]
    fn clean_data_stay_almost_unchanged() {
        let srate = 250.0;
        let clean = synth_clean_eeg(8, 5000, srate, 0x1234_5678);
        let clean_rms = rms_range(&clean, 0, clean.ncols());

        let mut cfg20 = BurstRepairConfig::new(srate);
        cfg20.cutoff = 20.0;
        let out20 = match apply_burst_repair(&clean, &cfg20).unwrap() {
            BurstRepairOutput::Corrected { data, model } => {
                println!(
                    "[clean c=20] clean_wins={}/{}",
                    model.n_clean_windows, model.n_total_windows
                );
                data
            }
            _ => panic!("expected Corrected output"),
        };
        let rel_rmse_20 = rmse_range(&out20, &clean, 0, clean.ncols()) / clean_rms;

        let mut cfg5 = BurstRepairConfig::new(srate);
        cfg5.cutoff = 5.0;
        let out5 = match apply_burst_repair(&clean, &cfg5).unwrap() {
            BurstRepairOutput::Corrected { data, .. } => data,
            _ => panic!("expected Corrected output"),
        };
        let rel_rmse_5 = rmse_range(&out5, &clean, 0, clean.ncols()) / clean_rms;

        let mut cfg_rej = BurstRepairConfig::new(srate);
        cfg_rej.cutoff = 20.0;
        cfg_rej.mode = BurstMode::Reject;
        let drop_frac = match apply_burst_repair(&clean, &cfg_rej).unwrap() {
            BurstRepairOutput::Rejected { drop_mask, .. } => {
                drop_mask.iter().filter(|&&b| b).count() as f64 / drop_mask.len() as f64
            }
            _ => panic!("expected Rejected output"),
        };

        println!(
            "[clean] rel_rmse(c=20)={:.6}, rel_rmse(c=5)={:.6}, drop_frac(c=20)={:.6}",
            rel_rmse_20, rel_rmse_5, drop_frac
        );

        assert!(rel_rmse_20 < 0.01, "rel_rmse_20={}", rel_rmse_20);
        assert!(rel_rmse_5 < 0.05, "rel_rmse_5={}", rel_rmse_5);
        assert!(drop_frac < 0.02, "drop_frac={}", drop_frac);
    }

    #[test]
    fn large_bursts_shrink_and_approach_clean_signal() {
        let srate = 250.0;
        let n_samp = 5000;
        let clean = synth_clean_eeg(8, n_samp, srate, 0xCAFE_BABE);
        let clean_rms = rms_range(&clean, 0, n_samp);

        let mut dirty = clean.clone();
        let mut rng = Mt19937::new(0xBEEF_0001);
        let b1 = (1000usize, 1250usize); // 1 s burst
        let b2 = (3000usize, 3250usize); // 1 s burst
        let spatial1 = [1.0, 0.85, 0.3, -0.1, 0.0, 0.0, 0.0, 0.0];
        let spatial2 = [0.0, 0.0, 0.0, 0.2, 0.9, -0.75, 0.6, 0.1];
        inject_burst(&mut dirty, b1.0, b1.1, &spatial1, 20.0 * clean_rms, 11.0, srate, &mut rng);
        inject_burst(&mut dirty, b2.0, b2.1, &spatial2, 16.0 * clean_rms, 23.0, srate, &mut rng);

        let mut cfg = BurstRepairConfig::new(srate);
        cfg.cutoff = 20.0;
        let (repaired, model) = match apply_burst_repair(&dirty, &cfg).unwrap() {
            BurstRepairOutput::Corrected { data, model } => (data, model),
            _ => panic!("expected Corrected output"),
        };

        let in_b1_rms = rms_range(&dirty, b1.0, b1.1);
        let out_b1_rms = rms_range(&repaired, b1.0, b1.1);
        let in_b2_rms = rms_range(&dirty, b2.0, b2.1);
        let out_b2_rms = rms_range(&repaired, b2.0, b2.1);

        let in_total_rmse = rmse_range(&dirty, &clean, 0, n_samp);
        let out_total_rmse = rmse_range(&repaired, &clean, 0, n_samp);
        let in_b1_rmse = rmse_range(&dirty, &clean, b1.0, b1.1);
        let out_b1_rmse = rmse_range(&repaired, &clean, b1.0, b1.1);
        let in_b2_rmse = rmse_range(&dirty, &clean, b2.0, b2.1);
        let out_b2_rmse = rmse_range(&repaired, &clean, b2.0, b2.1);

        // Non-burst segment well away from both bursts.
        let non_burst_rel = rmse_range(&repaired, &clean, 1750, 2500) / rms_range(&clean, 1750, 2500);

        let mut cfg_rej = cfg.clone();
        cfg_rej.mode = BurstMode::Reject;
        let mask = detect_burst_mask(&dirty, &model, &cfg_rej).unwrap();
        let mut burst_total = 0usize;
        let mut burst_flagged = 0usize;
        let mut clean_total = 0usize;
        let mut clean_flagged = 0usize;
        for (t, &drop) in mask.iter().enumerate() {
            let in_burst = (t >= b1.0 && t < b1.1) || (t >= b2.0 && t < b2.1);
            let far_clean = (t >= 1750 && t < 2500) || (t >= 3750 && t < 4750);
            if in_burst {
                burst_total += 1;
                if drop {
                    burst_flagged += 1;
                }
            } else if far_clean {
                clean_total += 1;
                if drop {
                    clean_flagged += 1;
                }
            }
        }
        let burst_recall = burst_flagged as f64 / burst_total as f64;
        let clean_kept = 1.0 - clean_flagged as f64 / clean_total as f64;

        println!(
            "[burst] clean_wins={}/{}, b1_rms_ratio={:.4}, b2_rms_ratio={:.4}, total_rmse: {:.4}->{:.4} ({:.4}x), b1_rmse_ratio={:.4}, b2_rmse_ratio={:.4}, non_burst_rel={:.6}, reject_recall={:.4}, reject_clean_kept={:.4}",
            model.n_clean_windows,
            model.n_total_windows,
            out_b1_rms / in_b1_rms,
            out_b2_rms / in_b2_rms,
            in_total_rmse,
            out_total_rmse,
            out_total_rmse / in_total_rmse,
            out_b1_rmse / in_b1_rmse,
            out_b2_rmse / in_b2_rmse,
            non_burst_rel,
            burst_recall,
            clean_kept
        );

        assert!(out_b1_rms < 0.35 * in_b1_rms);
        assert!(out_b2_rms < 0.35 * in_b2_rms);
        assert!(out_total_rmse < 0.35 * in_total_rmse);
        assert!(out_b1_rmse < 0.35 * in_b1_rmse);
        assert!(out_b2_rmse < 0.35 * in_b2_rmse);
        assert!(non_burst_rel < 0.05);
        assert!(burst_recall > 0.85, "burst_recall={}", burst_recall);
        assert!(clean_kept > 0.95, "clean_kept={}", clean_kept);
    }

    #[test]
    fn lower_cutoff_removes_more() {
        let srate = 250.0;
        let n_samp = 6000;
        let clean = synth_clean_eeg(8, n_samp, srate, 0x0A0B_0C0D);
        let clean_rms = rms_range(&clean, 0, n_samp);

        let mut dirty = clean.clone();
        let mut rng = Mt19937::new(0x0D0C_0B0A);
        let sp1 = [1.0, 0.5, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0];
        let sp2 = [0.0, 0.0, 1.0, -0.6, 0.4, 0.0, 0.0, 0.0];
        let sp3 = [0.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.8, -0.5];
        inject_burst(&mut dirty, 1000, 1250, &sp1, 4.0 * clean_rms, 9.0, srate, &mut rng);
        inject_burst(&mut dirty, 2500, 2750, &sp2, 8.0 * clean_rms, 14.0, srate, &mut rng);
        inject_burst(&mut dirty, 4000, 4250, &sp3, 20.0 * clean_rms, 21.0, srate, &mut rng);

        let cutoffs = [25.0, 10.0, 5.0, 2.0];
        let mut mod_norms = Vec::new();
        let mut drop_counts = Vec::new();

        for &c in &cutoffs {
            let mut cfg = BurstRepairConfig::new(srate);
            cfg.cutoff = c;
            let out = match apply_burst_repair(&dirty, &cfg).unwrap() {
                BurstRepairOutput::Corrected { data, .. } => data,
                _ => panic!("expected Corrected output"),
            };
            let norm = frob_diff_mat(&out, &dirty);

            let mut cfg_rej = cfg.clone();
            cfg_rej.mode = BurstMode::Reject;
            let dropped = match apply_burst_repair(&dirty, &cfg_rej).unwrap() {
                BurstRepairOutput::Rejected { drop_mask, .. } => {
                    drop_mask.iter().filter(|&&b| b).count()
                }
                _ => panic!("expected Rejected output"),
            };

            println!("[cutoff={:>4.1}] mod_norm={:.4}, dropped={}/{}", c, norm, dropped, n_samp);
            mod_norms.push(norm);
            drop_counts.push(dropped);
        }

        for i in 0..(cutoffs.len() - 1) {
            assert!(
                mod_norms[i + 1] >= mod_norms[i],
                "mod_norm not monotonic: {:?}",
                mod_norms
            );
            assert!(
                drop_counts[i + 1] >= drop_counts[i],
                "drop_counts not monotonic: {:?}",
                drop_counts
            );
        }
        assert!(mod_norms[3] > mod_norms[0]);
        assert!(drop_counts[3] > drop_counts[0]);
    }

    #[test]
    fn trials_never_bridge_boundaries() {
        let srate = 250.0;
        let clean0 = synth_clean_eeg(8, 2500, srate, 0x1111_2222);
        let clean1 = synth_clean_eeg(8, 2500, srate, 0x3333_4444);
        let rms0 = rms_range(&clean0, 0, clean0.ncols());
        let rms1 = rms_range(&clean1, 0, clean1.ncols());

        // Trial 0 has a massive burst right at its trailing edge; Trial 1 is completely clean.
        let mut burst_end = clean0.clone();
        let mut rng = Mt19937::new(0x5555_6666);
        let sp = [1.0, -0.8, 0.6, 0.0, 0.0, 0.0, 0.0, 0.0];
        inject_burst(&mut burst_end, 2350, 2500, &sp, 30.0 * rms0, 15.0, srate, &mut rng);

        let mut cfg = BurstRepairConfig::new(srate);
        cfg.cutoff = 20.0;
        let trials_a = [&burst_end, &clean1];
        let out_a = match apply_burst_repair_trials(&trials_a, &cfg).unwrap() {
            TrialBurstRepairOutput::Corrected { trials, .. } => trials,
            _ => panic!("expected Corrected output"),
        };
        let max_diff_a = out_a[1]
            .iter()
            .zip(clean1.iter())
            .map(|(a, b)| (a - b).abs())
            .fold(0.0_f64, f64::max);

        let mut cfg_rej = cfg.clone();
        cfg_rej.mode = BurstMode::Reject;
        let masks_a = match apply_burst_repair_trials(&trials_a, &cfg_rej).unwrap() {
            TrialBurstRepairOutput::Rejected { drop_masks, .. } => drop_masks,
            _ => panic!("expected Rejected output"),
        };
        let dropped_clean_a = masks_a[1].iter().filter(|&&b| b).count();
        let dropped_burst_a = masks_a[0][2350..2500].iter().filter(|&&b| b).count();

        // Reverse: burst at leading edge of Trial 1; Trial 0 is clean.
        let mut burst_start = clean1.clone();
        inject_burst(&mut burst_start, 0, 150, &sp, 30.0 * rms1, 15.0, srate, &mut rng);
        let trials_b = [&clean0, &burst_start];
        let out_b = match apply_burst_repair_trials(&trials_b, &cfg).unwrap() {
            TrialBurstRepairOutput::Corrected { trials, .. } => trials,
            _ => panic!("expected Corrected output"),
        };
        let max_diff_b = out_b[0]
            .iter()
            .zip(clean0.iter())
            .map(|(a, b)| (a - b).abs())
            .fold(0.0_f64, f64::max);
        let masks_b = match apply_burst_repair_trials(&trials_b, &cfg_rej).unwrap() {
            TrialBurstRepairOutput::Rejected { drop_masks, .. } => drop_masks,
            _ => panic!("expected Rejected output"),
        };
        let dropped_clean_b = masks_b[0].iter().filter(|&&b| b).count();
        let dropped_burst_b = masks_b[1][0..150].iter().filter(|&&b| b).count();

        println!(
            "[trials] caseA: clean_max_diff={:.3e}, clean_dropped={}, burst_dropped={}/150 | caseB: clean_max_diff={:.3e}, clean_dropped={}, burst_dropped={}/150",
            max_diff_a, dropped_clean_a, dropped_burst_a, max_diff_b, dropped_clean_b, dropped_burst_b
        );

        assert!(max_diff_a < 1e-12);
        assert_eq!(dropped_clean_a, 0);
        assert!(dropped_burst_a > 100);
        assert!(max_diff_b < 1e-12);
        assert_eq!(dropped_clean_b, 0);
        assert!(dropped_burst_b > 100);
    }

    #[test]
    fn short_flat_and_low_rank_data_do_not_crash() {
        let srate = 250.0;
        let cfg = BurstRepairConfig::new(srate);
        let mut cfg_rej = cfg.clone();
        cfg_rej.mode = BurstMode::Reject;

        // 1. Empty matrices return Err cleanly.
        assert!(apply_burst_repair(&Mat::zeros(0, 0), &cfg).is_err());
        assert!(apply_burst_repair(&Mat::zeros(4, 0), &cfg).is_err());
        assert!(apply_burst_repair(&Mat::zeros(0, 100), &cfg).is_err());

        // 2. Non-finite inputs return Err cleanly.
        let mut bad = Mat::zeros(4, 200);
        bad[(1, 10)] = f64::NAN;
        assert!(apply_burst_repair(&bad, &cfg).is_err());

        // 3. Very short segments (1, 5, 50 samples).
        for &len in &[1usize, 5, 50] {
            let x = synth_clean_eeg(4, len, srate, 0x7777 + len as u32);
            match apply_burst_repair(&x, &cfg).unwrap() {
                BurstRepairOutput::Corrected { data, .. } => {
                    assert_eq!((data.nrows(), data.ncols()), (4, len));
                    assert!(all_finite(&data));
                }
                _ => panic!("expected Corrected"),
            }
            match apply_burst_repair(&x, &cfg_rej).unwrap() {
                BurstRepairOutput::Rejected { drop_mask, .. } => assert_eq!(drop_mask.len(), len),
                _ => panic!("expected Rejected"),
            }
        }

        // 4. All-zero (completely flat) matrix.
        let zeros = Mat::zeros(4, 1000);
        match apply_burst_repair(&zeros, &cfg).unwrap() {
            BurstRepairOutput::Corrected { data, .. } => {
                assert_eq!((data.nrows(), data.ncols()), (4, 1000));
                assert!(all_finite(&data));
                assert!(frob_norm(&data) == 0.0);
            }
            _ => panic!("expected Corrected"),
        }
        match apply_burst_repair(&zeros, &cfg_rej).unwrap() {
            BurstRepairOutput::Rejected { drop_mask, .. } => {
                assert_eq!(drop_mask.iter().filter(|&&b| b).count(), 0);
            }
            _ => panic!("expected Rejected"),
        }

        // 5. Single flat zero channel and single constant non-zero channel among active channels.
        let mut with_flat = synth_clean_eeg(8, 2500, srate, 0x9999_0001);
        for t in 0..2500 {
            with_flat[(2, t)] = 0.0;
            with_flat[(5, t)] = 3.5;
        }
        match apply_burst_repair(&with_flat, &cfg).unwrap() {
            BurstRepairOutput::Corrected { data, .. } => {
                assert_eq!((data.nrows(), data.ncols()), (8, 2500));
                assert!(all_finite(&data));
            }
            _ => panic!("expected Corrected"),
        }

        // 6. Average-referenced (rank 7 of 8) data with burst.
        let mut avg_ref = synth_clean_eeg(8, 2500, srate, 0xABCD_0001);
        let mut rng = Mt19937::new(0xABCD_0002);
        let sp = [1.0, 0.8, 0.2, -0.3, -0.5, -0.6, -0.4, -0.2];
        let base_rms = rms_range(&avg_ref, 0, 2500);
        inject_burst(&mut avg_ref, 1000, 1250, &sp, 20.0 * base_rms, 12.0, srate, &mut rng);
        for t in 0..2500 {
            let m = avg_ref.column(t).sum() / 8.0;
            for ch in 0..8 {
                avg_ref[(ch, t)] -= m;
            }
        }
        let in_avg_b = rms_range(&avg_ref, 1000, 1250);
        let out_avg = match apply_burst_repair(&avg_ref, &cfg).unwrap() {
            BurstRepairOutput::Corrected { data, .. } => data,
            _ => panic!("expected Corrected"),
        };
        assert!(all_finite(&out_avg));
        let out_avg_b = rms_range(&out_avg, 1000, 1250);

        // 7. Duplicated-channel low-rank (rank 4 of 8) data with burst.
        let base4 = synth_clean_eeg(4, 2500, srate, 0xDCBA_0001);
        let mut dup8 = Mat::zeros(8, 2500);
        for t in 0..2500 {
            for ch in 0..4 {
                dup8[(ch, t)] = base4[(ch, t)];
                dup8[(ch + 4, t)] = base4[(ch, t)];
            }
        }
        let sp_dup = [1.0, 0.5, 0.0, 0.0, 1.0, 0.5, 0.0, 0.0];
        let dup_rms = rms_range(&dup8, 0, 2500);
        inject_burst(&mut dup8, 1000, 1250, &sp_dup, 20.0 * dup_rms, 16.0, srate, &mut rng);
        let in_dup_b = rms_range(&dup8, 1000, 1250);
        let out_dup = match apply_burst_repair(&dup8, &cfg).unwrap() {
            BurstRepairOutput::Corrected { data, .. } => data,
            _ => panic!("expected Corrected"),
        };
        assert!(all_finite(&out_dup));
        let out_dup_b = rms_range(&out_dup, 1000, 1250);

        // 8. Single-channel (1 x 2500) data with burst.
        let mut one_ch = synth_clean_eeg(1, 2500, srate, 0x1010_2020);
        let one_rms = rms_range(&one_ch, 0, 2500);
        inject_burst(&mut one_ch, 1000, 1250, &[1.0], 25.0 * one_rms, 10.0, srate, &mut rng);
        let in_one_b = rms_range(&one_ch, 1000, 1250);
        let out_one = match apply_burst_repair(&one_ch, &cfg).unwrap() {
            BurstRepairOutput::Corrected { data, .. } => data,
            _ => panic!("expected Corrected"),
        };
        assert!(all_finite(&out_one));
        let out_one_b = rms_range(&out_one, 1000, 1250);

        println!(
            "[edge] avg_ref_b_ratio={:.4}, dup_rank4_b_ratio={:.4}, one_ch_b_ratio={:.4}",
            out_avg_b / in_avg_b,
            out_dup_b / in_dup_b,
            out_one_b / in_one_b
        );

        assert!(out_avg_b < 0.35 * in_avg_b);
        assert!(out_dup_b < 0.35 * in_dup_b);
        assert!(out_one_b < 0.35 * in_one_b);
    }

    #[test]
    fn geometric_median_resists_outlier_covariances() {
        let n = 4;
        let true_cov = Mat::from_row_slice(
            n,
            n,
            &[
                1.0, 0.3, 0.1, 0.0, //
                0.3, 1.2, 0.2, 0.1, //
                0.1, 0.2, 0.9, 0.3, //
                0.0, 0.1, 0.3, 1.1,
            ],
        );

        let mut rng = Mt19937::new(0x4242_4242);
        let mut covs = Vec::new();
        for _ in 0..20 {
            let mut noise = Mat::zeros(n, n);
            for i in 0..n {
                for j in i..n {
                    let v = 0.03 * next_normal(&mut rng);
                    noise[(i, j)] = v;
                    noise[(j, i)] = v;
                }
            }
            covs.push(&true_cov + noise);
        }
        // Add 5 huge outlier covariances.
        for _ in 0..5 {
            let mut spike = Mat::zeros(n, n);
            for i in 0..n {
                for j in 0..n {
                    spike[(i, j)] = 50.0;
                }
            }
            covs.push(&true_cov + spike);
        }

        let mut mean_cov = Mat::zeros(n, n);
        for c in &covs {
            mean_cov += c;
        }
        mean_cov /= covs.len() as f64;
        let gmed_cov = geometric_median_sym(&covs);

        let err_mean = frob_diff(&mean_cov, &true_cov);
        let err_gmed = frob_diff(&gmed_cov, &true_cov);
        println!("[geomed] err_mean={:.4}, err_gmed={:.4}", err_mean, err_gmed);

        assert!(err_gmed < 0.05 * err_mean);
    }
}

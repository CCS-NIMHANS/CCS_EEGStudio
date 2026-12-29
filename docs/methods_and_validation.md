# Methods, implementation conventions and validation

This guide accompanies version 1.2.51. Paper citations and original implementation
links appear in the [README method table](../README.md#-method-references).
Native ports and algorithms are integrated by
[`preprocessing.rs`](../bridge/vendor/ccs_algorithm/src/eeg/preprocessing.rs),
[`xpikan.rs`](../bridge/vendor/ccs_algorithm/src/eeg/xpikan.rs),
[`source_loc.rs`](../bridge/vendor/ccs_algorithm/src/eeg/source_loc.rs),
[`speech_tracking.rs`](../bridge/src/speech_tracking.rs), and
[`main.rs`](../bridge/src/main.rs); the vendored ICA library is
[`ccs_ica`](../bridge/vendor/ccs_ica/README.md).

## Processing order and input requirements

Continuous input follows filtering/downsampling, optional accepted/rejected time
selection, bad-channel detection, ICA, muscle cleaner (BSS-CCA), standard ASR,
fixed-window epoching, interpolation, output referencing, then optional source
projection. Stimulus epoching happens before the ICA stage; ICA, BSS-CCA and
ASR reject therefore skip stimulus epochs (ASR `correct` repairs trials
independently without bridging them).

ICA needs at least eight usable channels with positions in the 10-05 lookup and
at least 20 seconds. Bad and unlocated channels are excluded from the fit. ICA fits
on a 1 Hz high-passed copy unless input filtering already provides it; removed
contributions are applied to the analysis data. Bad-channel detection runs on the
bandpass/notch-filtered `f64` channels using 2 s windowed robust MAD amplitude,
high-frequency noise ratio, and glitch-masked windowed spatial max-correlation
(Bigdely-Shamlo et al., 2015), combined with manual exclusions from the UI table
before interpolation.

Interpolation occurs later. Cleaners are opt-in, and combining them can remove
more signal than any one cleaner. Logs and provenance report actual settings,
warnings, and component removals.

## ICA and ICLabel

The first stage detects blinks from a selected raw eye channel, or the first
recording-order channel matching Fp1/Fp2/AFz/Fz/F7/F8/AF3/AF4. It fits ICA on a
random subset of two-second blink-centred epochs of the 1 Hz copy. Defaults are
20 epochs, blink threshold 0.99, second-stage threshold 0.60, with heart-component
removal enabled. Selection loops lower thresholds within configured floors.

The second stage fits ICA on the stage-one-cleaned high-passed data after
standard ASR reject screening of the fit copy (default cutoff `7.5`, ≈ 15 in
EEGLAB; falls back to the unrejected copy if fewer than 10 s remain). Output
ASR uses standard ASR, our own implementation from Mullen et al. 2015, Blum et
al. 2019 and Miyakoshi 2023 (`burst_repair.rs`, default cutoff `10`, ≈ 20 in
EEGLAB; does not claim identity with EEGLAB). Detection is less sensitive
between 6 and 15 Hz to protect brain rhythms, so artifacts that lie only in
this band are removed less. Old ASR variants run standard
ASR with a clear note. ICLabel identifies Muscle, Line Noise and Channel
Noise classes. Selection limits include 10% of components and 30% signal loss.
Studio supports runica and Picard; random seed is fixed/configurable. Component
signs and independent stochastic fits need not match MATLAB component by component.

## Muscle cleaning

| Option | Actual implementation | Evidence or limitation |
| :--- | :--- | :--- |
| BSS-CCA | CCA with a lagged signal; remove low-correlation components | Checked against mne-denoise (BSD-3-Clause) and MATLAB canoncorr. |

Additional original sources: [mne-denoise](https://github.com/mne-tools/mne-denoise)
and [python-picard](https://github.com/mind-inria/picard).
Deep-learning denoisers are not implemented.

## Upstream numerical evidence

The following records were supplied with the library and inspected for this
release. They are scoped to those fixtures and are not newly rerun external
MATLAB/Python comparisons during packaging. The source workspace's
`ccs_toolbox/rust_ica/validation/` contains reference harnesses; the vendored
snapshot retains [its validation record](../bridge/vendor/ccs_ica/VALIDATION.md).

| Check | Recorded result | Important scope |
| :--- | :--- | :--- |
| runica/pop_runica | W/inverse differences about 1e-6–1e-4 across six runs | Random permutations replayed; PCA component signs may differ. |
| ICLabel continuous stage | Topographies exact; autocorrelation 6e-8; PSD up to 1e-5; class probabilities up to 1e-4; argmax classes identical | Three 120-second EDFs. |
| ICLabel blink stage | Probabilities up to 1.5e-2; argmax classes identical | Near-constant blink components had PSD discrepancies up to 0.16 normalized. |
| Component selection | Identical lists on six fits; blink cleaning 1e-5–1e-4 µV | Stage two removed no components on these fixtures, so removal effectiveness there is weakly tested. |
| Picard | About 1e-12 standard/orthogonal; 3e-6 non-extended orthogonal | Compared with python-picard. |
| Blink detection | Identical event counts 11/39/7; FIRLS 1.5e-14; eegfilt up to 5e-12 | Detector parity does not guarantee artifact labels in every recording. |
| BSS-CCA | About 1e-10 mne-denoise; canonical correlations 7.7e-14 MATLAB | Counts 3/6 and rho threshold 0.98. |

## DFA and other feature conventions

Band-limited DFA uses Hilbert amplitude envelopes and detrended fluctuation
scaling, following Hardstone et al. (2012). See
[`dfa.rs`](../bridge/vendor/ccs_algorithm/src/eeg/dfa.rs). Windows are clamped
for short data; bands unable to fit return NaN. Those adaptations cannot
establish long-range correlations from two-second epochs.

FOOOF/IRASA retain the documented 1–40 Hz fitting range. Connectivity uses the
4–40 Hz grid; GC − GC-TR is the difference of the same forward/time-reversed fits,
not net directional GC. Custom PSD bands and references follow the
[workflow conventions](workflow_improvements.md).

## New & audited algorithms (v1.2.49 – v1.2.51)

| Method | Actual implementation | Validation & explicit scope limits |
| :--- | :--- | :--- |
| **Windowed Bad Channel Detection** | Bigdely-Shamlo et al. (2015) PREP-style 2 s windowed robust MAD (`1.4826×MAD`), HF ratio, and glitch-masked windowed spatial max-`\|r\|` on filtered `f64` EEG | Verified against synthetic 16-ch EEG with `500,000 µV` global saturation spike and inspected on test recordings. Not full RANSAC channel-by-channel reconstruction during detection. |
| **IAF & Individual Bands** | Welch PSD + 5-pt cubic Savitzky–Golay smoothing + log-log 1/f background subtraction; parabolic PAF (`>0.15` peak prominence) or CoG fallback (`IAF_Hz`, Corcoran et al., 2018); Klimesch (1999) `[IAF-6, IAF-2]` & `[IAF-2, IAF+2]` relative PSD (`1–40 Hz`) | Verified on synthetic multi-oscillation epochs (`|IAF - 10.5| < 0.35 Hz`). Single short epochs (`< 2 s`) have coarser `Δf` resolution than multi-minute resting averages. |
| **Frequency Sliding** | Cohen (2014): reflection-padded raised-cosine plateau bandpass + Hilbert analytic phase derivative + 10-order temporal median filter (`50–400 ms`) with edge trim | Verified on synthetic rhythms and injected phase-slip spikes (`< 0.35 Hz` error). Reported per epoch as median sliding frequency (`Theta/Alpha_FreqSliding_Hz`). |
| **Neural Speech Tracking (`mTRF`)** | Streamed constant-memory WAV decoder + Hilbert `env^0.3` compression (Biesmans et al., 2017) + zero-phase `1–15 Hz` anti-aliased EEG/envelope + 64 Hz Crosse et al. (2016) mTRF first-difference Tikhonov smoothness `M` + 5-fold CV `λ` search + dense causal decoder (`0–250 ms`) + one-tailed 200-shift circular surrogate null test | Verified on synthetic auditory N1 (`−100 ms`) / P2 (`+200 ms`) convolution recovery (`r > 0.45, p < 0.02`) and uncorrelated pink/white noise (`p > 0.05`, no spurious low p on negative `r`). |
| **3-Shell XPIKAN (`xpikan.rs` & `source_loc.rs`)** | Domain-decomposed concentric 3-shell (`cerebrum / skull / scalp`) cubic B-spline × real spherical harmonic KAN (`∇²u = 0`, interface potential & normal flux continuity, outer scalp Neumann BC) verified against exact 3-shell Legendre series (`r > 0.995`, rel L2 `< 5%`); inverse operator uses outer-scalp Neumann-spline manifold projector + empirical sensor covariance with sLORETA depth standardization | CPU-native physics-informed solver over canonical concentric head shells + `fsaverage, 3-shell BEM` (`oct6`, FreeSurfer licence) 10–05 leadfield; not individualized MRI FEM/BEM or multi-hour GPU neural training. |
| **Group Statistics (`ErpGroupStatsEngine`)** | Split-plot Mixed-Design Factorial ANOVA (separating `SS_subj` between-subject intercept variance from `SS_within - SS_subj` within-subject residual) paired with exchangeable permutation testing (`p_perm`) and BH-FDR / Bonferroni post-hocs | Verified against exact balanced 2×2 analytical split-plot `F_within` (`640.0` within `1e-4`). Uses ANOVA cell-mean marginal SS rather than full REML `lme4` covariance estimation on unbalanced hierarchical designs. |

## Release checks

Use `bash scripts/preflight_release.sh` at the project root (runs `cargo test --release --locked`, `flutter analyze --no-fatal-infos`, `flutter test`, version sync, and Linux dependency checks). Documentation and [Release CI SOP](RELEASE_SOP.md) explain CI packaging verification across macOS, Windows, Ubuntu `.deb`, and AlmaLinux 9 `.rpm`.

## IRASA and FOOOF/specparam fit ranges (filter-safe)

IRASA estimates the aperiodic power at f from spectra resampled by h and 1/h, so it reads [f/hmax, f*hmax].
FOOOF/specparam reads only the band it fits. Any filter roll-off, high-pass or plateau inside what a method reads
biases its exponent (synthetic 1/f^1.5 data with a 40 Hz FIR: legacy 1-40 Hz IRASA slope -2.34, filter-safe range -1.50;
on real EEG a 40 Hz FIR added to unfiltered data raised the 2-40 Hz IRASA exponent by about 2).

Auto mode (default) sets the ranges from the filters applied:
- FOOOF: [high-pass edge, low-pass edge]; IRASA: [high-pass edge x hmax, low-pass edge / hmax].
- FIR: the automatic filter length follows the high-pass transition (floor 0.5 Hz), so the default 0.5-40 Hz FIR has a 0.5 Hz passband edge -> IRASA 1-21 Hz, FOOOF 1-40 Hz, Delta kept. (Before this change the length was clamped to a 2 Hz transition, which put the passband edge at 1.25 Hz.) Short epochs (< 3 kernel lengths, about 20 s at 250 Hz) keep the shorter 2 Hz kernel; for those, set the manual range. IIR: low-pass margin 0.6 (order <= 2) or 0.75 (order >= 4) of the cutoff; high-pass fit start at 3x (order 2) or 2x (order >= 4) the cutoff, because a zero-phase order-2 high-pass is still -0.5 dB at 2x and tilts a log-log fit.
- Order of trust: filter applied by the app, then the acquisition filter entered in settings, then a roll-off detected in the data.
  Detection is a safety net only (it misses gentle IIR roll-offs and can read steep beta peaks as filters); it warns when it
  disagrees with a declared filter. Use one range per study; exponents from different ranges are not comparable.
- Bands outside the range are NaN. Ranges, sources and warnings go to `<output>.spectral_ranges.json` and the `.ccsanalysis` file.
- Modes: auto, manual (set min/max in advanced parameters), legacy (fixed 1-40 Hz, previous behaviour).
- Default FOOOF maximum peaks is now 5 (recommended 3-5). Knee fitting is not implemented (fixed mode only).
- IRASA and FOOOF are different estimators and need not agree; on strongly curved spectra they differ even without artefacts.

## Microstate template naming

No microstate template maps are bundled with CCS EEG Studio. When the user opts in,
the app downloads `MetaMaps_2023_06.set` (averaged template maps from 40 study map sets,
Koenig et al. 2024, `doi:10.1007/s10548-023-00993-6`, published under the GPL as part of
MICROSTATELAB) into the app support folder after verifying byte size (`77768` bytes) and
SHA-256 (`ea2e94c09ab5ff7e213847a8120b110d2818d77bea812e2a5333d1e96029f5c2`), or uses a
user-chosen local `.set` template file.

- Class letters (`A`–`G`) come directly from the template file, where all classes are
  assigned together; clear matches come first (largest sum of `r^4`, polarity ignored;
  missing electrodes interpolated with spherical splines). Note that in a 6-state analysis
  `MetaMaps_2023_06.set` names its classes `A, B, C, D, E, G` (whereas v1.3.4 numbered
  them sequentially as `A–F`).
- `U` (`U1`, `U2`, …): unmatched states whose `|r|` did not exceed `0.5`, or extra states
  beyond the template.
- `S` (`S1`, `S2`, …): states ordered by explained variance when no template file is used.

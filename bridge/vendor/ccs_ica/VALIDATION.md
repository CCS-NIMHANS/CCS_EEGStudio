# ccs_ica — Validation Snapshot

Included modules: EEGLAB `runica` + `pop_runica` (BSD-2-Clause), Picard (`picard.rs`, BSD-3-Clause),
ICLabel (`iclabel.rs`, BSD-2-Clause), component selection helpers (`autoremove.rs`),
clean-room blink detection (`blink.rs`, Kleifges et al. 2017 BLINKER),
clean-room standard Euclidean ASR (`burst_repair.rs`, Mullen et al. 2015 / Blum et al. 2019 / Miyakoshi 2023),
clean-room polyphase resampler (`resample.rs`, SciPy BSD-3-Clause),
BSS-CCA (`bss_cca.rs`, mne-denoise BSD-3-Clause),
and the in-memory two-stage studio API (`studio.rs`).

Do not copy code from other CCS repositories without a licence check (`docs/LICENSING_POLICY.md`).

CLI: `ccs_ica <pop_runica|picard|blink|bss_cca|studio|iclabel|net|resample|ica1|ica2|select> <case_dir> <out_dir>`

## Parity & validation notes
| stage | result |
|---|---|
| `pop_runica` (replayed permutations) | W/winv max diff 1e-6..1e-4; only component *sign* differs in PCA path |
| ICLabel features | verified against EEGLAB ICLabel with SciPy `resample_poly` (< 1e-9 vs SciPy reference) |
| blink detection (`blink.rs`) | Clean-room implementation from Kleifges et al. (2017), BLINKER (1–7 Hz band, pAVR/nAVR > 4.5) |
| standard ASR (`burst_repair.rs`) | Clean-room implementation from Mullen et al. (2015), Blum et al. (2019), Miyakoshi (2023); does not claim parity with EEGLAB |
| BSS-CCA (De Clercq 2006) | vs mne-denoise `BSSCCA`: 2.3e-10 (n_remove=3), 1.2e-10 (6), 2.3e-10 (rho_threshold 0.98) |
| Picard | vs python-picard: 1e-12 (std, ortho), 3e-6 (ortho, extended=False) |

## Known limits
* `runica` is clock-seeded in EEGLAB, so independent runs are only statistically comparable; parity is shown by replaying logged draws.
* PCA-path component sign follows the eigen-solver.
* `burst_repair.rs` applies a fixed 6–15 Hz sensitivity dip to protect brain rhythms, so artifacts lying solely inside 6–15 Hz are attenuated less.

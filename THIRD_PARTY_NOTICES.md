# Third-Party Notices

CCS EEG Studio's own source code is released under the [MIT License](LICENSE). Third-party code, neural-network weights, anatomy/atlas templates, example screenshots depicting external datasets, and institutional logos retain their respective licences listed below. Full licence texts are bundled in `docs/licenses/` (and `assets/fonts/LICENSE_DEJAVU.txt` for DejaVu Sans).

## Algorithms, Data, Templates, and Media Components

| Component / Source | Repository Path(s) | Upstream Source | Licence | What Was Taken | Licence Text |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **EEGLAB** | `bridge/vendor/ccs_ica/src/runica.rs`, `bridge/vendor/ccs_ica/src/pop_runica.rs`, `bridge/vendor/ccs_ica/src/autoremove.rs` | [sccn/eeglab](https://github.com/sccn/eeglab) | BSD-2-Clause | Code (Infomax / `pop_runica` / `pop_subcomp` numerical routines) | `docs/licenses/EEGLAB-BSD-2-Clause.txt` |
| **ICLabel** | `bridge/vendor/ccs_ica/src/iclabel.rs`, `bridge/vendor/ccs_ica/data/netICL.bin` | [sccn/ICLabel](https://github.com/sccn/ICLabel) | BSD-2-Clause | Code + pre-trained network weights (`netICL.bin`) | `docs/licenses/ICLabel-BSD-2-Clause.txt` |
| **python-picard** | `bridge/vendor/ccs_ica/src/picard.rs` | [mind-inria/picard](https://github.com/mind-inria/picard) | BSD-3-Clause | Code (Picard / Picard-O algorithm) | `docs/licenses/python-picard-BSD-3-Clause.txt` |
| **mne-denoise** | `bridge/vendor/ccs_ica/src/bss_cca.rs` | [mne-tools/mne-denoise](https://github.com/mne-tools/mne-denoise) | BSD-3-Clause | Code (BSS-CCA muscle cleaner) | `docs/licenses/mne-denoise-BSD-3-Clause.txt` |
| **MNE-Python** | `bridge/src/mne_fif.rs`, `bridge/vendor/ccs_algorithm/src/eeg/montage.rs`, `bridge/vendor/ccs_algorithm/src/eeg/ransac.rs`, `lib/src/topostats/etfce.dart`, `lib/src/topostats/topo_interp.dart`, `lib/src/topostats/mne_constants.dart` | [mne-tools/mne-python](https://github.com/mne-tools/mne-python) | BSD-3-Clause | Code (incl. Perrin et al. 1989 spherical spline interpolation `_calc_g` / `_make_interpolation_matrix`) + montage coordinate constants | `docs/licenses/MNE-Python-BSD-3-Clause.txt` |
| **mne-connectivity** | `bridge/vendor/ccs_algorithm/src/eeg/connectivity.rs` | [mne-tools/mne-connectivity](https://github.com/mne-tools/mne-connectivity) | BSD-3-Clause | Code (spectral connectivity estimators) | `docs/licenses/mne-connectivity-BSD-3-Clause.txt` |
| **Frites** | `bridge/vendor/ccs_algorithm/src/eeg/information.rs` | [brainets/frites](https://github.com/brainets/frites) | BSD-3-Clause | Code (Gaussian-copula MI / CMI estimators) | `docs/licenses/Frites-BSD-3-Clause.txt` |
| **antropy** | `bridge/vendor/ccs_algorithm/src/eeg/nonlinear.rs` | [raphaelvallat/antropy](https://github.com/raphaelvallat/antropy) | BSD-3-Clause | Code (entropy, fractal dimension, and DFA formulas) | `docs/licenses/antropy-BSD-3-Clause.txt` |
| **Lempel-Ziv_Complexity** | `bridge/vendor/ccs_algorithm/src/eeg/nonlinear.rs` | [Naereen/Lempel-Ziv_Complexity](https://github.com/Naereen/Lempel-Ziv_Complexity) | MIT | Code (Kaspar–Schuster LZ complexity) | `docs/licenses/Lempel-Ziv_Complexity-MIT.txt` |
| **SciPy** | `bridge/vendor/ccs_ica/src/resample.rs`, `bridge/vendor/ccs_ica/src/butter.rs`, `lib/src/topostats/topo_interp.dart`, `lib/src/erp/sci_stats.dart` | [scipy/scipy](https://github.com/scipy/scipy) | BSD-3-Clause | Code (`resample_poly`, Butterworth SOS, Clough–Tocher, stats) | `docs/licenses/SciPy-BSD-3-Clause.txt` |
| **NumPy** | `lib/src/erp/np_random.dart`, `lib/src/erp/sci_stats.dart`, `lib/src/topostats/etfce.dart` | [numpy/numpy](https://github.com/numpy/numpy) | BSD-3-Clause | Code (PCG64 / SeedSequence, RandomState, pairwise sum) | `docs/licenses/NumPy-BSD-3-Clause.txt` |
| **specparam / fooof** | `bridge/vendor/ccs_algorithm/src/eeg/spectral.rs` | [fooof-tools/fooof](https://github.com/fooof-tools/fooof) | Apache-2.0 | Code (aperiodic/periodic parameterization) | `docs/licenses/specparam-Apache-2.0.txt` |
| **UnfoldSim.jl** | `lib/src/erp/unfold_sim.dart` | [unfoldtoolbox/UnfoldSim.jl](https://github.com/unfoldtoolbox/UnfoldSim.jl) | MIT | Code (synthetic ERP overlap simulation) | `docs/licenses/UnfoldSim-MIT.txt` |
| **microsynt** | `bridge/src/microstate_syntax.rs` | [Frederic-vW/EEG_microstates](https://github.com/Frederic-vW/EEG_microstates) | MIT | Code / definitions (Markov entropy representation) | `docs/licenses/microsynt-MIT.txt` |
| **Matplotlib** | `lib/src/topostats/mpl_colormaps.dart`, `lib/src/topostats/mpl_text.dart`, `lib/src/topostats/mpl_ticker.dart` | [matplotlib/matplotlib](https://github.com/matplotlib/matplotlib) | Matplotlib License | Code + colour-map LUTs | `docs/licenses/Matplotlib-License.txt` |
| **media_kit** | `lib/src/media/media_sync_service.dart`, `lib/src/media/synced_media_panel.dart` | [media-kit/media-kit](https://github.com/media-kit/media-kit) | MIT | Package dependency (video/audio playback wrapper) | `docs/licenses/media_kit-MIT.txt` |
| **libmpv & FFmpeg** | Bundled dynamically via `media_kit_libs_macos_video` (`v0.6.0`) and `media_kit_libs_windows_video` (`mpv-dev-x86_64-20230924-git-652a1dd`); system packages on Linux | [mpv-player/mpv](https://github.com/mpv-player/mpv), [FFmpeg](https://ffmpeg.org/download.html), [media-kit/libmpv-darwin-build](https://github.com/media-kit/libmpv-darwin-build), [media-kit/libmpv-win32-video-build](https://github.com/media-kit/libmpv-win32-video-build) | LGPL-2.1+ / LGPL-3.0+ (macOS `libavcodec` verified `LGPL version 3 or later`, no `--enable-gpl`) | Separate replaceable shared libraries (non-GPL builds) | `docs/licenses/LGPL-2.1.txt`, `docs/licenses/LGPL-3.0.txt` |
| **DejaVu Sans** | `assets/fonts/DejaVuSans.ttf` | [DejaVu Fonts](https://dejavu-fonts.github.io/) | Bitstream Vera / Arev / Public Domain | Font data | `assets/fonts/LICENSE_DEJAVU.txt` |
| **FreeSurfer `fsaverage` / Desikan–Killiany** | `bridge/vendor/ccs_algorithm/src/resources/fsaverage_1005_roi.json.gz`, `tools/build_fsaverage_leadfield.py`, `assets/source_review_geometry.json`, `assets/source_regions.json`, `tools/build_source_review_geometry.py` | [FreeSurfer](https://surfer.nmr.mgh.harvard.edu/) | FreeSurfer Software License Agreement | Derived `fsaverage, 3-shell BEM` (`oct6`, 8,196 sources) forward leadfield + DK68 ROI mapping, and 2D template cortical projection boundaries & ROI names (not covered by MIT) | `docs/licenses/FreeSurfer-License.txt` |
| **ERP CORE** | `lib/src/erp/task_guides.dart`, `assets/erp_group_protocols/erp_core.json`, `screenshots/` (listed in `screenshots/SOURCES.md`) | [Kappenman et al. (2021)](https://erpinfo.org/erp-core) | CC BY-SA 4.0 (strictest of erpinfo.org CC BY-SA 4.0 / OSF CC BY 4.0) | Preset parameters and example screenshots (pictures are NOT covered by MIT) | `docs/licenses/CC-BY-SA-4.0.txt` |

## Own Implementations of Published Methods (Method Only — No Third-Party Code)

| Feature / Method | Repository Path(s) | Citation / Reference | Notes |
| :--- | :--- | :--- | :--- |
| **Standard ASR** | `bridge/vendor/ccs_ica/src/burst_repair.rs` | Mullen et al. (2015), Blum et al. (2019), Miyakoshi (2023) | Clean-room Euclidean implementation; fixed 6–15 Hz sensitivity dip to protect brain rhythms. |
| **Eye-Blink Detector** | `bridge/vendor/ccs_ica/src/blink.rs` | Kleifges et al. (2017), BLINKER, doi:10.3389/fnins.2017.00012 | Clean-room implementation from published algorithm. |
| **ECG R-Peak Detection** | `bridge/vendor/ccs_algorithm/src/eeg/ecg.rs` | Pan & Tompkins (1985), IEEE Trans. Biomed. Eng. | Own implementation from published algorithm. |
| **Multi-Band DFA** | `bridge/vendor/ccs_algorithm/src/eeg/dfa.rs` | Hardstone et al. (2012), doi:10.3389/fphys.2012.00450 | Clean-room implementation (no fE/I). |
| **IRASA** | `bridge/vendor/ccs_algorithm/src/eeg/spectral.rs` | Wen & Liu (2016), doi:10.1007/s10548-015-0448-0 | Own implementation from published method. |
| **Weighted Graph Theory** | `bridge/vendor/ccs_algorithm/src/eeg/graph_theory.rs`, `bridge/tests/reference/graph_ref.py` | Brandes (2001), Blondel et al. (2008), Onnela et al. (2005), Fagiolo (2007), Rubinov & Sporns (2010) | Own implementation of published formulas. |
| **3-Shell XPIKAN Solver** | `bridge/vendor/ccs_algorithm/src/eeg/xpikan.rs` | Fokas, Aghaei & Hashemzadeh (2026); Liu et al. (2024); Jagtap & Karniadakis (2020) | Own linear-system solver from published math (no PyTorch repository code). |
| **Continuous FIR Overlap Correction** | `bridge/src/erp_overlap.rs`, `bridge/src/erp_workbench.rs`, `bridge/src/erp_math.rs` | Ehinger & Dimigen (2019), doi:10.7717/peerj.7838 | Own sparse linear FIR/LSQR implementation (method only; no Unfold code). |
| **State Dynamics Analysis** | `bridge/src/state_dynamics.rs` | Mikhaylets et al. (2024), doi:10.3389/fninf.2023.1301718; Sci Rep 2026 (s41598-026-45893-4) | Own implementation from published method. |
| **eTFCE** | `assets/group_stats.py` | Smith & Nichols (2009); Mensen et al. (2013) | Own CCS implementation from published method. |

## Open-Source Dependencies

- **Rust Compute Engine:** Locked in `bridge/Cargo.lock`. Includes `nalgebra` (**BSD-3-Clause**), `rustfft` (MIT OR Apache-2.0), `rayon` (MIT OR Apache-2.0), `serde` / `serde_json` (MIT OR Apache-2.0), `statrs` (MIT), `matfile` (MIT), `flate2` (MIT OR Apache-2.0), `matrixmultiply` (MIT/Apache-2.0), `rand` (MIT OR Apache-2.0), `regex` (MIT OR Apache-2.0), and `approx` (Apache-2.0).
- **Dart / Flutter Packages:** Every direct and transitive package (70 total) is listed with its licence in `docs/licenses/dart_packages.md` (note: transitive `dbus 0.7.14` is **MPL-2.0**, used unmodified; licence text in `docs/licenses/MPL-2.0.txt`).

## Downloaded by the user, not distributed by us

- **MetaMaps template maps (`MetaMaps_2023_06.set`):** Averaged microstate template maps of 40 study map sets from Koenig et al. (2024), *Brain Topography* 37:218–231, doi:10.1007/s10548-023-00993-6. Published by the authors as part of MICROSTATELAB under the **GPL**. This file is **never** included in the CCS EEG Studio repository, tests, installers, or release artifacts. When a user clicks **Download MetaMaps** in the app, it is downloaded from the authors' pinned commit directly into the user's application support folder after verifying exact byte size (`77768` bytes) and SHA-256 (`ea2e94c09ab5ff7e213847a8120b110d2818d77bea812e2a5333d1e96029f5c2`).

## Excluded from MIT

- Institutional logos (`assets/logo.png`, `screenshots/ccs_logo.png`): CCS, NIMHANS, and Axxonet — all rights reserved.
- Example screenshots depicting ERP CORE recordings: CC BY-SA 4.0 (see `screenshots/SOURCES.md`).
- FreeSurfer `fsaverage` / Desikan–Killiany head model and template geometry (`bridge/vendor/ccs_algorithm/src/resources/fsaverage_1005_roi.json.gz`, `assets/source_review_geometry.json`, `assets/source_regions.json`): FreeSurfer Software License Agreement.

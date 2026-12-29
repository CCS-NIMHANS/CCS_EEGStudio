<p align="center">
  <img src="screenshots/ccs_logo.png" width="140" alt="Centre for Consciousness Studies Logo">
</p>

<h1 align="center">CCS EEG Studio</h1>

<p align="center">
  <b>Native-speed EEG preprocessing, feature extraction, state dynamics, ERP/ERSP/rERP/ML analysis, and reporting</b>
</p>

<p align="center">
  A Research & Engineering Collaboration of<br>
  <b>Centre for Consciousness Studies (CCS)</b>, Department of Neurophysiology,<br>
  <b>National Institute of Mental Health and Neurosciences (NIMHANS)</b>, Bengaluru, India &nbsp;🤝&nbsp;
  <a href="https://axxonet.com/"><b>Axxonet</b></a>
</p>

<p align="center">
  <a href="https://github.com/CCS-NIMHANS/CCS_EEGStudio/releases/latest"><img alt="Latest release v1.4.0" src="https://img.shields.io/badge/Release-v1.4.0-2563eb"></a>
  <a href="https://github.com/CCS-NIMHANS/CCS_EEGStudio/actions/workflows/build.yml"><img alt="Build desktop apps" src="https://github.com/CCS-NIMHANS/CCS_EEGStudio/actions/workflows/build.yml/badge.svg"></a>
  <a href="https://github.com/CCS-NIMHANS/CCS_EEGStudio/releases/latest"><img alt="Download for macOS, Windows, and Linux" src="https://img.shields.io/badge/Downloads-macOS%20%7C%20Windows%20%7C%20Linux-16a34a"></a>
</p>

<p align="center">
  <b>Current version: 1.4.0</b> ·
  <a href="docs/wiki/Home.md"><b>Visual Wiki</b></a> ·
  <a href="CHANGELOG.md"><b>Release Notes</b></a> ·
  <a href="docs/methods_and_validation.md"><b>Methods &amp; Validation</b></a> ·
  <a href="docs/RELEASE_SOP.md"><b>Release CI SOP</b></a> ·
  <a href="CODE_SIGNING_POLICY.md"><b>Code Signing Policy</b></a> ·
  <a href="https://github.com/CCS-NIMHANS/CCS_EEGStudio/issues"><b>Report Issue</b></a>
</p>

---

## 📥 Quick Download

| Platform | Package | Direct Download |
| :--- | :--- | :--- |
| **macOS** | Universal (Apple Silicon + Intel) ZIP (macOS 12+) | [CCSEEGStudio-macos.zip](https://github.com/CCS-NIMHANS/CCS_EEGStudio/releases/latest/download/CCSEEGStudio-macos.zip) |
| **Windows (Recommended, signed)** | Microsoft Store (Windows 10/11; periodic stable milestones) | Search **CCS EEG Studio** in Microsoft Store |
| **Windows (Direct `.exe`, unsigned)** | 64-bit Installer (Windows 10/11; latest daily/direct releases) | [CCSEEGStudio-Installer.exe](https://github.com/CCS-NIMHANS/CCS_EEGStudio/releases/latest/download/CCSEEGStudio-Installer.exe) |
| **Linux (Debian / Ubuntu)** | amd64 `.deb` | [CCSEEGStudio-linux-amd64.deb](https://github.com/CCS-NIMHANS/CCS_EEGStudio/releases/latest/download/CCSEEGStudio-linux-amd64.deb) |
| **Linux (RHEL / AlmaLinux)** | x86_64 `.rpm` | [CCSEEGStudio-linux-x86_64.rpm](https://github.com/CCS-NIMHANS/CCS_EEGStudio/releases/latest/download/CCSEEGStudio-linux-x86_64.rpm) |

> 📦 Checksums (`SHA256SUMS.txt`) and all assets are on the **[GitHub Releases Page](https://github.com/CCS-NIMHANS/CCS_EEGStudio/releases/latest)**. Choose **Updates** in the app header, then **Download & update** (Microsoft Store installs update through the Microsoft Store; direct `.exe` installs update via the verified GitHub installer). macOS uses the universal ZIP, and Linux uses the x86-64 per-user bundle. Close the active analysis before replacing the app.

<details>
<summary><b>🪟 Windows SmartScreen, 🍏 macOS Gatekeeper & 🐧 Multi-User Linux Server Install</b></summary>

**Windows (Direct `.exe` SmartScreen warning):**
The direct GitHub installer (`CCSEEGStudio-Installer.exe`) is unsigned and verified via `SHA256SUMS.txt`. When downloading or launching it:
1. If your browser (Edge/Chrome) flags the download, select **Keep** / **Keep anyway**.
2. When **Windows Defender SmartScreen** shows *"Windows protected your PC"*, click **More info** → **Run anyway**.
3. Prefer zero security prompts? Install **CCS EEG Studio** from the **Microsoft Store** (signed by Microsoft upon Store certification).

**macOS (first launch):**
```sh
xattr -rd com.apple.quarantine ~/Downloads/CCS\ EEG\ Studio.app
mv ~/Downloads/CCS\ EEG\ Studio.app /Applications/
```

**Linux multi-user server (AlmaLinux / RHEL / Ubuntu / Debian):**
```bash
curl -fsSL https://raw.githubusercontent.com/CCS-NIMHANS/CCS_EEGStudio/main/scripts/install_linux.sh | sudo bash
# Update later:
sudo update-ccs-eeg-studio
```
Non-admin users can install/update per-user without `sudo` (see [Server Controls](docs/server_and_plot_controls.md)).

</details>

<!-- Retake interactive preprocessing demo GIF from ERP CORE or simulated data -->

---

## What's new in v1.4.0

- **MIT Licence Clean-Up & Clean-Room Replacements.** Replaced ASR, blink detection, heartbeat detection, DFA, and polyphase resampling with clean-room or permissively licensed implementations. Removed GEDAI, wICA, iCanClean, fE/I, and older ASR variants; old settings and results still open with a clear note (old ASR cutoffs convert automatically to the new scale).
- **Corrected `fsaverage` 3-Shell BEM Head Model.** Replaced the previous head model where electrodes were misplaced. **Source results from version 1.3.4 and earlier should be calculated again.**
- **User-Downloaded Microstate Templates (`MetaMaps_2023_06.set`).** Microstate class letters (`A–G`) are assigned using a template `.set` file downloaded once by the user on opt-in (or a chosen local file); without one, states are labelled `S1, S2, …`. All classes are assigned together so clear matches come first (largest sum of `r^4`), and 6-state analyses now show `G` where older versions wrote `F`.
- **Example recordings withdrawn** from the repository, and third-party licence texts are bundled inside every installer and visible under **File → Licences**.

<details>
<summary><b>Previously in v1.3.4</b></summary>

- **Filter-Safe IRASA & FOOOF/specparam Fit Ranges (`auto` / `manual` / `legacy`).** Fit ranges now adapt to the filters applied to the recording (low-pass, high-pass, and IRASA's `1.9×` resampling span) with a sharper automatic FIR high-pass (`0.5 Hz` transition floor, restoring Delta: IRASA `1–21 Hz`, FOOOF `1–40 Hz` on default `0.5–40 Hz` FIR), updated IIR margins (low-pass `0.6×` / `0.75×`; high-pass `3×` order 2 / `2×` order ≥ 4), roll-off safety-net detection, settings dialog controls (including manual min/max Hz and acquisition filter inputs), and `<output>.spectral_ranges.json` + `.ccsanalysis` provenance export.
- **Fixed Oscillatory AUC & Spectral Edge (`auc_FOOOF`, `auc_Irasa`, `oscspectraledge_*`).** Removed double aperiodic subtraction so AUC reports positive oscillatory area above the aperiodic fit, and fixed `oscspectraledge_*` to the interpolated true frequency below which half of the oscillatory power lies (`NaN` when no oscillatory power is present; IRASA gates at 5% of the aperiodic area). Values differ from earlier outputs.
- **Updated FOOOF Defaults.** Changed default FOOOF maximum peaks from `20` to `5`.

</details>

<details>
<summary><b>Previously in v1.3.3</b></summary>

- **Mastoid `M1`/`M2` Kept as EEG (`TP9`/`TP10`).** Stopped auto-dropping `M1` and `M2` as non-EEG auxiliary channels; both are now retained as EEG and canonicalized to `TP9`/`TP10` (with collision protection when `TP9`/`TP10` already exist).
- **Batch Channel Include/Reject UI & Consistency Audit.** Automatically inspects queued batch files, populates channel controls from a random template file (with **Random file** shuffle), shows per-channel presence (`present/total`), logs cross-file channel count/label/order/rate consistency to the Activity Log and `Batch_Channel_Audit.csv` / `.json`, and adds **Keep common only** / **Reject uncommon** controls for batch statistics.
- **Fixed `"Preprocessing failed with code 1"` & Protocol Save/Load.** Fixed binary staging for mapped recordings (`BatchChannels`), captured engine `stderr` reliably, persisted channel type overrides and batch channel mappings in `.ccspipeline` / `.ccsprotocol` files, and added direct preprocessing protocol Load/Save controls in Single File Preprocess.

</details>

<details>
<summary><b>Previously in v1.3.2</b></summary>

- **Full Extended `10-05` & Up to 256-Ch BioSemi / EGI Montages.** Added the complete extended `10-05` inferior ring (`AF11/12`, `F11/12`, `FT11/12`, `T11/12`, `TP11/12`, `P11/12`, `PO11/12`, `O11/12`), `O9/O10`, `T1/T2`, and `CB1/CB2/CBz`, plus BioSemi ActiveTwo `128`/`160`/`256` (`A1`–`H32`) and EGI HydroCel `64/65` (complementing `128` and `256`) with collision-free `MontageNet` auto-detection and zero-padding cleanup (`A05`→`A5`, `E005`→`E5`).

</details>

<details>
<summary><b>Previously in v1.3.1</b></summary>

- **Complete 128-Ch RapidCap / Neuroscan `10-05` Coverage (`F11`, `F12`, `FT11`, `FT12`, `CBz`).** Added MNE-aligned 3D head-frame and 2D topomap coordinates (`0.97 mm` median fit across `121` common anchors) for the 5 inferior-ring/cerebellar extended `10-05` labels (`F11`, `F12`, `FT11`, `FT12`, `CBz`), resolving all `126/126` EEG channels (`128` total with `M1`/`M2`) without falling back to unlocated warnings.

</details>

<details>
<summary><b>Previously in v1.3.0</b></summary>

- **Name-Preserving `10-05` & EGI 128/256 Montage Support.** Replaced order-altering positional presets with name-based cleaning across `343` `standard_1005` + `CB1`/`CB2` locations, legacy `10-20` aliases (`T3→T7`, `T4→T8`, `T5→P7`, `T6→P8`), and EGI HydroCel 128/256 geodesic coordinates (`E005`→`E5`, `VREF`/`E129`/`E257`→`Cz`), including mixed `10-05` + EGI recordings.
- **Fast Binary Preprocessing & Single-Epoch `.set` Fix.** Eliminated repeated multi-hundred-MB JSON rewrites (`input_temp.ccseeg.json`) during interactive preprocessing via direct binary `.fif`/`.ccseeg` staging, and enabled Muscle (`bss_cca`) cleaning on single-trial continuous `.set` files.
- **Temporary Disk Cache Detection & Cleanup.** Added automatic startup stale-cache detection (`>= 50 MB`) and `File → Check & Clear Temporary Caches…` to reclaim disk space safely without touching active sessions.
- **Readable Dark Mode Release Notes & macOS App Icon.** Made Update dialog release notes theme-aware with `Installed → Latest` version pills, fixed macOS `AppIcon.icns` multi-resolution packaging (`CFBundleIconFile = AppIcon`), and refreshed LaunchServices after app updates.

</details>

<details>
<summary><b>Previously in v1.2.74</b></summary>

- **Fast ML Block Permutations & Live Progress.** Eliminated the `63%` permutation stall on high-dimensional multi-window datasets (`1s`–`16s` across 10+ states) using column-major 1-pass histogram CART trees, an orthonormal randomized PCA subspace with flat mini-batch SGD for `LogReg_L2` / `LinearSVM`, pre-whitened Crossnobis RDM, and live Rayon progress updates across permutations and pairwise TreeSHAP (~3 s for 11 recordings & 500 permutations).

</details>

<details>
<summary><b>Previously in v1.2.73</b></summary>

- **Native Rust + Dart ML, TreeSHAP & Crossnobis State Analysis.** Run state decoding, out-of-sample TreeSHAP, single/multi-subject common-scale 2D Metric MDS, Concentric-Ring Polar Impact profiles, and interactive **All Features** inspection natively without Python or Matplotlib. Automatically uses all extracted time windows (`[1s]`, `[2s]`, `[4s]`, `[8s]`, `[16s]`) and supports one-click **Reload Existing / Load Saved…** for previously saved runs.
- **Faster Feature Plots & Reliable Multi-Window Switching.** Native Rust CSV parsing and State Dynamics computation accelerate loading, keep `.ccsanalysis` metadata intact, show readable event marker labels and live progress indicators, and let you switch `Feature` and `Extraction window` anytime without stalling.
- **External Marker Import & Alignment.** Use **Import / Align Markers** in the EEG viewer to import CSV/TSV/XLSX event tables with PsychoPy/E-Prime/custom alignment and time-unit conversion.
- **Individuals QC, Factor Spreadsheet & Store Update Routing.** Inspect/exclude individual participants in Grand Average, edit factor tables in an inline **Spreadsheet** tab, pick explicit `Cond B − Cond A` differences in Grouped ERP Figure Studio, and update seamlessly via Microsoft Store or verified GitHub Releases.

</details>

<details>
<summary><b>Previously in v1.2.72</b></summary>

- **Repeated-session ERP review.** Open a parent folder containing saved ERP analyses. Use **Within subject** to compare sessions for one participant and **Across subjects** for session grand averages. Use **Continue to statistics** to carry the session and participant fields into the model.
- **Guided ERP workflow.** Load raw or cleaned EEG, define stimulus events and B − A, review condition averages to choose the ROI and window, then measure. Waveforms default to positive up.
- **Multi-window features.** Enter several extraction durations in seconds. In **Plots & Report**, select **Extraction window** to plot one duration at a time.
- **Appearance.** Use **File → UI settings** for light, dark or system mode, text size, accent palette and contour or smooth scalp maps. Use the toolbar controls to collapse panels or enter Focus view.

</details>

<details>
<summary><b>Previously in v1.2.69</b></summary>

- **Unclipped Publication Stats Brackets & Bracket-Mode Sync:** Unified shared y-axis headroom across uneven facet columns in `Export Stats Figure (PNG/SVG/PDF)…` so every significance bracket line and label renders cleanly inside panels without colliding with titles or legends, synced with the active `Off` / `Top 4` / `All` setting.
- **Interactive Measurement Window & Offline Re-Measurement in Grouped ERP Studio:** Added a live `RangeSlider` synced to `.ccserp` epoch bounds with optional live preview refresh and a 1-click **`Re-measure ERPs & update stats`** action that re-measures ROI waveforms directly from cached `.ccserp` files (matching recordings strictly by path/basename before `subjid`) and updates Group Statistics automatically.
- **Persistent Studio & Group Workbench Arrangements:** ROI channels, measurement window, axis bounds, `Negative up`, cohort colours, facet/condition selections, plot roles, bracket mode, and comparison choices persist across mode switches, re-measured CSV reloads, and studio/workbench reopens.
- **Offline Window/ROI Re-Measurement for Saved `.ccserp` Folders:** Opening an already-analyzed `.ccserp` folder syncs saved ROI, window, and profile settings into the waveform cache and recomputes measurements (including 50% fractional-area latency), reports, and Group Statistics CSV tables in memory even when original `.edf` paths from another computer are absent.

</details>

<details>
<summary><b>Previously in v1.2.68</b></summary>

- **Fast Cached Grouped ERPs & Topomaps:** Added a binary `.npz` + JSON index cache in system temp and parallel `.ccserp` parsing, cutting repeat grouped ERP & topography figure generation on 350+ recordings from ~14 s down to ~1.4 s.
- **Unfold-Style Smooth Scalp Topographies:** Replaced convex-hull `griddata` with precomputed thin-plate spline `RBFInterpolator` grids featuring 12 discrete symmetric contour bands, white dotted iso-contours, ears, nose, hollow white electrode circles, and a clean `Voltage [µV]` colorbar.
- **Channel Picker, Instant Preview Refresh & Facet Fix:** `ErpGroupFigureStudio` now defaults ROI channels from the measurement table (`Chan`), adds an interactive **`Pick channels…`** dialog, displays the ROI channel list in waveform titles, fixes `Condition × Condition` facet cross-products, and reloads fresh PNG bytes on every render so parameter edits always update the preview.
- **Built-In `UnfoldSim` EEG / ERP Simulator (`UnfoldSimStudio`):** Ported the modular 4-ingredient `UnfoldSim.jl` workflow (**Design**, **Components + 10–20 topography**, **Overlapping Onsets**, **1/f Pink/Red/White Noise & Artifacts**) with live **Ground-Truth vs. Overlap ERP** plots, 1-click **`Load into Studio`**, and multi-subject BIDS `_events.tsv` / `.ccseeg` / covariates / `ground_truth.json` export.

</details>

## ✨ What's New in v1.2.67

- **Light Theme Contrast & Readability Fixes:** Replaced the dark-theme overlay inside `GroupStatisticsWorkbench` with `buildCcsLightTheme()` and audited low-contrast text, segmented buttons, chips, expansion tiles, and plots across Microstates, ERP Workbench, Connectivity, Source Review, and Group Statistics.
- **Flexible Post-Hoc Comparison Picker & Streamlined Results:** Choose any subset of factors, comparison scope (`Simple`, `Marginal`, or `Both`), and specific level pairs (`Choose pairs…` with 1-click `vs Reference` shortcuts) with instant in-place FDR/Bonferroni re-adjustment, a 1-click `Compare groups` preset, inline `Raw ERPs` vs `ERP Differences` switching, plot bracket filtering, and 1-click `Export Stats Figure (PNG/SVG/PDF)…`.
- **Redesigned Grouped ERP Waveforms & Topomaps:** Smart 2D `facet × condition` waveform grids with one shared top legend, real 2D `cohort × condition` topography grids with one shared colorbar, canonical 10–20 channel alignment across heterogeneous channel orders (e.g. `F9`/`FT9`), and participant-level ERP difference waveforms and difference topomaps.

## ✨ What's New in v1.2.66

- **Guaranteed Universal Intel + Apple Silicon macOS Releases:** Hardened `sign_and_notarize_macos.sh` and `build_macos.sh` with automatic dual-architecture (`x86_64` + `arm64`) `ccs-eeg-engine` compilation and a strict bundle-wide Mach-O slice gate so Intel Macs run natively without missing slices.
- **Native Physiological & Artifact Event Extraction (HEP / Cognitive Strain / EOG / EMG / ECG):** Extract **Eye Blinks** (`Physio/Blink`), **Eye Movements** (`EyeMove_Left`/`EyeMove_Right`), **EMG Surges** (`EMG_Surge`, burden %), **ECG R-Peaks** (`ECG_R` with HR/SDNN/RMSSD for **Heartbeat-Evoked Potential** analysis), and optional **Artifact Bursts** via the viewer **`Extract Events`** chip or pre-cleaning preprocessing, with direct marker injection and EEGLAB `.evt` / BIDS `_events.tsv` exports.
- **Single-File & Collated Batch Preprocessing Outcome Logs:** Reports **signal lost % & duration**, dropped edge epochs, bad/interpolated/skipped channels, **signal change (NRMSE %, correlation `r`, RMS Δ%)**, **input vs. new amplitude range (`µV`)**, and physiological event counts in-app and in **`Batch_Preprocessing_Outcomes.csv` / `.json`**.

## ✨ What's New in v1.2.65

- **Light Clinical UI Theme & Workflow Persistence:** Adopted a clean light clinical palette matching **CCS Sleep Studio** across all workspaces, progress bars, waveforms, and statistical plots, with persistent green completion ticks on the Workflow Modules strip when navigating between modules and a refreshed, tightly cropped **CCS EEG Studio** app icon.
- **Universal macOS (Apple Silicon + Intel) & Windows Fixes:** Packaged `ccs-eeg-engine` as a universal `arm64 + x86_64` macOS binary, increased Windows Rayon worker stacks (`8 MB`), added Windows long-path (`\\?\...`) and short cache naming support to fix Windows source-space extraction crashes, and restored ERP Measurement Window visibility on Windows.
- **Individual Alpha & Spectral Ratios Feature Extraction:** Added toggleable **Individual Alpha** (`IAF_Hz`, `IndAlpha_PSD`, `IndTheta_PSD`, `Theta/Alpha_FreqSliding_Hz`) with a configurable search range and the 8 **Spectral Ratios** directly in the Feature Extraction panel and CSV exports.
- **Surround-Aware Interpolation & 5-Step Default Preprocessing:** Added configurable 3D surround-support checks (`min neighbors`, `max angle`, `max azimuthal gap`) to skip unsupported perimeter bad electrodes safely, set Average re-referencing as default (5 active preprocessing steps), and added `Standard (5)` / `Full (ICA)` preset chips.
- **Unified Source-Space TopoStats, State Dynamics & Batch Channel Numbers:** Routed source-level feature CSVs through the full statistical TopoStats + State Dynamics pipeline with **3-axis Glass Brains** in place of bottom scalp topoplots, updated waveform controls for `ROIs` / `12 ROIs/page`, and added numeric/positional batch channel matching across mixed channel counts.

## ✨ What's New in v1.2.64

- Standalone native multi-factor Group Statistics (`Linear Mixed Model / GLM` + Type III Wald tests), composable multi-source factor grouping, interactive Stage 4 Grouped Grand Averages, explicit `Contrast scope`, multiple ERP differences (`+ Add difference`), and enhanced statistical plots with jittered box points and Markdown in-app release notes.

## ✨ What's New in v1.2.61

- **eLORETA Inverse Model & Cleaner Glass Brain:** Implemented computationally efficient, average-reference-centered fixed-orientation **eLORETA** (Pascual-Marqui, 2007) alongside MNE, dSPM, sLORETA, LCMV, and XPIKAN; added a publication-ready model specification card (forward model, shell conductivities, atlas, $\lambda^2$, covariance) and upgraded Glass Brain with an interactive threshold slider, muted wireframe, single-row Sagittal/Coronal/Axial layout, and center `0` colorbar tick.
- **Unified Channel Setup, Live 2D Headmap & EGI Mapping:** Merged `CHANNEL TYPES` into `1. Channel setup & montage` with a live 2D headmap showing plottable vs unlocated channels, manual rename/type controls, and an `EGI HydroCel 128 -> 10-20` preset.
- **ICA Transparency:** Added explicit ICA high-pass (`1.0 Hz`) and safety-cap (`10%` components / `30%` variance) notes, robust median/MAD fit-window screening, and upgraded ICA Component Review to show major ICLabel classes + `%` and total signal variance removed.

## ✨ What's New in v1.2.60

- Preserve all SET channel labels, including datasets with empty channel metadata.
- Compiled microstate group tables include syntax; compare recordings or participant means in the results workbench.
- Raw input opens as raw, interactive steps match finalisation, and global Start fresh clears each interactive analysis.
- Unsaved-preview close prompts, temporary-cache cleanup, selectable preprocessing working drive and disk-space checks.

- ERP factor aliases, corrected cell-specific contrast markers, fitted Python GLM/MixedLM and B-minus-A waveform models.
- Grouped publication figures export PNG, SVG and PDF for ERP/topography, ERSP/ITC, and saved rERP/ML results. Earlier native group statistics should be rerun with the fitted model.

## ✨ What's New in v1.2.59

- Load XDF recordings with small isolated timestamp reversals; timing repairs remain visible.
- Manage sessions across all subject groups, or directly from each stacked plot.

## ✨ What's New in v1.2.58

- Editable batch subject IDs persist into flat output folders; existing Sub/TKG exports group by subject.
- Compatibility video renderer refreshes frames during audio playback.

## ✨ What's New in v1.2.57

- ERPimage and live ERP averages have aligned time axes; Butterfly offers condition averages from accepted trials.

- Paused timeline scrubbing shows a decoded frame for the selected video time.
- Speech tracking explains recording-wide cross-validation, moving-window evaluation and silence limitations in the UI.
- State Dynamics headings and state selectors wrap without distorting the feature mapping section.

## ✨ What's New in v1.2.56

Persistent **Start fresh**, independent audio/envelope/tracking visibility, accessible video playback controls, and corrected speech-tracking input resolution for feature CSVs.

## What's New in v1.2.55

Readable ICA/ERP scaling, matched-channel raw/clean comparison, per-file PDF reports, feature-plot media attachment, feature-specific settings, and corrected microstate map orientation with clearer sequence views. See [CHANGELOG.md](CHANGELOG.md) for details.

## What's New in v1.2.54

- **ERP workflow:** One stage navigator, direct loading from cleaned EEG / saved epochs / saved results, and a repaired preprocessing handoff. Compact measurement tables open group statistics without loading waveform arrays.
- **Interactive labels and groups:** No-regex filename setup, explicit label sources, participant/session identity, Excel cohort matching, and guided group-analysis results.
- **Connectivity and microstates:** Graph measures and Louvain communities, configurable ROIs and connectivity plots, plus clearer microstate maps, syntax and transition displays.

See [CHANGELOG.md](CHANGELOG.md) for full release notes and previous versions.

---

## 🧭 Visual Workflow & Wiki

**CCS EEG Studio** pairs a **Flutter** desktop UI with a **native Rust engine (`ccs-eeg-engine`)**—requiring no Python or MATLAB for core EEG workflows.

```mermaid
flowchart LR
  A["Open Recording<br/>EDF/EDF+, FIF, SET, VHDR,<br/>MAT, XDF, ORB, CCSEEG"] --> B["Channel Setup & Preprocess<br/>10-20 Montage, Filter, Bad Ch,<br/>ICA, Muscle (BSS-CCA), ASR"]
  B --> C1["Continuous EEG<br/>Source Space · Features ·<br/>Plots & State Dynamics"]
  B --> C2["Epochs & ERP Suite<br/>Protocol Shades · ERPimage ·<br/>Butterfly+GFP · ERSP/ITC · rERP/ML"]
  B --> C3["Batch Pipeline<br/>Multi-file Stages 1-4 ·<br/>Live Progress · Group Stats"]
  C1 --> D["Exports & Reports<br/>CSV · EDF+/FIF/CCSEEG ·<br/>SVG/PNG · PDF"]
  C2 --> D
  C3 --> D
```

### 📖 Visual Wiki Guides

| Guide | Topics Covered |
| :--- | :--- |
| [**Wiki Home**](docs/wiki/Home.md) | Architecture overview, supported formats, and end-to-end workflow map |
| [**1. Continuous & Preprocessing**](docs/wiki/Continuous-and-Preprocessing.md) | Rust XDF import, unlocated channel guard, montage presets, ICA/BSS-CCA preview |
| [**2. Features & State Dynamics**](docs/wiki/Features-and-State-Dynamics.md) | PSD/FOOOF/IRASA, DFA, connectivity, microstates, all-states feature mapping |
| [**3. Epochs & ERP Suite**](docs/wiki/Epochs-and-ERP-Suite.md) | Protocol shades, ERPimage, Butterfly + separate GFP, ERP & Topo, ERSP/ITC, rERP & ML |
| [**4. Batch & Group Statistics**](docs/wiki/Batch-and-Group-Statistics.md) | Multi-file Stage 1–4 pipeline, step toggles, progress monitor, grand-average review, shortcuts |
| [**5. Synced Video/Audio & Speech Tracking**](docs/wiki/Video-Audio-and-Speech-Tracking.md) | Timestamp-synced multi-video/audio, speech envelope, Neural Speech Tracking (TRF & Decoder) |

---

## 🖥️ Screenshots

| Main Workspace | Channel Setup & Montage |
| :---: | :---: |
| ![Main Window](screenshots/main.png) | ![Channel Selection](screenshots/channel_selection.png) |

| Preprocessing Options |
| :---: |
| ![Preprocessing Options](screenshots/preprocessing_options.png) |

| Batch Analysis Pipeline |
| :---: |
| ![Batch Analysis Pipeline](screenshots/batch_analysis.png) |

| ERPimage (Grouped Events + Topo) | Butterfly Plot + Separate GFP |
| :---: | :---: |
| ![ERPimage](screenshots/erpimage.png) | ![Butterfly Plot](screenshots/erp_butterflyplot.png) |

| ERP Waveforms & Topographies | ERSP & ITC Linked Topos |
| :---: | :---: |
| ![ERP & Topo](screenshots/erp_topo.png) | ![ERSP & ITC](screenshots/ersp_itc.png) |

| rERP & ML Decoding | ERP Measurements & Export |
| :---: | :---: |
| ![rERP & ML](screenshots/erp_regression_ml.png) | ![ERP Measurements](screenshots/erp_measurements.png) |

---

## 🚀 Building & Testing Locally

**Prerequisites:** Flutter SDK (`3.x+`) and Rust toolchain (`cargo` / `rustc`).

```bash
# 1. Build the native Rust engine
cargo build --release --manifest-path bridge/Cargo.toml

# 2. Run Flutter desktop app in development mode
flutter pub get
flutter run -d macos   # or windows / linux

# 3. Run mandatory pre-release CI preflight (Rust --release --locked + Flutter tests)
bash scripts/preflight_release.sh
```

<details>
<summary><b>📦 Packaging Production Releases (macOS / Windows / Linux)</b></summary>

```bash
./scripts/build_macos.sh                           # macOS (.app bundle)
iscc windows\installer.iss                         # Windows (Inno Setup .exe)
./scripts/build_linux_deb.sh                       # Debian / Ubuntu (.deb)
./scripts/build_linux_rpm.sh                       # RHEL / AlmaLinux (.rpm)
```

</details>

---

## 📚 Method References

| Category | App Method | Paper or Original Reference | Studio Convention / Scope |
| :--- | :--- | :--- | :--- |
| **Preprocessing** | Bad channel detection (PREP-style) | Bigdely-Shamlo et al. (2015), [doi:10.3389/fninf.2015.00016](https://doi.org/10.3389/fninf.2015.00016) | 2 s windowed robust MAD, HF noise ratio, and windowed spatial correlation on filtered `f64` channels + manual table. |
| **Preprocessing** | Spherical spline interpolation | Perrin et al. (1989), [doi:10.1016/0013-4694(89)90180-6](https://doi.org/10.1016/0013-4694(89)90180-6) | Surround-aware Legendre spherical spline over 10–05 geometry (skips bad channels lacking angular neighbor support when enabled). |
| **Preprocessing** | Infomax ICA / `runica` | Bell & Sejnowski (1995), [doi:10.1162/neco.1995.7.6.1129](https://doi.org/10.1162/neco.1995.7.6.1129); [EEGLAB](https://github.com/sccn/eeglab) | Native `runica`/`pop_runica` port; fixed seed; two-stage CCS component selection. |
| **Preprocessing** | Picard | Ablin, Cardoso & Gramfort (2018), [doi:10.1109/TSP.2018.2844203](https://doi.org/10.1109/TSP.2018.2844203); [code](https://github.com/mind-inria/picard) | Native port of `python-picard` 0.8 (extended & orthogonal). |
| **Preprocessing** | ICLabel | Pion-Tonachini et al. (2019), [doi:10.1016/j.neuroimage.2019.05.026](https://doi.org/10.1016/j.neuroimage.2019.05.026); [ICLabel](https://github.com/sccn/ICLabel) | Default network; dynamic class thresholds; recognized 10–05 scalp positions. |
| **Preprocessing** | Standard ASR | Mullen et al. (2015), [doi:10.1109/TBME.2015.2481482](https://doi.org/10.1109/TBME.2015.2481482); Blum et al. (2019), [doi:10.3389/fnhum.2019.00141](https://doi.org/10.3389/fnhum.2019.00141); Miyakoshi (2023), *SLEEP* 46(12):zsad241 | Standard ASR, our own implementation from Mullen et al. 2015, Blum et al. 2019 and Miyakoshi 2023 (`correct` & `reject`; default cutoff `10`, ≈ 20 in EEGLAB). Detection is less sensitive between 6 and 15 Hz to protect brain rhythms, so artifacts that lie only in this band are removed less. |
| **Preprocessing** | BSS-CCA | De Clercq et al. (2006), [doi:10.1109/TBME.2006.879459](https://doi.org/10.1109/TBME.2006.879459) | Lagged-signal CCA muscle cleaning with configurable count or `rho` threshold. |
| **Spectral & IAF** | Welch & Multitaper PSD | Welch (1967), [doi:10.1109/TAU.1967.1161901](https://doi.org/10.1109/TAU.1967.1161901); Thomson (1982), [doi:10.1109/PROC.1982.12433](https://doi.org/10.1109/PROC.1982.12433) | 1–40 Hz density integration; DPSS adaptive multitaper (`NW = 3`). |
| **Spectral & IAF** | Individual Alpha Frequency (`IAF_Hz`, Individual Bands) | Klimesch (1999), [doi:10.1016/S0165-0173(98)00056-3](https://doi.org/10.1016/S0165-0173(98)00056-3); Corcoran et al. (2018), [doi:10.1111/psyp.13064](https://doi.org/10.1111/psyp.13064) | Savitzky–Golay smoothed Welch PSD + 1/f subtraction (`PAF`/`CoG`); Klimesch `[IAF-6, IAF-2]` & `[IAF-2, IAF+2]` relative power. |
| **Spectral & IAF** | Frequency Sliding (`*_FreqSliding_Hz`) | Cohen (2014), [doi:10.1523/JNEUROSCI.2619-14.2014](https://doi.org/10.1523/JNEUROSCI.2619-14.2014) | Reflection-padded plateau bandpass + Hilbert phase derivative + 10-order (50–400 ms) median filter. |
| **Spectral & IAF** | FOOOF / `specparam` | Donoghue et al. (2020), [doi:10.1038/s41593-020-00744-x](https://doi.org/10.1038/s41593-020-00744-x) | Native 1–40 Hz aperiodic/periodic Gaussian peak parameterization. |
| **Spectral & IAF** | IRASA | Wen & Liu (2016), [doi:10.1007/s10548-015-0448-0](https://doi.org/10.1007/s10548-015-0448-0) | Polyphase fractional resampling (`h` factors) separating 1/f fractal and oscillatory spectra. |
| **Spectral & IAF** | Spectral Ratios & Bandpower | Klimesch (1999); Moreau et al. (2020) | Dedicated Feature Extraction toggle for 8 band ratios (`Ratio_DeltaTheta`, `Ratio_ThetaBeta`, `Ratio_DAR`, `Ratio_TBR`, etc.). |
| **Temporal & Complexity** | DFA | Hardstone et al. (2012), [doi:10.3389/fphys.2012.00450](https://doi.org/10.3389/fphys.2012.00450) | Band-limited Hilbert envelope DFA scaling exponent. |
| **Temporal & Complexity** | ACW & Nonlinear Complexity | Golesorkhi et al. (2021), [doi:10.1038/s42003-021-02483-6](https://doi.org/10.1038/s42003-021-02483-6); Higuchi (1988); Richman & Moorman (2000); Bandt & Pompe (2002); Lempel & Ziv (1976) | ACW-50/0, Higuchi FD, Petrosian FD, Sample Entropy, Permutation Entropy, and LZC. |
| **Connectivity** | iCOH, PLV, ciPLV, PLI, wPLI, MIC/MIM, GC/GC-TR | Nolte et al. (2004); Lachaux et al. (1999); Bruña et al. (2018); Stam et al. (2007); Vinck et al. (2011); Ewald et al. (2012); Winkler et al. (2016) | 4–40 Hz Morlet & multitaper connectivity + time-reversed Granger contrast (`GC − GC-TR`). |
| **State Dynamics** | EEG Microstates & Syntax | Lehmann et al. (1987); Pascual-Marqui et al. (1995); Koenig et al. (2002); Michel & Koenig (2018), [doi:10.1016/j.neuroimage.2017.11.062](https://doi.org/10.1016/j.neuroimage.2017.11.062); Koenig et al. (2024), [doi:10.1007/s10548-023-00993-6](https://doi.org/10.1007/s10548-023-00993-6); von Wegner et al. (2017) | Modified k-means, GFP peaks, Microsynt Markov entropy/complexity & per-epoch sequence CSVs. Class letters use user-downloaded MetaMaps templates (not bundled). |
| **ERP & Stats** | ERP, ERSP/ITC, rERP & e-TFCE / FDR | Luck (2014); Delorme & Makeig (2004); Ehinger & Dimigen (2019), [doi:10.7717/peerj.7838](https://doi.org/10.7717/peerj.7838); Mensen & Khatami (2013), [doi:10.1016/j.neuroimage.2012.10.027](https://doi.org/10.1016/j.neuroimage.2012.10.027); Benjamini & Hochberg (1995) | Morlet ERSP/ITC, GLM overlap deconvolution (`rERP`), e-TFCE, and split-plot Mixed-Design ANOVA / Permutation. |
| **Source Space** | MNE, dSPM, sLORETA, LCMV & XPIKAN | Hämäläinen & Ilmoniemi (1994); Dale et al. (2000); Pascual-Marqui (2002); Van Veen et al. (1997); Liu et al. (2024), [arXiv:2404.19756](https://arxiv.org/abs/2404.19756); Fokas, Aghaei & Hashemzadeh (2026), [XPIKAN](https://github.com/alirezaafzalaghaei/xpikan-forward-eeg) | 68 Desikan–Killiany ROIs (`fsaverage, 3-shell BEM`, `oct6`, FreeSurfer licence); 3-shell domain-decomposed cubic B-spline × spherical harmonic XPIKAN solver + scalp Neumann prior (method only). |
| **Audio & Speech** | Neural Speech Tracking (mTRF) | Ding & Simon (2012), [doi:10.1073/pnas.1205381109](https://doi.org/10.1073/pnas.1205381109); Crosse et al. (2016), [doi:10.3389/fnhum.2016.00604](https://doi.org/10.3389/fnhum.2016.00604); Biesmans et al. (2017), [doi:10.1109/TNSRE.2016.2571900](https://doi.org/10.1109/TNSRE.2016.2571900) | Streamed Hilbert + `env^0.3` loudness envelope, `1–15 Hz` anti-aliased EEG, Tikhonov smoothness `M` + CV, circular-shift permutation null (`N=200`). |

See [Method Validation, Parity & Limitations](docs/methods_and_validation.md) for exact mathematical conventions, fixture comparisons, and known scope limits.

---

## 🤝 Acknowledgments, Related Projects & Citation

- **Research Collaboration:** **Centre for Consciousness Studies (CCS)**, Dept. of Neurophysiology, **NIMHANS**, Bengaluru & **[Axxonet](https://axxonet.com/)**.
- **Related Repositories:** [CCS Sleep Studio](https://github.com/CCS-NIMHANS/CCS_SleepStudio) · [CCS Mobile Studio](https://github.com/CCS-NIMHANS/CCS_MobileStudio) · [CCS PPG Studio](https://github.com/CCS-NIMHANS/CCS_PPGStudio)
- **Scientific Validation:** [Method Validation & References](docs/methods_and_validation.md)
- **License:** [MIT License](LICENSE) © 2026 Dr. Arun Sasidharan, Centre for Consciousness Studies, NIMHANS. The MIT license covers our own code. Third-party components (see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and `docs/licenses/`), FreeSurfer anatomy/atlas geometry, ERP CORE example pictures (CC BY-SA 4.0; see [screenshots/SOURCES.md](screenshots/SOURCES.md)), and the CCS, NIMHANS, and Axxonet logos are not covered by MIT.

```bibtex
@software{Sasidharan2026CCSEEGStudio,
  author      = {Arun Sasidharan},
  title       = {{CCS EEG Studio}: A cross-platform desktop application for cognitive and clinical neurophysiology research, artifact cleaning, and quantitative electroencephalography},
  year        = {2026},
  institution = {Centre for Consciousness Studies, NIMHANS},
  url         = {https://github.com/CCS-NIMHANS/CCS_EEGStudio}
}
```

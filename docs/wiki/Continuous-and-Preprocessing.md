# 1. Recording Import, Channel Setup & Preprocessing

[← Wiki Home](Home.md) · [Next: Features & State Dynamics →](Features-and-State-Dynamics.md)

---

## Visual Flow

```mermaid
flowchart TD
  A["Open Recording<br/>(Rust XDF / EDF / FIF / SET / VHDR / MAT)"] --> B{"Unlocated Channels?<br/>(e.g. X, Y, Z, AUX)"}
  B -- Yes --> C["Prompt / Step 1 Banner<br/>One-click Exclude or Map Montage"]
  B -- No --> D["Step 1: Channel Setup & Montage<br/>10-20 / 10-05 Presets"]
  C --> D
  D --> E["Interactive Preprocessing Preview<br/>Apply / Update / Disable individual steps"]
  E --> F["Finalise & Use This Signal<br/>(Cached EDF+ / FIF / CCSEEG)"]
```

---

## Main Workspace & Channel Selection

| Main Continuous EEG Workspace | Channel Selection & Montage Mapping |
| :---: | :---: |
| ![Main Workspace](../../screenshots/main.png) | ![Channel Selection](../../screenshots/channel_selection.png) |

- **Fast Rust XDF Import:** `.xdf` files load via the native Rust engine (`inspect_xdf`) and automatically snap minor LSL clock drift (within `0.5%`) to the exact nominal rate (e.g. `250.0 Hz`).
- **Source-Space ROI Viewer Labels:** When viewing reconstructed DK68 source recordings (`src-...`), the waveform viewer displays ROI counts (`68 ROIs`), `ROIs/page` pagination presets (including `12 ROIs/page`), and `Manage ROIs`.
- **Unlocated Channel Guard:** Channels lacking 10–20/10–05 scalp coordinates (such as motion channels `X`, `Y`, `Z` or auxiliary channels) are flagged immediately with a one-click removal button so spatial filters (ICA, interpolation) never run on non-scalp channels (while keeping `-lh`/`-rh` source ROIs intact).

---

## Interactive Preprocessing Steps

![Preprocessing Options](../../screenshots/preprocessing_options.png)

| Step | Purpose | Key Notes |
| :--- | :--- | :--- |
| **Resample** | Uniform target sampling rate | Preserves event marker alignment |
| **Bandpass + Notch** | High-pass, low-pass & line-noise notch | Leave any field blank (`0.0`) to disable that filter |
| **Detect Bad Channels** | Flatline, correlation & line-noise check | Feeds bad-channel list to interpolation |
| **ICA / ICLabel** | Automated ocular/muscle component rejection | Respects epoch boundaries when run on epoched data |
| **Muscle Cleaning** | BSS-CCA lagged-signal muscle artifact reduction | Optional EMG cleaning |
| **ASR (standard)** | Standard ASR, our own implementation from Mullen et al. 2015, Blum et al. 2019 and Miyakoshi 2023. Detection is less sensitive between 6 and 15 Hz to protect brain rhythms, so artifacts that lie only in this band are removed less | `correct` or `reject`; default cutoff `10` (≈ 20 in EEGLAB) |
| **Interpolate (Surround-Aware)** | Spherical spline repair with 3D surround-support check | Configurable `min neighbors`, `max angle`, `max gap`; safely skips unsupported edge channels |
| **Re-reference** | Average (default) / Linked-ear / Custom ref | Default `Standard (5)` preset applies Resample, Filter, Bad Ch, Interpolate, Reference; also offers `Full (ICA+ASR)` |

> **Tip:** Click **Apply selected & finalise…** to lock the exact displayed waveform for downstream **Source Space**, **Feature Extraction**, or **Epochs & ERP** without re-running cleaning. The **Workflow Modules** strip retains green completion checkmarks across module switches, and parameter logs (`preprocessing_parameters.json`, `analysis_parameters_log.md`) are saved automatically alongside finalized outputs.

---

## Physiological Event Extraction (Blinks, Eye Movements, EMG Surges, ECG / HEP)

- Click **`Extract Events`** in the waveform toolbar (or enable **`Physiological event extraction (pre-cleaning)`** in Preprocessing Options) to detect and label:
  - **Eye Blinks (`Physio/Blink`):** VEOG / frontal EEG morphological peak detection.
  - **Eye Movements (`Physio/EyeMovement`):** HEOG / bipolar horizontal saccade velocity events (`EyeMove_Left`, `EyeMove_Right`).
  - **EMG Surges (`Physio/EMG`):** High-frequency (20–90 Hz) jaw/temporal burst envelopes with strain burden %.
  - **ECG R-Peaks (`Physio/ECG`):** Cardiac R-peak detection with HR/RMSSD/SDNN metrics for **Heartbeat-Evoked Potential (HEP)** epoching.
- Inject events directly into recording markers for **Epoch Events** / **ERP Workbench** or export EEGLAB **`.evt`** and BIDS **`_events.tsv`** sidecars.

## Preprocessing Outcome Logs (Single & Collated Batch)

- Click **`Outcome Log…`** after single-file preprocessing (or **`Outcomes`** in Batch Stage 1) to inspect **signal lost %**, **bad/interpolated/skipped channels**, **waveform signal change (NRMSE %, median `r`, RMS Δ%)**, **input vs. new amplitude range (`µV` & P1..P99)**, and ICA metrics. Batch runs automatically save **`Batch_Preprocessing_Outcomes.csv`** and **`Batch_Preprocessing_Outcomes.json`** to the batch output folder.

---

## Method References

| Step / Model | Reference |
| :--- | :--- |
| **Bad Channel Detection (PREP-style)** | Bigdely-Shamlo et al. (2015), *Front. Neuroinform.* 9:16, [doi:10.3389/fninf.2015.00016](https://doi.org/10.3389/fninf.2015.00016) |
| **Spherical Spline Interpolation** | Perrin et al. (1989), *Electroencephalogr. Clin. Neurophysiol.* 72:184–187, [doi:10.1016/0013-4694(89)90180-6](https://doi.org/10.1016/0013-4694(89)90180-6) |
| **Infomax ICA (`runica`)** | Bell & Sejnowski (1995), [doi:10.1162/neco.1995.7.6.1129](https://doi.org/10.1162/neco.1995.7.6.1129); Delorme & Makeig (2004), [doi:10.1016/j.jneumeth.2003.10.009](https://doi.org/10.1016/j.jneumeth.2003.10.009) |
| **Picard** | Ablin, Cardoso & Gramfort (2018), *IEEE Trans. Signal Process.* 66(15), [doi:10.1109/TSP.2018.2844203](https://doi.org/10.1109/TSP.2018.2844203) |
| **ICLabel** | Pion-Tonachini et al. (2019), *NeuroImage* 198:181–197, [doi:10.1016/j.neuroimage.2019.05.026](https://doi.org/10.1016/j.neuroimage.2019.05.026) |
| **Standard ASR** | Mullen et al. (2015), [doi:10.1109/TBME.2015.2481482](https://doi.org/10.1109/TBME.2015.2481482); Blum et al. (2019), [doi:10.3389/fnhum.2019.00141](https://doi.org/10.3389/fnhum.2019.00141); Miyakoshi (2023), *SLEEP* 46(12):zsad241 (own implementation) |
| **BSS-CCA** | De Clercq et al. (2006), [doi:10.1109/TBME.2006.879459](https://doi.org/10.1109/TBME.2006.879459) |
| **MNE / dSPM / sLORETA / LCMV** | Hämäläinen & Ilmoniemi (1994); Dale et al. (2000); Pascual-Marqui (2002); Van Veen et al. (1997) |
| **XPIKAN (3-Shell Physics-Informed KAN)** | Fokas, Aghaei & Hashemzadeh (2026), [XPIKAN Forward EEG](https://github.com/alirezaafzalaghaei/xpikan-forward-eeg); Liu et al. (2024), [arXiv:2404.19756](https://arxiv.org/abs/2404.19756); Jagtap & Karniadakis (2020), [doi:10.4208/cicp.OA-2020-0164](https://doi.org/10.4208/cicp.OA-2020-0164) |

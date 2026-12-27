use serde::{Deserialize, Serialize};

pub use features::BANDS;

pub fn default_true() -> bool {
    true
}

fn default_reference_mode()->String {"average".into()}
fn default_psd_method() -> String { "welch".into() }
fn default_multitaper_nw() -> f64 { 3.0 }
fn default_psd_window() -> f64 { 1.0 }
fn default_psd_average() -> String { "median".into() }
fn default_iaf_min_hz() -> f64 { 7.0 }
fn default_iaf_max_hz() -> f64 { 14.0 }
#[derive(Debug, Serialize, Deserialize, Clone)]
pub struct PsdBand { pub label:String, pub low:f64, pub high:f64 }
#[derive(Debug,Serialize,Deserialize,Clone)]
#[serde(default)]
pub struct AdvancedParameters {
    pub fooof_max_peaks:usize,
    pub fooof_peak_threshold:f64,
    pub irasa_factors:Vec<f64>,
    /// "auto" (default): fit ranges follow the filters, "manual": use `spectral_fit_*`, "legacy": fixed 1-40 Hz.
    pub spectral_range_mode:String,
    pub spectral_fit_min_hz:f64,
    pub spectral_fit_max_hz:f64,
    /// Low-/high-pass of the acquisition system, if known (0 = unknown).
    pub source_lowpass_hz:f64,
    pub source_highpass_hz:f64,
    /// Filled in by the engine from the resolved ranges (0 = not resolved, use 1-40 Hz).
    pub irasa_fit_min_hz:usize,
    pub irasa_fit_max_hz:usize,
    pub fooof_fit_min_hz:usize,
    pub fooof_fit_max_hz:usize,
    pub sample_entropy_tolerance:f64,
    pub higuchi_kmax:usize,
    pub acw_fraction:f64,
    pub gc_lags:usize,
}
impl Default for AdvancedParameters {
    fn default()->Self {Self {fooof_max_peaks:5,fooof_peak_threshold:2.0,irasa_factors:Vec::new(),spectral_range_mode:"auto".into(),spectral_fit_min_hz:0.0,spectral_fit_max_hz:0.0,source_lowpass_hz:0.0,source_highpass_hz:0.0,irasa_fit_min_hz:0,irasa_fit_max_hz:0,fooof_fit_min_hz:0,fooof_fit_max_hz:0,sample_entropy_tolerance:0.2,higuchi_kmax:10,acw_fraction:0.5,gc_lags:25}}
}
#[derive(Debug, Serialize, Deserialize, Clone)]
pub struct Options {
    pub mode: String,
    #[serde(default)]
    pub advanced_parameters:AdvancedParameters,
    #[serde(default="default_psd_method")]
    pub psd_method: String,
    #[serde(default="default_multitaper_nw")]
    pub psd_multitaper_nw: f64,
    #[serde(default="default_true")]
    pub psd_multitaper_adaptive: bool,
    #[serde(default="default_psd_window")]
    pub psd_window_seconds: f64,
    #[serde(default="default_psd_average")]
    pub psd_average: String,
    #[serde(default)]
    pub psd_bands: Vec<PsdBand>,
    #[serde(default="default_reference_mode")]
    pub reference_mode:String,
    #[serde(default)]
    pub reference_channels:Vec<String>,
    pub start_seconds: f64,
    pub end_seconds: f64,
    pub bin_seconds: f64,
    pub psd: bool,
    #[serde(default)]
    pub individual_alpha: bool,
    #[serde(default = "default_iaf_min_hz")]
    pub iaf_min_hz: f64,
    #[serde(default = "default_iaf_max_hz")]
    pub iaf_max_hz: f64,
    #[serde(default)]
    pub spectral_ratios: bool,
    pub fooof: bool,
    pub irasa: bool,
    pub nonlinear: bool,
    pub acw: bool,
    pub connectivity: bool,
    #[serde(default)]
    pub information: information::InformationOptions,
    #[serde(default)]
    pub mic: bool,
    #[serde(default)]
    pub mim: bool,
    #[serde(default)]
    pub gc: bool,
    #[serde(default)]
    pub gc_tr: bool,
    #[serde(default)]
    pub gc_contrast: bool,
    #[serde(default)]
    pub coh: bool,
    #[serde(default)]
    pub plv: bool,
    #[serde(default)]
    pub ciplv: bool,
    #[serde(default)]
    pub pli: bool,
    #[serde(default)]
    pub wpli: bool,
    #[serde(default = "default_true")]
    pub remove_non_eeg: bool,
    /// Explicit non-EEG channel labels resolved by the UI. When non-empty the
    /// engine drops exactly these channels and does not apply its own name
    /// heuristics, so UI and engine can never disagree about what is EEG.
    #[serde(default)]
    pub non_eeg_channels: Vec<String>,
    /// DFA (Detrended Fluctuation Analysis, multi-band) feature family.
    /// Legacy `dfa_fei` JSON key is accepted as an alias; fE/I has been removed.
    #[serde(default, alias = "dfa_fei")]
    pub dfa: bool,
    #[serde(default, alias = "dfa_fei_window_seconds")]
    pub dfa_window_seconds: f64,
    #[serde(default, alias = "dfa_fei_short_epoch")]
    pub dfa_short_epoch: bool,
}

impl Options {
    pub fn connectivity_test() -> Self {
        Self {
            mode: "full".into(),
            advanced_parameters:AdvancedParameters::default(),
            psd_method: "welch".into(),
            psd_multitaper_nw: 3.0,
            psd_multitaper_adaptive: true,
            psd_window_seconds: 1.0,
            psd_average: "median".into(),
            psd_bands: Vec::new(),
            reference_mode:"average".into(),
            reference_channels:Vec::new(),
            start_seconds: 0.0,
            end_seconds: 1.0,
            bin_seconds: 1.0,
            psd: false,
            individual_alpha: false,
            iaf_min_hz: 7.0,
            iaf_max_hz: 14.0,
            spectral_ratios: false,
            fooof: false,
            irasa: false,
            nonlinear: false,
            acw: false,
            connectivity: true,
            information: information::InformationOptions::default(),
            mic: true,
            mim: true,
            gc: true,
            gc_tr: true,
            gc_contrast: false,
            coh: true,
            plv: true,
            ciplv: true,
            pli: true,
            wpli: true,
            remove_non_eeg: false,
            non_eeg_channels: Vec::new(),
            dfa: false,
            dfa_window_seconds: 0.0,
            dfa_short_epoch: false,
        }
    }
}

pub struct Recording {
    pub rate: f64,
    pub labels: Vec<String>,
    pub channels: Vec<Vec<f32>>,
    pub source_epoch_samples: Option<usize>,
    pub epoch_labels: Option<Vec<String>>,
}

#[derive(Clone)]
pub struct Row {
    pub values: Vec<f64>,
    pub channel: String,
    pub epoch: usize,
    pub bin: usize,
    pub start: f64,
    pub end: f64,
    pub epoch_label: Option<String>,
}

pub mod connectivity;
pub mod graph_theory;
pub mod information;
pub mod dfa;
pub mod features;
pub mod fif_loader;
pub mod montage;
pub mod nonlinear;
pub mod orb_extract;
pub mod physio_events;
pub mod preprocessing;
pub mod ransac;
pub mod set_loader;
pub mod signal;
pub mod source_loc;
pub mod spectral;
pub mod spectral_range;
pub mod vhdr_loader;
pub mod xpikan;

mod preprocessing_cache;

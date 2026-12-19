use ccs_eeg_engine::*;
use rayon::prelude::*;
use serde::Deserialize;
use std::{env, fs, io::Write, path::Path};

#[derive(Deserialize)]
struct Job {
    #[serde(default = "default_extract_job")]
    job_type: String,
    input: String,
    #[serde(default)]
    recording_path: Option<String>,
    output: String,
    format: String,
    data_path: Option<String>,
    sample_rate: Option<f64>,
    labels: Option<Vec<String>>,
    sample_count: Option<usize>,
    epoch_count: Option<usize>,
    points_per_epoch: Option<usize>,
    epoch_seconds: f64,
    #[serde(default)]
    epoch_overlap_seconds: f64,
    #[serde(default)]
    epoch_start_seconds: Vec<f64>,
    options: Options,
    preprocessing: Option<preprocessing::PreprocessOptions>,
    /// Filters already applied to the data being analysed (from the preprocessing provenance).
    #[serde(default)]
    filter_context: Option<spectral_range::FilterContext>,
    selected_channels: Option<Vec<String>>,
    accepted_intervals: Option<Vec<[f64; 2]>>,
    rejected_intervals: Option<Vec<[f64; 2]>>,
    #[serde(default)]
    microstate_inputs: Vec<String>,
    #[serde(default)]
    microstate_names: Vec<String>,
    #[serde(default)]
    microstate_options: microstates::MicrostateOptions,
}

fn main() -> Result<(), String> {
    let _ = rayon::ThreadPoolBuilder::new()
        .stack_size(8 * 1024 * 1024)
        .build_global();
    let job_path = env::args()
        .nth(1)
        .ok_or("usage: ccs-eeg-engine <job.json>")?;
    if job_path == "--help" || job_path == "-h" {
        println!("usage: ccs-eeg-engine <job.json>");
        return Ok(());
    }
    let resolved_job_path = preprocessing::long_path(Path::new(&job_path));
    let erp_value: serde_json::Value =
        serde_json::from_slice(&fs::read(&resolved_job_path).map_err(err)?).map_err(err)?;
    if erp_value["job_type"]
        .as_str()
        .is_some_and(|t| t == "erp_workbench" || t == "inspect_erp")
    {
        let erp_job: erp_workbench::Job = serde_json::from_value(erp_value.clone()).map_err(err)?;
        let result = if erp_value["job_type"] == "inspect_erp" {
            erp_workbench::inspect(&erp_job.inputs, &erp_job.options)
        } else {
            erp_workbench::run(&erp_job, |path| {
                let mut rec = if path.to_lowercase().ends_with(".edf") {
                    load_edf(Path::new(path))?
                } else if path.to_lowercase().ends_with(".fif") {
                    mne_fif::load_fif(Path::new(path))?
                } else if path.to_lowercase().ends_with(".xdf") {
                    let xdf = ccs_eeg_engine::xdf_loader::load_xdf(Path::new(path))?;
                    xdf.recording
                } else {
                    preprocessing::load_portable(Path::new(path))?
                };
                recording_metadata::apply(&mut rec,Path::new(path))?;
                Ok(rec)
            })?
        };
        println!("{}", serde_json::to_string(&result).map_err(err)?);
        return Ok(());
    }
    if erp_value["job_type"]
        .as_str()
        .is_some_and(|t| t == "state_dynamics")
    {
        let sda_job: state_dynamics::Job = serde_json::from_value(erp_value.clone()).map_err(err)?;
        let result = state_dynamics::run(&sda_job).map_err(err)?;
        println!("{}", serde_json::to_string(&result).map_err(err)?);
        return Ok(());
    }
    if erp_value["job_type"]
        .as_str()
        .is_some_and(|t| t == "ersp_itc")
    {
        let ersp_job: ersp_itc::ErspItcJob =
            serde_json::from_value(erp_value.clone()).map_err(err)?;
        let result = ersp_itc::run(&ersp_job).map_err(err)?;
        println!("{}", serde_json::to_string(&result).map_err(err)?);
        return Ok(());
    }
    if erp_value["job_type"]
        .as_str()
        .is_some_and(|t| t == "group_ersp_itc")
    {
        let grp_job: ersp_itc::GroupErspItcJob =
            serde_json::from_value(erp_value.clone()).map_err(err)?;
        let result = ersp_itc::run_group(&grp_job).map_err(err)?;
        println!("{}", serde_json::to_string(&result).map_err(err)?);
        return Ok(());
    }
    if erp_value["job_type"]
        .as_str()
        .is_some_and(|t| t == "erp_within_stats")
    {
        let stats_job: ersp_itc::WithinErpStatsJob =
            serde_json::from_value(erp_value.clone()).map_err(err)?;
        let result = ersp_itc::run_within_erp_stats(&stats_job).map_err(err)?;
        println!("{}", serde_json::to_string(&result).map_err(err)?);
        return Ok(());
    }
    if erp_value["job_type"].as_str() == Some("inspect_xdf") {
        let input = erp_value["input"].as_str().ok_or("missing input path")?;
        let output = erp_value["output"].as_str().ok_or("missing output binary path")?;
        let stream_id = erp_value["stream_id"].as_u64().map(|v| v as u32);
        let xdf = ccs_eeg_engine::xdf_loader::load_xdf_stream(Path::new(input), stream_id)?;
        let n_samples = xdf.recording.channels.first().map(Vec::len).unwrap_or(0);
        {
            let file = fs::File::create(output).map_err(err)?;
            let mut writer = std::io::BufWriter::with_capacity(1024 * 1024, file);
            let mut buf = Vec::with_capacity(n_samples * 4);
            for ch in &xdf.recording.channels {
                buf.clear();
                for &v in ch {
                    buf.extend_from_slice(&v.to_le_bytes());
                }
                writer.write_all(&buf).map_err(err)?;
            }
            writer.flush().map_err(err)?;
        }
        let markers: Vec<serde_json::Value> = xdf
            .events
            .iter()
            .map(|e| {
                serde_json::json!({
                    "type": xdf.stream_name,
                    "description": e.label,
                    "start_seconds": e.onset,
                })
            })
            .collect();
        let json = serde_json::json!({
            "sample_rate": xdf.recording.rate,
            "labels": xdf.recording.labels,
            "sample_count": n_samples,
            "stream_id": xdf.stream_id,
            "timestamp_repairs": xdf.timestamp_repairs,
            "stream_name": xdf.stream_name,
            "markers": markers,
            "binary_path": output,
            "format": "xdf",
        });
        println!("{}", serde_json::to_string(&json).map_err(err)?);
        return Ok(());
    }
    if erp_value["job_type"].as_str() == Some("extract_audio_envelope") {
        let audio_job: speech_tracking::AudioEnvelopeJob =
            serde_json::from_value(erp_value.clone()).map_err(err)?;
        let res = speech_tracking::run_audio_envelope(&audio_job)?;
        println!("{}", serde_json::to_string(&res).map_err(err)?);
        return Ok(());
    }
    if erp_value["job_type"].as_str() == Some("factorial_lmm") {
        let lmm_job: ccs_eeg_engine::factorial_lmm::FactorialLmmJob =
            serde_json::from_value(erp_value.clone()).map_err(err)?;
        let res = ccs_eeg_engine::factorial_lmm::run_factorial_lmm(&lmm_job)?;
        if lmm_job.output_path.is_none() {
            println!("{}", serde_json::to_string(&res).map_err(err)?);
        }
        return Ok(());
    }
    if erp_value["job_type"].as_str() == Some("ml_shap") {
        let ml_job: ccs_eeg_engine::ml_shap::MlShapJob =
            serde_json::from_value(erp_value.clone()).map_err(err)?;
        let res = ccs_eeg_engine::ml_shap::run_ml_shap(&ml_job)?;
        println!("{}", serde_json::to_string(&res).map_err(err)?);
        return Ok(());
    }
    if erp_value["job_type"].as_str() == Some("parse_feature_csvs") {
        let parse_job: ccs_eeg_engine::feature_csv::ParseFeatureCsvsJob =
            serde_json::from_value(erp_value.clone()).map_err(err)?;
        let res = ccs_eeg_engine::feature_csv::run_parse_feature_csvs(&parse_job)?;
        println!("{}", serde_json::to_string(&res).map_err(err)?);
        return Ok(());
    }
    if erp_value["job_type"].as_str() == Some("align_audio") {
        let align_job: speech_tracking::AlignAudioJob =
            serde_json::from_value(erp_value.clone()).map_err(err)?;
        let res = speech_tracking::run_align_audio(&align_job)?;
        println!("{}", serde_json::to_string(&res).map_err(err)?);
        return Ok(());
    }
    if erp_value["job_type"].as_str() == Some("speech_tracking") {
        let st_job: speech_tracking::SpeechTrackingJob =
            serde_json::from_value(erp_value.clone()).map_err(err)?;
        let p = &st_job.eeg_path;
        let low = p.to_lowercase();
        let rec = if low.ends_with(".edf") {
            load_edf(Path::new(p))?
        } else if low.ends_with(".fif") {
            mne_fif::load_fif(Path::new(p))?
        } else if low.ends_with(".xdf") {
            ccs_eeg_engine::xdf_loader::load_xdf(Path::new(p))?.recording
        } else if low.ends_with(".mat") {
            fieldtrip_loader::load_fieldtrip(Path::new(p))?
        } else if low.ends_with(".vhdr") {
            vhdr_loader::load_vhdr(Path::new(p))?
        } else {
            preprocessing::load_portable(Path::new(p))?
        };
        let res = speech_tracking::run_speech_tracking(&st_job, &rec.channels, &rec.labels, rec.rate)?;
        println!("{}", serde_json::to_string(&res).map_err(err)?);
        return Ok(());
    }
    if erp_value["job_type"].as_str() == Some("extract_physio_events") {
        let input = erp_value["input"].as_str().ok_or("missing input path")?;
        let fmt = erp_value["format"].as_str().unwrap_or("");
        let data_path = erp_value["data_path"].as_str().unwrap_or("");
        let physio_opts: physio_events::PhysioEventOptions = if erp_value["physio_options"].is_null() {
            physio_events::PhysioEventOptions::default()
        } else {
            serde_json::from_value(erp_value["physio_options"].clone()).map_err(err)?
        };
        let mut recording = if fmt == "set" || input.to_lowercase().ends_with(".set") {
            if !data_path.is_empty() {
                let job: Job = serde_json::from_value(erp_value.clone()).map_err(err)?;
                load_fdt(&job)?
            } else {
                let mat = set_loader::load_set(Path::new(input))?;
                recording_from_embedded_set(&mat)?
            }
        } else if fmt == "fif" || input.to_lowercase().ends_with(".fif") {
            mne_fif::load_fif(Path::new(input))?
        } else if fmt == "mat" || input.to_lowercase().ends_with(".mat") {
            fieldtrip_loader::load_fieldtrip(Path::new(input))?
        } else if fmt == "vhdr" || input.to_lowercase().ends_with(".vhdr") {
            vhdr_loader::load_vhdr(Path::new(input))?
        } else if fmt == "xdf" || input.to_lowercase().ends_with(".xdf") {
            ccs_eeg_engine::xdf_loader::load_xdf(Path::new(input))?.recording
        } else if fmt == "ccseeg" || input.ends_with(".ccseeg.json") || input.ends_with(".ccseeg") {
            preprocessing::load_portable(Path::new(input))?
        } else {
            load_edf(Path::new(input))?
        };
        recording_metadata::apply(&mut recording, Path::new(input))?;
        let res = physio_events::extract_physio_events(&recording, &physio_opts)?;
        println!("{}", serde_json::to_string(&res).map_err(err)?);
        return Ok(());
    }
    let mut job: Job = serde_json::from_slice(&fs::read(&resolved_job_path).map_err(err)?).map_err(err)?;
    eprintln!("PROGRESS 0 Loading {}", job.input);
    if job.job_type == "microstates" {
        let paths = if job.microstate_inputs.is_empty() {
            vec![job.input.clone()]
        } else {
            job.microstate_inputs.clone()
        };
        let mut recordings = Vec::new();
        let total=paths.len();
        for (index, path) in paths.into_iter().enumerate() {
            eprintln!("PROGRESS 0 Reading microstate input {}/{}",index+1,total);
            let recording = preprocessing::load_portable(Path::new(&path))?;
            let name = job.microstate_names.get(index).cloned().unwrap_or_else(|| {
                Path::new(&path)
                    .file_stem()
                    .and_then(|x| x.to_str())
                    .unwrap_or("recording")
                    .trim_end_matches(".ccseeg")
                    .to_string()
            });
            recordings.push((name, recording));
        }
        let mut report = |percent: usize, message: &str| eprintln!("PROGRESS {percent} {message}");
        let result = microstates::analyse(
            recordings,
            Path::new(&job.output),
            &job.microstate_options,
            &mut report,
        )?;
        println!("{}", serde_json::to_string_pretty(&result).map_err(err)?);
        return Ok(());
    }

    if job.job_type == "inspect_set" {
        let mat = set_loader::load_set(Path::new(&job.input))?;
        let srate = mat
            .fields
            .get("srate")
            .and_then(|v| v.first())
            .and_then(|v| v.numeric.first().copied())
            .unwrap_or(0.0);
        let trials = mat
            .fields
            .get("trials")
            .and_then(|v| v.first())
            .and_then(|v| v.numeric.first().copied())
            .unwrap_or(1.0) as usize;

        let data = mat.fields.get("data").and_then(|v| v.first());
        let data_dims = data.map(|d| d.dims.clone()).unwrap_or_default();
        let channel_count = mat
            .fields
            .get("nbchan")
            .and_then(|v| v.first())
            .and_then(|v| v.numeric.first().copied())
            .unwrap_or(if !data_dims.is_empty() {
                data_dims[0] as f64
            } else {
                1.0
            }) as usize;
        let points_per_epoch = mat
            .fields
            .get("pnts")
            .and_then(|v| v.first())
            .and_then(|v| v.numeric.first().copied())
            .unwrap_or(if data_dims.len() > 1 {
                data_dims[1] as f64
            } else {
                0.0
            }) as usize;

        let mut labels = Vec::new();
        if let Some(chanlocs_vec) = mat.fields.get("chanlocs") {
            if let Some(chanlocs) = chanlocs_vec.first() {
                if let Some(label_fields) = chanlocs.fields.get("labels") {
                    for l in label_fields {
                        if !l.text.is_empty() {
                            labels.push(l.text.clone());
                        }
                    }
                }
            }
        }
        while labels.len() < channel_count {
            labels.push(format!("Ch {}", labels.len() + 1));
        }
        labels.truncate(channel_count);

        let mut markers = Vec::new();
        if let Some(events_vec) = mat.fields.get("event") {
            for ev in events_vec {
                let event_type = ev
                    .fields
                    .get("type")
                    .and_then(|v| v.first())
                    .map(|v| {
                        if !v.text.is_empty() {
                            v.text.clone()
                        } else if let Some(n) = v.numeric.first() {
                            format!("{}", n)
                        } else {
                            "Event".to_string()
                        }
                    })
                    .unwrap_or_else(|| "Event".to_string());
                let latency = ev
                    .fields
                    .get("latency")
                    .and_then(|v| v.first())
                    .and_then(|v| v.numeric.first().copied())
                    .unwrap_or(1.0);
                let duration = ev
                    .fields
                    .get("duration")
                    .and_then(|v| v.first())
                    .and_then(|v| v.numeric.first().copied())
                    .unwrap_or(0.0);

                let start_seconds = if srate > 0.0 {
                    (latency - 1.0) / srate
                } else {
                    0.0
                };
                let duration_seconds = if srate > 0.0 { duration / srate } else { 0.0 };

                markers.push(serde_json::json!({
                    "type": "Event",
                    "description": event_type,
                    "start_seconds": start_seconds.max(0.0),
                    "duration_seconds": duration_seconds.max(0.0),
                }));
            }
        }

        let datfile = data.map(|d| d.text.clone()).unwrap_or_default();
        let preview = if datfile.is_empty() && data.is_some_and(|d| !d.numeric.is_empty()) {
            Some(recording_from_embedded_set(&mat)?.channels)
        } else {
            None
        };
        let json = serde_json::json!({
            "sample_rate": srate,
            "labels": labels,
            "sample_count": points_per_epoch * trials,
            "epoch_count": trials,
            "points_per_epoch": points_per_epoch,
            "datfile": datfile,
            "preview": preview,
            "format": "set",
            "markers": markers,
        });
        println!("{}", serde_json::to_string_pretty(&json).map_err(err)?);
        return Ok(());
    }
    if job.job_type == "inspect_fif" {
        let rec = mne_fif::load_fif(Path::new(&job.input))?;
        let total_samples = rec.channels.first().map(Vec::len).unwrap_or(0);
        let points_per_epoch = rec.source_epoch_samples.unwrap_or(total_samples);
        let epoch_count = if points_per_epoch > 0 {
            total_samples / points_per_epoch
        } else {
            1
        };
        let stride = if epoch_count > 1 {
            1
        } else {
            (total_samples / 50_000).max(1)
        };
        let preview: Vec<Vec<f32>> = rec
            .channels
            .iter()
            .map(|ch| ch.iter().step_by(stride).copied().collect())
            .collect();
        let json = serde_json::json!({
            "sample_rate": rec.rate,
            "labels": rec.labels,
            "sample_count": total_samples,
            "epoch_count": epoch_count,
            "points_per_epoch": points_per_epoch,
            "epoch_labels": rec.epoch_labels,
            "preview": preview,
            "is_epoched":rec.source_epoch_samples.is_some(),
            "format": "fif"
        });
        println!("{}", serde_json::to_string_pretty(&json).map_err(err)?);
        return Ok(());
    }
    if job.job_type == "inspect_mat" {
        let rec = fieldtrip_loader::load_fieldtrip(Path::new(&job.input))?;
        let total_samples = rec.channels.first().map(Vec::len).unwrap_or(0);
        let points_per_epoch = rec.source_epoch_samples.unwrap_or(total_samples);
        let epoch_count = if points_per_epoch > 0 {
            total_samples / points_per_epoch
        } else {
            1
        };
        let stride = if epoch_count > 1 {
            1
        } else {
            (total_samples / 50_000).max(1)
        };
        let preview: Vec<Vec<f32>> = rec
            .channels
            .iter()
            .map(|channel| channel.iter().step_by(stride).copied().collect())
            .collect();
        let json = serde_json::json!({
            "sample_rate": rec.rate,
            "labels": rec.labels,
            "sample_count": total_samples,
            "epoch_count": epoch_count,
            "points_per_epoch": rec.source_epoch_samples,
            "epoch_labels": rec.epoch_labels,
            "preview": preview,
            "format": "mat"
        });
        println!("{}", serde_json::to_string_pretty(&json).map_err(err)?);
        return Ok(());
    }

    let mut recording = if job.format == "set" {
        if job
            .data_path
            .as_deref()
            .is_some_and(|path| !path.is_empty())
        {
            load_fdt(&job)?
        } else {
            let mat = set_loader::load_set(Path::new(&job.input))?;
            recording_from_embedded_set(&mat)?
        }
    } else if job.format == "fif" || job.input.to_lowercase().ends_with(".fif") {
        mne_fif::load_fif(Path::new(&job.input))?
    } else if job.format == "mat" || job.input.to_lowercase().ends_with(".mat") {
        fieldtrip_loader::load_fieldtrip(Path::new(&job.input))?
    } else if job.format == "vhdr" || job.input.to_lowercase().ends_with(".vhdr") {
        vhdr_loader::load_vhdr(Path::new(&job.input))?
    } else if job.format == "xdf" || job.input.to_lowercase().ends_with(".xdf") {
        let xdf = ccs_eeg_engine::xdf_loader::load_xdf(Path::new(&job.input))?;
        xdf.recording
    } else if job.format == "ccseeg" || (job.input.ends_with(".ccseeg.json") || job.input.ends_with(".ccseeg")) {
        preprocessing::load_portable(Path::new(&job.input))?
    } else {
        load_edf(Path::new(&job.input))?
    };
    recording_metadata::apply(&mut recording,Path::new(&job.input))?;
    if recording.channels.is_empty() {
        return Err("recording has no channels".into());
    }
    apply_channel_selection(&mut recording, job.selected_channels.as_deref());
    let retained_parent_epochs = if recording.source_epoch_samples.is_some() {
        select_parent_epochs(
            &mut recording,
            job.accepted_intervals.as_deref(),
            job.rejected_intervals.as_deref(),
        )?
    } else {
        apply_interval_selection(
            &mut recording,
            job.accepted_intervals.as_deref(),
            job.rejected_intervals.as_deref(),
        );
        None
    };
    let mut epoch_onsets = retained_parent_epochs
        .as_ref()
        .map(|indices| {
            indices
                .iter()
                .filter_map(|i| job.epoch_start_seconds.get(*i).copied())
                .collect::<Vec<_>>()
        })
        .unwrap_or_else(|| job.epoch_start_seconds.clone());

    if job.job_type == "export_portable" {
        let portable = serde_json::json!({"format":"ccseeg-v1","sample_rate":recording.rate,"labels":recording.labels,"channels":recording.channels,"source_epoch_samples":recording.source_epoch_samples,"epoch_labels":recording.epoch_labels});
        fs::write(&job.output, serde_json::to_vec(&portable).map_err(err)?).map_err(err)?;
        return Ok(());
    }
    if job.job_type == "preprocess" {
        let summary = preprocessing::run(
            &mut recording,
            job.recording_path.as_deref().unwrap_or(&job.input),
            &job.output,
            &job.preprocessing
                .clone()
                .unwrap_or_else(default_preprocessing),
        )?;
        let mut metadata = serde_json::to_value(&summary).map_err(err)?;
        if let Some(indices) = retained_parent_epochs {
            metadata["retained_parent_epochs"] = serde_json::json!(indices);
        }
        println!("{}", serde_json::to_string_pretty(&metadata).map_err(err)?);
        eprintln!("PROGRESS 100 Preprocessing complete");
        return Ok(());
    }

    remove_non_eeg_and_reference_configured(
        &mut recording,
        &job.options.non_eeg_channels,
        &job.options.reference_mode,
        &job.options.reference_channels,
        job.options.remove_non_eeg,
    )?;
    let epoch_samples = recording
        .source_epoch_samples
        .unwrap_or_else(|| (job.epoch_seconds * recording.rate).round() as usize)
        .max(4);
    if job.options.psd || job.options.spectral_ratios || job.options.individual_alpha {
        let is_multitaper = job.options.psd_method.eq_ignore_ascii_case("multitaper");
        if is_multitaper {
            if !job.options.psd_multitaper_nw.is_finite()
                || job.options.psd_multitaper_nw < 1.0
                || job.options.psd_multitaper_nw > 20.0
            {
                return Err(
                    "Multitaper NW time-halfbandwidth product must be between 1.0 and 20.0".into(),
                );
            }
        } else {
            if !job.options.psd_window_seconds.is_finite()
                || job.options.psd_window_seconds <= 0.0
                || job.options.psd_window_seconds * recording.rate > epoch_samples as f64
            {
                return Err(
                    "PSD window must be positive and no longer than each analysis epoch".into(),
                );
            }
            if !["median", "mean"].contains(&job.options.psd_average.as_str()) {
                return Err("PSD average must be median or mean".into());
            }
        }
        for band in &job.options.psd_bands {
            if band.label.is_empty()
                || !band.low.is_finite()
                || !band.high.is_finite()
                || band.low < 0.0
                || band.high <= band.low
                || band.high > recording.rate / 2.0
            {
                return Err("Invalid PSD frequency band".into());
            }
        }
    }
    if !job.options.psd_bands.is_empty() {
        let bands = psd_bands(&job.options);
        if (job.options.fooof || job.options.irasa) && bands.iter().any(|b| b.0 < 1.0 || b.1 > 40.0)
        {
            return Err("FOOOF/IRASA band definitions must be within 1-40 Hz (bands outside the filter-safe fit range are reported as NaN)".into());
        }
        if job.options.connectivity
            && (bands.iter().any(|b| b.1 > 40.0 || (b.0 < 4.0 && b.1 > 4.0))
                || !bands.iter().any(|b| b.0 >= 4.0))
        {
            return Err(
                "Connectivity needs bands within 4-40 Hz; bands entirely below 4 Hz are omitted"
                    .into(),
            );
        }
        if bands.iter().any(|b| {
            !b.0.is_finite()
                || !b.1.is_finite()
                || b.0 < 0.0
                || b.1 <= b.0
                || b.1 > recording.rate / 2.0
        }) {
            return Err("Invalid frequency bands".into());
        }
    }
    let parameters = &job.options.advanced_parameters;
    if parameters.gc_lags == 0
        || parameters.gc_lags >= 28
        || parameters.fooof_max_peaks > 20
        || !parameters.fooof_peak_threshold.is_finite()
        || parameters.fooof_peak_threshold <= 0.0
        || !parameters.sample_entropy_tolerance.is_finite()
        || parameters.sample_entropy_tolerance <= 0.0
        || parameters.sample_entropy_tolerance >= 1.0
        || parameters.higuchi_kmax < 2
        || parameters.higuchi_kmax > 100
        || !parameters.acw_fraction.is_finite()
        || parameters.acw_fraction <= 0.0
        || parameters.acw_fraction >= 1.0
    {
        return Err("Invalid advanced feature parameters".into());
    }
    if parameters
        .irasa_factors
        .iter()
        .any(|h| !h.is_finite() || *h <= 1.0 || *h >= 2.0)
    {
        return Err("IRASA factors must be between 1 and 2 (exclusive)".into());
    }
    validate_spectral_range_params(parameters)?;
    if (job.options.fooof || job.options.irasa) && epoch_samples < recording.rate.round() as usize {
        return Err("FOOOF and IRASA require epochs at least one second long".into());
    }
    if (job.options.fooof || job.options.irasa) && recording.rate < 80.0 {
        return Err(
            "FOOOF and IRASA require a sampling rate of at least 80 Hz (their fit range reaches 40 Hz)"
                .into(),
        );
    }
    if job.options.fooof || job.options.irasa {
        let hmax = job
            .options
            .advanced_parameters
            .irasa_factors
            .iter()
            .cloned()
            .fold(f64::NAN, f64::max);
        let hmax = if hmax.is_finite() { hmax } else { 1.9 };
        let filter_ctx = job.filter_context.clone().or_else(|| {
            job.preprocessing.as_ref().map(|p| spectral_range::FilterContext {
                filter_applied: p.filter,
                low_hz: p.low_hz,
                high_hz: p.high_hz,
                filter_type: p.filter_type.clone(),
                iir_order: p.iir_order,
                fir_taps: p.fir_taps,
                notch_hz: p.notch_hz,
            })
        });
        let mains = filter_ctx
            .as_ref()
            .map(|c| c.notch_hz)
            .filter(|m| *m > 0.0)
            .or_else(|| {
                job.preprocessing
                    .as_ref()
                    .map(|p| p.notch_hz)
                    .filter(|m| *m > 0.0)
            })
            .unwrap_or(50.0);
        let raw_mode = job.options.advanced_parameters.spectral_range_mode.trim().to_ascii_lowercase();
        let mut mode = if raw_mode.is_empty() { "auto".into() } else { raw_mode };
        if mode == "auto"
            && (job.options.advanced_parameters.spectral_fit_min_hz > 0.0
                || job.options.advanced_parameters.spectral_fit_max_hz > 0.0)
        {
            mode = "manual".into();
        }
        let detected = if mode.eq_ignore_ascii_case("auto") {
            let n = recording.channels.len();
            let step = (n / 16).max(1);
            let sample: Vec<Vec<f64>> = recording
                .channels
                .iter()
                .step_by(step)
                .take(16)
                .map(|c| c.iter().take((120.0 * recording.rate) as usize).map(|v| *v as f64).collect())
                .collect();
            let refs: Vec<&[f64]> = sample.iter().map(|v| v.as_slice()).collect();
            spectral_range::detection_psd(&refs, recording.rate, 120.0)
                .and_then(|(f, p)| spectral_range::detect_lowpass(&f, &p, mains))
        } else {
            None
        };
        let ap = &job.options.advanced_parameters;
        let resolved = spectral_range::resolve(&spectral_range::ResolveInput {
            mode: &mode,
            manual_min_hz: ap.spectral_fit_min_hz,
            manual_max_hz: ap.spectral_fit_max_hz,
            filter: filter_ctx.as_ref(),
            source_lowpass_hz: ap.source_lowpass_hz,
            source_highpass_hz: ap.source_highpass_hz,
            detected_lowpass_hz: detected,
            rate: recording.rate,
            hmax,
        });
        for w in &resolved.warnings {
            eprintln!("WARNING spectral fit range: {w}");
        }
        eprintln!(
            "Spectral fit ranges ({}): IRASA {}-{} Hz{}, FOOOF {}-{} Hz{}",
            resolved.mode,
            resolved.irasa.min_hz,
            resolved.irasa.max_hz,
            if resolved.irasa.usable { "" } else { " (unusable: NaN)" },
            resolved.fooof.min_hz,
            resolved.fooof.max_hz,
            if resolved.fooof.usable { "" } else { " (unusable: NaN)" },
        );
        {
            let ap = &mut job.options.advanced_parameters;
            if job.options.irasa {
                ap.irasa_fit_min_hz = if resolved.irasa.usable { resolved.irasa.min_hz } else { usize::MAX };
                ap.irasa_fit_max_hz = if resolved.irasa.usable { resolved.irasa.max_hz } else { usize::MAX };
            }
            if job.options.fooof {
                ap.fooof_fit_min_hz = if resolved.fooof.usable { resolved.fooof.min_hz } else { usize::MAX };
                ap.fooof_fit_max_hz = if resolved.fooof.usable { resolved.fooof.max_hz } else { usize::MAX };
            }
        }
        let sidecar = format!("{}.spectral_ranges.json", job.output);
        if let Ok(bytes) = serde_json::to_vec_pretty(&resolved) {
            let _ = fs::write(&sidecar, bytes);
        }
    }
    let offsets = analysis_offsets(
        recording.channels[0].len(),
        epoch_samples,
        recording.source_epoch_samples,
        job.epoch_overlap_seconds,
        recording.rate,
    )?;
    let total_epochs = offsets.len();
    if job.epoch_overlap_seconds > 0.0 && epoch_onsets.is_empty() {
        epoch_onsets = offsets.iter().map(|&x| x as f64 / recording.rate).collect();
    }
    if total_epochs == 0 {
        return Err("recording is shorter than one analysis epoch".into());
    }
    let groups = if epoch_onsets.is_empty() {
        groups(
            &job.options,
            total_epochs,
            epoch_samples as f64 / recording.rate,
        )?
    } else {
        groups_for_onsets(
            &job.options,
            &epoch_onsets,
            epoch_samples as f64 / recording.rate,
            total_epochs,
        )?
    };
    if !job.options.dfa_fei_window_seconds.is_finite() || job.options.dfa_fei_window_seconds < 0.0 {
        return Err("DFA/fE:I context must be zero (epoch only) or a positive duration".into());
    }
    let requested_context =
        if !job.options.dfa_fei_short_epoch && job.options.dfa_fei_window_seconds > 0.0 {
            (job.options.dfa_fei_window_seconds * recording.rate).round() as usize
        } else {
            epoch_samples
        };
    let parent_samples = recording.source_epoch_samples;
    let context_samples = if job
        .accepted_intervals
        .as_ref()
        .is_some_and(|x| !x.is_empty())
        || job
            .rejected_intervals
            .as_ref()
            .is_some_and(|x| !x.is_empty())
    {
        epoch_samples
    } else {
        requested_context
            .max(epoch_samples)
            .min(parent_samples.unwrap_or(recording.channels[0].len()))
    };
    let context_times: Vec<(f64, f64)> = offsets
        .iter()
        .enumerate()
        .map(|(i, &a)| {
            let (ca, cb) = feature_context_bounds(
                a,
                a + epoch_samples,
                recording.channels[0].len(),
                parent_samples,
                context_samples,
            );
            let epoch_start = epoch_onsets
                .get(i)
                .copied()
                .unwrap_or(a as f64 / recording.rate);
            let start = epoch_start + (ca as f64 - a as f64) / recording.rate;
            (start, start + (cb - ca) as f64 / recording.rate)
        })
        .collect();
    job.options.information.validate()?;
    // Validate before launching parallel epoch work; overlapping epochs remain independent windows.
    if job.options.information.te {
        information::temporal_te_matrix(
            &recording.channels,
            offsets[0],
            offsets[0] + epoch_samples,
            &job.options.information,
        )?;
    }
    let mut columns = columns(&job.options);
    columns.extend(information::column_names(
        &recording.labels,
        &job.options.information,
    ));
    if job.options.information.spectral_graph && job.options.connectivity {
        for name in connectivity::spectral_network_names(&job.options) {
            columns.extend(information::network_columns(
                &name,
                &recording.labels,
                &job.options.information,
            ));
        }
    }
    let basename = recording_stem(job.recording_path.as_deref().unwrap_or(&job.input));
    let parts: Vec<&str> = basename.split('_').collect();
    let mut all = Vec::new();
    for (gi, (first, last, start, end)) in groups.iter().copied().enumerate() {
        eprintln!(
            "PROGRESS {} Extracting bin {}",
            5 + gi * 90 / groups.len(),
            gi + 1
        );
        let channels = &recording.channels;
        let labels = &recording.labels;
        let rate = recording.rate;
        let epoch_labels = &recording.epoch_labels;
        let rows: Vec<Row> = (first..last)
            .into_par_iter()
            .flat_map_iter(|epoch| {
                let a = offsets[epoch];
                let b = a + epoch_samples;
                let options = &job.options;
                let connectivity =
                    connectivity::compute_epoch(channels, labels, a, b, rate, options);
                let info = if options.information.gcmi {
                    Some(information::summarize(
                        &information::gcmi_matrix(channels, a, b),
                        &options.information,
                    ))
                } else {
                    None
                };
                let networks: Vec<_> = if options.information.spectral_graph && options.connectivity
                {
                    connectivity::spectral_networks(channels, a, b, rate, options)
                        .iter()
                        .map(|(_, w)| information::summarize(w, &options.information))
                        .collect()
                } else {
                    Vec::new()
                };
                let te = if options.information.te {
                    Some(information::summarize_with(
                        &information::temporal_te_matrix(channels, a, b, &options.information)
                            .expect("validated equal-sized epoch bounds"),
                        &options.information,
                        true, // transfer entropy is directed: [source][target]
                    ))
                } else {
                    None
                };
                let el = epoch_labels.as_ref().and_then(|v| v.get(epoch)).cloned();
                (0..channels.len()).map(move |channel| {
                    let signal = &channels[channel];
                    let slice = &signal[a..b];
                    let (ca, cb) =
                        feature_context_bounds(a, b, signal.len(), parent_samples, context_samples);
                    let mut values = features(slice, rate, options, &signal[ca..cb]);
                    values.extend_from_slice(&connectivity[channel]);
                    if let Some(ref info) = info {
                        values.extend_from_slice(&info[channel]);
                    }
                    if let Some(ref te) = te {
                        values.extend_from_slice(&te[channel]);
                    }
                    for rows in &networks {
                        values.extend_from_slice(&rows[channel]);
                    }
                    Row {
                        values,
                        channel: labels[channel].clone(),
                        epoch: epoch + 1,
                        bin: gi,
                        start,
                        end,
                        epoch_label: el.clone(),
                    }
                })
            })
            .collect();
        all.extend(rows);
    }
    write_csv(
        &job.output,
        &columns,
        &all,
        &basename,
        parts.get(0).copied().unwrap_or("NA"),
        parts.get(1).copied().unwrap_or("NA"),
        parts.get(2).copied().unwrap_or("NA"),
        &job.options.mode,
        &epoch_onsets,
        epoch_samples as f64 / recording.rate,
        if job.options.dfa_fei {
            &context_times
        } else {
            &[]
        },
        if job.options.information.gcmi
            || job.options.information.te
            || job.options.information.spectral_graph
            || job.options.mic
            || job.options.mim
            || job.options.gc
            || job.options.gc_tr
        {
            let mut info = job.options.information.clone();
            if job.options.mic || job.options.mim || job.options.gc || job.options.gc_tr {
                // Record the ROIs that were actually used (explicit or the built-in default).
                let (seed, target, seed_name, target_name) =
                    connectivity::resolve_rois(&recording.labels, &info);
                info.roi_seed = seed.iter().map(|&i| recording.labels[i].clone()).collect();
                info.roi_target = target.iter().map(|&i| recording.labels[i].clone()).collect();
                info.roi_seed_name = seed_name;
                info.roi_target_name = target_name;
            }
            serde_json::to_string(&info).map_err(err)?
        } else {
            String::new()
        }
        .as_str(),
    )?;
    eprintln!("PROGRESS 100 Complete");
    Ok(())
}

fn feature_context_bounds(
    a: usize,
    b: usize,
    total: usize,
    parent: Option<usize>,
    window: usize,
) -> (usize, usize) {
    let parent = parent.unwrap_or(total).max(1);
    let base = a / parent * parent;
    let end = (base + parent).min(total);
    let length = window.max(b - a).min(end - base);
    let start = (a + (b - a) / 2)
        .saturating_sub(length / 2)
        .max(base)
        .min(end - length);
    (start, start + length)
}

fn analysis_offsets(
    total: usize,
    window: usize,
    parent: Option<usize>,
    overlap: f64,
    rate: f64,
) -> Result<Vec<usize>, String> {
    // Existing trials are complete analysis windows; overlap cannot change them.
    if parent == Some(window) && window > 0 {
        return Ok((0..total/window).map(|i|i*window).collect());
    }
    if !overlap.is_finite() || overlap < 0.0 || overlap * rate >= window as f64 {
        return Err("Epoch overlap must be nonnegative and shorter than the epoch".into());
    }
    let hop = window.saturating_sub((overlap * rate).round() as usize);
    if hop == 0 {
        return Err("Epoch overlap leaves no sample hop".into());
    }
    let parent = parent.unwrap_or(total);
    let mut offsets = Vec::new();
    if parent >= window && parent > 0 {
        for base in (0..total).step_by(parent) {
            let end = (base + parent).min(total);
            if end >= base + window {
                offsets.extend((base..=end - window).step_by(hop));
            }
        }
    }
    Ok(offsets)
}

fn recording_stem(path: &str) -> String {
    let name = Path::new(path)
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("recording");
    let lower = name.to_lowercase();
    for suffix in [
        ".ccseeg.json",
        ".ccseeg",
        ".edf",
        ".set",
        ".fif",
        ".vhdr",
        ".mat",
        ".orb",
        ".signal",
    ] {
        if lower.ends_with(suffix) {
            return name[..name.len() - suffix.len()].to_string();
        }
    }
    Path::new(name)
        .file_stem()
        .and_then(|n| n.to_str())
        .unwrap_or(name)
        .to_string()
}

fn groups(o: &Options, n: usize, len: f64) -> Result<Vec<(usize, usize, f64, f64)>, String> {
    let total = n as f64 * len;
    match o.mode.as_str() {
        "interval" => {
            let a = (o.start_seconds.max(0.0) / len).floor() as usize;
            let b = (o.end_seconds.min(total) / len).ceil() as usize;
            if a >= b || a >= n {
                Err("invalid interval".into())
            } else {
                Ok(vec![(a, b.min(n), a as f64 * len, b.min(n) as f64 * len)])
            }
        }
        "bins" => {
            let per = (o.bin_seconds / len).floor() as usize;
            if per == 0 {
                return Err("bin is shorter than an epoch".into());
            };
            let count = n / per;
            if count == 0 {
                return Err("recording is shorter than one bin".into());
            };
            Ok((0..count)
                .map(|i| {
                    let a = i * per;
                    let b = a + per;
                    (a, b, a as f64 * len, b as f64 * len)
                })
                .collect())
        }
        "middleTwoMinutes" => {
            let take = n.min((120.0 / len).round() as usize);
            let a = (n - take) / 2;
            Ok(vec![(a, a + take, a as f64 * len, (a + take) as f64 * len)])
        }
        _ => Ok(vec![(0, n, 0.0, total)]),
    }
}

fn groups_for_onsets(
    options: &Options,
    onsets: &[f64],
    duration: f64,
    count: usize,
) -> Result<Vec<(usize, usize, f64, f64)>, String> {
    if count == 0
        || onsets.len() != count
        || onsets.iter().any(|t| !t.is_finite() || *t < 0.0)
        || onsets.windows(2).any(|pair| pair[0] > pair[1])
    {
        return Err("Epoch timestamps must be ordered and match the encoded epochs".into());
    }
    let first = onsets[0];
    let last = onsets[count - 1] + duration;
    let range = |start: f64, end: f64, centres: bool| {
        let indices: Vec<usize> = onsets
            .iter()
            .enumerate()
            .filter(|(_, t)| {
                if centres {
                    **t + duration / 2.0 >= start && **t + duration / 2.0 < end
                } else {
                    **t >= start && **t + duration <= end + 1e-9
                }
            })
            .map(|(i, _)| i)
            .collect();
        indices
            .first()
            .zip(indices.last())
            .map(|(a, b)| (*a, *b + 1, start, end))
    };
    match options.mode.as_str() {
        "bins" => {
            if !options.bin_seconds.is_finite() || options.bin_seconds < duration {
                return Err("Bin duration must be at least one epoch".into());
            }
            let bins = ((last - first) / options.bin_seconds).floor() as usize;
            let ranges: Vec<_> = (0..bins)
                .filter_map(|i| {
                    range(
                        first + i as f64 * options.bin_seconds,
                        first + (i + 1) as f64 * options.bin_seconds,
                        true,
                    )
                })
                .collect();
            if ranges.is_empty() {
                Err("No complete time bins".into())
            } else {
                Ok(ranges)
            }
        }
        "interval" => range(
            options.start_seconds.max(first),
            options.end_seconds.min(last),
            false,
        )
        .map(|r| vec![r])
        .ok_or_else(|| "Interval contains no complete epochs".into()),
        "middleTwoMinutes" => {
            let start = first + ((last - first - 120.0) / 2.0).max(0.0);
            range(start, (start + 120.0).min(last), false)
                .map(|r| vec![r])
                .ok_or_else(|| "No epochs in middle interval".into())
        }
        _ => Ok(vec![(0, count, first, last)]),
    }
}

fn median_val(vals: &mut [f64]) -> f64 {
    if vals.is_empty() {
        return 0.0;
    }
    vals.sort_by(|a, b| a.total_cmp(b));
    let m = vals.len();
    if m % 2 == 0 {
        0.5 * (vals[m / 2 - 1] + vals[m / 2])
    } else {
        vals[m / 2]
    }
}

fn savgol5_smooth(vals: &[f64]) -> Vec<f64> {
    let n = vals.len();
    if n < 5 {
        return vals.to_vec();
    }
    let mut out = vals.to_vec();
    for i in 2..(n - 2) {
        out[i] = (-3.0 * vals[i - 2]
            + 12.0 * vals[i - 1]
            + 17.0 * vals[i]
            + 12.0 * vals[i + 1]
            - 3.0 * vals[i + 2])
            / 35.0;
    }
    out
}

fn integrate_psd_trapezoid(freqs: &[f64], psd: &[f64], lo: f64, hi: f64) -> f64 {
    let pts: Vec<(f64, f64)> = freqs
        .iter()
        .copied()
        .zip(psd.iter().copied())
        .filter(|&(f, _)| f >= lo && f <= hi)
        .collect();
    if pts.len() < 2 {
        return 0.0;
    }
    let mut area = 0.0;
    for w in pts.windows(2) {
        let df = w[1].0 - w[0].0;
        area += 0.5 * (w[0].1 + w[1].1) * df;
    }
    area
}

fn sliding_median_filter(x: &[f64], win_odd: usize) -> Vec<f64> {
    let n = x.len();
    if n == 0 || win_odd <= 1 {
        return x.to_vec();
    }
    let half = win_odd / 2;
    let mut out = Vec::with_capacity(n);
    let mut buf = Vec::with_capacity(win_odd);
    for i in 0..n {
        buf.clear();
        let a = i.saturating_sub(half);
        let b = (i + half + 1).min(n);
        buf.extend_from_slice(&x[a..b]);
        out.push(median_val(&mut buf));
    }
    out
}

/// Computes IAF (restingIAF Savitzky-Golay + 1/f background PAF/CoG),
/// Klimesch individual theta/alpha relative PSD, and Cohen (2014) 10-order
/// median-filtered plateau-bandpass frequency sliding.
fn iaf_and_sliding_features(signal: &[f64], rate: f64) -> (f64, f64, f64, f64, f64) {
    iaf_and_sliding_features_range(signal, rate, 7.0, 14.0)
}

fn iaf_and_sliding_features_range(
    signal: &[f64],
    rate: f64,
    iaf_min_hz: f64,
    iaf_max_hz: f64,
) -> (f64, f64, f64, f64, f64) {
    use rustfft::{num_complex::Complex, FftPlanner};
    let (search_lo, search_hi) = if iaf_min_hz.is_finite() && iaf_max_hz.is_finite() && iaf_max_hz > iaf_min_hz {
        (iaf_min_hz.clamp(4.0, 18.0), iaf_max_hz.clamp(5.0, 20.0))
    } else {
        (7.0, 14.0)
    };
    let default_iaf = 0.5 * (search_lo + search_hi);
    let n = signal.len();
    if n < 32 || !rate.is_finite() || rate < 30.0 {
        return (default_iaf, 0.0, 0.0, (default_iaf - 4.0).max(2.0), default_iaf);
    }

    // 1. Compute Welch PSD on the exact same density scale as *_PSD
    let target_seg = ((2.0 * rate).round() as usize).clamp(32, n);
    let (mut freqs, mut psd) = features::welch_psd_nperseg(signal, rate, target_seg, false);
    if freqs.len() < 8 {
        let nfft = n.next_power_of_two().max(((2.0 * rate).round() as usize).next_power_of_two());
        let mut planner = FftPlanner::<f64>::new();
        let fft = planner.plan_fft_forward(nfft);
        let mean = signal.iter().sum::<f64>() / n as f64;
        let mut buf: Vec<Complex<f64>> = vec![Complex::new(0.0, 0.0); nfft];
        let mut win_e = 0.0;
        for (i, &v) in signal.iter().enumerate() {
            let w = 0.54 - 0.46 * (2.0 * std::f64::consts::PI * i as f64 / (n - 1).max(1) as f64).cos();
            win_e += w * w;
            buf[i] = Complex::new((v - mean) * w, 0.0);
        }
        fft.process(&mut buf);
        let df = rate / nfft as f64;
        let bins = nfft / 2 + 1;
        freqs = (0..bins).map(|k| k as f64 * df).collect();
        psd = (0..bins)
            .map(|k| {
                let scale = if k != 0 && (nfft % 2 != 0 || k != nfft / 2) { 2.0 } else { 1.0 };
                (buf[k].norm_sqr() * scale / (rate * win_e).max(1e-12)).max(1e-20)
            })
            .collect();
    }

    // Limit fit & integration range to [1..45 Hz] matching PSD conventions
    let mut fit_freqs = Vec::new();
    let mut fit_psd = Vec::new();
    for (&f, &p) in freqs.iter().zip(&psd) {
        if (0.5..=45.0).contains(&f) {
            fit_freqs.push(f);
            fit_psd.push(p.max(1e-20));
        }
    }
    if fit_freqs.len() < 5 {
        return (10.0, 0.0, 0.0, 6.0, 10.0);
    }

    // 2. restingIAF-style 5-pt cubic Savitzky-Golay smooth on log(PSD) + 1/f background fit
    let log_psd: Vec<f64> = fit_psd.iter().map(|p| p.ln()).collect();
    let smooth_log = savgol5_smooth(&log_psd);

    let (mut sx, mut sy, mut sxx, mut sxy, mut cnt) = (0.0, 0.0, 0.0, 0.0, 0.0);
    for (&f, &lp) in fit_freqs.iter().zip(&smooth_log) {
        if f >= 1.5 && (f <= 6.5 || (f >= 14.5 && f <= 40.0)) {
            let lx = f.ln();
            sx += lx;
            sy += lp;
            sxx += lx * lx;
            sxy += lx * lp;
            cnt += 1.0;
        }
    }
    let denom = (cnt * sxx - sx * sx).max(1e-12);
    let slope = if cnt >= 4.0 { (cnt * sxy - sx * sy) / denom } else { 0.0 };
    let intercept = if cnt >= 4.0 { (sy - slope * sx) / cnt } else { 0.0 };

    let alpha_idx: Vec<usize> = fit_freqs
        .iter()
        .enumerate()
        .filter_map(|(idx, &f)| (search_lo..=search_hi).contains(&f).then_some(idx))
        .collect();
    let mut res_vals: Vec<(usize, f64)> = Vec::with_capacity(alpha_idx.len());
    let mut best_pos = None;
    let mut best_res = f64::NEG_INFINITY;
    let mut weighted_f = 0.0;
    let mut weight_sum = 0.0;
    for &idx in &alpha_idx {
        let f = fit_freqs[idx];
        let res = (smooth_log[idx] - (intercept + slope * f.ln())).max(0.0);
        res_vals.push((idx, res));
        if res > best_res {
            best_res = res;
            best_pos = Some(idx);
        }
        weighted_f += f * res;
        weight_sum += res;
    }

    // Parabolic Peak Alpha Frequency (PAF) if periodic bump is significant, else CoG
    let paf_cog = if best_res > 0.15 {
        if let Some(pidx) = best_pos {
            let mut f_peak = fit_freqs[pidx];
            if pidx > 0 && pidx + 1 < fit_freqs.len() && fit_freqs[pidx] > search_lo + 0.2 && fit_freqs[pidx] < search_hi - 0.2 {
                let y_l = (smooth_log[pidx - 1] - (intercept + slope * fit_freqs[pidx - 1].ln())).max(0.0);
                let y_c = best_res;
                let y_r = (smooth_log[pidx + 1] - (intercept + slope * fit_freqs[pidx + 1].ln())).max(0.0);
                let den = 2.0 * (y_l - 2.0 * y_c + y_r);
                if den.abs() > 1e-12 && den < 0.0 {
                    let delta = ((y_l - y_r) / den).clamp(-0.5, 0.5);
                    let df = fit_freqs[pidx + 1] - fit_freqs[pidx];
                    f_peak += delta * df;
                }
            }
            f_peak
        } else {
            default_iaf
        }
    } else if weight_sum > 1e-6 {
        weighted_f / weight_sum
    } else {
        default_iaf
    };
    let iaf = paf_cog.clamp(search_lo, search_hi);

    // 3. Klimesch (1999) individual bands on matching relative PSD scale [1..40 Hz]
    let alpha_lo = (iaf - 2.0).max(6.0);
    let alpha_hi = (iaf + 2.0).min(16.0);
    let theta_lo = (iaf - 6.0).max(2.0);
    let theta_hi = alpha_lo.max(theta_lo + 1.0);

    let total_1_40 = integrate_psd_trapezoid(&fit_freqs, &fit_psd, 1.0, 40.0);
    let (ind_theta_psd, ind_alpha_psd) = if total_1_40 > 0.0 {
        (
            integrate_psd_trapezoid(&fit_freqs, &fit_psd, theta_lo, theta_hi) / total_1_40,
            integrate_psd_trapezoid(&fit_freqs, &fit_psd, alpha_lo, alpha_hi) / total_1_40,
        )
    } else {
        (0.0, 0.0)
    };

    // 4. Cohen (2014) Frequency Sliding: reflection-padded raised-cosine plateau bandpass
    //    + Hilbert analytic phase derivative + 10-order temporal median filter (50..400 ms)
    let pad = n.min((2.0 * rate).round() as usize);
    let padded_len = n + 2 * pad;
    let nfft = padded_len.next_power_of_two().max(256);
    let mean_sig = signal.iter().sum::<f64>() / n as f64;
    let mut padded = Vec::with_capacity(padded_len);
    for k in (1..=pad).rev() {
        let src = k.min(n - 1);
        padded.push(signal[src] - mean_sig);
    }
    for &v in signal {
        padded.push(v - mean_sig);
    }
    for k in 0..pad {
        let src = n.saturating_sub(2 + k.min(n.saturating_sub(2)));
        padded.push(signal[src] - mean_sig);
    }

    let mut planner = FftPlanner::<f64>::new();
    let fft = planner.plan_fft_forward(nfft);
    let ifft = planner.plan_fft_inverse(nfft);
    let mut raw_buf: Vec<Complex<f64>> = vec![Complex::new(0.0, 0.0); nfft];
    for (i, &v) in padded.iter().enumerate() {
        raw_buf[i] = Complex::new(v, 0.0);
    }
    fft.process(&mut raw_buf);
    let df_fft = rate / nfft as f64;

    let freq_slide = |lo: f64, hi: f64, fallback: f64| -> f64 {
        if n < 8 {
            return fallback;
        }
        let trans = (0.15 * (hi - lo)).max(0.75);
        let lo_edge = (lo - trans).max(0.2);
        let hi_edge = (hi + trans).min(rate * 0.48);

        let mut analytic = vec![Complex::new(0.0, 0.0); nfft];
        for k in 1..(nfft / 2) {
            let f = k as f64 * df_fft;
            let gain = if f >= lo && f <= hi {
                1.0
            } else if f >= lo_edge && f < lo {
                0.5 * (1.0 - (std::f64::consts::PI * (f - lo_edge) / (lo - lo_edge).max(1e-6)).cos())
            } else if f > hi && f <= hi_edge {
                0.5 * (1.0 + (std::f64::consts::PI * (f - hi) / (hi_edge - hi).max(1e-6)).cos())
            } else {
                0.0
            };
            if gain > 0.0 {
                analytic[k] = raw_buf[k] * (2.0 * gain / nfft as f64);
            }
        }
        ifft.process(&mut analytic);

        let two_pi = 2.0 * std::f64::consts::PI;
        let mut f_inst = Vec::with_capacity(n - 1);
        for i in 1..n {
            let z0 = analytic[pad + i - 1];
            let z1 = analytic[pad + i];
            let p0 = z0.im.atan2(z0.re);
            let p1 = z1.im.atan2(z1.re);
            let mut dphi = p1 - p0;
            while dphi > std::f64::consts::PI {
                dphi -= two_pi;
            }
            while dphi < -std::f64::consts::PI {
                dphi += two_pi;
            }
            let fi = rate * dphi / two_pi;
            f_inst.push(if fi.is_finite() { fi } else { fallback });
        }
        if f_inst.is_empty() {
            return fallback;
        }

        // Cohen (2014) 10-order median filter: 10 windows from 50 ms to 400 ms
        let max_win = ((f_inst.len() / 2) | 1).max(3);
        let orders: Vec<Vec<f64>> = (0..10)
            .map(|o| {
                let w_sec = 0.050 + (0.350 * o as f64) / 9.0;
                let w_odd = ((w_sec * rate).round() as usize | 1).clamp(3, max_win);
                sliding_median_filter(&f_inst, w_odd)
            })
            .collect();

        let trim = (f_inst.len() / 10).min((0.1 * rate).round() as usize);
        let a = trim.min(f_inst.len().saturating_sub(1));
        let b = f_inst.len().saturating_sub(trim).max(a + 1);
        let mut cleaned = Vec::with_capacity(b - a);
        let mut col = [0.0_f64; 10];
        for t in a..b {
            for o in 0..10 {
                col[o] = orders[o][t];
            }
            let val = median_val(&mut col);
            if val.is_finite() && val >= lo * 0.5 && val <= hi * 1.5 {
                cleaned.push(val);
            }
        }
        if cleaned.is_empty() {
            fallback
        } else {
            median_val(&mut cleaned)
        }
    };

    let theta_fs = freq_slide(theta_lo, theta_hi, (theta_lo + theta_hi) * 0.5);
    let alpha_fs = freq_slide(alpha_lo, alpha_hi, iaf);
    (iaf, ind_theta_psd, ind_alpha_psd, theta_fs, alpha_fs)
}

fn psd_bands(options: &Options) -> Vec<(f64, f64, &str)> {
    if options.psd_bands.is_empty() {
        BANDS.to_vec()
    } else {
        options
            .psd_bands
            .iter()
            .map(|b| (b.low, b.high, b.label.as_str()))
            .collect()
    }
}

fn validate_spectral_range_params(p: &AdvancedParameters) -> Result<String, String> {
    let trimmed = p.spectral_range_mode.trim().to_ascii_lowercase();
    let mode = if trimmed.is_empty() {
        "auto".to_string()
    } else {
        trimmed
    };
    if !matches!(mode.as_str(), "auto" | "manual" | "legacy") {
        return Err(format!(
            "Invalid spectral_range_mode '{}': must be auto, manual, or legacy",
            p.spectral_range_mode
        ));
    }
    for (name, v) in [
        ("spectral_fit_min_hz", p.spectral_fit_min_hz),
        ("spectral_fit_max_hz", p.spectral_fit_max_hz),
        ("source_lowpass_hz", p.source_lowpass_hz),
        ("source_highpass_hz", p.source_highpass_hz),
    ] {
        if !v.is_finite() || v < 0.0 {
            return Err(format!("Invalid {name}: must be finite and >= 0"));
        }
    }
    if p.spectral_fit_min_hz > 0.0
        && p.spectral_fit_max_hz > 0.0
        && p.spectral_fit_max_hz <= p.spectral_fit_min_hz
    {
        return Err("Manual spectral_fit_max_hz must exceed spectral_fit_min_hz".into());
    }
    Ok(mode)
}

/// 0 = unresolved (legacy 1-40 Hz); usize::MAX = resolved as unusable (all features NaN).
fn fit_range(lo: usize, hi: usize) -> (usize, usize) {
    if lo == 0 && hi == 0 {
        (1, 40)
    } else if lo == usize::MAX || hi == usize::MAX {
        (1, 1)
    } else {
        (lo, hi)
    }
}

fn features(x: &[f32], rate: f64, o: &Options, dfa_context: &[f32]) -> Vec<f64> {
    let signal: Vec<f64> = x.iter().map(|value| *value as f64).collect();
    let mut out = Vec::new();
    let psd_values = if o.psd || o.spectral_ratios {
        let bands = psd_bands(o);
        let values = features::bandpowers_with_options(
            &signal,
            rate,
            &o.psd_method,
            o.psd_window_seconds,
            o.psd_average == "mean",
            o.psd_multitaper_nw,
            o.psd_multitaper_adaptive,
            &bands,
        );
        if o.psd {
            out.extend(bands.iter().map(|band| values[&format!("{}_PSD", band.2)]));
        }
        Some(values)
    } else {
        None
    };
    if o.individual_alpha {
        let (iaf_hz, ind_theta_psd, ind_alpha_psd, theta_fs_hz, alpha_fs_hz) =
            iaf_and_sliding_features_range(&signal, rate, o.iaf_min_hz, o.iaf_max_hz);
        out.extend([
            iaf_hz,
            ind_theta_psd,
            ind_alpha_psd,
            theta_fs_hz,
            alpha_fs_hz,
        ]);
    }
    if o.spectral_ratios {
        let bp = psd_values.as_ref().expect("computed above");
        let ratios = features::spectral_ratios_from_bandpowers(bp);
        out.extend(
            features::SPECTRAL_RATIO_NAMES
                .iter()
                .map(|name| ratios[*name]),
        );
    }
    if o.fooof {
        let (lo, hi) = fit_range(o.advanced_parameters.fooof_fit_min_hz, o.advanced_parameters.fooof_fit_max_hz);
        let values = spectral::fooof_features_ranged(
            &signal,
            rate,
            o.advanced_parameters.fooof_max_peaks,
            o.advanced_parameters.fooof_peak_threshold,
            &psd_bands(o),
            lo,
            hi,
        );
        out.extend(
            psd_bands(o)
                .iter()
                .map(|band| values[&format!("{}_FOOOF", band.2)]),
        );
        out.extend([
            values["offset_FOOOF"],
            values["exponent_FOOOF"],
            values["cf_0_FOOOF"],
            values["pw_0_FOOOF"],
            values["bw_0_FOOOF"],
            values["cf_1_FOOOF"],
            values["pw_1_FOOOF"],
            values["bw_1_FOOOF"],
            values["error_FOOOF"],
            values["r_squared_FOOOF"],
            values["auc_FOOOF"],
            values["oscspectraledge_FOOOF"],
        ]);
    }
    if o.irasa {
        let (lo, hi) = fit_range(o.advanced_parameters.irasa_fit_min_hz, o.advanced_parameters.irasa_fit_max_hz);
        let values = spectral::irasa_features_ranged(
            &signal,
            rate,
            &o.advanced_parameters.irasa_factors,
            &psd_bands(o),
            lo,
            hi,
        );
        out.extend(
            psd_bands(o)
                .iter()
                .map(|band| values[&format!("{}_Irasa", band.2)]),
        );
        out.extend([
            values["intercept_Irasa"],
            values["slope_Irasa"],
            values["rsquared_Irasa"],
            values["auc_Irasa"],
            values["oscspectraledge_Irasa"],
        ]);
    }
    if o.nonlinear {
        let values = nonlinear::all_configured(
            &signal,
            o.advanced_parameters.sample_entropy_tolerance,
            o.advanced_parameters.higuchi_kmax,
        );
        out.extend([
            values["perm_entropy_nonlinear"],
            values["svd_entropy_nonlinear"],
            values["sample_entropy_nonlinear"],
            values["dfa_nonlinear"],
            values["petrosian_nonlinear"],
            values["katz_nonlinear"],
            values["higuchi_nonlinear"],
            values["lziv_nonlinear"],
        ]);
    }
    if o.acw {
        out.push(features::acw_fraction(
            &signal,
            rate,
            o.advanced_parameters.acw_fraction,
        ));
    }
    if o.dfa_fei {
        let bands = psd_bands(o);
        let context: Vec<f64> = dfa_context.iter().map(|&v| v as f64).collect();
        let values = if o.dfa_fei_short_epoch {
            dfa_fei::all_short(&context, rate, &bands)
        } else {
            dfa_fei::all(&context, rate, &bands)
        };
        for band in &bands {
            out.push(values[&format!("{}_DFA", band.2)]);
            out.push(values[&format!("{}_fEI", band.2)]);
        }
    }
    out
}

fn columns(o: &Options) -> Vec<String> {
    let mut c = Vec::new();
    if o.psd {
        c.extend(psd_bands(o).iter().map(|b| format!("{}_PSD", b.2)));
    }
    if o.individual_alpha {
        c.extend([
            "IAF_Hz".to_string(),
            "IndTheta_PSD".to_string(),
            "IndAlpha_PSD".to_string(),
            "Theta_FreqSliding_Hz".to_string(),
            "Alpha_FreqSliding_Hz".to_string(),
        ]);
    }
    if o.spectral_ratios {
        c.extend(features::SPECTRAL_RATIO_NAMES.iter().map(|s| s.to_string()));
    }
    if o.fooof {
        c.extend(psd_bands(o).iter().map(|b| format!("{}_FOOOF", b.2)));
        c.extend(
            [
                "offset_FOOOF",
                "exponent_FOOOF",
                "cf_0_FOOOF",
                "pw_0_FOOOF",
                "bw_0_FOOOF",
                "cf_1_FOOOF",
                "pw_1_FOOOF",
                "bw_1_FOOOF",
                "error_FOOOF",
                "r_squared_FOOOF",
                "auc_FOOOF",
                "oscspectraledge_FOOOF",
            ]
            .map(str::to_string),
        );
    }
    if o.irasa {
        c.extend(psd_bands(o).iter().map(|b| format!("{}_Irasa", b.2)));
        c.extend(
            [
                "intercept_Irasa",
                "slope_Irasa",
                "rsquared_Irasa",
                "auc_Irasa",
                "oscspectraledge_Irasa",
            ]
            .map(str::to_string),
        );
    }
    if o.nonlinear {
        c.extend(
            [
                "perm_entropy_nonlinear",
                "svd_entropy_nonlinear",
                "sample_entropy_nonlinear",
                "dfa_nonlinear",
                "petrosian_nonlinear",
                "katz_nonlinear",
                "higuchi_nonlinear",
                "lziv_nonlinear",
            ]
            .map(str::to_string),
        );
    }
    if o.acw {
        c.push("ACW".into());
    }
    if o.dfa_fei {
        for band in psd_bands(o) {
            c.push(format!(
                "{}_DFA{}",
                band.2,
                if o.dfa_fei_short_epoch { "_short" } else { "" }
            ));
            c.push(format!(
                "{}_fEI{}",
                band.2,
                if o.dfa_fei_short_epoch { "_short" } else { "" }
            ));
        }
    }
    if o.connectivity {
        c.extend(connectivity::column_names(o));
    }
    c
}

fn default_extract_job() -> String {
    "extract".into()
}
fn default_preprocessing() -> preprocessing::PreprocessOptions {
    serde_json::from_value(serde_json::json!({})).expect("default preprocessing")
}

/// Drops auxiliary channels and re-references the remainder to the common
/// average.
///
/// When `non_eeg` is non-empty it is treated as authoritative: the UI has
/// already auto-detected and (possibly) had the user override the channel
/// types, so the engine drops exactly those labels.  Only when the list is
/// empty — e.g. a job authored outside the GUI — do we fall back to the
/// built-in name heuristics.
///
/// Note the ordering: channels are removed *before* the average is computed,
/// so ECG/EOG/GSR never leak into the reference.
#[cfg(test)]
fn remove_non_eeg_and_reference(recording: &mut Recording, non_eeg: &[String]) {
    remove_non_eeg_and_reference_configured(recording, non_eeg, "average", &[], true).unwrap();
}
fn remove_non_eeg_and_reference_configured(
    recording: &mut Recording,
    non_eeg: &[String],
    mode: &str,
    references: &[String],
    drop_auxiliary: bool,
) -> Result<(), String> {
    let keep: Vec<usize> = if non_eeg.is_empty() {
        const EXCLUDED: [&str; 8] = [
            "GSR", "ECG", "EOG", "EMG", "RESP", "X_DIR", "Y_DIR", "Z_DIR",
        ];
        recording
            .labels
            .iter()
            .enumerate()
            .filter(|(_, label)| {
                let upper = label.to_uppercase();
                !EXCLUDED.iter().any(|name| upper.contains(name))
            })
            .map(|(index, _)| index)
            .collect()
    } else {
        let drop: std::collections::HashSet<String> =
            non_eeg.iter().map(|l| l.trim().to_uppercase()).collect();
        recording
            .labels
            .iter()
            .enumerate()
            .filter(|(_, label)| !drop.contains(&label.trim().to_uppercase()))
            .map(|(index, _)| index)
            .collect()
    };
    let is_source_rois = !recording.labels.is_empty()
        && recording
            .labels
            .iter()
            .all(|l| l.ends_with("-lh") || l.ends_with("-rh"));
    if drop_auxiliary && !is_source_rois && !keep.is_empty() && keep.len() != recording.channels.len() {
        recording.labels = keep.iter().map(|i| recording.labels[*i].clone()).collect();
        recording.channels = keep
            .iter()
            .map(|i| recording.channels[*i].clone())
            .collect();
    }
    if mode == "none" {
        return Ok(());
    }
    let indices: Vec<usize> = match mode {
        "average" => recording
            .labels
            .iter()
            .enumerate()
            .filter(|(_, label)| {
                if !non_eeg.is_empty() {
                    !non_eeg.iter().any(|aux| aux.eq_ignore_ascii_case(label))
                } else {
                    let upper = label.to_uppercase();
                    ![
                        "GSR", "ECG", "EOG", "EMG", "RESP", "X_DIR", "Y_DIR", "Z_DIR",
                    ]
                    .iter()
                    .any(|aux| upper.contains(aux))
                }
            })
            .map(|(i, _)| i)
            .collect(),
        "channels" => references
            .iter()
            .map(|name| {
                recording
                    .labels
                    .iter()
                    .position(|label| label.eq_ignore_ascii_case(name))
                    .ok_or_else(|| format!("Reference channel {name} is unavailable"))
            })
            .collect::<Result<_, _>>()?,
        _ => return Err("Reference mode must be none, average, or channels".into()),
    };
    if indices.is_empty() {
        return Err("Choose reference channels".into());
    }
    if recording.channels.len() < 2 && mode == "average" {
        return Ok(());
    }
    for sample in 0..recording.channels[0].len() {
        let mean = indices
            .iter()
            .map(|i| recording.channels[*i][sample] as f64)
            .sum::<f64>()
            / indices.len() as f64;
        for (index, channel) in recording.channels.iter_mut().enumerate() {
            let label = &recording.labels[index];
            let auxiliary = if !non_eeg.is_empty() {
                non_eeg.iter().any(|name| name.eq_ignore_ascii_case(label))
            } else {
                let upper = label.to_uppercase();
                [
                    "GSR", "ECG", "EOG", "EMG", "RESP", "X_DIR", "Y_DIR", "Z_DIR",
                ]
                .iter()
                .any(|name| upper.contains(name))
            };
            if !auxiliary || indices.contains(&index) {
                channel[sample] -= mean as f32;
            }
        }
    }
    Ok(())
}

fn apply_channel_selection(recording: &mut Recording, selected: Option<&[String]>) {
    let Some(selected) = selected else {
        return;
    };
    if selected.is_empty() {
        return;
    }
    let keep: Vec<usize> = recording
        .labels
        .iter()
        .enumerate()
        .filter(|(_, label)| selected.iter().any(|s| s == *label))
        .map(|(i, _)| i)
        .collect();
    if keep.is_empty() {
        return;
    }
    recording.labels = keep.iter().map(|i| recording.labels[*i].clone()).collect();
    recording.channels = keep
        .iter()
        .map(|i| recording.channels[*i].clone())
        .collect();
}

fn select_parent_epochs(
    recording: &mut Recording,
    accepted: Option<&[[f64; 2]]>,
    rejected: Option<&[[f64; 2]]>,
) -> Result<Option<Vec<usize>>, String> {
    let has_selection = accepted.map(|v| !v.is_empty()).unwrap_or(false)
        || rejected.map(|v| !v.is_empty()).unwrap_or(false);
    if !has_selection {
        return Ok(None);
    }
    let points = recording
        .source_epoch_samples
        .ok_or("No epoch boundaries")?;
    let samples = recording.channels[0].len();
    if points == 0 || samples % points != 0 {
        return Err("Invalid encoded epoch boundaries".into());
    }
    let parents = samples / points;
    let mut keep = vec![!accepted.map(|v| !v.is_empty()).unwrap_or(false); parents];
    for (intervals, value) in [(accepted, true), (rejected, false)] {
        if let Some(intervals) = intervals {
            for interval in intervals {
                let a = interval[0].min(interval[1]);
                let b = interval[0].max(interval[1]);
                if !a.is_finite() || !b.is_finite() || a < 0.0 || b <= a {
                    return Err("Invalid selection interval".into());
                }
                let start = (a * recording.rate).round() as usize;
                let end = (b * recording.rate).round() as usize;
                if start % points != 0 || (end < samples && end % points != 0) {
                    return Err("Select complete parent epochs, or use Crop / subepoch for within-trial windows".into());
                }
                for selected in keep
                    .iter_mut()
                    .take((end / points).min(parents))
                    .skip((start / points).min(parents))
                {
                    *selected = value;
                }
            }
        }
    }
    let indices: Vec<usize> = keep
        .iter()
        .enumerate()
        .filter(|(_, keep)| **keep)
        .map(|(i, _)| i)
        .collect();
    if indices.is_empty() {
        return Err("Selection contains no complete epochs".into());
    }
    for channel in &mut recording.channels {
        let selected = indices
            .iter()
            .flat_map(|i| channel[*i * points..(*i + 1) * points].iter().copied())
            .collect();
        *channel = selected;
    }
    if let Some(labels) = recording.epoch_labels.as_ref() {
        recording.epoch_labels = Some(
            indices
                .iter()
                .map(|i| {
                    labels
                        .get(*i)
                        .cloned()
                        .unwrap_or_else(|| format!("Epoch {}", i + 1))
                })
                .collect(),
        );
    }
    Ok(Some(indices))
}

fn apply_interval_selection(
    recording: &mut Recording,
    accepted: Option<&[[f64; 2]]>,
    rejected: Option<&[[f64; 2]]>,
) {
    let n = recording.channels.first().map(Vec::len).unwrap_or(0);
    if n == 0 {
        return;
    }
    let mut mask = vec![accepted.map(|x| !x.is_empty()).unwrap_or(false) == false; n];
    if let Some(accepted) = accepted {
        if !accepted.is_empty() {
            mask.fill(false);
            for interval in accepted {
                mark_interval(&mut mask, recording.rate, interval, true);
            }
        }
    }
    if let Some(rejected) = rejected {
        for interval in rejected {
            mark_interval(&mut mask, recording.rate, interval, false);
        }
    }
    if mask.iter().all(|x| *x) {
        return;
    }
    let kept = mask.iter().filter(|x| **x).count();
    if kept < 4 {
        return;
    }
    for ch in &mut recording.channels {
        let mut out = Vec::with_capacity(kept);
        for (sample, keep) in ch.iter().zip(&mask) {
            if *keep {
                out.push(*sample);
            }
        }
        *ch = out;
    }
    recording.source_epoch_samples = None;
}

fn mark_interval(mask: &mut [bool], rate: f64, interval: &[f64; 2], value: bool) {
    let a = (interval[0].min(interval[1]).max(0.0) * rate).floor() as usize;
    let b = (interval[0].max(interval[1]).max(0.0) * rate).ceil() as usize;
    let len = mask.len();
    for item in mask.iter_mut().take(b.min(len)).skip(a.min(len)) {
        *item = value;
    }
}
fn load_fdt(j: &Job) -> Result<Recording, String> {
    let rate = j.sample_rate.ok_or("SET sample rate missing")?;
    let labels = j.labels.clone().ok_or("SET labels missing")?;
    let n = j.sample_count.ok_or("SET sample count missing")?;
    let path = j.data_path.as_ref().ok_or("SET data path missing")?;
    let bytes = fs::read(path).map_err(err)?;
    let need = n * labels.len() * 4;
    if bytes.len() < need {
        return Err(format!("FDT truncated: {} < {}", bytes.len(), need));
    }
    let mut ch = vec![vec![0.0; n]; labels.len()];
    for s in 0..n {
        for c in 0..labels.len() {
            let i = (s * labels.len() + c) * 4;
            ch[c][s] = f32::from_le_bytes(bytes[i..i + 4].try_into().unwrap())
        }
    }
    Ok(Recording {
        rate,
        labels,
        channels: ch,
        source_epoch_samples: j
            .points_per_epoch
            .filter(|_| j.epoch_count.unwrap_or(1) > 1),
        epoch_labels: None,
    })
}

fn recording_from_embedded_set(mat: &set_loader::MatValue) -> Result<Recording, String> {
    let rate = mat
        .fields
        .get("srate")
        .and_then(|v| v.first())
        .and_then(|v| v.numeric.first())
        .copied()
        .ok_or("SET sample rate missing")?;
    let data = mat
        .fields
        .get("data")
        .and_then(|v| v.first())
        .ok_or("SET data missing")?;
    if data.numeric.is_empty() {
        return Err(if data.text.is_empty() {
            "SET contains no embedded numeric data".into()
        } else {
            format!("SET references companion data file {}", data.text)
        });
    }
    let channel_count = mat
        .fields
        .get("nbchan")
        .and_then(|v| v.first())
        .and_then(|v| v.numeric.first())
        .copied()
        .map(|v| v as usize)
        .or_else(|| data.dims.first().map(|v| *v as usize))
        .ok_or("SET channel count missing")?;
    if channel_count == 0 || data.numeric.len() % channel_count != 0 {
        return Err("Embedded SET data dimensions are inconsistent".into());
    }
    let sample_count = data.numeric.len() / channel_count;
    let mut channels = vec![vec![0.0_f32; sample_count]; channel_count];
    for sample in 0..sample_count {
        for channel in 0..channel_count {
            channels[channel][sample] = data.numeric[sample * channel_count + channel] as f32;
        }
    }
    let mut labels = Vec::new();
    if let Some(chanlocs) = mat.fields.get("chanlocs").and_then(|v| v.first()) {
        if let Some(values) = chanlocs.fields.get("labels") {
            labels.extend(values.iter().filter_map(|v| {
                let label = v.text.trim();
                (!label.is_empty()).then(|| label.to_string())
            }));
        }
    }
    while labels.len() < channel_count {
        labels.push(format!("Ch {}", labels.len() + 1));
    }
    labels.truncate(channel_count);
    let trials = mat
        .fields
        .get("trials")
        .and_then(|v| v.first())
        .and_then(|v| v.numeric.first())
        .copied()
        .unwrap_or(1.0) as usize;
    let points = mat
        .fields
        .get("pnts")
        .and_then(|v| v.first())
        .and_then(|v| v.numeric.first())
        .copied()
        .unwrap_or(sample_count as f64) as usize;
    Ok(Recording {
        rate,
        labels,
        channels,
        source_epoch_samples: (trials > 1 && points > 0).then_some(points),
        epoch_labels: None,
    })
}

// load_edf moved to ccs_eeg_engine::load_edf (lib.rs)

fn write_csv(
    path: &str,
    cols: &[String],
    rows: &[Row],
    file: &str,
    sub: &str,
    sess: &str,
    cond: &str,
    mode: &str,
    epoch_onsets: &[f64],
    epoch_duration: f64,
    dfa_context_times: &[(f64, f64)],
    connectivity_settings: &str,
) -> Result<(), String> {
    let resolved_out = preprocessing::long_path(Path::new(path));
    let mut w = fs::File::create(&resolved_out).map_err(err)?;
    let mut h = cols.to_vec();
    h.extend(
        [
            "Chan",
            "Epoch",
            "epoch_label",
            "filename",
            "subjid",
            "sessn",
            "condn",
            "bin_idx",
            "bin_start_s",
            "bin_end_s",
            "mode",
            "epoch_start_s",
            "epoch_end_s",
            "dfa_fei_window_s",
            "dfa_fei_context_start_s",
            "dfa_fei_context_end_s",
            "connectivity_settings",
        ]
        .map(str::to_string),
    );
    writeln!(
        w,
        "{}",
        h.iter().map(|s| csv(s)).collect::<Vec<_>>().join(",")
    )
    .map_err(err)?;
    for r in rows {
        let mut v: Vec<String> = r
            .values
            .iter()
            .map(|x| {
                if x.is_finite() {
                    format!("{x:.10}")
                } else {
                    String::new()
                }
            })
            .collect();
        v.extend([
            csv(&r.channel),
            r.epoch.to_string(),
            csv(r.epoch_label.as_deref().unwrap_or("NA")),
            csv(file),
            csv(sub),
            csv(sess),
            csv(cond),
            r.bin.to_string(),
            format!("{:.3}", r.start),
            format!("{:.3}", r.end),
            mode.into(),
            format!(
                "{:.6}",
                epoch_onsets
                    .get(r.epoch - 1)
                    .copied()
                    .unwrap_or((r.epoch - 1) as f64 * epoch_duration)
            ),
            format!(
                "{:.6}",
                epoch_onsets
                    .get(r.epoch - 1)
                    .copied()
                    .unwrap_or((r.epoch - 1) as f64 * epoch_duration)
                    + epoch_duration
            ),
        ]);
        if let Some(&(start, end)) = dfa_context_times.get(r.epoch - 1) {
            v.extend([
                format!("{:.6}", end - start),
                format!("{start:.6}"),
                format!("{end:.6}"),
            ]);
        } else {
            v.extend([String::new(), String::new(), String::new()]);
        }
        v.push(csv(connectivity_settings));
        writeln!(w, "{}", v.join(",")).map_err(err)?
    }
    Ok(())
}
fn csv(s: &str) -> String {
    if s.contains([',', '"', '\n']) {
        format!("\"{}\"", s.replace('"', "\"\""))
    } else {
        s.into()
    }
}
fn err<E: std::fmt::Display>(e: E) -> String {
    e.to_string()
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn sine_is_alpha() {
        let rate = 100.0;
        let x: Vec<f64> = (0..1000)
            .map(|i| (2.0 * std::f64::consts::PI * 10.0 * i as f64 / rate).sin())
            .collect();
        let powers = features::bandpowers(&x, rate);
        assert!(powers["Alpha_PSD"] > powers["Delta_PSD"]);
        assert!(features::acw50(&x, rate) > 0.0)
    }
    #[test]
    fn modes_validate() {
        let o = Options {
            advanced_parameters: AdvancedParameters::default(),
            psd_method: "welch".into(),
            psd_multitaper_nw: 3.0,
            psd_multitaper_adaptive: true,
            psd_window_seconds: 1.0,
            psd_average: "median".into(),
            psd_bands: Vec::new(),
            reference_mode: "average".into(),
            reference_channels: Vec::new(),
            mode: "bins".into(),
            start_seconds: 0.0,
            end_seconds: 10.0,
            bin_seconds: 4.0,
            psd: true,
            individual_alpha: false,
            iaf_min_hz: 7.0,
            iaf_max_hz: 14.0,
            spectral_ratios: false,
            fooof: false,
            irasa: false,
            nonlinear: false,
            acw: false,
            connectivity: false,
            information: information::InformationOptions::default(),
            mic: false,
            mim: false,
            gc: false,
            gc_tr: false,
            gc_contrast: false,
            coh: false,
            plv: false,
            ciplv: false,
            pli: false,
            wpli: false,
            remove_non_eeg: true,
            non_eeg_channels: Vec::new(),
            dfa_fei: false,
            dfa_fei_window_seconds: 0.0,
            dfa_fei_short_epoch: false,
        };
        assert_eq!(groups(&o, 5, 2.0).unwrap().len(), 2)
    }

    fn recording_with(labels: &[&str]) -> Recording {
        Recording {
            rate: 100.0,
            labels: labels.iter().map(|s| s.to_string()).collect(),
            // Distinct constant per channel so the average reference is easy
            // to reason about.
            channels: (0..labels.len())
                .map(|i| vec![(i as f32) + 1.0; 8])
                .collect(),
            source_epoch_samples: None,
            epoch_labels: None,
        }
    }

    #[test]
    fn explicit_non_eeg_list_is_authoritative() {
        // "FT9" contains no aux token, but the built-in heuristic is substring
        // based and this test pins that the explicit list is what governs.
        let mut rec = recording_with(&["Fp1", "FT9", "Cz", "ECG", "GSR"]);
        let non_eeg = vec!["ECG".to_string(), "GSR".to_string()];
        remove_non_eeg_and_reference(&mut rec, &non_eeg);
        assert_eq!(rec.labels, vec!["Fp1", "FT9", "Cz"]);
        assert_eq!(rec.channels.len(), 3);
    }

    #[test]
    fn explicit_list_matches_case_insensitively() {
        let mut rec = recording_with(&["Fp1", "ecg", "Cz"]);
        remove_non_eeg_and_reference(&mut rec, &["ECG".to_string()]);
        assert_eq!(rec.labels, vec!["Fp1", "Cz"]);
    }

    #[test]
    fn explicit_list_can_keep_a_channel_the_heuristic_would_drop() {
        // User overrode "EOG1" back to EEG: passing an empty-of-it list must
        // keep it, even though the built-in heuristic contains "EOG".
        let mut rec = recording_with(&["Fp1", "EOG1", "Cz"]);
        remove_non_eeg_and_reference(&mut rec, &["SomethingElse".to_string()]);
        assert_eq!(rec.labels, vec!["Fp1", "EOG1", "Cz"]);
    }

    #[test]
    fn empty_list_falls_back_to_heuristic() {
        let mut rec = recording_with(&["Fp1", "ECG", "GSR", "Cz"]);
        remove_non_eeg_and_reference(&mut rec, &[]);
        assert_eq!(rec.labels, vec!["Fp1", "Cz"]);
    }

    #[test]
    fn aux_channels_are_excluded_from_the_average_reference() {
        // Two EEG channels at 1.0 and 2.0 plus a huge aux channel. If the aux
        // channel leaked into the mean, the EEG values would be dragged far
        // from their true ±0.5 deviation about their own average.
        let mut rec = Recording {
            rate: 100.0,
            labels: vec!["Fp1".into(), "Cz".into(), "ECG".into()],
            channels: vec![vec![1.0; 4], vec![2.0; 4], vec![1000.0; 4]],
            source_epoch_samples: None,
            epoch_labels: None,
        };
        remove_non_eeg_and_reference(&mut rec, &["ECG".to_string()]);
        assert_eq!(rec.labels, vec!["Fp1", "Cz"]);
        assert!((rec.channels[0][0] - (-0.5)).abs() < 1e-5);
        assert!((rec.channels[1][0] - 0.5).abs() < 1e-5);
    }

    #[test]
    fn never_removes_every_channel() {
        // A misconfigured list must not leave the recording empty.
        let mut rec = recording_with(&["Fp1", "Cz"]);
        let result = remove_non_eeg_and_reference_configured(
            &mut rec,
            &["Fp1".to_string(), "Cz".to_string()],
            "average",
            &[],
            true,
        );
        assert!(result.is_err());
        assert_eq!(rec.labels.len(), 2);
    }
}

#[cfg(test)]
mod overlap_tests {
    #[test]
    fn context_does_not_cross_trial_edges() {
        assert_eq!(
            super::feature_context_bounds(8, 10, 20, Some(10), 60),
            (0, 10)
        );
        assert_eq!(
            super::feature_context_bounds(12, 14, 20, Some(10), 6),
            (10, 16)
        );
    }
    use super::analysis_offsets;
    #[test]
    fn sliding_windows_keep_original_trial_boundaries() {
        assert_eq!(
            analysis_offsets(20, 4, Some(10), 0.2, 10.0).unwrap(),
            vec![0, 2, 4, 6, 10, 12, 14, 16]
        );
        assert_eq!(
            analysis_offsets(10, 4, None, 0.0, 10.0).unwrap(),
            vec![0, 4]
        );
        assert!(analysis_offsets(10, 4, None, 0.4, 10.0).is_err());
    }
}

#[cfg(test)]
mod saved_epoch_overlap_regression {
    #[test]
    fn reuse_ignores_continuous_overlap() {
        assert_eq!(
            super::analysis_offsets(750, 250, Some(250), 2.0, 250.0).unwrap(),
            vec![0, 250, 500]
        );
        assert!(super::analysis_offsets(750, 250, None, 2.0, 250.0).is_err());
    }
}

#[cfg(test)]
mod iaf_sliding_tests {
    #[test]
    fn iaf_and_frequency_sliding_recover_synthetic_oscillations_and_reject_phase_slips() {
        let rate = 250.0;
        let n = 8 * 250;
        let two_pi = 2.0 * std::f64::consts::PI;
        let sig: Vec<f64> = (0..n)
            .map(|i| {
                let t = i as f64 / rate;
                20.0 * (two_pi * 10.5 * t).sin() + 6.0 * (two_pi * 5.8 * t).sin()
            })
            .collect();
        let (iaf, ind_theta, ind_alpha, theta_fs, alpha_fs) =
            super::iaf_and_sliding_features(&sig, rate);
        assert!((iaf - 10.5).abs() < 0.35, "expected IAF ~10.5 Hz, got {iaf}");
        assert!((alpha_fs - 10.5).abs() < 0.25, "expected Alpha_FreqSliding ~10.5 Hz, got {alpha_fs}");
        assert!((theta_fs - 5.8).abs() < 0.30, "expected Theta_FreqSliding ~5.8 Hz, got {theta_fs}");
        assert!(ind_alpha > ind_theta, "expected ind_alpha ({ind_alpha}) > ind_theta ({ind_theta})");

        // Inject 3 abrupt phase-slip spikes into a 9.5 Hz oscillation and verify Cohen 10-order median robustness
        let mut spiky: Vec<f64> = (0..n)
            .map(|i| 18.0 * (two_pi * 9.5 * (i as f64 / rate)).sin())
            .collect();
        for &idx in &[400_usize, 950, 1450] {
            spiky[idx] += 150.0;
            spiky[idx + 1] -= 150.0;
        }
        let (_, _, _, _, alpha_spiky) = super::iaf_and_sliding_features(&spiky, rate);
        assert!(
            (alpha_spiky - 9.5).abs() < 0.35,
            "10-order median filter failed to reject phase-slip spikes: {alpha_spiky}"
        );
    }
}

#[cfg(test)]
mod spectral_range_wiring_tests {
    use super::*;

    #[test]
    fn fit_range_maps_sentinels_and_resolved_bounds() {
        assert_eq!(fit_range(0, 0), (1, 40));
        assert_eq!(fit_range(usize::MAX, usize::MAX), (1, 1));
        assert_eq!(fit_range(1, usize::MAX), (1, 1));
        assert_eq!(fit_range(1, 21), (1, 21));
        assert_eq!(fit_range(2, 38), (2, 38));
    }

    #[test]
    fn validate_spectral_range_modes_and_bounds() {
        let mut p = AdvancedParameters::default();
        assert_eq!(validate_spectral_range_params(&p).unwrap(), "auto");
        p.spectral_range_mode = "".into();
        assert_eq!(validate_spectral_range_params(&p).unwrap(), "auto");
        p.spectral_range_mode = " MANUAL ".into();
        assert_eq!(validate_spectral_range_params(&p).unwrap(), "manual");
        p.spectral_range_mode = "Legacy".into();
        assert_eq!(validate_spectral_range_params(&p).unwrap(), "legacy");
        p.spectral_range_mode = "bogus".into();
        assert!(validate_spectral_range_params(&p).is_err());

        p.spectral_range_mode = "manual".into();
        p.spectral_fit_min_hz = 20.0;
        p.spectral_fit_max_hz = 10.0;
        assert!(validate_spectral_range_params(&p).is_err());
        p.spectral_fit_max_hz = 20.0;
        assert!(validate_spectral_range_params(&p).is_err());
        p.spectral_fit_max_hz = 30.0;
        assert_eq!(validate_spectral_range_params(&p).unwrap(), "manual");

        p.source_lowpass_hz = -1.0;
        assert!(validate_spectral_range_params(&p).is_err());
        p.source_lowpass_hz = f64::NAN;
        assert!(validate_spectral_range_params(&p).is_err());
    }
}

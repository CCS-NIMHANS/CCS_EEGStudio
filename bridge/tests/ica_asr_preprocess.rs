//! Smoke tests for ICA (runica / Picard + ICLabel + blink detection), BSS-CCA muscle cleaning,
//! and backward-compatibility warnings for removed methods (GEDAI, ASR, wICA, iCanClean).
use ccs_eeg_engine::{preprocessing, Recording};

const LABELS: [&str; 16] = [
    "Fp1", "Fp2", "F7", "F3", "Fz", "F4", "F8", "C3", "Cz", "C4", "P3", "Pz", "P4", "O1", "O2",
    "T7",
];

fn lcg(state: &mut u64) -> f64 {
    *state = state
        .wrapping_mul(6364136223846793005)
        .wrapping_add(1442695040888963407);
    ((*state >> 11) as f64 / (1u64 << 53) as f64) - 0.5
}

fn synthetic(seconds: usize, rate: f64) -> Recording {
    let n = (seconds as f64 * rate) as usize;
    let mut s = 7u64;
    let mut ch = vec![vec![0.0f32; n]; LABELS.len()];
    for c in 0..LABELS.len() {
        let phase = c as f64 * 0.7;
        for t in 0..n {
            let time = t as f64 / rate;
            let alpha = 8.0 * (2.0 * std::f64::consts::PI * 10.0 * time + phase).sin();
            ch[c][t] = (alpha + 6.0 * lcg(&mut s)) as f32;
        }
    }
    let mut b = 2.0;
    while b < seconds as f64 - 2.0 {
        for t in 0..n {
            let d = t as f64 / rate - b;
            if d.abs() < 0.4 {
                let g = (-(d * d) / (2.0 * 0.07 * 0.07)).exp();
                for (c, w) in [(0usize, 120.0), (1, 110.0), (2, 40.0), (6, 35.0), (4, 30.0)] {
                    ch[c][t] += (w * g) as f32;
                }
            }
        }
        b += 3.0;
    }
    Recording {
        rate,
        labels: LABELS.iter().map(|l| l.to_string()).collect(),
        channels: ch,
        source_epoch_samples: None,
        epoch_labels: None,
    }
}

fn options(extra: serde_json::Value) -> preprocessing::PreprocessOptions {
    let mut base = serde_json::json!({"downsample": false, "filter": false, "badchannel": false, "interpolate": false});
    for (k, v) in extra.as_object().unwrap() {
        base[k] = v.clone();
    }
    serde_json::from_value(base).unwrap()
}

#[test]
fn ica_blink_stage_runs_and_reports() {
    let mut rec = synthetic(60, 250.0);
    let dir = std::env::temp_dir().join("ccs_ica_test.ccseeg.json");
    let summary = preprocessing::run(
        &mut rec,
        "synthetic",
        dir.to_str().unwrap(),
        &options(serde_json::json!({"ica_method": "runica", "ica_other": false})),
    )
    .unwrap();
    let ica = summary.ica.expect("ica report");
    assert_eq!(ica["ica"]["method"], "runica");
    assert!(ica["ica"]["blink_events"].as_u64().unwrap() >= 10);
    assert_eq!(ica["ica"]["blink_stage"]["ran"], true);
    let stage = &ica["ica"]["blink_stage"];
    let count = stage["components"].as_u64().unwrap() as usize;
    let review = &stage["review"];
    assert_eq!(review["probabilities"].as_array().unwrap().len(), count);
    assert_eq!(review["mixing"].as_array().unwrap().len(), LABELS.len());
    assert_eq!(review["traces"].as_array().unwrap().len(), count);
    assert_eq!(review["class_names"].as_array().unwrap().len(), 7);
    for row in review["probabilities"].as_array().unwrap() {
        let sum: f64 = row.as_array().unwrap().iter().map(|v| v.as_f64().unwrap()).sum();
        assert!((sum - 1.0).abs() < 1e-4);
    }
    assert_eq!(review["trace_duration_seconds"], 60.0);
    assert!(review["traces"][0].as_array().unwrap().len() > 6000);
    let criteria = &review["criteria"];
    let threshold = criteria["applied_threshold"].as_f64().unwrap();
    assert!(threshold <= 0.99 && threshold >= 0.60 - 0.0005);
    for removed in stage["removed"].as_array().unwrap() {
        let scores = &review["probabilities"][removed.as_u64().unwrap() as usize - 1];
        assert!(scores[2].as_f64().unwrap() >= threshold || scores[3].as_f64().unwrap() >= threshold);
    }
    assert_eq!(summary.channels, LABELS.len());
}

#[test]
fn invalid_ica_method_is_rejected() {
    let mut rec = synthetic(30, 250.0);
    let out = std::env::temp_dir().join("ccs_bad_test.ccseeg.json");
    assert!(preprocessing::run(
        &mut rec,
        "x",
        out.to_str().unwrap(),
        &options(serde_json::json!({"ica_method": "fastica"}))
    )
    .is_err());
}

#[test]
fn bss_cca_muscle_cleaner_runs() {
    let mut rec = synthetic(40, 250.0);
    let out = std::env::temp_dir().join("ccs_muscle_test.ccseeg.json");
    let s = preprocessing::run(
        &mut rec,
        "synthetic",
        out.to_str().unwrap(),
        &options(serde_json::json!({"muscle_method": "bss_cca"})),
    )
    .unwrap();
    let rep = s.ica.expect("report");
    assert_eq!(rep["muscle"]["method"], "bss_cca", "{:?}", s.warnings);
}

#[test]
fn invalid_muscle_option_rejected() {
    let mut rec = synthetic(30, 250.0);
    let out = std::env::temp_dir().join("ccs_variant_bad.ccseeg.json");
    assert!(preprocessing::run(
        &mut rec,
        "synthetic",
        out.to_str().unwrap(),
        &options(serde_json::json!({"muscle_method": "magic"}))
    )
    .is_err());
}

#[test]
fn legacy_removed_methods_are_skipped_with_one_clear_warning() {
    let mut rec = synthetic(30, 250.0);
    let out = std::env::temp_dir().join("ccs_legacy_warn.ccseeg.json");
    let s = preprocessing::run(
        &mut rec,
        "synthetic",
        out.to_str().unwrap(),
        &options(serde_json::json!({
            "gedai": true,
            "asr_mode": "correct",
            "muscle_method": "wica",
        })),
    )
    .unwrap();
    let warn: Vec<&String> = s
        .warnings
        .iter()
        .filter(|w| w.contains("Skipped removed method"))
        .collect();
    assert_eq!(warn.len(), 1, "expected one combined warning, got {:?}", s.warnings);
    assert!(warn[0].contains("GEDAI"));
    assert!(!warn[0].contains("ASR"), "ASR should no longer be in removed warning: {:?}", s.warnings);
    assert!(warn[0].contains("wICA"));

    let mut rec2 = synthetic(30, 250.0);
    let s2 = preprocessing::run(
        &mut rec2,
        "synthetic",
        out.to_str().unwrap(),
        &options(serde_json::json!({"muscle_method": "icanclean"})),
    )
    .unwrap();
    assert!(
        s2.warnings.iter().any(|w| w.contains("iCanClean")),
        "{:?}",
        s2.warnings
    );
    let _ = std::fs::remove_file(out);
}

#[test]
fn asr_modes_off_correct_reject_and_trials() {
    let rate = 250.0;
    let out = std::env::temp_dir().join("ccs_asr_modes_test.ccseeg.json");
    let make_bursty = || {
        let mut r = synthetic(30, rate);
        // Add a strong localized AC EMG-like burst in 12..13 s (>1 Hz so it survives the 1 Hz ASR copy).
        for t in (12 * 250)..(13 * 250) {
            let time = t as f64 / rate;
            let wave = (2.0 * std::f64::consts::PI * 35.0 * time).sin();
            r.channels[0][t] += (300.0 * wave) as f32;
            r.channels[1][t] -= (260.0 * wave) as f32;
            r.channels[2][t] += (220.0 * wave) as f32;
        }
        r
    };

    // Off: unchanged length and no ASR report.
    let mut r_off = make_bursty();
    let orig_len = r_off.channels[0].len();
    let s_off = preprocessing::run(
        &mut r_off,
        "synthetic",
        out.to_str().unwrap(),
        &options(serde_json::json!({"asr_mode": "off"})),
    )
    .unwrap();
    assert_eq!(r_off.channels[0].len(), orig_len);
    assert_eq!(s_off.outcomes.asr_samples_total, 0);

    // Correct: preserves length, shrinks burst.
    let mut r_corr = make_bursty();
    let burst_rms_before: f64 = ((12 * 250)..(13 * 250))
        .map(|t| (r_corr.channels[0][t] as f64).powi(2))
        .sum::<f64>()
        / 250.0;
    let s_corr = preprocessing::run(
        &mut r_corr,
        "synthetic",
        out.to_str().unwrap(),
        &options(serde_json::json!({"asr_mode": "correct", "asr_repair_cutoff": 10.0})),
    )
    .unwrap();
    let burst_rms_after: f64 = ((12 * 250)..(13 * 250))
        .map(|t| (r_corr.channels[0][t] as f64).powi(2))
        .sum::<f64>()
        / 250.0;
    assert_eq!(r_corr.channels[0].len(), orig_len);
    assert!(burst_rms_after < burst_rms_before * 0.5, "before={burst_rms_before}, after={burst_rms_after}");
    assert_eq!(s_corr.ica.unwrap()["asr"]["mode"], "correct");
    assert!(s_corr.outcomes.asr_samples_modified > 0);

    // Reject: drops burst samples and keeps all channels (including non-located auxiliary) aligned.
    let mut r_rej = make_bursty();
    r_rej.labels.push("AUX1".into());
    r_rej.channels.push(vec![1.0; orig_len]);
    let s_rej = preprocessing::run(
        &mut r_rej,
        "synthetic",
        out.to_str().unwrap(),
        &options(serde_json::json!({
            "asr_mode": "reject",
            "asr_repair_cutoff": 10.0,
            "non_eeg_channels": [],
        })),
    )
    .unwrap();
    assert!(r_rej.channels[0].len() < orig_len);
    assert!(r_rej.channels.iter().all(|c| c.len() == r_rej.channels[0].len()));
    assert_eq!(s_rej.ica.unwrap()["asr"]["mode"], "reject");

    // Reject + stim_epochs must error.
    let mut r_stim = make_bursty();
    let err = preprocessing::run(
        &mut r_stim,
        "synthetic",
        out.to_str().unwrap(),
        &options(serde_json::json!({
            "asr_mode": "reject",
            "stim_epochs": {"onsets": [5.0, 10.0], "labels": ["A", "B"], "tmin": -0.2, "tmax": 0.5}
        })),
    );
    assert!(err.is_err());
    let _ = std::fs::remove_file(out);
}

#[test]
fn legacy_asr_cutoff_is_halved_and_variant_runs_standard() {
    let mut rec = synthetic(30, 250.0);
    let out = std::env::temp_dir().join("ccs_asr_legacy_test.ccseeg.json");
    let s = preprocessing::run(
        &mut rec,
        "synthetic",
        out.to_str().unwrap(),
        &options(serde_json::json!({
            "asr_mode": "correct",
            "asr_cutoff": 20.0,
            "asr_variant": "riemannian",
        })),
    )
    .unwrap();
    assert_eq!(s.ica.unwrap()["asr"]["cutoff"], 10.0);
    assert!(s.warnings.iter().any(|w| w.contains("halved to 10")), "{:?}", s.warnings);
    assert!(s.warnings.iter().any(|w| w.contains("riemannian") && w.contains("standard ASR")), "{:?}", s.warnings);
    let _ = std::fs::remove_file(out);
}

#[test]
fn legacy_dfa_fei_option_deserializes_to_dfa() {
    let o: ccs_algorithm::eeg::Options = serde_json::from_value(serde_json::json!({
        "mode": "full",
        "start_seconds": 0.0,
        "end_seconds": 2.0,
        "bin_seconds": 2.0,
        "psd": false,
        "fooof": false,
        "irasa": false,
        "nonlinear": false,
        "acw": false,
        "connectivity": false,
        "dfa_fei": true,
        "dfa_fei_window_seconds": 10.0,
        "dfa_fei_short_epoch": true
    }))
    .unwrap();
    assert!(o.dfa);
    assert_eq!(o.dfa_window_seconds, 10.0);
    assert!(o.dfa_short_epoch);
}

#[test]
fn persistent_prefix_cache_reuses_ica_for_later_steps_and_invalidates_upstream_changes() {
    let dir = std::env::temp_dir().join(format!("ccs-prefix-test-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let cache = dir.join("stages");
    let make_options = |low: f64, reference: &str, cached: bool| options(serde_json::json!({
        "ica_method":"runica", "ica_other":false, "filter":true, "low_hz":low, "high_hz":40.0,"notch_hz":0,
        "reference_mode":reference, "preview_cache_dir":if cached {Some(cache.to_str().unwrap())} else {None},
    }));
    let first = preprocessing::run(&mut synthetic(60,250.0),"source",dir.join("first.ccseeg").to_str().unwrap(),&make_options(1.0,"none",true)).unwrap();
    assert!(first.cache_hits.is_empty());
    let mut cached_rec = synthetic(60,250.0);
    let second = preprocessing::run(&mut cached_rec,"source",dir.join("second.ccseeg").to_str().unwrap(),&make_options(1.0,"average",true)).unwrap();
    assert!(second.cache_hits.contains(&"ica".to_string()));
    assert!(second.cache_hits.contains(&"filter".to_string()));
    assert!(first.ica == second.ica, "ICA review metadata must survive checkpoint serialization exactly");
    let mut fresh_rec = synthetic(60,250.0);
    preprocessing::run(&mut fresh_rec,"source",dir.join("fresh.ccseeg").to_str().unwrap(),&make_options(1.0,"average",false)).unwrap();
    assert_eq!(cached_rec.channels, fresh_rec.channels, "checkpoint reuse must preserve exact output samples");
    let changed = preprocessing::run(&mut synthetic(60,250.0),"source",dir.join("changed.ccseeg").to_str().unwrap(),&make_options(1.5,"average",true)).unwrap();
    assert!(!changed.cache_hits.contains(&"ica".to_string()),"ICA must refit when its filtered input changes");
    let mut no_op = make_options(1.5,"average",true);
    no_op.downsample = true; no_op.downsample_freq=250.0;
    let toggled = preprocessing::run(&mut synthetic(60,250.0),"source",dir.join("noop.ccseeg").to_str().unwrap(),&no_op).unwrap();
    assert!(toggled.cache_hits.contains(&"ica".to_string()),"ineffective resampling must not invalidate ICA");
    let reopened = preprocessing::run(&mut synthetic(60,250.0),"source",dir.join("reopened.ccseeg").to_str().unwrap(),&make_options(1.5,"average",true)).unwrap();
    assert_eq!(reopened.cache_hits, vec!["filter","ica","reference"]);
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn review_retains_all_odd_length_trials_without_sampling_across_boundaries() {
    let mut rec = synthetic(60, 250.0);
    let points = 251usize;
    let trials = rec.channels[0].len() / points;
    for ch in &mut rec.channels { ch.truncate(trials * points); }
    rec.source_epoch_samples = Some(points);
    let path = std::env::temp_dir().join(format!("ccs-ica-review-trials-{}.ccseeg",std::process::id()));
    let summary = preprocessing::run(&mut rec,"odd-trials",path.to_str().unwrap(),&options(serde_json::json!({"ica_method":"runica","ica_other":false}))).unwrap();
    let report = summary.ica.unwrap();
    let review = &report["ica"]["blink_stage"]["review"];
    assert_eq!(report["ica"]["blink_stage"]["ran"],true);
    assert_eq!(review["trace_points_per_epoch"],126);
    assert_eq!(review["epoch_duration_seconds"],251.0/250.0);
    assert_eq!(review["traces"][0].as_array().unwrap().len(),126*trials);
    assert_eq!(review["trace_duration_seconds"],(251*trials) as f64 / 250.0);
    std::fs::remove_file(path).unwrap();
}

//! Application metadata companions for standard EDF/FIF signal files.
use crate::Recording;
use serde_json::Value;
use std::{fs, path::Path};
/// Companions of ICA-cleaned recordings carry every component's sample-by-sample trace for the
/// review plots: often hundreds of megabytes of text around a few kilobytes of metadata. Nothing
/// in the engine uses those traces, so they are skipped while parsing instead of being stored.
struct Slim;
impl<'de> serde::de::DeserializeSeed<'de> for Slim {
    type Value = Value;
    fn deserialize<D: serde::Deserializer<'de>>(self, d: D) -> Result<Value, D::Error> {
        d.deserialize_any(self)
    }
}
impl<'de> serde::de::Visitor<'de> for Slim {
    type Value = Value;
    fn expecting(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
        f.write_str("JSON")
    }
    fn visit_bool<E>(self, v: bool) -> Result<Value, E> {
        Ok(v.into())
    }
    fn visit_i64<E>(self, v: i64) -> Result<Value, E> {
        Ok(v.into())
    }
    fn visit_u64<E>(self, v: u64) -> Result<Value, E> {
        Ok(v.into())
    }
    fn visit_f64<E>(self, v: f64) -> Result<Value, E> {
        Ok(v.into())
    }
    fn visit_str<E>(self, v: &str) -> Result<Value, E> {
        Ok(v.into())
    }
    fn visit_unit<E>(self) -> Result<Value, E> {
        Ok(Value::Null)
    }
    fn visit_seq<A: serde::de::SeqAccess<'de>>(self, mut a: A) -> Result<Value, A::Error> {
        let mut out = Vec::new();
        while let Some(v) = a.next_element_seed(Slim)? {
            out.push(v);
        }
        Ok(Value::Array(out))
    }
    fn visit_map<A: serde::de::MapAccess<'de>>(self, mut a: A) -> Result<Value, A::Error> {
        let mut out = serde_json::Map::new();
        while let Some(k) = a.next_key::<String>()? {
            if k == "traces" {
                a.next_value::<serde::de::IgnoredAny>()?;
            } else {
                out.insert(k, a.next_value_seed(Slim)?);
            }
        }
        Ok(Value::Object(out))
    }
}
pub fn parse_without_traces(bytes: &[u8]) -> Result<Value, String> {
    use serde::de::DeserializeSeed;
    let mut d = serde_json::Deserializer::from_slice(bytes);
    let v = Slim.deserialize(&mut d).map_err(|e| e.to_string())?;
    d.end().map_err(|e| e.to_string())?;
    Ok(v)
}

type Stamp = (u64, Option<std::time::SystemTime>);
type Known = std::collections::HashMap<std::path::PathBuf, (Stamp, Value)>;
/// Scanning, loading and event reading each ask for the same companion.
static KNOWN: std::sync::LazyLock<std::sync::Mutex<Known>> = std::sync::LazyLock::new(Default::default);

pub fn read(path: &Path) -> Result<Option<Value>, String> {
    let file = path.with_file_name(format!(
        "{}.ccsmeta",
        path.file_name()
            .ok_or("Missing data filename")?
            .to_string_lossy()
    ));
    if !file.exists() {
        return Ok(None);
    }
    let info = fs::metadata(&file).map_err(|e| e.to_string())?;
    let stamp = (info.len(), info.modified().ok());
    let known = KNOWN.lock().unwrap().get(&file).filter(|k| k.0 == stamp).map(|k| k.1.clone());
    let m = match known {
        Some(m) => m,
        None => {
            let m = parse_without_traces(&fs::read(&file).map_err(|e| e.to_string())?)?;
            KNOWN.lock().unwrap().insert(file, (stamp, m.clone()));
            m
        }
    };
    if m["schema"] != "ccs-recording-metadata-v1"
        || m["data_bytes"].as_u64() != Some(fs::metadata(path).map_err(|e| e.to_string())?.len())
    {
        return Err("The .ccsmeta companion does not match the signal file".into());
    }
    Ok(Some(m))
}
pub fn apply(rec: &mut Recording, path: &Path) -> Result<(), String> {
    let Some(m) = read(path)? else { return Ok(()) };
    let labels: Vec<String> =
        serde_json::from_value(m["labels"].clone()).map_err(|e| e.to_string())?;
    let n = m["sample_count"]
        .as_u64()
        .ok_or("Metadata sample_count missing")? as usize;
    let rate = m["sample_rate"]
        .as_f64()
        .filter(|r| r.is_finite() && *r > 0.)
        .ok_or("Invalid metadata sampling rate")?;
    let pts = m["source_epoch_samples"].as_u64().map(|n| n as usize);
    if labels.len() != rec.channels.len()
        || n == 0
        || rec.channels.iter().any(|c| c.len() < n)
        || pts.is_some_and(|p| p == 0 || n % p != 0)
    {
        return Err("Recording/metadata dimensions do not match".into());
    }
    for c in &mut rec.channels {
        c.truncate(n);
    }
    rec.labels = labels;
    rec.rate = rate;
    rec.source_epoch_samples = pts;
    rec.epoch_labels = if m["epoch_labels"].is_array() {
        Some(serde_json::from_value(m["epoch_labels"].clone()).map_err(|e| e.to_string())?)
    } else {
        None
    };
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn traces_are_skipped_and_everything_else_is_identical() {
        let t = r#"{"a":[1,-2,3.5,null,true,"x\"y"],"p":{"ica":{"traces":[[1,2],[3,4]],"n":2}},"markers":[{"start_seconds":0.1}]}"#;
        let mut full: Value = serde_json::from_str(t).unwrap();
        full["p"]["ica"].as_object_mut().unwrap().remove("traces");
        assert_eq!(parse_without_traces(t.as_bytes()).unwrap(), full);
        assert!(parse_without_traces(b"{\"a\":1} x").is_err());
    }
}

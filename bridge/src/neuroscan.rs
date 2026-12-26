//! Neuroscan continuous recordings (`.cnt`, SynAmps/NuAmps, 16 or 32 bit).
use crate::erp_workbench::Event;
use ccs_algorithm::eeg::Recording;
use std::{
    fs::File,
    io::{Read, Seek, SeekFrom},
    path::Path,
};

pub struct Cnt {
    pub labels: Vec<String>,
    pub rate: f64,
    pub samples: usize,
    /// Bytes per value.
    width: usize,
    /// Samples of one channel that are stored together.
    block: usize,
    offset: Vec<f32>,
    scale: Vec<f32>,
    start: usize,
    table: u64,
}

pub fn is_cnt(path: &str) -> bool {
    path.to_lowercase().ends_with(".cnt")
}
fn int(b: &[u8], at: usize) -> i64 {
    i32::from_le_bytes(b[at..at + 4].try_into().unwrap()) as i64
}
fn short(b: &[u8], at: usize) -> usize {
    u16::from_le_bytes([b[at], b[at + 1]]) as usize
}
fn float(b: &[u8], at: usize) -> f32 {
    f32::from_le_bytes(b[at..at + 4].try_into().unwrap())
}

pub fn header(path: &Path) -> Result<Cnt, String> {
    let fail = |e: std::io::Error| format!("Cannot read {}: {e}", path.display());
    let mut f = File::open(path).map_err(fail)?;
    let size = f.metadata().map_err(fail)?.len();
    let mut h = vec![0u8; 900];
    f.read_exact(&mut h).map_err(|_| format!("{} is not a Neuroscan recording", path.display()))?;
    let (channels, rate) = (short(&h, 370), short(&h, 376) as f64);
    if !h.starts_with(b"Version") || channels == 0 || channels > 1024 || rate < 1. {
        return Err(format!("{} is not a Neuroscan recording", path.display()));
    }
    let mut e = vec![0u8; 75 * channels];
    f.read_exact(&mut e).map_err(fail)?;
    let start = 900 + 75 * channels;
    // Files over 2 GB overflow the 32-bit position of the event table.
    let table = u32::from_le_bytes(h[886..890].try_into().unwrap()) as u64;
    if table <= start as u64 || table > size {
        return Err("The event table of this .cnt file is missing; the recording was not closed properly".into());
    }
    let bytes = table as usize - start;
    // Neither the sample count nor the version tells the width reliably. Events do: each one
    // points at the first byte of a sample, so with 4 bytes per value all of them fit 4 bytes.
    let mut t = Vec::new();
    f.seek(SeekFrom::Start(table)).and_then(|_| f.read_to_end(&mut t)).map_err(fail)?;
    let step = if t.first() == Some(&1) { 8 } else { 19 };
    let places: Vec<usize> = t
        .get(9..9 + t.get(1..5).map_or(0, |_| int(&t, 1).max(0) as usize))
        .unwrap_or(&[])
        .chunks_exact(step)
        .map(|r| u32::from_le_bytes(r[4..8].try_into().unwrap()) as usize)
        .filter(|p| *p > start)
        .collect();
    let told = int(&h, 864).max(0) as usize;
    let width = if places.len() >= 10 && t[0] != 3 {
        // Chance would give half of them in a 16-bit file. A few rows can point elsewhere.
        let fit = places.iter().filter(|p| (*p - start) % (4 * channels) == 0).count();
        if fit * 10 >= places.len() * 9 { 4 } else { 2 }
    } else if told > 0 && (bytes / channels / told == 4 || bytes / channels / told == 2) {
        bytes / channels / told
    } else {
        // 32-bit files hold small numbers: their upper two bytes are nearly always equal.
        let mut b = vec![0u8; 4 * channels * 64.min(bytes / 4 / channels).max(1)];
        f.seek(SeekFrom::Start(start as u64)).and_then(|_| f.read_exact(&mut b)).map_err(fail)?;
        let small = b.chunks_exact(4).filter(|v| (v[3] == 0 && v[2] < 16) || (v[3] == 255 && v[2] > 239)).count();
        if small * 8 > b.len() / 4 * 7 { 4 } else { 2 }
    };
    let one = |c: usize| &e[75 * c..75 * (c + 1)];
    let stored = int(&h, 894).max(0) as usize;
    Ok(Cnt {
        labels: (0..channels)
            .map(|c| {
                let l = &one(c)[..10];
                let n = l.iter().position(|b| *b == 0).unwrap_or(10);
                l[..n].iter().map(|b| *b as char).collect::<String>().trim().to_string()
            })
            .collect(),
        rate,
        samples: bytes / width / channels,
        width,
        block: if stored > 1 && stored % width == 0 { stored / width } else { 1 },
        offset: (0..channels).map(|c| i16::from_le_bytes([one(c)[47], one(c)[48]]) as f32).collect(),
        scale: (0..channels).map(|c| float(one(c), 59) * float(one(c), 71) / 204.8).collect(),
        start,
        table,
    })
}

impl Cnt {
    pub fn read(&self, path: &Path) -> Result<Vec<u8>, String> {
        let mut b = vec![0u8; self.samples * self.labels.len() * self.width];
        let mut f = File::open(path).map_err(|e| format!("Cannot read {}: {e}", path.display()))?;
        f.seek(SeekFrom::Start(self.start as u64))
            .and_then(|_| f.read_exact(&mut b))
            .map_err(|e| format!("Cannot read {}: {e}", path.display()))?;
        Ok(b)
    }
    /// One channel in microvolts.
    pub fn channel(&self, bytes: &[u8], c: usize) -> Vec<f32> {
        let (n, b) = (self.labels.len(), self.block);
        let (o, k) = (self.offset[c], self.scale[c]);
        let whole = if b > 1 { self.samples / b * b } else { self.samples };
        (0..whole)
            .map(|s| {
                let at = (s / b * b * n + c * b + s % b) * self.width;
                let v = if self.width == 2 {
                    i16::from_le_bytes([bytes[at], bytes[at + 1]]) as f32
                } else {
                    i32::from_le_bytes(bytes[at..at + 4].try_into().unwrap()) as f32
                };
                (v - o) * k
            })
            .collect()
    }
}

/// Stimulus codes and key presses. Reads the end of the file only.
pub fn events(path: &Path) -> Result<Vec<Event>, String> {
    let h = header(path)?;
    let fail = |e: std::io::Error| format!("Cannot read {}: {e}", path.display());
    let mut f = File::open(path).map_err(fail)?;
    f.seek(SeekFrom::Start(h.table)).map_err(fail)?;
    let mut b = Vec::new();
    f.read_to_end(&mut b).map_err(fail)?;
    if b.len() < 9 {
        return Ok(Vec::new());
    }
    let (kind, bytes) = (b[0], int(&b, 1).max(0) as usize);
    let step = match kind {
        1 => 8,
        2 | 3 => 19,
        k => return Err(format!("Unknown event table type {k} in {}", path.display())),
    };
    let frame = h.width * h.labels.len();
    let rows = &b[9..(9 + bytes).min(b.len())];
    let mut out: Vec<Event> = rows
        .chunks_exact(step)
        .enumerate()
        .filter_map(|(i, r)| {
            let (code, pad) = (short(r, 0), r[3] & 15);
            let at = u32::from_le_bytes(r[4..8].try_into().unwrap()) as usize;
            // Type 3 stores the sample, the others the place in the file.
            let sample = if kind == 3 { at } else { at.checked_sub(h.start)? / frame };
            let label = match (code, pad) {
                // Neither a stimulus nor a key: a pause in the recording or a rejected stretch.
                (0, 0) => return None,
                (0, p) => format!("KEY {p}"),
                (c, _) => c.to_string(),
            };
            Some(Event { label, onset: sample as f64 / h.rate, duration: 0., index: i + 1 })
        })
        .collect();
    // Some files list every event twice, at the very same sample.
    out.sort_by(|a, b| a.onset.total_cmp(&b.onset).then_with(|| a.label.cmp(&b.label)));
    out.dedup_by(|a, b| a.label == b.label && a.onset == b.onset);
    Ok(out)
}

pub fn load(path: &Path) -> Result<Recording, String> {
    let h = header(path)?;
    let bytes = h.read(path)?;
    Ok(Recording {
        rate: h.rate,
        channels: (0..h.labels.len()).map(|c| h.channel(&bytes, c)).collect(),
        labels: h.labels,
        source_epoch_samples: None,
        epoch_labels: None,
    })
}

#[cfg(test)]
pub mod tests {
    use super::*;

    /// A small file as the amplifier software writes it.
    pub fn write(path: &Path, labels: &[&str], rate: u16, data: &[Vec<i32>], events: &[(usize, u16)], wide: bool, block: usize) {
        let (n, samples, width) = (labels.len(), data[0].len(), if wide { 4 } else { 2 });
        let mut b = vec![0u8; 900];
        b[..11].copy_from_slice(b"Version 3.0");
        b[370..372].copy_from_slice(&(n as u16).to_le_bytes());
        b[376..378].copy_from_slice(&rate.to_le_bytes());
        b[864..868].copy_from_slice(&(samples as u32).to_le_bytes());
        b[894..898].copy_from_slice(&(if block > 1 { block * width } else { 1 } as u32).to_le_bytes());
        let start = 900 + 75 * n;
        b[886..890].copy_from_slice(&((start + n * samples * width) as u32).to_le_bytes());
        for l in labels {
            let mut e = vec![0u8; 75];
            e[..l.len()].copy_from_slice(l.as_bytes());
            e[47..49].copy_from_slice(&5i16.to_le_bytes());
            e[59..63].copy_from_slice(&2f32.to_le_bytes());
            e[71..75].copy_from_slice(&10.24f32.to_le_bytes());
            b.extend(e);
        }
        for s in (0..samples).step_by(block) {
            for d in data {
                for v in &d[s..s + block] {
                    if wide { b.extend(v.to_le_bytes()) } else { b.extend((*v as i16).to_le_bytes()) }
                }
            }
        }
        b.push(2);
        b.extend(((19 * events.len()) as u32).to_le_bytes());
        b.extend([0; 4]);
        for (sample, code) in events {
            let mut r = vec![0u8; 19];
            r[..2].copy_from_slice(&code.to_le_bytes());
            r[4..8].copy_from_slice(&((start + sample * n * width) as u32).to_le_bytes());
            b.extend(r);
        }
        std::fs::write(path, b).unwrap();
    }

    #[test]
    fn values_and_events_are_read_in_every_layout() {
        let data: Vec<Vec<i32>> = (0..3).map(|c| (0..400).map(|s| c * 1000 + s).collect()).collect();
        for (wide, block) in [(false, 1), (true, 1), (false, 40), (true, 40)] {
            let p = std::env::temp_dir().join(format!("ccs-{}-{wide}-{block}.cnt", std::process::id()));
            write(&p, &["FP1", "CZ", "HEO"], 1000, &data, &[(100, 40), (250, 1), (300, 0), (100, 40)], wide, block);
            let r = load(&p).unwrap();
            assert_eq!((r.rate, r.labels.join(" ")), (1000., "FP1 CZ HEO".to_string()));
            for c in 0..3 {
                for s in [0, 39, 41, 399] {
                    assert!((r.channels[c][s] - (data[c][s] as f32 - 5.) * 0.1).abs() < 1e-3);
                }
            }
            let e = events(&p).unwrap();
            assert_eq!(e.iter().map(|e| (e.label.as_str(), e.onset)).collect::<Vec<_>>(), [("40", 0.1), ("1", 0.25)]);
            std::fs::remove_file(p).unwrap();
        }
    }
}

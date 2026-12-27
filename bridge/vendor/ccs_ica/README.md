Vendored `ccs_ica` crate with nalgebra pinned to 0.32 to match this engine.

**WARNING: Do not copy from `ccs_toolbox/rust_ica` or re-sync from there.**
That repository contains GPL / non-MIT code (ASR, yulewalk, wICA, VMD, EMD,
iCanClean) that was intentionally removed from CCS EEG Studio for MIT
compliance.

See [VALIDATION.md](VALIDATION.md) for the ICA, ICLabel, Picard, and BSS-CCA
validation snapshot, and [Studio method conventions](../../../docs/methods_and_validation.md)
for integration limits and references.

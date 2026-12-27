//! Detrended Fluctuation Analysis (DFA) placeholder awaiting clean-room
//! implementation from Hardstone et al. (2012), doi:10.3389/fphys.2012.00450.
//!
//! fE/I has been removed for licence/patent reasons.

use std::collections::HashMap;

/// Compute multi-band DFA scaling exponents (placeholder returning `NaN` until B2 rewrite).
pub fn all(_signal: &[f64], _srate: f64, bands: &[(f64, f64, &str)]) -> HashMap<String, f64> {
    bands
        .iter()
        .map(|(_, _, name)| (format!("{name}_DFA"), f64::NAN))
        .collect()
}

/// Compute multi-band short-epoch DFA scaling exponents (placeholder returning `NaN` until B2 rewrite).
pub fn all_short(
    _signal: &[f64],
    _srate: f64,
    bands: &[(f64, f64, &str)],
) -> HashMap<String, f64> {
    bands
        .iter()
        .map(|(_, _, name)| (format!("{name}_DFA"), f64::NAN))
        .collect()
}

# Compact reports and DFA context

## Reports

The default per-recording analysis report is a compact summary: overview,
one representative-channel signal snapshot, selected scalp maps, selected time
courses and key statistics. The reviewed 64-channel PC001 report is four pages.
Detailed PDF mode retains all channel snapshots and feature tables when needed.

Waveforms use the effective sampling rate of the preview buffer, rather than
mistaking decimated samples for full-rate samples. A shared peak-safe scale is
computed across the shown channels and both inputs when comparing raw/cleaned
signals. Each trace is centred; matching time and amplitude scales are retained.
Typical scalp channels are selected (Fp1/Fp2/F3/F4/Cz/Pz/O1/O2), with an evenly
spaced fallback when that montage is unavailable.

Scalp maps have fitted head/nose/ear outlines, sensor markers, contour lines and
per-map colorbars. This is an EEGLAB/Brainstorm-style presentation using the
existing MNE-compatible interpolation grid; it is not a claim of numerical
identity to either package's interpolation implementation. Full channel and
parameter provenance remains in CSV/JSON, avoiding repeated detail in the PDF.
Empty compact statistics sections are omitted, and DFA is named as its own
family with a missing-column availability note.

## Why five-second epochs can produce missing values

The envelope already uses Hilbert analysis. Computing an amplitude envelope or
power at a frequency is different from fitting its temporal scaling law. DFA
requires multiple fitting scales and enough envelope windows at each scale;
the frequency-dependent lower fit bounds and four-fit-point requirement cannot
always fit in five seconds after edge trimming.

Method reference: [Hardstone et al. (2012), DFA of neuronal oscillations](https://doi.org/10.3389/fphys.2012.00450).
The paper's five-second local fluctuation window should not be confused with
estimating the full measure from one isolated five-second recording.

The supplied PC001 five-second CSV has 6,016 rows. Beta2 and Gamma1 DFA are finite
throughout; Delta through Beta1 DFA are missing. Values are not fabricated by
shortening the published fit scales.

## Separate context window

When DFA is selected, the UI defaults to 60 seconds of source context, while
PSD and other epoch features retain the chosen analysis window. The context is
centred on the epoch where possible, shifted at recording edges to retain its
length, and limited to the recording or saved parent trial. It never joins recognized saved trials. Context estimates require genuinely continuous input; gaps removed upstream cannot be inferred from a feature CSV alone.
Masked/discontinuous selections use epoch-only context rather than span gaps.
Zero selects epoch-only mode; native jobs omitting the parameter retain epoch-only
behavior. A longer context remains a practical estimate, not a universal validity
guarantee.

CSV metadata records `dfa_window_s`, `dfa_context_start_s` and
`dfa_context_end_s` (legacy CSVs with `dfa_fei_*` remain readable). Provenance stores the requested setting. These are metadata,
not outcomes. The report notes actual context when recorded in the CSV. Overlapping
contexts are dependent; group analysis still aggregates recording/channel values
rather than treating each epoch as an independent subject.

Validation on PC001 used five-second output epochs and 60-second context for
Fz/Cz/Pz/O1/O2 across the full recording: all seven DFA bands were finite in all
285 channel/epoch rows. This is a computation/validity check, not a physiological
finding.

# Reopening ERP results and reading reports

## Saved results versus cleaned recordings

Use **Open saved ERP analysis…** in the batch header to reopen waveform results
from any step. **Results & groups** is the fourth workflow step; it also offers
**Load Saved ERP Folder** and individual result-file selection.
Choose **Load full ERP waveforms** when the folder also contains measurement
tables. A `.ccserp` or `erp_results.json` contains the traces needed for review.
A measurement CSV contains scalar outcomes; a PDF contains rendered plots.
Neither can restore the original interactive waveform cache.

If only cleaned EEG remains, use **Events & trials** to recreate averages with
the original event mapping, epoch limits, baseline, reference and rejection
settings. Keep recreated output separate from the original results. Compare
trial counts and measurements before treating it as a reproduction.

## Selecting files

Use **Add files…** or **Add folder…** repeatedly to accumulate recordings from
different locations. File paths are deduplicated, and each row shows its parent
folder. Enter comma-separated plain keywords, then choose **All keywords** or
**Any keyword**. **Advanced patterns** retains the existing wildcard syntax.
Search hides rows without discarding selected files. **Select all** selects the
whole accumulated list; **Select shown** selects the filtered rows; **Select none**
clears the selection. The Open button reports the full selected count.

## Analysis output layout

New ERP runs default to `ERP_Results` beside the first input recording. The top
level contains one `erp_results.ccserp` for reopening, `erp_report.pdf` for
reading, `erp_component_measurements.csv` for measurements, and a short opening
guide. Supporting exports and optional per-recording caches are retained under
`Details`. Only recognized generated files are relocated; recording inputs and
unrelated files are left in place.

Statistics tables are reshaped views needed by group models, rather than a
second analysis result. Generate them on demand in `Details/Group_Statistics`.
Both the old `Group_Statistics` layout and the new layout remain readable.
Re-measurement also updates the primary saved waveform cache.

## Conditions and differences

The publication studio offers **Condition ERPs**, **ERP Differences (B − A)**,
and **Conditions + differences**. The combined mode retains selected condition
panels and adds the reviewed difference pairs in the same export. Differences
are calculated from each recording's condition waveforms before participant
aggregation; peak or latency scalar values are not subtracted to create a trace.

## Event matching and counts

The native workbench normalizes numeric event labels such as `51`, `S51`,
`S 51` and `Stimulus/S 51`. Continuous-input UI counts now use the same
normalization and count each inventory entry only once, even if multiple aliases
are selected. Saved epoch condition names remain exact identities.

Continuous-input counts are **candidate events**, not accepted epochs. Boundary,
behavioral and amplitude rejection can reduce the accepted count later.
Filename-based ERP-CORE suggestions do not establish the stimulus mapping for
a different experiment. In particular, the ERP-CORE MMN preset uses 80/70;
custom MMN tasks may use completely different event codes.

## Report layout

Reports now start with the grand-average response and scalp map, participant
count, selected channels and measurement window. A short reading guide explains
the lines and highlight. Recording details and methods follow the plots.
Recording names replace full filesystem paths in the report table.
Unavailable group statistics no longer produce an empty statistics table.
Technical spatial-test diagnostics remain in the methods section.

The report remains descriptive when no valid participant-level statistics exist;
a visible difference curve is not a significance test. CSV and `.ccserp` exports
retain detailed values for further analysis.

## Validation

`test/workbench_event_counts_test.dart` covers numeric aliases, duplicate
selections, nonmatching MMN codes, exact saved condition names and the rendered
continuous-input condition editor. ERP folder and report tests exercise loading
and PDF generation. Optional local recovery validation can be run with
`CCS_ERP_RECOVERY_ROOT` pointing to a folder with Emptiness, Meditation and Reading
subfolders; it checks six recordings per condition, folder reopening without
duplicating combined/per-recording caches, and report generation.

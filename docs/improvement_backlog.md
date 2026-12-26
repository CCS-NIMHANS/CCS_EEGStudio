# Requested improvements

Captured 2026-12-03. All items remain open until their acceptance criteria have
been demonstrated. Existing code is evidence of a starting point, not completion.

## First implementation pass — 2026-12-03

Changes implemented in source, pending testing in the desktop app:

- Source identity now uses saved `source` completion and `source_localized`
  provenance as well as hemisphere labels. Custom atlas regions therefore receive
  the same extraction safeguards as standard atlas regions: no scalp reference
  and no auxiliary-channel removal.
- Batch scalp-channel mapping bypasses source recordings entirely.
- Numbered montage mapping uses the channel's number, never an unrelated row
  position. Already named channels retain identity when reordered. Unmapped
  channels are excluded rather than silently assigned another electrode's name.
- File-loader progress now updates the batch dialog's current file/status and
  progress, reserving completion for processing rather than loading alone.

Validation: 14 tests passed across `batch_channels_test.dart`,
`source_connectivity_options_test.dart`, `batch_progress_tracker_test.dart` and
`source_feature_export_test.dart`. Targeted Flutter analysis found no issues.
These checks establish routing/mapping and export behavior; they do not reproduce
the original source-extraction failure end to end or establish completion of any
whole backlog item.

Manual checks using a development build (`flutter run -d macos`):

1. Configure a numbered batch montage, then load a recording with reordered or
   missing numbered channels. Verify electrode names follow numbers and inspect
   which channels are retained. Also try a recording with actual electrode names
   in a different order; it must preserve those identities.
2. Save and reopen source-localized data from a custom atlas. With scalp mapping
   and a scalp feature reference still configured, extract PSD features. Confirm
   the exported labels remain atlas regions and no missing-reference error occurs.
3. Run batch extraction on several large files. While each input loads, check the
   batch dialog for filename and loader messages/progress. Formats that cannot
   estimate a fraction should still report status rather than invented read
   percentages. Check cancellation separately during a load.

Next reliability work: reproduce the ERP measurement-window visibility problem
and verify the full source-to-feature native execution path with a real recording.

## Reliability and visibility

| ID | Request | Starting point and acceptance criteria |
| --- | --- | --- |
| 11 | Feature extraction after source localization | Investigate the complete source-to-feature path. `test/source_feature_export_test.dart` covers plotting atlas CSVs, not extraction itself. Verify extraction and exports with ROI labels, missing electrode positions, and reopened source recordings. |
| 12 | Visible ERP measurement window | Verify component bounds on interactive, grand-average, and exported plots; keep shading and bounds visible after zooming and changing components. Existing coverage includes `test/linked_erp_measurements_test.dart`. |
| 8 | Channel counts in batch | `lib/src/batch_channels.dart` implements mapping. Verify different montages, missing/duplicate labels, auxiliary channels, and per-file channel counts; report mismatches before analysis. |
| 22 | Batch loading progress | Progress infrastructure exists in `lib/src/batch_progress_tracker.dart`. Ensure the batch loading dialog reports file index, filename and available read progress, remains responsive, and supports cancellation. Treat the original wording as a request to improve loading visibility. |
| 7 | Surround-aware interpolation | Settings already expose minimum support and maximum angular gap. Verify isolated/edge electrodes are skipped with reasons, defaults are safe, and single/batch paths honor configuration. |
| 14 | Preprocessing outcome log | `lib/src/preprocessing_outcome_log.dart` exists. Verify actual samples/time lost, removed and interpolated channels, skipped interpolation, signal change and before/after range, units and persisted per-file outcomes. |

## Analysis methods

| ID | Request | Starting point and acceptance criteria |
| --- | --- | --- |
| 2 | Unfold for rERP | Simulation tools exist in `lib/src/erp/unfold_sim*.dart`; this does not establish an Unfold analysis implementation. Define event-expanded design, overlap correction, categorical/continuous predictors, rank diagnostics, coefficient plots and reference parity. |
| 3 | Whole brain criticality | Define sensor/source inputs, estimators, thresholds, binning, finite-size and surrogate checks, and output units before implementing. Distinguish measured criticality indicators from claims of a critical state. |
| 4 | Document methods | Extend `docs/methods_and_validation.md` with equations/conventions, references, defaults, input requirements, failure behavior, validation and limitations for every new method. Keep generated methodology reports consistent with options actually run. |
| 5 | Microstate sequences per epoch | Sequence export code exists in `bridge/src/microstates.rs`. Verify parent epoch identity, local and recording time, labels, sampling rate, rejected epochs and no transitions across epoch boundaries. |
| 6 | Microstate syntax per category in batch | Group syntax UI/exports exist in `lib/src/microstate_analysis.dart`. Verify category grouping, shared template identity, per-category denominators, transition boundaries, participant aggregation and missing categories. |
| 9 | Other preprocessing pipelines | Select named additional pipelines and reference versions; expose ordered stages, required inputs, reproducible presets and outcome reports. Do not silently combine incompatible cleaners. |
| 10 | Spectral ratios | Options and engine implementation exist in `lib/src/models.dart` and `bridge/src/main.rs`. Verify named numerator/denominator bands, integration, units, zero denominators, Nyquist limits and CSV/report labeling. |
| 13 | Blinks, eye movements, EMG and ECG as events | Implement typed detectors with optional auxiliary channels, confidence/threshold metadata, onset/duration, timeline preservation and review/export. Validate timing and false detections against annotated data. |
| 15 | FOOOF knee and Spectparam recommendations | Audit the existing implementation against current primary Spectparam guidance before choosing changes. Add selectable aperiodic mode, fit diagnostics, parameter units, failed-fit reporting and synthetic/reference validation. |
| 16 | Heart phase influence on reaction time; ERPCORE | Establish usable ECG or a validated cardiac proxy in the chosen recordings first. Specify R-peak quality, phase convention, stimulus/response alignment, exclusions, participant effects and circular inference; record dataset provenance. |
| 17 | Individual alpha via frequency sliding and individualized ratios | IAF/frequency sliding code exists in `bridge/src/main.rs`. Verify alpha-peak quality/absence handling and individualized alpha/theta/beta bounds, then export ratios with actual per-recording band limits. |
| 18 | LMM/GLM with permutation inference in TopoStats | Existing group statistics do not establish this feature. Define design/contrasts, participant random effects, exchangeability blocks or valid residual permutations, spatial correction, seeds and model-failure behavior. |
| 21 | Multiple feature time windows | Accept a validated user list such as 1, 2, 4, 8 and 16 seconds. Respect parent epochs; record duration, hop, start/end, feature-specific minimum duration and failures. Collate outputs with window identity and prevent file overwrites. |

## Workflow and distribution

| ID | Request | Starting point and acceptance criteria |
| --- | --- | --- |
| 1 | Intel Mac and smooth Windows installation | macOS CI currently builds one runner-native engine; verify architectures of Flutter, engine and bundled dependencies. Produce and smoke-test Intel-compatible signed/notarized artifacts. Windows SignPath steps exist; verify installer and payload signatures in the released artifact and test fresh Windows installation. Signing cannot guarantee that every local security policy permits execution. |
| 19 | Context mapping by filename/grouping | Filename factor parsing exists in `lib/src/erp/factor_grouping_designer.dart`. Provide reusable mapping rules with preview, explicit precedence, unmatched/ambiguous-file handling and exported provenance across batch analyses. |
| 20 | Whole-app dark/light modes | `lib/src/theme.dart` currently supplies a light theme with static colors. Add persisted light/dark/system choice and theme-aware colors across plots, tables, dialogs and tooltips. Check text contrast, focus, disabled states and exported figures. |
| 23 | Collapse/hide side and top panels | Sidebar collapse and viewer focus controls already exist. Verify consistent discovery and behavior across tabs; add reversible top-panel hiding with a visible restore control and keyboard access. |

## Suggested implementation order

1. Reproduce and resolve source extraction, ERP window visibility and batch loading/channel issues.
2. Validate existing interpolation, outcome logging, microstate and spectral implementations.
3. Complete panel visibility, context mapping, themes and multiple-window collation.
4. Implement and validate additional research methods, with methods documentation alongside each change.
5. Verify release architecture, signing and installation on actual target systems before release.

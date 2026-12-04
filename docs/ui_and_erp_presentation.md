# UI appearance and ERP presentation

## Appearance

Open **File → UI settings…** from the app toolbar or the native macOS File menu.
The toolbar sun/moon button switches directly between light and dark.
Choose Light, Dark, or Follow system, then Clinical blue, Teal, or Violet.
These are coordinated seed palettes rather than independent foreground and
background colour pickers. Material controls derive their on-colours from the
selected scheme. Explicit legacy widget colours are adapted by their role:
surface, text, or border. Scientific painters keep a light plot surface.

Appearance and text size apply immediately and persist in `appearance.ccssettings`
beside the existing storage preferences. Preference writes are serialized so a
rapid series of slider/theme changes cannot save an older selection last.
Text size is applied on top of the system text scaling preference.

Contrast tests cover normal text on surfaces and primary buttons for every
palette in both light and dark modes (at least 4.5:1). Additional checks cover
explicit legacy text, warning colours, transparent colours and colour swatches.
The major app, ERP results and settings views are rendered in light and dark for
visual inspection; this is not a claim of accessibility certification.

## Panel visibility and navigation

The side-panel button now hides the actual EEG, feature and source controls.
**Focus view** hides the app header, workflow panels and batch profile selector;
**Show app panels** remains visible to restore them. The ERP header also has a
separate **Hide workflow controls / Show workflow controls** toggle.

The app opens directly in the recording workspace. The workflow selector
switches modules. The toolbar sidebar button also controls panels in individual
ERP, TopoStats and microstates.

## Recorded events

Detected markers and experiment condition assignments are different things.
For example, a recording containing `S 51` and `S 52` is not an ERP-CORE MMN
recording using 80/70 simply because its filename contains MMN.
**Choose recorded event codes…** shows the available labels and counts for review.
Applying a custom mapping retains the selected channels and time windows.
Refreshing event inspection preserves reviewed custom conditions.

## Scientific plot conventions

**File → UI settings → Scalp map style** switches between **Contour bands**
and **Smooth**. Contour bands is the default. The choice applies to scalp maps
and newly generated exports. Text size in the same dialog scales the app UI
from 90% to 140%.


`lib/src/erp/plot_style.dart` holds shared presentation conventions: DejaVu Sans,
milliseconds, microvolts, positive-up waveforms, stable condition colours,
a neutral difference trace, amber measurement-window shading, and `RdBu_r`
topomaps. The Python publication path receives the same style metadata.
Compared voltage topomaps use a common symmetric range within a figure.
Statistical maps retain their own units and scales.

The single-recording topomap view now uses the workbench topomap renderer.
Single-recording FDR and participant-level permutation correction retain their
own labels; presentation changes do not turn one inference into the other.
The legacy waveform view includes a descriptive B-minus-A line without inventing
a paired-trial uncertainty band. Group error bands retain participant weighting.
An image regression verifies that changing the UI theme does not alter waveform
PNG output for the same inputs.

## Windows plotting diagnostics

Python discovery checks the Windows launcher and common per-user installations
as well as the configured `CCS_EEG_PYTHON` executable. Scientific dependency
probing includes the interpolation API actually used by topomaps. Plot processes
use UTF-8 I/O, retain tracebacks and expose **Open / copy error details**.
Errors are also written to `plot_error.log` without keeping the UI busy while
logging. The Windows CI preflight now includes the condition/difference plotting
test. A successful run on the affected Windows computer is still required to
confirm resolution of its reported error.

## Validation notes

The full Flutter run passed 354 tests and skipped 20 optional/local-data cases;
nine older navigation assertions failed. The same nine named tests fail in a
temporary copy of the committed baseline. Focused theme, navigation, mapping and
plotting checks cover the new behavior independently. Windows execution cannot
be certified from a macOS build.

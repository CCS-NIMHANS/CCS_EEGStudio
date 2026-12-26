# Group ERP comparison

**Batch Workspace → ERP → Compare groups.** For example patients against controls, with one or more task levels or sessions.

1. **Recordings.** Add the folders with your recordings. Group, session and participant names are read from folder and file names and can be edited. Missing marker files, recordings without markers and duplicate runs are listed before anything is computed.
2. **Conditions.** Tick the event codes of each condition, choose the comparisons, and set measurement windows and channels. *Use a template* fills this in; *Save as template* keeps it for the next study.
3. **Review participants.** Exclude unusable ERPs by checkbox or with the X key (K keeps, arrows move). The participant and the average of everyone included are side by side; grey lines keep the average before exclusions, and the size of the change is written out, because one person in thirty moves it very little. Names and groups are hidden by default. Flags are suggestions; check them in the ERP image, which shows every trial in recorded order, rejected trials marked, with the electrode that had the largest voltage, and the odd and even averages behind the reliability value.
4. **Window and channels.** The average over all included participants, never split by group. Drag the band to set the window, click electrodes to choose the channels, or click a map in the time strip. Scalp maps show both conditions and their difference, with a paired t test at every electrode (FDR over electrodes). Choosing the window where the condition effect is largest makes the test of that condition effect too optimistic, so also use the known timing and place of the component; tests between groups are hardly affected.
5. **Results.** Waveforms, individual values, scalp maps with statistics per group and between groups, tests and clusters. *Save report and tables* writes the files below.

*Help with this step* explains each step in the app. *New study* starts again; a new study never uses the folder of an existing one.

## Study layouts

| Layout | What is tested |
|---|---|
| One group, one level | Conditions |
| One group, several levels | Conditions at each level, and change between levels |
| Two groups | Conditions within each group, group differences, group × condition |
| Three to six groups | As above, with an overall test first and then every pair |
| Several groups and levels | All of the above, and whether the change between levels differs by group |

Folders may hold one group each, one group and level each, or everything together (*Set group per recording*). BIDS datasets are read with the group column of `participants.tsv`. When no group is named, everyone is one group. Participants must have the same name at every level.

**Compare sessions** in the results lists comparisons that have the same name, conditions and measurement at several levels. Levels with entirely different conditions cannot be compared this way.

## Names, groups and versions

No naming scheme is assumed. File names are split into parts (also `SAMPLE013SESSION03`), and the parts are compared across all files: the one with the most different values is the participant, one that repeats within participants is the session, one that is constant per participant is the group. Explicit marks win: BIDS `sub-`/`ses-`/`participants.tsv`, `L1`, task names, and `CP_`-style folder names. *Names from file names* on each folder shows the parts and lets you say what each one means.

*Groups from a spreadsheet* reads the first sheet of an `.xlsx`, or a `.csv`/`.tsv`, with a heading row. IDs match regardless of case, punctuation and leading zeros; if none match, a unique number is enough (13 for SAMPLE013), and the dialog says so. Participants missing from the sheet, or listed with two groups, are named and left out unless you untick that.

When a folder holds a raw and a cleaned version of the same recording, the cleaned one is used and the other is not opened. The same goes for several file formats, and for epochs next to a continuous recording. Recordings whose names say they are cleaned are not cleaned again.

Condition averages of an earlier analysis (`.ccserp`, one per recording) can be compared directly when a folder holds no recordings. Agreement between odd and even trials is unknown for these.

## Files

| File | Contents |
|---|---|
| `study.ccsgroup` | Recordings, settings and decisions. Open this to continue. |
| `Results/Report.html` | Figures, statistics, exclusions and methods in one page |
| `Results/Statistics.csv` | One row per test |
| `Results/Measurements.csv` | One row per participant, condition and measurement, for JASP, R or SPSS |
| `Results/Participants.csv` | Trials kept, repaired electrodes, quality values, decision and reason |
| `Results/Group waveforms.csv` | Group averages and standard errors |
| `Results with everyone/` | The same analysis without exclusions, written when anyone was excluded |
| `Results overlap-corrected/` | The same analysis with overlap-corrected averages, when they were made |
| `Averages (safe to delete)/` | Cached averages, and single trials of the recordings you looked at (about 10 MB each); rebuilt from the recordings when missing |

## Processing of raw recordings

1. Reduce the sampling rate by a whole number to at least 250 Hz, with a linear-phase FIR filter that keeps aliasing out of the analysed band.
2. Zero-phase Butterworth high-pass (order 2) and low-pass (order 4), each run forward and backward. Defaults 0.1 and 30 Hz.
3. Bad electrodes: flat, amplitude more than 5 robust SD from the others on a log scale (9 at the frontal poles, where blinks are expected), or correlation below 0.4 with every other electrode in over 40% of sampled one-second windows. They are replaced by spherical-spline interpolation. A recording with over a third bad electrodes is refused.
4. Blinks: peaks in 1 to 10 Hz Fp1/Fp2 activity give a median blink map. One source with that map is estimated with a minimum-variance spatial filter and subtracted. It is skipped with a warning when the map is not frontal, and when fewer than 8 blinks are found. It does not remove horizontal eye movements, muscle or cardiac activity. For those, clean the recordings first and choose *Already cleaned*.
5. The recording reference is restored if named, then the new reference is applied (default: average).
6. Trials are cut at the trigger plus the stimulus delay, baseline corrected, and rejected when any electrode exceeds the threshold (default ±100 µV).

Saved epochs are averaged as they are. Epoch onsets are placed on the nearest retained sample, at most 2 ms off at 250 Hz.

## Statistics

The participant is the unit; several recordings of one participant in a session are averaged first. A participant with fewer accepted trials than the minimum (default 8) in either condition sits out that comparison and is named.

- **Within a group:** paired t test on mean window amplitude, Cohen's dz.
- **Difference wave, group × condition:** Welch test on B − A, Hedges' g.
- **Average of both conditions:** Welch test on (A + B) / 2.
- **Three or more groups:** Welch's ANOVA, then every pair. Pairwise cluster p values are multiplied by the number of pairs.
- **Between sessions:** paired t test of later minus earlier within a group; Welch test of that change between groups. Only participants recorded in both sessions enter. There is no overall repeated-measures test. FDR covers all tests of one comparison and measurement.
- **FDR q:** Benjamini–Hochberg over all window tests of one comparison. It does not correct across comparisons or sessions.
- **Clusters:** channel × time from 0 ms, two-sided 5% cluster-forming threshold, maximum cluster mass, 2,000 permutations. Group labels are shuffled (pooled-variance t) or signs flipped. A cluster does not establish exact onset, offset or electrodes.

Choose windows before looking at group differences, or from the average of all groups and conditions.

## Quality flags

Few trials in a condition, over 40% of trials rejected, odd and even averages correlating below 0.5, over 15% bad electrodes, or overall ERP amplitude more than 3.5 robust SD from the session. No rule uses the group.

## Templates

A template holds the codes and delays of one E-Prime program, and names it. Step 2 shows that name, and warns when the logs of the recordings come from another program.

**Use a template** offers EMOANGEL v2 (E-Prime programs `1_`, `2_` and `3_CCS_EEG_EMOANGELv2_Level1` to `Level3` only), ERP CORE (seven tasks) and the user's own. **Save as template** keeps event codes, comparisons, timing and cleaning, never participants, in `~/.config/ccs-eeg-studio/erp_group_templates`. Session names need not match: the app suggests a part of the template from the event codes in the recordings and asks for confirmation.

The ERP CORE template expects cleaned recordings. It keeps trials by response (201 correct, 202 wrong, 200 to 1000 ms after the stimulus), and for ERN and LRP requires a stimulus 200 to 1000 ms before the response. N2pc and LRP are contralateral minus ipsilateral: one side's events are averaged with left and right electrodes exchanged, and the right-hemisphere electrode is measured.

## Key presses and response analyses

Many tasks log key presses in E-Prime but not in the EEG. When a log with the recording's name (`name.txt` or `name_EPrime.txt`) lies next to the recording, its presses become events: `PRESS` and the key, `CORRECT`, `WRONG`. The app uses the marker column that tells which answer was correct, because that one belongs to the answered picture, and lets the most regular marker track the drift between both clocks. Each press is placed at logged onset plus reaction time. A condition can also be timed by the logged onset of an E-Prime object (`log_onset` in a template) when its EEG marker is not sent together with the stimulus.

*Add response analysis* in step 2 uses the recordings of a session again with their own trial timing, by default -800 to 400 ms around the press with a baseline of -800 to -600 ms. Each recording is averaged once more, reviewed once more, and compared separately. Leaving someone out of the session also leaves them out of its response analysis, which can then be decided on its own.

## Create a design from E-Prime logs

**Create from E-Prime logs** in step 2 reads the `.txt` logs of any E-Prime task. They may lie beside the recordings or in a folder of their own, under other names.

1. Each recording is matched to the log whose trials have the same codes in the same order and spacing. File names are not used. When several logs fit equally well (a fixed trial order), the app says so.
2. Columns whose name contains marker, trigger or code, and whose values occur in the EEG, are listed with the names that go with each code. Compound names such as `CDOnLeftFacePresentRare` are taken apart into Left/Right, Face/Shape and so on. A code that the program used for two conditions is reported and left out where the two differ.
3. Timing. A log gives the start of every display but not the moment a marker was sent. It is settled when two different markers coincide with the start of two different displays to within 4 ms, and checked against key presses that are both in the EEG and in the log. Otherwise the possibilities are listed for the user to choose from. A stimulus at a varying distance from its marker is timed trial by trial from the log.
4. Practice trials named in the log are left out.

What a log cannot show, and the user has to add: the delay of screen, sound card and keyboard, and silence at the beginning of a sound file. Check in step 4: P1 at about 100 to 130 ms after a picture, N1 at about 100 ms after a sound, LRP largest shortly before the press.

The compiled E-Prime files (`.es2`, `.ebs2`) are not read.

Checked on the ANGEL task (2013, Neuroscan, three programs) and on EMOANGEL without its template:

| | Result |
|---|---|
| ANGEL, 138 recordings, 151 usable logs in another folder | 137 matched, all to the right person; no log of the last one exists there |
| ANGEL marker timing | Settled in all three programs; key presses agree within 3 ms; the same to 0.5 ms in 12 recordings |
| ANGEL trial counts | 200 of 200 and 320 to 80 per split, as designed, in 6 people |
| ANGEL averages, 6 people, no groups | Tone N1 at 108 ms (with the silence of 200 and 400 ms in the second and third files entered), N170 at 190 to 220 ms, LRP before the press |
| EMOANGEL picture delays | 22, 149 and 516 ms from the logs; 0, 164 and 528 ms in the template, which includes the screen |

ANGEL slips found this way: code 59 in LearnAndDo stands for ActiveRightShapeAbsentRare and ActiveRightFaceAbsentRare, code 183 in DiscernAndDecide for CDOffLeftFaceAbsentRare and CDOffRightFaceAbsentRare.

## Overlapping responses

With **Also make overlap-corrected averages** in step 2, each recording gets a second set of averages. The method is that of the Unfold toolbox: one response per kind of event (every combination of conditions, key presses, and other events the user names), estimated together from the continuous recording by least squares. Responses are sampled every 8 ms, from 0 to 1 s after stimuli and from -0.5 to 0.5 s around presses. Then the estimated responses to all other events are subtracted from each trial, and the same trials are averaged with the same baseline.

- **Plain** and **Overlap-corrected** can be switched in steps 3 to 5. Step 4 can draw both together. Step 5 puts both statistics side by side, and saving writes both reports.
- Quality flags, trial rejection and the ERP image always use the plain data.
- Events that always follow each other at the same distance (a word 516 ms before its picture, say) cannot be separated and stay together.
- It needs continuous recordings, and the key presses must be known. Where that fails the recording keeps its plain average, is left out of the corrected comparison, and is named there.

On simulated data with a known answer the error falls from 1.39 to 0.36 µV (about the noise that remains in the average). On EMOANGEL (32 people, no groups) LRP, MMN and tone repetition stay as they were. The L1 oddball effect falls from 1.09 to 0.88 µV and the face effect from -0.61 to -0.41 µV: part of both came from the key press.

## EMOANGEL protocol

This template belongs to the E-Prime programs named above, as recorded in 2021 and 2022. For any other version, create the design from its logs.

Codes come from the E-Prime logs, components from `accs_createEventEMOANGEL.m` and the April 2022 results. Windows were placed on the average of all 32 participants without group information.

| Comparison | Codes | Components |
|---|---|---|
| L1 Face detection, Oddball | 84-87, 92-95, 116-119, 124-127 | N170, P3b |
| L1 Visual field | 253 upper, 254 lower | C1 |
| L1 Attended side | same as faces; picture left or right, electrodes mirrored | N2pc |
| L1 Corollary discharge | 246 tone with the press, 247 delayed tone, 248 no tone | N1, P2 |
| Tone mismatch (all levels) | 220 and 225; 8 and 9 | MMN, P3a |
| Tone repetition (all levels) | first tone 220 or 8, second tone 500 ms later | P50; also N1 and P2 in L2 and L3 |
| L2 Emotional oddball, Valence, against neutral | 120, 130, 140, 220, 230, 240; 30 neutral | EPN, P3b, LPP |
| L3 Affective priming, Valence | 11-14, 21-24 | N400, EPN, LPP |
| Responses (all levels) | `PRESS 1`, `PRESS 5`, `CORRECT`, `WRONG` | LRP, ERN, Pe |

Things to know:

- Timing was settled by the brain responses of all 32 participants together. Delays are relative to the marker, or to the logged onset for tones:

| | Picture | Tone | Key press |
|---|---|---|---|
| L1 | 0 (appears about 60 ms late, windows allow for it) | 0 | 0 |
| L2 | 164 ms | logged onset + 164 ms | + 80 ms |
| L3 | 528 ms | logged onset + 528 ms | + 445 ms |

- In L3 the marker is sent when the 500 ms word prime starts. The picture follows about 528 ms later (MATLAB code: 400 ms).
- In L2 and L3 the tone marker is sent at a fixed time after the picture marker while the tone itself varies by several hundred ms, so tones are timed by the log.
- With this timing the LRP peaks at the press in every level (-4.4, -3.4, -2.5 µV; t about -10 each), tone N1 at 88 to 112 ms, picture N1 near 180 ms in L2 and L3.
- L2 tones and all L3 results made before 26 December 2026 used wrong timing and should be discarded.
- Neutral pictures were only viewed, without a task, so differences from neutral mix emotion with task.
- ERN: participants made a median of 2 errors in L1 and 4 in L2, too few for most people. In L3, "wrong" is a judgement that differs from the picture's rating rather than a slip.
- The template turns overlap correction on, as in the MATLAB analysis with Unfold.

## Validation

- Against MNE-Python 1.13 on one Level 1 recording (filter, FCz restored, average reference, epochs, baseline; no artifact steps): r ≥ 0.9995 in all six conditions, equal trial counts, largest single-sample difference 0.41 µV.
- `cargo test erp_group`: Welch and paired tests against SciPy, filter response, cluster false-positive rate on null data, and a synthetic study with known group and condition effects.
- `flutter test test/group_compare_test.dart`: the whole flow with the real engine.

Other naming schemes and data sets, December 2026:

| Data | Result |
|---|---|
| 10 cleaned EDFs (`SAMPLE013SESSION03_clean.edf`) with a group spreadsheet | 4 participants and 3 sessions found; every condition correlates at 0.98 or higher with the earlier analysis of the same recordings (Fz, Cz, Pz, P3, P4) |
| 362 saved averages, 123 participants, 4 groups, 3 sessions | 120 matched to the sheet; 708 P300 window means equal the earlier table within its rounding |
| ERP CORE, 40 cleaned recordings from 7 tasks | Trial counts and difference waves identical to the full workbench |

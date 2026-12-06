import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';

import 'filtered_file_picker.dart';
import 'marker_import.dart';
import 'models.dart';
import 'theme.dart';

typedef ApplyImportedMarkersFn = void Function(
  List<EegMarker> combinedMarkers,
  Map<String, dynamic> provenanceMeta,
);

Future<MarkerTableData> _readMarkerFileSync(String path) =>
    MarkerImportService.readMarkerFile(path);

Future<MarkerTableData> _readMarkerFileInWorker(String path) =>
    compute(_readMarkerFileSync, path);

ClockAlignmentResult _runAngelAlignmentSync(
  ({
    List<EegMarker> recordingMarkers,
    double recordingDurationS,
    MarkerTableData markersTable,
    MarkerTableData? trialsTable,
    String hwOnLabel,
    String hwOffLabel,
    double markerDelayS,
  }) a,
) => MarkerImportService.runAngelPsychopyAlignment(
  recordingMarkers: a.recordingMarkers,
  recordingDurationS: a.recordingDurationS,
  markersTable: a.markersTable,
  trialsTable: a.trialsTable,
  hwOnLabel: a.hwOnLabel,
  hwOffLabel: a.hwOffLabel,
  markerDelayS: a.markerDelayS,
);

Future<ClockAlignmentResult> _runAngelAlignmentInWorker({
  required List<EegMarker> recordingMarkers,
  required double recordingDurationS,
  required MarkerTableData markersTable,
  required MarkerTableData? trialsTable,
  required String hwOnLabel,
  required String hwOffLabel,
  required double markerDelayS,
}) => compute(
  _runAngelAlignmentSync,
  (
    recordingMarkers: recordingMarkers,
    recordingDurationS: recordingDurationS,
    markersTable: markersTable,
    trialsTable: trialsTable,
    hwOnLabel: hwOnLabel,
    hwOffLabel: hwOffLabel,
    markerDelayS: markerDelayS,
  ),
);

ClockAlignmentResult _runGenericAlignmentSync(
  ({
    List<EegMarker> recordingMarkers,
    double recordingDurationS,
    double sampleRate,
    MarkerTableData table,
    String timestampColumn,
    MarkerTimeUnit timeUnit,
    String labelColumn,
    String hwTriggerLabel,
    Set<String> anchorLabels,
    List<double> burstOffsetsS,
    double markerDelayS,
    bool keepHardwareMarkers,
  }) a,
) => MarkerImportService.runGenericAlignment(
  recordingMarkers: a.recordingMarkers,
  recordingDurationS: a.recordingDurationS,
  sampleRate: a.sampleRate,
  table: a.table,
  timestampColumn: a.timestampColumn,
  timeUnit: a.timeUnit,
  labelColumn: a.labelColumn,
  hwTriggerLabel: a.hwTriggerLabel,
  anchorLabels: a.anchorLabels,
  burstOffsetsS: a.burstOffsetsS,
  markerDelayS: a.markerDelayS,
  keepHardwareMarkers: a.keepHardwareMarkers,
);

Future<ClockAlignmentResult> _runGenericAlignmentInWorker({
  required List<EegMarker> recordingMarkers,
  required double recordingDurationS,
  required double sampleRate,
  required MarkerTableData table,
  required String timestampColumn,
  required MarkerTimeUnit timeUnit,
  required String labelColumn,
  required String hwTriggerLabel,
  required Set<String> anchorLabels,
  required List<double> burstOffsetsS,
  required double markerDelayS,
  required bool keepHardwareMarkers,
}) => compute(
  _runGenericAlignmentSync,
  (
    recordingMarkers: recordingMarkers,
    recordingDurationS: recordingDurationS,
    sampleRate: sampleRate,
    table: table,
    timestampColumn: timestampColumn,
    timeUnit: timeUnit,
    labelColumn: labelColumn,
    hwTriggerLabel: hwTriggerLabel,
    anchorLabels: anchorLabels,
    burstOffsetsS: burstOffsetsS,
    markerDelayS: markerDelayS,
    keepHardwareMarkers: keepHardwareMarkers,
  ),
);

Future<void> showMarkerImportDialog({
  required BuildContext context,
  required EegRecording recording,
  required ApplyImportedMarkersFn onApplyToRecording,
}) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) => _MarkerImportDialog(
      recording: recording,
      onApplyToRecording: onApplyToRecording,
    ),
  );
}

class _MarkerImportDialog extends StatefulWidget {
  const _MarkerImportDialog({
    required this.recording,
    required this.onApplyToRecording,
  });

  final EegRecording recording;
  final ApplyImportedMarkersFn onApplyToRecording;

  @override
  State<_MarkerImportDialog> createState() => _MarkerImportDialogState();
}

class _MarkerImportDialogState extends State<_MarkerImportDialog> {
  MarkerImportMergeMode _mergeMode = MarkerImportMergeMode.merge;

  // Direct import state
  MarkerTableData? _directTable;
  String? _directOnsetCol;
  String? _directLabelCol;
  String? _directDurationCol;
  String? _directTypeCol;
  MarkerTimeUnit _directUnit = MarkerTimeUnit.seconds;
  final _directOffsetMsCtrl = TextEditingController(text: '0');
  List<EegMarker>? _directPreview;
  String? _directError;

  // Clock alignment state
  AlignmentPreset _preset = AlignmentPreset.psychopyAngel;
  MarkerTableData? _alignMarkersTable;
  MarkerTableData? _alignTrialsTable;
  String _hwOnLabel = 'MARK ON';
  final String _hwOffLabel = 'MARK OFF';
  final _markerDelayMsCtrl = TextEditingController(text: '60');
  bool _keepHwMarkers = true;

  // Generic / E-Prime alignment columns
  String? _genTsCol;
  String? _genLabelCol;
  MarkerTimeUnit _genUnit = MarkerTimeUnit.seconds;
  final Set<String> _genAnchorLabels = {};
  final _genOffsetsMsCtrl = TextEditingController(text: '0');

  ClockAlignmentResult? _alignResult;
  String? _alignError;
  bool _busy = false;
  String _busyMsg = '';

  @override
  void initState() {
    super.initState();
    final markerCounts = <String, int>{};
    for (final m in widget.recording.markers) {
      final k = m.label.trim();
      if (k.isNotEmpty) markerCounts[k] = (markerCounts[k] ?? 0) + 1;
    }
    if (!markerCounts.containsKey('MARK ON') && markerCounts.isNotEmpty) {
      final sorted = markerCounts.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      _hwOnLabel = sorted.first.key;
    }
  }

  @override
  void dispose() {
    _directOffsetMsCtrl.dispose();
    _markerDelayMsCtrl.dispose();
    _genOffsetsMsCtrl.dispose();
    super.dispose();
  }

  List<String> get _recordingTriggerLabels {
    final set = <String>{};
    for (final m in widget.recording.markers) {
      final k = m.label.trim();
      if (k.isNotEmpty) set.add(k);
    }
    return set.toList()..sort();
  }

  Future<void> _pickDirectFile() async {
    final pick = await pickFilteredFiles(
      context,
      type: FileType.custom,
      allowedExtensions: ['csv', 'tsv', 'evt', 'vmrk', 'txt', 'xlsx'],
      dialogTitle: 'Select Marker / Event File',
    );
    if (pick == null || pick.files.single.path == null || !mounted) return;
    final path = pick.files.single.path!;
    setState(() {
      _busy = true;
      _busyMsg = 'Loading marker table…';
    });
    try {
      final tbl = await _readMarkerFileInWorker(path);
      if (!mounted) return;
      final onsetGuess = tbl.guessColumn([
        'onset',
        'timestamp_s',
        'latency',
        'onset_samples',
        'time',
        'start',
      ]);
      final labelGuess = tbl.guessColumn([
        'trial_type',
        'label',
        'type',
        'description',
        'event',
        'condition',
        'marker',
      ]);
      final durGuess = tbl.guessColumn(['duration', 'duration_samples', 'dur']);
      final typeGuess = tbl.guessColumn(['source', 'category', 'type']);
      var unit = MarkerTimeUnit.seconds;
      if (tbl.detectedFormat == 'vmrk' ||
          (onsetGuess?.toLowerCase().contains('sample') ?? false)) {
        unit = MarkerTimeUnit.samples;
      } else if (tbl.detectedFormat == 'eprime' ||
          (onsetGuess?.toLowerCase().contains('ms') ?? false)) {
        unit = MarkerTimeUnit.milliseconds;
      }
      setState(() {
        _directTable = tbl;
        _directOnsetCol = onsetGuess ?? tbl.headers.firstOrNull;
        _directLabelCol = labelGuess ?? tbl.headers.lastOrNull;
        _directDurationCol = durGuess;
        _directTypeCol = typeGuess;
        _directUnit = unit;
        _directPreview = null;
        _directError = null;
        _busy = false;
        _busyMsg = '';
      });
      _previewDirect();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _busyMsg = '';
        _directError = '$e';
      });
    }
  }

  void _previewDirect() {
    final tbl = _directTable;
    if (tbl == null || _directOnsetCol == null || _directLabelCol == null) {
      return;
    }
    try {
      final offMs = double.tryParse(_directOffsetMsCtrl.text.trim()) ?? 0.0;
      final list = MarkerImportService.importDirectMarkers(
        table: tbl,
        onsetColumn: _directOnsetCol!,
        timeUnit: _directUnit,
        sampleRate: widget.recording.sampleRate,
        labelColumn: _directLabelCol!,
        durationColumn: _directDurationCol,
        typeColumn: _directTypeCol,
        constantOffsetMs: offMs,
        maxDurationSeconds: widget.recording.durationSeconds,
      );
      setState(() {
        _directPreview = list;
        _directError = null;
      });
    } catch (e) {
      setState(() {
        _directPreview = null;
        _directError = '$e';
      });
    }
  }

  Future<void> _pickAlignMarkersFile() async {
    final pick = await pickFilteredFiles(
      context,
      type: FileType.custom,
      allowedExtensions: ['csv', 'tsv', 'txt', 'xlsx'],
      dialogTitle: 'Select PsychoPy / E-Prime / Custom Event Log',
    );
    if (pick == null || pick.files.single.path == null || !mounted) return;
    final path = pick.files.single.path!;
    setState(() {
      _busy = true;
      _busyMsg = 'Loading PsychoPy / E-Prime event log…';
    });
    try {
      var tbl = await _readMarkerFileInWorker(path);
      if (!mounted) return;
      MarkerTableData? autoTrialsTable = _alignTrialsTable;

      // Auto-pair ANGEL PsychoPy *_markers.csv <-> *.csv trials table
      if (RegExp(r'_markers\.csv$', caseSensitive: false).hasMatch(path)) {
        final trialsPath = path.replaceFirst(
          RegExp(r'_markers\.csv$', caseSensitive: false),
          '.csv',
        );
        if (File(trialsPath).existsSync()) {
          final candTrials = await _readMarkerFileInWorker(trialsPath);
          if (candTrials.detectedFormat == 'psychopy_trials') {
            autoTrialsTable = candTrials;
          }
        }
      } else if (tbl.detectedFormat == 'psychopy_trials') {
        final markersPath = path.replaceFirst(
          RegExp(r'\.csv$', caseSensitive: false),
          '_markers.csv',
        );
        if (File(markersPath).existsSync()) {
          autoTrialsTable = tbl;
          tbl = await _readMarkerFileInWorker(markersPath);
        }
      }
      if (!mounted) return;

      final tsGuess = tbl.guessColumn([
        'timestamp_s',
        'onset',
        'onsettime',
        'time',
        'start',
      ]);
      final lblGuess = tbl.guessColumn([
        'label',
        'trial_type',
        'condition',
        'event',
        'procedure',
      ]);
      final unit = tbl.detectedFormat == 'eprime'
          ? MarkerTimeUnit.milliseconds
          : MarkerTimeUnit.seconds;
      var preset = _preset;
      if (tbl.detectedFormat == 'eprime') {
        preset = AlignmentPreset.eprime;
      } else if (tbl.headers.contains('timestamp_s') &&
          tbl.headers.contains('label')) {
        preset = AlignmentPreset.psychopyAngel;
      }
      setState(() {
        _preset = preset;
        _alignMarkersTable = tbl;
        _alignTrialsTable = autoTrialsTable;
        _genTsCol = tsGuess ?? tbl.headers.firstOrNull;
        _genLabelCol = lblGuess ?? tbl.headers.lastOrNull;
        _genUnit = unit;
        _genAnchorLabels.clear();
        if (_genLabelCol != null) {
          final colIdx = tbl.headers.indexOf(_genLabelCol!);
          if (colIdx >= 0) {
            for (final r in tbl.rows) {
              if (colIdx < r.length && r[colIdx].trim() == 'paired_standard') {
                _genAnchorLabels.add('paired_standard');
              }
            }
          }
        }
        _alignResult = null;
        _alignError = null;
        _busy = false;
        _busyMsg = '';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _busyMsg = '';
        _alignError = '$e';
      });
    }
  }

  Future<void> _pickAlignTrialsFile() async {
    final pick = await pickFilteredFiles(
      context,
      type: FileType.custom,
      allowedExtensions: ['csv', 'tsv', 'xlsx'],
      dialogTitle: 'Select PsychoPy Trials CSV (Optional)',
    );
    if (pick == null || pick.files.single.path == null || !mounted) return;
    final trialsPath = pick.files.single.path!;
    setState(() {
      _busy = true;
      _busyMsg = 'Loading trials CSV…';
    });
    try {
      final tbl = await _readMarkerFileInWorker(trialsPath);
      if (!mounted) return;
      setState(() {
        _alignTrialsTable = tbl;
        _alignResult = null;
        _alignError = null;
        _busy = false;
        _busyMsg = '';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _busyMsg = '';
        _alignError = '$e';
      });
    }
  }

  Future<void> _runClockAlignment() async {
    final tbl = _alignMarkersTable;
    if (tbl == null) return;
    setState(() {
      _busy = true;
      _busyMsg = 'Aligning hardware triggers and event clocks…';
      _alignError = null;
    });
    try {
      final delayS =
          (double.tryParse(_markerDelayMsCtrl.text.trim()) ?? 0.0) / 1000.0;
      final recMarkers = widget.recording.markers;
      final recDur = widget.recording.durationSeconds;
      final sampleRate = widget.recording.sampleRate;
      final preset = _preset;
      final trialsTbl = _alignTrialsTable;
      final hwOn = _hwOnLabel;
      final hwOff = _hwOffLabel;
      final genTs = _genTsCol;
      final genLbl = _genLabelCol;
      final genUnit = _genUnit;
      final anchorSet = Set<String>.from(_genAnchorLabels);
      final offsetsText = _genOffsetsMsCtrl.text;
      final keepHw = _keepHwMarkers;

      late final ClockAlignmentResult res;
      if (preset == AlignmentPreset.psychopyAngel) {
        res = await _runAngelAlignmentInWorker(
          recordingMarkers: recMarkers,
          recordingDurationS: recDur,
          markersTable: tbl,
          trialsTable: trialsTbl,
          hwOnLabel: hwOn,
          hwOffLabel: hwOff,
          markerDelayS: delayS,
        );
      } else {
        if (genTs == null || genLbl == null) {
          throw ArgumentError('Select timestamp and label columns.');
        }
        final offsets = offsetsText
            .split(',')
            .map((s) => double.tryParse(s.trim()))
            .whereType<double>()
            .map((ms) => ms / 1000.0)
            .toList();
        res = await _runGenericAlignmentInWorker(
          recordingMarkers: recMarkers,
          recordingDurationS: recDur,
          sampleRate: sampleRate,
          table: tbl,
          timestampColumn: genTs,
          timeUnit: genUnit,
          labelColumn: genLbl,
          hwTriggerLabel: hwOn,
          anchorLabels: anchorSet,
          burstOffsetsS: offsets.isEmpty ? const [0.0] : offsets,
          markerDelayS: delayS,
          keepHardwareMarkers: keepHw,
        );
      }
      if (!mounted) return;
      setState(() {
        _alignResult = res;
        _alignError = null;
        _busy = false;
        _busyMsg = '';
        if (_preset == AlignmentPreset.psychopyAngel || _keepHwMarkers) {
          _mergeMode = MarkerImportMergeMode.replace;
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _alignResult = null;
        _alignError = '$e';
        _busy = false;
        _busyMsg = '';
      });
    }
  }

  Future<void> _exportAligned({required bool tsv}) async {
    final res = _alignResult;
    if (res == null) return;
    final ext = tsv ? 'tsv' : 'csv';
    final path = await FilePicker.saveFile(
      dialogTitle: 'Export Aligned Events ($ext)',
      fileName: 'aligned_events.$ext',
      type: FileType.custom,
      allowedExtensions: [ext],
    );
    if (path == null || path.trim().isEmpty) return;
    await MarkerImportService.exportAlignedEventsTable(
      path,
      res.alignedEvents,
      tsv: tsv,
    );
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Exported ${res.alignedEvents.length} events to $path')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final hwLabels = _recordingTriggerLabels;
    return AlertDialog(
      title: Row(
        children: [
          Icon(
            Icons.add_location_alt_outlined,
            size: 20,
            color: CcsTheme.resolve(const Color(0xFF0284C7)),
          ),
          const SizedBox(width: 8),
          const Expanded(
            child: Text('Import & Align EEG Markers (CSV / PsychoPy / E-Prime)'),
          ),
          SegmentedButton<MarkerImportMergeMode>(
            showSelectedIcon: false,
            style: SegmentedButton.styleFrom(
              visualDensity: VisualDensity.compact,
              textStyle: const TextStyle(fontSize: 11),
            ),
            segments: const [
              ButtonSegment(
                value: MarkerImportMergeMode.merge,
                label: Text('Merge'),
              ),
              ButtonSegment(
                value: MarkerImportMergeMode.replace,
                label: Text('Replace Existing'),
              ),
            ],
            selected: {_mergeMode},
            onSelectionChanged: (s) => setState(() => _mergeMode = s.first),
          ),
        ],
      ),
      content: SizedBox(
        width: 980,
        height: 620,
        child: DefaultTabController(
          length: 2,
          child: Column(
            children: [
              const TabBar(
                tabs: [
                  Tab(text: '1. Direct Marker Import (CSV/TSV/EVT/VMRK/XLSX)'),
                  Tab(text: '2. Hardware-Trigger Clock Alignment (PsychoPy / E-Prime)'),
                ],
              ),
              if (_busy) ...[
                const LinearProgressIndicator(minHeight: 3),
                if (_busyMsg.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(_busyMsg, style: const TextStyle(fontSize: 11)),
                  ),
              ],
              const SizedBox(height: 10),
              Expanded(
                child: TabBarView(
                  children: [
                    _buildDirectTab(),
                    _buildAlignTab(hwLabels),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        if (_alignResult != null) ...[
          OutlinedButton.icon(
            onPressed: () => _exportAligned(tsv: false),
            icon: const Icon(Icons.download, size: 15),
            label: const Text('Export CSV'),
          ),
          OutlinedButton.icon(
            onPressed: () => _exportAligned(tsv: true),
            icon: const Icon(Icons.download, size: 15),
            label: const Text('Export BIDS TSV'),
          ),
        ],
        FilledButton.icon(
          onPressed: (_directPreview == null && _alignResult == null)
              ? null
              : () {
                  final incoming = _alignResult != null
                      ? _alignResult!.toMarkers()
                      : _directPreview!;
                  final combined = MarkerImportService.combineMarkers(
                    widget.recording.markers,
                    incoming,
                    _mergeMode,
                  );
                  widget.onApplyToRecording(combined, {
                    'marker_import_mode': _alignResult != null
                        ? 'clock_alignment'
                        : 'direct',
                    'imported_count': incoming.length,
                    if (_alignResult != null) ...{
                      'slope_a': _alignResult!.slopeA,
                      'intercept_b_s': _alignResult!.interceptBS,
                      'clock_drift_ppm': _alignResult!.clockDriftPpm,
                      'hw_explained': _alignResult!.hwTriggersExplained,
                      'hw_total': _alignResult!.totalHwTriggers,
                    },
                  });
                  Navigator.pop(context);
                },
          icon: const Icon(Icons.check, size: 16),
          label: Text(
            _alignResult != null
                ? 'Apply ${_alignResult!.alignedEvents.length} Aligned Markers'
                : _directPreview != null
                ? 'Apply ${_directPreview!.length} Markers'
                : 'Apply Markers',
          ),
        ),
      ],
    );
  }

  Widget _buildDirectTab() {
    final tbl = _directTable;
    return ListView(
      children: [
        Row(
          children: [
            FilledButton.tonalIcon(
              onPressed: _pickDirectFile,
              icon: const Icon(Icons.upload_file, size: 16),
              label: const Text('Load Marker / Event File…'),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                tbl == null
                    ? 'Supports CSV, TSV, BIDS *_events.tsv, EEGLAB .evt, BrainVision .vmrk, and .xlsx'
                    : '${tbl.sourcePath.split(RegExp(r'[/\\]')).last} (${tbl.rows.length} rows, format: ${tbl.detectedFormat})',
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11.5),
              ),
            ),
          ],
        ),
        if (tbl != null) ...[
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 175,
                child: DropdownButtonFormField<String>(
                  initialValue: tbl.headers.contains(_directOnsetCol)
                      ? _directOnsetCol
                      : null,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Onset / Time Column',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    for (final h in tbl.headers)
                      DropdownMenuItem(value: h, child: Text(h)),
                  ],
                  onChanged: (v) {
                    setState(() => _directOnsetCol = v);
                    _previewDirect();
                  },
                ),
              ),
              SizedBox(
                width: 145,
                child: DropdownButtonFormField<MarkerTimeUnit>(
                  initialValue: _directUnit,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Time Unit',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(
                      value: MarkerTimeUnit.seconds,
                      child: Text('Seconds (s)'),
                    ),
                    DropdownMenuItem(
                      value: MarkerTimeUnit.milliseconds,
                      child: Text('Milliseconds (ms)'),
                    ),
                    DropdownMenuItem(
                      value: MarkerTimeUnit.samples,
                      child: Text('Samples'),
                    ),
                  ],
                  onChanged: (v) {
                    if (v != null) {
                      setState(() => _directUnit = v);
                      _previewDirect();
                    }
                  },
                ),
              ),
              SizedBox(
                width: 175,
                child: DropdownButtonFormField<String>(
                  initialValue: tbl.headers.contains(_directLabelCol)
                      ? _directLabelCol
                      : null,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Label / Trial Type Column',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    for (final h in tbl.headers)
                      DropdownMenuItem(value: h, child: Text(h)),
                  ],
                  onChanged: (v) {
                    setState(() => _directLabelCol = v);
                    _previewDirect();
                  },
                ),
              ),
              SizedBox(
                width: 120,
                child: TextField(
                  controller: _directOffsetMsCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Offset (ms)',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _previewDirect(),
                ),
              ),
              OutlinedButton(
                onPressed: _previewDirect,
                child: const Text('Refresh Preview'),
              ),
            ],
          ),
        ],
        if (_directError != null) ...[
          const SizedBox(height: 8),
          Text(
            _directError!,
            style: const TextStyle(color: Color(0xFFDC2626), fontSize: 11.5),
          ),
        ],
        if (_directPreview != null) ...[
          const SizedBox(height: 12),
          Text(
            'Preview (${_directPreview!.length} markers within ${widget.recording.durationSeconds.toStringAsFixed(1)} s recording):',
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          Container(
            height: 280,
            decoration: BoxDecoration(
              border: Border.all(color: const Color(0xFFCBD5E1)),
              borderRadius: BorderRadius.circular(6),
            ),
            child: ListView.builder(
              itemCount: math.min(100, _directPreview!.length),
              itemExtent: 26,
              itemBuilder: (_, i) {
                final m = _directPreview![i];
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 85,
                        child: Text(
                          '${m.startSeconds.toStringAsFixed(4)} s',
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 11,
                          ),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          m.description,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11),
                        ),
                      ),
                      Text(
                        m.type,
                        style: const TextStyle(
                          fontSize: 10.5,
                          color: Color(0xFF64748B),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildAlignTab(List<String> hwLabels) {
    final tbl = _alignMarkersTable;
    final res = _alignResult;
    final uniqueExtLabels = <String>[];
    if (tbl != null && _genLabelCol != null) {
      final idx = tbl.headers.indexOf(_genLabelCol!);
      if (idx >= 0) {
        final s = <String>{};
        for (final r in tbl.rows) {
          if (idx < r.length && r[idx].trim().isNotEmpty) {
            s.add(r[idx].trim());
          }
        }
        uniqueExtLabels.addAll(s.toList()..sort());
      }
    }

    return ListView(
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 240,
              child: DropdownButtonFormField<AlignmentPreset>(
                initialValue: _preset,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Alignment Preset',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                items: const [
                  DropdownMenuItem(
                    value: AlignmentPreset.psychopyAngel,
                    child: Text('PsychoPy (ANGEL 2-Burst Preset)'),
                  ),
                  DropdownMenuItem(
                    value: AlignmentPreset.eprime,
                    child: Text('E-Prime Event Log'),
                  ),
                  DropdownMenuItem(
                    value: AlignmentPreset.genericCustom,
                    child: Text('Generic / Custom PsychoPy CSV'),
                  ),
                ],
                onChanged: (v) {
                  if (v != null) {
                    setState(() {
                      _preset = v;
                      if (v == AlignmentPreset.eprime) {
                        _genUnit = MarkerTimeUnit.milliseconds;
                        _markerDelayMsCtrl.text = '0';
                      } else if (v == AlignmentPreset.psychopyAngel) {
                        _markerDelayMsCtrl.text = '60';
                      }
                    });
                  }
                },
              ),
            ),
            FilledButton.tonalIcon(
              onPressed: _pickAlignMarkersFile,
              icon: const Icon(Icons.upload_file, size: 16),
              label: Text(
                tbl == null
                    ? 'Load Markers Log…'
                    : 'Markers: ${tbl.sourcePath.split(RegExp(r'[/\\]')).last}',
                style: const TextStyle(fontSize: 11.5),
              ),
            ),
            if (_preset == AlignmentPreset.psychopyAngel)
              OutlinedButton.icon(
                onPressed: _pickAlignTrialsFile,
                icon: const Icon(Icons.table_rows_outlined, size: 16),
                label: Text(
                  _alignTrialsTable == null
                      ? '+ Trials CSV (Optional)'
                      : 'Trials: ${_alignTrialsTable!.sourcePath.split(RegExp(r'[/\\]')).last}',
                  style: const TextStyle(fontSize: 11.5),
                ),
              ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 170,
              child: hwLabels.isNotEmpty
                  ? DropdownButtonFormField<String>(
                      initialValue: hwLabels.contains(_hwOnLabel)
                          ? _hwOnLabel
                          : hwLabels.first,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'EEG Hardware Trigger',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      items: [
                        for (final l in hwLabels)
                          DropdownMenuItem(value: l, child: Text(l)),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => _hwOnLabel = v);
                      },
                    )
                  : TextFormField(
                      initialValue: _hwOnLabel,
                      decoration: const InputDecoration(
                        labelText: 'EEG Hardware Trigger',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (v) => _hwOnLabel = v.trim(),
                    ),
            ),
            SizedBox(
              width: 130,
              child: TextField(
                controller: _markerDelayMsCtrl,
                decoration: const InputDecoration(
                  labelText: 'HW Delay Corr (ms)',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            if (_preset != AlignmentPreset.psychopyAngel && tbl != null) ...[
              SizedBox(
                width: 160,
                child: DropdownButtonFormField<String>(
                  initialValue: tbl.headers.contains(_genTsCol) ? _genTsCol : null,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Timestamp Col',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    for (final h in tbl.headers)
                      DropdownMenuItem(value: h, child: Text(h)),
                  ],
                  onChanged: (v) => setState(() => _genTsCol = v),
                ),
              ),
              SizedBox(
                width: 120,
                child: DropdownButtonFormField<MarkerTimeUnit>(
                  initialValue: _genUnit,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Unit',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(
                      value: MarkerTimeUnit.seconds,
                      child: Text('Seconds'),
                    ),
                    DropdownMenuItem(
                      value: MarkerTimeUnit.milliseconds,
                      child: Text('ms'),
                    ),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _genUnit = v);
                  },
                ),
              ),
              SizedBox(
                width: 150,
                child: DropdownButtonFormField<String>(
                  initialValue: tbl.headers.contains(_genLabelCol)
                      ? _genLabelCol
                      : null,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Label Col',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    for (final h in tbl.headers)
                      DropdownMenuItem(value: h, child: Text(h)),
                  ],
                  onChanged: (v) => setState(() => _genLabelCol = v),
                ),
              ),
              SizedBox(
                width: 145,
                child: TextField(
                  controller: _genOffsetsMsCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Burst offsets ms',
                    hintText: 'e.g. 2, 518',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
            ],
            FilterChip(
              label: const Text('Keep hw/ triggers', style: TextStyle(fontSize: 11)),
              selected: _keepHwMarkers,
              onSelected: (v) => setState(() => _keepHwMarkers = v),
            ),
            FilledButton.icon(
              onPressed: tbl == null ? null : _runClockAlignment,
              icon: const Icon(Icons.sync, size: 16),
              label: const Text('Run Alignment & QC'),
            ),
          ],
        ),
        if (_preset != AlignmentPreset.psychopyAngel &&
            uniqueExtLabels.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text(
                'Anchor event labels (leave empty = all):',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
              ),
              for (final lbl in uniqueExtLabels.take(20))
                FilterChip(
                  visualDensity: VisualDensity.compact,
                  label: Text(lbl, style: const TextStyle(fontSize: 10.5)),
                  selected: _genAnchorLabels.contains(lbl),
                  onSelected: (sel) => setState(() {
                    if (sel) {
                      _genAnchorLabels.add(lbl);
                    } else {
                      _genAnchorLabels.remove(lbl);
                    }
                  }),
                ),
            ],
          ),
        ],
        if (_alignError != null) ...[
          const SizedBox(height: 8),
          Text(
            _alignError!,
            style: const TextStyle(color: Color(0xFFDC2626), fontSize: 11.5),
          ),
        ],
        if (res != null) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: CcsTheme.resolve(const Color(0xFFF0F9FF), background: true),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFF7DD3FC)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Affine fit: t_edf = ${res.slopeA.toStringAsFixed(9)} × t_ext + (${res.interceptBS.toStringAsFixed(4)} s) − ${(res.markerDelayS * 1000).toStringAsFixed(1)} ms  |  '
                  'Drift: ${res.clockDriftPpm >= 0 ? "+" : ""}${res.clockDriftPpm.toStringAsFixed(2)} ppm',
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Explained HW triggers: ${res.hwTriggersExplained}/${res.totalHwTriggers}  |  '
                  'Pass1 anchor: ${res.pass1AnchorMatched}  |  Pass2 inliers: ${res.pass2AnchorInliers}/${res.pass2AnchorMatched}  |  '
                  'Residual median: ${res.residualMedianMs.toStringAsFixed(2)} ms (SD ${res.residualStdMs.toStringAsFixed(2)} ms, max |err| ${res.residualMaxAbsMs.toStringAsFixed(1)} ms)  |  '
                  'Total output events: ${res.alignedEvents.length}',
                  style: const TextStyle(fontSize: 11),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 230,
            child: ScientificPlotSurface(
              child: CustomPaint(
                painter: _AlignmentQcPainter(result: res),
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _AlignmentQcPainter extends CustomPainter {
  const _AlignmentQcPainter({required this.result});
  final ClockAlignmentResult result;

  @override
  void paint(Canvas canvas, Size size) {
    final matched = result.qcRows.where((r) => r.matched).toList();
    if (matched.isEmpty) return;

    const padL = 46.0;
    const padR = 14.0;
    const padT = 18.0;
    const padB = 24.0;
    final w = math.max(1.0, size.width - padL - padR);
    final h = math.max(1.0, size.height - padT - padB);

    var tMin = matched.first.predEdfS;
    var tMax = matched.first.predEdfS;
    for (final r in matched) {
      if (r.predEdfS < tMin) tMin = r.predEdfS;
      if (r.predEdfS > tMax) tMax = r.predEdfS;
    }
    final tSpan = math.max(1.0, tMax - tMin);
    const yLim = 130.0;

    double xOf(double t) => padL + ((t - tMin) / tSpan) * w;
    double yOf(double ms) =>
        padT + h * (0.5 - (ms.clamp(-yLim, yLim) / (2.0 * yLim)));

    canvas.drawRect(
      Rect.fromLTWH(padL, padT, w, h),
      Paint()
        ..color = const Color(0xFFCBD5E1)
        ..style = PaintingStyle.stroke,
    );
    canvas.drawLine(
      Offset(padL, yOf(0)),
      Offset(padL + w, yOf(0)),
      Paint()
        ..color = const Color(0xFF64748B)
        ..strokeWidth = 1.0,
    );

    const kindColors = [
      Color(0xFF0284C7),
      Color(0xFF38BDF8),
      Color(0xFFDC2626),
      Color(0xFFF97316),
      Color(0xFF16A34A),
      Color(0xFF7C3AED),
    ];
    final kinds = result.byBurstKind.keys.toList()..sort();
    for (final r in matched) {
      final ki = math.max(0, kinds.indexOf(r.burstKind));
      final col = kindColors[ki % kindColors.length];
      canvas.drawCircle(
        Offset(xOf(r.predEdfS), yOf(r.residualMs ?? 0)),
        2.6,
        Paint()..color = col.withValues(alpha: 0.78),
      );
    }

    final titleTp = TextPainter(
      text: const TextSpan(
        text: 'Clock Alignment Residuals Across Recording (ms)',
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.bold,
          color: Color(0xFF0F172A),
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    titleTp.paint(canvas, Offset(padL, 2));

    for (final yVal in [100.0, 0.0, -100.0]) {
      final tp = TextPainter(
        text: TextSpan(
          text: '${yVal.round()}',
          style: const TextStyle(fontSize: 9, color: Color(0xFF64748B)),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(6, yOf(yVal) - tp.height / 2));
    }
    for (final tVal in [tMin, (tMin + tMax) / 2, tMax]) {
      final tp = TextPainter(
        text: TextSpan(
          text: '${tVal.round()} s',
          style: const TextStyle(fontSize: 9, color: Color(0xFF64748B)),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(xOf(tVal) - tp.width / 2, padT + h + 4));
    }
  }

  @override
  bool shouldRepaint(covariant _AlignmentQcPainter oldDelegate) => true;
}

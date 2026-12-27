import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'filtered_file_picker.dart';
import 'ml_shap_charts.dart';
import 'ml_shap_engine.dart';
import 'models.dart';
import 'recording_subject.dart';
import 'theme.dart';
import 'topostats/topostats_engine.dart' show splitFeatureCsvLine;

Future<void> showMlShapWorkbench(
  BuildContext context, {
  List<String> initialCsvPaths = const [],
  List<EegMarker> initialMarkers = const [],
}) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) => Dialog.fullscreen(
      child: MlShapWorkbench(
        initialCsvPaths: initialCsvPaths,
        initialMarkers: initialMarkers,
      ),
    ),
  );
}

class MlMarkerItem {
  const MlMarkerItem({
    required this.description,
    required this.type,
    required this.startSeconds,
  });

  final String description;
  final String type;
  final double startSeconds;

  Map<String, dynamic> toJson() => {
    'description': description,
    'type': type,
    'start_seconds': startSeconds,
  };
}

class MlSegmentSpec {
  MlSegmentSpec({
    required this.state,
    required this.mode,
    this.csvPath = '',
    this.sessionIndex = 0,
    this.sessionName = '',
    this.startS = 0,
    this.endS = 60,
    this.markerDesc = '',
    this.offsetStartS = -120,
    this.offsetEndS = 0,
    this.occurrence = 0,
  });

  String state;
  String mode; // 'manual' | 'relative_to_marker'
  String csvPath;
  int sessionIndex;
  String sessionName;
  double startS;
  double endS;
  String markerDesc;
  double offsetStartS;
  double offsetEndS;
  int occurrence;

  (double start, double end)? resolveWindow(List<MlMarkerItem> markers) {
    if (mode == 'manual') {
      return (math.min(startS, endS), math.max(startS, endS));
    }
    final hits = markers
        .where((m) => m.description.trim() == markerDesc.trim())
        .toList();
    if (hits.isEmpty) return null;
    final t = hits[occurrence.clamp(0, hits.length - 1)].startSeconds;
    final a = t + offsetStartS;
    final b = t + offsetEndS;
    return (math.min(a, b), math.max(a, b));
  }

  Map<String, dynamic> toJson() => {
    'state': state,
    'mode': mode,
    if (mode == 'manual') ...{
      'start_s': startS,
      'end_s': endS,
    } else ...{
      'marker_desc': markerDesc,
      'offset_start_s': offsetStartS,
      'offset_end_s': offsetEndS,
      'occurrence': occurrence,
    },
  };

  factory MlSegmentSpec.fromJson(Map<String, dynamic> m, {String csvPath = ''}) => MlSegmentSpec(
    state: '${m['state'] ?? 'State'}',
    mode: '${m['mode'] ?? 'manual'}',
    csvPath: csvPath,
    startS: (m['start_s'] as num?)?.toDouble() ?? 0,
    endS: (m['end_s'] as num?)?.toDouble() ?? 60,
    markerDesc: '${m['marker_desc'] ?? ''}',
    offsetStartS: (m['offset_start_s'] as num?)?.toDouble() ?? -120,
    offsetEndS: (m['offset_end_s'] as num?)?.toDouble() ?? 0,
    occurrence: (m['occurrence'] as num?)?.toInt() ?? 0,
  );
}

class MlSubjectRecordingInput {
  const MlSubjectRecordingInput({
    required this.subId,
    required this.csvPath,
    required this.markers,
    required this.segments,
  });

  final String subId;
  final String csvPath;
  final List<MlMarkerItem> markers;
  final List<MlSegmentSpec> segments;
}

class MlShapJobRunner {
  static const List<Color> segmentPalette = [
    Color(0xFF0284C7),
    Color(0xFF16A34A),
    Color(0xFFD97706),
    Color(0xFF9333EA),
    Color(0xFFDC2626),
    Color(0xFF0D9488),
  ];

  static Future<MlShapResult> runNativeJob({
    required String analysisMode,
    required String outputDir,
    required String spatialMode,
    required int nBlocks,
    required int nPerms,
    required List<MlSubjectRecordingInput> inputs,
    void Function(double progress, String message)? onProgress,
    void Function(String logLine)? onLog,
    void Function(void Function() cancel)? onCancelReady,
  }) async {
    final bySub = <String, List<MlSubjectRecordingInput>>{};
    for (final inp in inputs) {
      if (inp.segments.isEmpty) continue;
      bySub.putIfAbsent(inp.subId, () => []).add(inp);
    }
    if (bySub.isEmpty) {
      throw StateError('No segments defined for ML & SHAP analysis.');
    }

    final cfgJson = {
      'analysis_mode': analysisMode,
      'output_dir': outputDir,
      'spatial_mode': spatialMode,
      'n_blocks': nBlocks,
      'n_perms': nPerms,
      'subjects': [
        for (final e in bySub.entries)
          {
            'sub_id': e.key,
            'recordings': [
              for (final r in e.value)
                {
                  'csv_path': r.csvPath,
                  'markers': [for (final m in r.markers) m.toJson()],
                  'segments': [for (final s in r.segments) s.toJson()],
                },
            ],
          },
      ],
    };

    try {
      Directory(outputDir).createSync(recursive: true);
      File('$outputDir${Platform.pathSeparator}segments_config.json').writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert({
          'analysis_mode': analysisMode,
          'spatial_mode': spatialMode,
          'n_blocks': nBlocks,
          'n_perms': nPerms,
          'recordings': [
            for (final inp in inputs)
              if (inp.segments.isNotEmpty)
                {
                  'sub_id': inp.subId,
                  'csv_path': inp.csvPath,
                  'segments': [for (final s in inp.segments) s.toJson()],
                },
          ],
        }),
      );
    } catch (_) {}

    return runNativeMlShapPipeline(
      cfgJson,
      onProgress: onProgress,
      onLog: onLog,
      onCancelReady: onCancelReady,
    );
  }
}

class _LoadedFeatureRecording {
  _LoadedFeatureRecording({
    required this.csvPath,
    required this.subId,
    required this.features,
    required this.channels,
    required this.epochStartsS,
    required this.epochEndsS,
    required this.previewFeature,
    required this.previewSeriesByRegion,
    required this.markers,
    this.availableWindows = const [],
  });

  final String csvPath;
  String subId;
  final List<String> features;
  final List<String> channels;
  final Float64List epochStartsS;
  final Float64List epochEndsS;
  String? previewFeature;
  Map<String, Float64List> previewSeriesByRegion;
  final List<MlMarkerItem> markers;
  final List<double> availableWindows;
  final List<MlSegmentSpec> segments = [];

  double get minTimeS => epochStartsS.isEmpty ? 0.0 : epochStartsS.first;
  double get maxTimeS => epochEndsS.isEmpty ? 60.0 : epochEndsS.last;
  String get fileName => csvPath.split(RegExp(r'[/\\]')).last;

  int countEpochsInWindow(double startS, double endS) {
    var cnt = 0;
    for (var i = 0; i < epochStartsS.length; i++) {
      if (epochStartsS[i] >= startS - 1e-6 && epochEndsS[i] <= endS + 1e-6) {
        cnt++;
      }
    }
    return cnt;
  }
}

const _kMetaCols = {
  'Chan',
  'Epoch',
  'epoch_label',
  'filename',
  'subjid',
  'sessn',
  'condn',
  'bin_idx',
  'bin_start_s',
  'bin_end_s',
  'mode',
  'epoch_start_s',
  'epoch_end_s',
  'dfa_window_s',
  'dfa_context_start_s',
  'dfa_context_end_s',
  'dfa_fei_window_s',
  'dfa_fei_context_start_s',
  'dfa_fei_context_end_s',
  'Analysis_Window_s',
  'connectivity_settings',
  'event_markers',
};

String _inferRegionStatic(String ch) {
  final u = ch.trim().toUpperCase();
  if (u.startsWith('FP') ||
      u.startsWith('AF') ||
      u.startsWith('FT') ||
      u.startsWith('F')) {
    if (!u.startsWith('FC')) return 'Frontal';
  }
  if (u.startsWith('FC') || u.startsWith('C') || u.startsWith('T')) {
    if (!u.startsWith('CP') && !u.startsWith('TP')) return 'Central';
  }
  if (u.startsWith('CP') || u.startsWith('TP') || u.startsWith('P')) {
    if (!u.startsWith('PO')) return 'Parietal';
  }
  if (u.startsWith('PO') || u.startsWith('O') || u.startsWith('I')) {
    return 'Occipital';
  }
  return 'Other';
}

/// Parses ONLY headers, epochs, channels, markers, and a single selected feature
/// inside a background Isolate so multi-MB CSVs never freeze or OOM-crash.
Future<_LoadedFeatureRecording?> _parseFeatureCsvBackground(
  String path,
  String? requestedFeature,
  List<MlMarkerItem> fallbackMarkers,
) {
  return Isolate.run(() {
    final f = File(path);
    if (!f.existsSync()) return null;
    final lines = f.readAsLinesSync();
    if (lines.length < 2) return null;

    List<String> splitRow(String l) => splitFeatureCsvLine(l);

    final headers = splitRow(lines.first);
    final chanIdx = headers.indexOf('Chan');
    final epochIdx = headers.indexOf('Epoch');
    if (chanIdx < 0 || epochIdx < 0) return null;

    final startIdx = headers.indexOf('epoch_start_s');
    final endIdx = headers.indexOf('epoch_end_s');
    final subjIdx = headers.indexOf('subjid');
    final evIdx = headers.indexOf('event_markers');
    final winIdx = headers.indexWhere((h) => h.toLowerCase() == 'analysis_window_s');

    final features = <String>[
      for (var i = 0; i < headers.length; i++)
        if (!_kMetaCols.contains(headers[i]) && headers[i].isNotEmpty) headers[i],
    ]..sort();
    if (features.isEmpty) return null;

    final discoveredWindows = <double>{};
    if (winIdx >= 0) {
      for (var li = 1; li < lines.length; li++) {
        final line = lines[li];
        if (line.isEmpty) continue;
        final row = splitRow(line);
        if (winIdx < row.length) {
          final w = double.tryParse(row[winIdx]);
          if (w != null && w.isFinite && w > 0) discoveredWindows.add(w);
        }
      }
    }
    final sortedWindows = discoveredWindows.toList()..sort();
    final previewWindow = sortedWindows.isEmpty
        ? null
        : (sortedWindows.where((w) => w >= 2.0).firstOrNull ?? sortedWindows.first);

    final activeFeat = (requestedFeature != null && features.contains(requestedFeature))
        ? requestedFeature
        : (features.contains('Alpha_PSD') ? 'Alpha_PSD' : features.first);
    final activeFeatCol = headers.indexOf(activeFeat);

    final epochMap = <int, ({double s, double e})>{};
    final chanSet = <String>{};
    final sumMap = <String, Map<int, double>>{};
    final cntMap = <String, Map<int, int>>{};
    final csvMarkers = <MlMarkerItem>[];
    final seenCsvMarkers = <String>{};
    String? detectedSubj;

    for (var li = 1; li < lines.length; li++) {
      final line = lines[li];
      if (line.isEmpty) continue;
      final row = splitRow(line);
      if (row.length <= chanIdx || row.length <= epochIdx) continue;
      if (previewWindow != null && winIdx >= 0 && winIdx < row.length) {
        final rw = double.tryParse(row[winIdx]);
        if (rw == null || (rw - previewWindow).abs() > 1e-3) continue;
      }
      final ep = int.tryParse(row[epochIdx]);
      if (ep == null) continue;
      final ch = row[chanIdx].trim();
      chanSet.add(ch);
      final reg = _inferRegionStatic(ch);

      if (detectedSubj == null &&
          subjIdx >= 0 &&
          subjIdx < row.length &&
          row[subjIdx].isNotEmpty &&
          row[subjIdx].toLowerCase() != 'na') {
        detectedSubj = row[subjIdx];
      }

      final t0 = (startIdx >= 0 && startIdx < row.length)
          ? (double.tryParse(row[startIdx]) ?? ep * 2.0)
          : ep * 2.0;
      final t1 = (endIdx >= 0 && endIdx < row.length)
          ? (double.tryParse(row[endIdx]) ?? (t0 + 2.0))
          : (t0 + 2.0);
      epochMap.putIfAbsent(ep, () => (s: t0, e: t1));

      if (evIdx >= 0 && evIdx < row.length) {
        final rawEv = row[evIdx].trim();
        if (rawEv.isNotEmpty &&
            rawEv.toLowerCase() != 'nan' &&
            rawEv.toLowerCase() != 'na') {
          if (rawEv.startsWith('[')) {
            try {
              final decoded = jsonDecode(rawEv);
              if (decoded is List) {
                for (final item in decoded) {
                  if (item is Map) {
                    final lbl = (item['label']?.toString().trim() ?? '').isNotEmpty
                        ? item['label'].toString().trim()
                        : (item['type']?.toString().trim() ?? '');
                    final typ = item['type']?.toString().trim() ?? 'Event';
                    final ts = (item['onset_s'] as num?)?.toDouble() ?? t0;
                    if (lbl.isNotEmpty) {
                      final k = '$lbl@${ts.toStringAsFixed(2)}';
                      if (seenCsvMarkers.add(k)) {
                        csvMarkers.add(
                          MlMarkerItem(description: lbl, type: typ, startSeconds: ts),
                        );
                      }
                    }
                  }
                }
              }
            } catch (_) {}
          } else {
            for (final tok in rawEv.split(';')) {
              final t = tok.trim();
              if (t.isEmpty) continue;
              var desc = t;
              var ts = t0;
              if (t.contains('@')) {
                final parts = t.split('@');
                desc = parts.first.trim();
                ts = double.tryParse(parts.last.replaceAll('s', '').trim()) ?? t0;
              }
              final k = '$desc@${ts.toStringAsFixed(2)}';
              if (seenCsvMarkers.add(k)) {
                csvMarkers.add(
                  MlMarkerItem(description: desc, type: 'Event', startSeconds: ts),
                );
              }
            }
          }
        }
      }

      if (activeFeatCol >= 0 && activeFeatCol < row.length) {
        final v = double.tryParse(row[activeFeatCol]);
        if (v != null && v.isFinite) {
          for (final key in ['All Mean', reg, ch]) {
            final sm = sumMap.putIfAbsent(key, () => {});
            final cm = cntMap.putIfAbsent(key, () => {});
            sm[ep] = (sm[ep] ?? 0.0) + v;
            cm[ep] = (cm[ep] ?? 0) + 1;
          }
        }
      }
    }

    final sortedEpochs = epochMap.keys.toList()
      ..sort((a, b) => epochMap[a]!.s.compareTo(epochMap[b]!.s));
    final nEp = sortedEpochs.length;
    final epochStarts = Float64List(nEp);
    final epochEnds = Float64List(nEp);
    for (var i = 0; i < nEp; i++) {
      final info = epochMap[sortedEpochs[i]]!;
      epochStarts[i] = info.s;
      epochEnds[i] = info.e;
    }

    final previewSeries = <String, Float64List>{};
    for (final key in sumMap.keys) {
      final arr = Float64List(nEp);
      final sm = sumMap[key]!;
      final cm = cntMap[key]!;
      for (var i = 0; i < nEp; i++) {
        final ep = sortedEpochs[i];
        final c = cm[ep] ?? 0;
        arr[i] = c > 0 ? (sm[ep]! / c) : double.nan;
      }
      previewSeries[key] = arr;
    }

    final markers = <MlMarkerItem>[];
    final stem = path.replaceFirst(RegExp(r'(\.features)?\.csv$'), '');
    final parentDir = File(path).parent;
    final stemName = stem.split(RegExp(r'[/\\]')).last;
    if (parentDir.existsSync()) {
      for (final ent in parentDir.listSync()) {
        if (ent is! File) continue;
        final n = ent.uri.pathSegments.last;
        if (n.startsWith(stemName) &&
            (n.endsWith('.ccsmeta') || n.endsWith('.ccseeg'))) {
          try {
            final parsed = jsonDecode(ent.readAsStringSync());
            if (parsed is Map && parsed['markers'] is List) {
              for (final m in parsed['markers'] as List) {
                if (m is Map) {
                  final t = (m['start_seconds'] as num?)?.toDouble();
                  final d = '${m['description'] ?? ''}'.trim();
                  if (t != null && d.isNotEmpty) {
                    markers.add(
                      MlMarkerItem(
                        description: d,
                        type: '${m['type'] ?? 'Event'}',
                        startSeconds: t,
                      ),
                    );
                  }
                }
              }
              break;
            }
          } catch (_) {}
        }
      }
    }
    if (markers.isEmpty) markers.addAll(csvMarkers);
    if (markers.isEmpty && fallbackMarkers.isNotEmpty) {
      markers.addAll(fallbackMarkers);
    }
    markers.sort((a, b) => a.startSeconds.compareTo(b.startSeconds));

    final subId = (detectedSubj != null && detectedSubj.isNotEmpty)
        ? detectedSubj
        : (recordingSubject(path) ?? stemName);

    return _LoadedFeatureRecording(
      csvPath: path,
      subId: subId.isEmpty ? stemName : subId,
      features: features,
      channels: chanSet.toList()..sort(),
      epochStartsS: epochStarts,
      epochEndsS: epochEnds,
      previewFeature: activeFeat,
      previewSeriesByRegion: previewSeries,
      markers: markers,
      availableWindows: sortedWindows,
    );
  });
}

class MlShapWorkbench extends StatefulWidget {
  const MlShapWorkbench({
    super.key,
    this.initialCsvPaths = const [],
    this.initialMarkers = const [],
  });

  final List<String> initialCsvPaths;
  final List<EegMarker> initialMarkers;

  @override
  State<MlShapWorkbench> createState() => _MlShapWorkbenchState();
}

class _MlShapWorkbenchState extends State<MlShapWorkbench>
    with SingleTickerProviderStateMixin {
  late final TabController _tabCtrl = TabController(length: 3, vsync: this);

  String _analysisMode = 'single_subject';
  final List<_LoadedFeatureRecording> _recordings = [];
  int _activeRecIdx = 0;
  bool _loadingCsv = false;

  String? _selectedFeature;
  String _selectedSpatial = 'All Mean';
  int _smoothEpochs = 3;
  String _markingMode = 'manual';
  final _stateCtrl = TextEditingController(text: 'State_1');
  final _manStartCtrl = TextEditingController(text: '0');
  final _manEndCtrl = TextEditingController(text: '120');
  String? _anchorMarkerDesc;
  final _offStartCtrl = TextEditingController(text: '-120');
  final _offEndCtrl = TextEditingController(text: '0');
  bool _applyRelativeToAll = true;
  double? _dragStartS;
  double? _dragEndS;

  String _spatialMode = '4_region';
  int _nBlocks = 5;
  int _nPerms = 200;
  final _outDirCtrl = TextEditingController();

  bool _running = false;
  double _progress = 0.0;
  String _statusMsg = '';
  final List<String> _logs = [];
  void Function()? _cancelJob;
  MlShapResult? _mlResult;

  @override
  void initState() {
    super.initState();
    if (widget.initialCsvPaths.isNotEmpty) {
      _outDirCtrl.text =
          '${File(widget.initialCsvPaths.first).parent.path}${Platform.pathSeparator}ML_SHAP_Analysis';
      _loadCsvPaths(widget.initialCsvPaths, useInitialMarkers: true);
    }
  }

  @override
  void dispose() {
    _cancelJob?.call();
    _tabCtrl.dispose();
    _stateCtrl.dispose();
    _manStartCtrl.dispose();
    _manEndCtrl.dispose();
    _offStartCtrl.dispose();
    _offEndCtrl.dispose();
    _outDirCtrl.dispose();
    super.dispose();
  }

  _LoadedFeatureRecording? get _activeRecording =>
      (_recordings.isNotEmpty &&
          _activeRecIdx >= 0 &&
          _activeRecIdx < _recordings.length)
      ? _recordings[_activeRecIdx]
      : null;

  Future<void> _pickFeatureCsvs() async {
    final pick = await pickFilteredFiles(
      context,
      allowMultiple: true,
      type: FileType.custom,
      allowedExtensions: ['csv'],
      dialogTitle: 'Select Feature CSV Files (.features.csv)',
    );
    if (pick == null) return;
    final paths = pick.files.map((f) => f.path).whereType<String>().toList();
    if (paths.isEmpty) return;
    if (_outDirCtrl.text.trim().isEmpty) {
      _outDirCtrl.text =
          '${File(paths.first).parent.path}${Platform.pathSeparator}ML_SHAP_Analysis';
    }
    await _loadCsvPaths(paths);
  }

  Future<void> _loadCsvPaths(
    List<String> paths, {
    bool useInitialMarkers = false,
  }) async {
    if (_loadingCsv) return;
    setState(() => _loadingCsv = true);
    try {
      final fallback = [
        for (final m in widget.initialMarkers)
          MlMarkerItem(
            description: m.label,
            type: m.type,
            startSeconds: m.startSeconds,
          ),
      ];
      final loaded = <_LoadedFeatureRecording>[];
      for (var pi = 0; pi < paths.length; pi++) {
        final path = paths[pi];
        if (_recordings.any((r) => r.csvPath == path)) continue;
        final rec = await _parseFeatureCsvBackground(
          path,
          _selectedFeature,
          (useInitialMarkers && pi == 0) ? fallback : const [],
        );
        if (rec != null) loaded.add(rec);
      }
      if (!mounted) return;
      setState(() {
        _recordings.addAll(loaded);
        final uniqueSubs = _recordings.map((r) => r.subId).toSet();
        if (uniqueSubs.length >= 2) _analysisMode = 'group';
        final active = _activeRecording;
        if (active != null) {
          _selectedFeature ??= active.previewFeature;
          _manStartCtrl.text = active.minTimeS.toStringAsFixed(1);
          _manEndCtrl.text = math
              .min(active.maxTimeS, active.minTimeS + 120.0)
              .toStringAsFixed(1);
          if (active.markers.isNotEmpty) {
            _anchorMarkerDesc ??= active.markers.first.description;
          }
        }
      });
    } catch (e) {
      if (mounted) setState(() => _statusMsg = 'Failed to load CSV: $e');
    } finally {
      if (mounted) setState(() => _loadingCsv = false);
    }
  }

  Future<void> _switchPreviewFeature(String feature) async {
    final rec = _activeRecording;
    setState(() => _selectedFeature = feature);
    if (rec == null || rec.previewFeature == feature) return;
    setState(() => _loadingCsv = true);
    try {
      final updated = await _parseFeatureCsvBackground(
        rec.csvPath,
        feature,
        rec.markers,
      );
      if (updated != null && mounted) {
        setState(() {
          rec.previewFeature = updated.previewFeature;
          rec.previewSeriesByRegion = updated.previewSeriesByRegion;
        });
      }
    } finally {
      if (mounted) setState(() => _loadingCsv = false);
    }
  }

  void _addSegmentFromControls() {
    final rec = _activeRecording;
    if (rec == null) return;
    final stateName = _stateCtrl.text.trim();
    if (stateName.isEmpty) return;

    if (_markingMode == 'manual') {
      final a = double.tryParse(_manStartCtrl.text.trim());
      final b = double.tryParse(_manEndCtrl.text.trim());
      if (a == null || b == null) return;
      setState(() {
        rec.segments.add(
          MlSegmentSpec(
            state: stateName,
            mode: 'manual',
            csvPath: rec.csvPath,
            startS: math.min(a, b),
            endS: math.max(a, b),
          ),
        );
      });
    } else {
      final mDesc = (_anchorMarkerDesc ?? '').trim();
      final o0 = double.tryParse(_offStartCtrl.text.trim());
      final o1 = double.tryParse(_offEndCtrl.text.trim());
      if (mDesc.isEmpty || o0 == null || o1 == null) return;
      setState(() {
        final targets = _applyRelativeToAll ? _recordings : [rec];
        for (final target in targets) {
          if (target.markers.any((m) => m.description.trim() == mDesc)) {
            target.segments.add(
              MlSegmentSpec(
                state: stateName,
                mode: 'relative_to_marker',
                csvPath: target.csvPath,
                markerDesc: mDesc,
                offsetStartS: o0,
                offsetEndS: o1,
              ),
            );
          }
        }
      });
    }
  }

  void _addPrePostMarkerPair() {
    final rec = _activeRecording;
    final mDesc = (_anchorMarkerDesc ?? '').trim();
    if (rec == null || mDesc.isEmpty) return;
    final base = _stateCtrl.text.trim().isEmpty ? 'State' : _stateCtrl.text.trim();
    setState(() {
      final targets = _applyRelativeToAll ? _recordings : [rec];
      for (final target in targets) {
        if (target.markers.any((m) => m.description.trim() == mDesc)) {
          target.segments.add(
            MlSegmentSpec(
              state: '${base}_Pre',
              mode: 'relative_to_marker',
              csvPath: target.csvPath,
              markerDesc: mDesc,
              offsetStartS: -120,
              offsetEndS: 0,
            ),
          );
          target.segments.add(
            MlSegmentSpec(
              state: '${base}_Post',
              mode: 'relative_to_marker',
              csvPath: target.csvPath,
              markerDesc: mDesc,
              offsetStartS: 0,
              offsetEndS: 120,
            ),
          );
        }
      }
    });
  }

  Future<void> _runPipeline() async {
    if (_recordings.isEmpty || _running) return;
    final validRecs = _recordings.where((r) => r.segments.isNotEmpty).toList();
    if (validRecs.isEmpty) {
      setState(() => _statusMsg = 'Define at least two state segments first.');
      return;
    }
    final outDir = _outDirCtrl.text.trim().isEmpty
        ? '${File(validRecs.first.csvPath).parent.path}${Platform.pathSeparator}ML_SHAP_Analysis'
        : _outDirCtrl.text.trim();

    setState(() {
      _running = true;
      _progress = 0.02;
      _statusMsg = 'Running Rust ML, TreeSHAP & Crossnobis engine…';
      _logs.clear();
    });

    try {
      final targetSub = _activeRecording?.subId ?? validRecs.first.subId;
      final inputs = [
        for (final r in validRecs)
          MlSubjectRecordingInput(
            subId: _analysisMode == 'single_subject' ? targetSub : r.subId,
            csvPath: r.csvPath,
            markers: r.markers,
            segments: r.segments,
          ),
      ];
      final res = await MlShapJobRunner.runNativeJob(
        analysisMode: _analysisMode,
        outputDir: outDir,
        spatialMode: _spatialMode,
        nBlocks: _nBlocks,
        nPerms: _nPerms,
        inputs: inputs,
        onCancelReady: (cancel) => _cancelJob = cancel,
        onProgress: (p, msg) {
          if (mounted) {
            setState(() {
              _progress = p;
              _statusMsg = msg;
            });
          }
        },
        onLog: (line) {
          if (mounted) setState(() => _logs.add(line));
        },
      );
      if (mounted) {
        setState(() {
          _running = false;
          _cancelJob = null;
          _progress = 1.0;
          _mlResult = res;
          _statusMsg = 'Analysis complete (${res.subjects.length} subject(s) in ${res.elapsedS.toStringAsFixed(1)}s).';
        });
        _tabCtrl.animateTo(2);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _running = false;
          _cancelJob = null;
          _statusMsg = 'Error: $e';
          _logs.add('ERROR: $e');
        });
      }
    }
  }

  Future<void> _loadSavedMlResults([String? pathOrDir]) async {
    try {
      var target = pathOrDir;
      if (target == null) {
        final pick = await pickFilteredFiles(
          context,
          allowMultiple: false,
          type: FileType.custom,
          allowedExtensions: ['json'],
          dialogTitle: 'Select saved ML & SHAP summary.json',
        );
        target = pick?.files.single.path;
      }
      if (target == null || target.trim().isEmpty) return;
      final bundle = await loadSavedMlShapResult(target);
      if (!mounted) return;
      setState(() {
        _mlResult = bundle.result;
        if (bundle.result.outputDir.isNotEmpty) {
          _outDirCtrl.text = bundle.result.outputDir;
        } else {
          _outDirCtrl.text = File(bundle.summaryPath).parent.path;
        }
        if (bundle.segmentsByPath.isNotEmpty) {
          final byBase = <String, List<Map<String, dynamic>>>{
            for (final e in bundle.segmentsByPath.entries)
              e.key.split(RegExp(r'[/\\]')).last: e.value,
          };
          for (final rec in _recordings) {
            final rawSegs = bundle.segmentsByPath[rec.csvPath] ?? byBase[rec.fileName];
            if (rawSegs != null) {
              rec.segments
                ..clear()
                ..addAll([for (final m in rawSegs) MlSegmentSpec.fromJson(m, csvPath: rec.csvPath)]);
            }
          }
        }
        _statusMsg = 'Loaded saved ML results (${bundle.result.subjects.length} subject(s)) from ${bundle.summaryPath}';
      });
      _tabCtrl.animateTo(2);
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusMsg = 'Failed to load saved results: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('ML & Out-of-Sample SHAP State Analysis'),
        actions: [
          TextButton.icon(
            onPressed: _running ? null : () => _loadSavedMlResults(),
            icon: const Icon(Icons.history, size: 16),
            label: const Text('Load Saved…', style: TextStyle(fontSize: 11.5)),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: SegmentedButton<String>(
              showSelectedIcon: false,
              style: SegmentedButton.styleFrom(
                visualDensity: VisualDensity.compact,
                textStyle: const TextStyle(fontSize: 11.5),
              ),
              segments: const [
                ButtonSegment(value: 'single_subject', label: Text('Single Subject')),
                ButtonSegment(value: 'group', label: Text('Group (Multi-Subject)')),
              ],
              selected: {_analysisMode},
              onSelectionChanged: (s) => setState(() => _analysisMode = s.first),
            ),
          ),
          IconButton(
            tooltip: 'Close',
            icon: const Icon(Icons.close),
            onPressed: () => Navigator.pop(context),
          ),
        ],
        bottom: TabBar(
          controller: _tabCtrl,
          tabs: const [
            Tab(text: '1. Data & Interactive Segments'),
            Tab(text: '2. ML, SHAP & Crossnobis Settings'),
            Tab(text: '3. Results & Figures'),
          ],
        ),
      ),
      body: Column(
        children: [
          if (_loadingCsv) const LinearProgressIndicator(minHeight: 2),
          Expanded(
            child: TabBarView(
              controller: _tabCtrl,
              children: [
                _buildDataAndSegmentsTab(),
                _buildSettingsTab(),
                _buildResultsTab(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDataAndSegmentsTab() {
    final rec = _activeRecording;
    final spatialOptions = rec == null
        ? const ['All Mean']
        : ['All Mean', 'Frontal', 'Central', 'Parietal', 'Occipital', ...rec.channels];
    final activeSpatial = spatialOptions.contains(_selectedSpatial)
        ? _selectedSpatial
        : 'All Mean';
    final rawSeries = rec?.previewSeriesByRegion[activeSpatial] ?? const <double>[];
    final smoothed = _smoothSeries(rawSeries, _smoothEpochs);
    final uniqueMarkerLabels = rec == null
        ? const <String>[]
        : (rec.markers.map((m) => m.description.trim()).where((s) => s.isNotEmpty).toSet().toList()
            ..sort());

    return Padding(
      padding: const EdgeInsets.all(14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 270,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                FilledButton.tonalIcon(
                  onPressed: _loadingCsv ? null : _pickFeatureCsvs,
                  icon: const Icon(Icons.add_circle_outline, size: 16),
                  label: const Text('Add Feature CSV(s)…'),
                ),
                const SizedBox(height: 8),
                Text(
                  'Recordings (${_recordings.length}):',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 4),
                Expanded(
                  child: ListView.builder(
                    itemCount: _recordings.length,
                    itemBuilder: (_, i) {
                      final r = _recordings[i];
                      final selected = i == _activeRecIdx;
                      return Card(
                        color: selected
                            ? CcsTheme.resolve(const Color(0xFFE0F2FE), background: true)
                            : null,
                        child: ListTile(
                          dense: true,
                          title: Text(
                            r.fileName,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
                          ),
                          subtitle: Text(
                            'Subj: ${r.subId} · ${r.epochStartsS.length} ep · ${r.segments.length} seg(s)',
                            style: const TextStyle(fontSize: 10),
                          ),
                          trailing: IconButton(
                            icon: const Icon(Icons.close, size: 15),
                            onPressed: () => setState(() {
                              _recordings.removeAt(i);
                              if (_activeRecIdx >= _recordings.length) {
                                _activeRecIdx = math.max(0, _recordings.length - 1);
                              }
                            }),
                          ),
                          onTap: () {
                            setState(() {
                              _activeRecIdx = i;
                              if (r.markers.isNotEmpty &&
                                  (_anchorMarkerDesc == null ||
                                      !r.markers.any((m) => m.description == _anchorMarkerDesc))) {
                                _anchorMarkerDesc = r.markers.first.description;
                              }
                            });
                            if (_selectedFeature != null &&
                                r.features.contains(_selectedFeature) &&
                                r.previewFeature != _selectedFeature) {
                              _switchPreviewFeature(_selectedFeature!);
                            }
                          },
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          const VerticalDivider(width: 20),
          Expanded(
            child: rec == null
                ? const Center(
                    child: Text('Add one or more .features.csv files to plot features and mark segments.'),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          SizedBox(
                            width: 210,
                            child: DropdownButtonFormField<String>(
                              initialValue: rec.features.contains(_selectedFeature)
                                  ? _selectedFeature
                                  : rec.features.firstOrNull,
                              isExpanded: true,
                              isDense: true,
                              decoration: const InputDecoration(
                                labelText: 'Feature to Plot',
                                border: OutlineInputBorder(),
                              ),
                              items: [
                                for (final f in rec.features)
                                  DropdownMenuItem(value: f, child: Text(f, style: const TextStyle(fontSize: 11.5))),
                              ],
                              onChanged: (v) {
                                if (v != null) _switchPreviewFeature(v);
                              },
                            ),
                          ),
                          SizedBox(
                            width: 145,
                            child: DropdownButtonFormField<String>(
                              initialValue: activeSpatial,
                              isExpanded: true,
                              isDense: true,
                              decoration: const InputDecoration(
                                labelText: 'Region / Channel',
                                border: OutlineInputBorder(),
                              ),
                              items: [
                                for (final s in spatialOptions)
                                  DropdownMenuItem(value: s, child: Text(s, style: const TextStyle(fontSize: 11.5))),
                              ],
                              onChanged: (v) {
                                if (v != null) setState(() => _selectedSpatial = v);
                              },
                            ),
                          ),
                          SizedBox(
                            width: 120,
                            child: DropdownButtonFormField<int>(
                              initialValue: _smoothEpochs,
                              isExpanded: true,
                              isDense: true,
                              decoration: const InputDecoration(
                                labelText: 'Smooth',
                                border: OutlineInputBorder(),
                              ),
                              items: const [
                                DropdownMenuItem(value: 1, child: Text('Off (1 ep)')),
                                DropdownMenuItem(value: 3, child: Text('3 epochs')),
                                DropdownMenuItem(value: 7, child: Text('7 epochs')),
                                DropdownMenuItem(value: 15, child: Text('15 epochs')),
                              ],
                              onChanged: (v) {
                                if (v != null) setState(() => _smoothEpochs = v);
                              },
                            ),
                          ),
                          SegmentedButton<String>(
                            showSelectedIcon: false,
                            style: SegmentedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              textStyle: const TextStyle(fontSize: 11),
                            ),
                            segments: const [
                              ButtonSegment(value: 'manual', label: Text('Manual Drag')),
                              ButtonSegment(value: 'relative_to_marker', label: Text('Relative to Marker')),
                            ],
                            selected: {_markingMode},
                            onSelectionChanged: (s) =>
                                setState(() => _markingMode = s.first),
                          ),
                          if (rec.availableWindows.length > 1)
                            Chip(
                              visualDensity: VisualDensity.compact,
                              label: Text(
                                '${rec.availableWindows.length} windows (${rec.availableWindows.map((w) => '${w == w.roundToDouble() ? w.round() : w}s').join(', ')}) → all used as ML features',
                                style: const TextStyle(fontSize: 10.5),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Expanded(
                        flex: 5,
                        child: Container(
                          decoration: BoxDecoration(
                            color: CcsTheme.resolve(Colors.white, background: true),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: const Color(0xFFCBD5E1)),
                          ),
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              const padL = 52.0;
                              const padR = 14.0;
                              final plotW = math.max(1.0, constraints.maxWidth - padL - padR);
                              final tMin = rec.minTimeS;
                              final tMax = math.max(tMin + 1.0, rec.maxTimeS);

                              double xToSec(double dx) {
                                final frac = ((dx - padL) / plotW).clamp(0.0, 1.0);
                                return tMin + frac * (tMax - tMin);
                              }

                              return GestureDetector(
                                onTapDown: (d) {
                                  if (_markingMode == 'relative_to_marker' &&
                                      rec.markers.isNotEmpty) {
                                    final clickS = xToSec(d.localPosition.dx);
                                    var best = rec.markers.first;
                                    var bestDist = (best.startSeconds - clickS).abs();
                                    for (final m in rec.markers) {
                                      final dist = (m.startSeconds - clickS).abs();
                                      if (dist < bestDist) {
                                        bestDist = dist;
                                        best = m;
                                      }
                                    }
                                    setState(() => _anchorMarkerDesc = best.description);
                                  }
                                },
                                onHorizontalDragStart: _markingMode == 'manual'
                                    ? (d) => setState(() {
                                        _dragStartS = xToSec(d.localPosition.dx);
                                        _dragEndS = _dragStartS;
                                      })
                                    : null,
                                onHorizontalDragUpdate: _markingMode == 'manual'
                                    ? (d) => setState(() {
                                        _dragEndS = xToSec(d.localPosition.dx);
                                        if (_dragStartS != null && _dragEndS != null) {
                                          _manStartCtrl.text =
                                              math.min(_dragStartS!, _dragEndS!).toStringAsFixed(1);
                                          _manEndCtrl.text =
                                              math.max(_dragStartS!, _dragEndS!).toStringAsFixed(1);
                                        }
                                      })
                                    : null,
                                onHorizontalDragEnd: _markingMode == 'manual'
                                    ? (_) => setState(() {
                                        _dragStartS = null;
                                        _dragEndS = null;
                                      })
                                    : null,
                                child: ScientificPlotSurface(
                                  child: CustomPaint(
                                    size: Size(constraints.maxWidth, constraints.maxHeight),
                                    painter: _FeatureSegmentPainter(
                                      epochStartsS: rec.epochStartsS,
                                      values: smoothed,
                                      minTimeS: tMin,
                                      maxTimeS: tMax,
                                      markers: rec.markers,
                                      segments: rec.segments,
                                      dragStartS: _dragStartS,
                                      dragEndS: _dragEndS,
                                      selectedMarkerDesc: _anchorMarkerDesc,
                                      featureLabel: '${_selectedFeature ?? ""} ($activeSpatial)',
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          SizedBox(
                            width: 130,
                            child: TextField(
                              controller: _stateCtrl,
                              decoration: const InputDecoration(
                                labelText: 'State Label',
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          if (_markingMode == 'manual') ...[
                            SizedBox(
                              width: 95,
                              child: TextField(
                                controller: _manStartCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'Start (s)',
                                  isDense: true,
                                  border: OutlineInputBorder(),
                                ),
                              ),
                            ),
                            SizedBox(
                              width: 95,
                              child: TextField(
                                controller: _manEndCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'End (s)',
                                  isDense: true,
                                  border: OutlineInputBorder(),
                                ),
                              ),
                            ),
                          ] else ...[
                            SizedBox(
                              width: 155,
                              child: uniqueMarkerLabels.isNotEmpty
                                  ? DropdownButtonFormField<String>(
                                      initialValue: uniqueMarkerLabels.contains(_anchorMarkerDesc)
                                          ? _anchorMarkerDesc
                                          : uniqueMarkerLabels.first,
                                      isExpanded: true,
                                      isDense: true,
                                      decoration: const InputDecoration(
                                        labelText: 'Anchor Marker',
                                        border: OutlineInputBorder(),
                                      ),
                                      items: [
                                        for (final m in uniqueMarkerLabels)
                                          DropdownMenuItem(value: m, child: Text(m, style: const TextStyle(fontSize: 11))),
                                      ],
                                      onChanged: (v) => setState(() => _anchorMarkerDesc = v),
                                    )
                                  : const Text('No markers found', style: TextStyle(fontSize: 11)),
                            ),
                            SizedBox(
                              width: 90,
                              child: TextField(
                                controller: _offStartCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'Offset 0 (s)',
                                  isDense: true,
                                  border: OutlineInputBorder(),
                                ),
                              ),
                            ),
                            SizedBox(
                              width: 90,
                              child: TextField(
                                controller: _offEndCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'Offset 1 (s)',
                                  isDense: true,
                                  border: OutlineInputBorder(),
                                ),
                              ),
                            ),
                            if (_recordings.length > 1)
                              FilterChip(
                                visualDensity: VisualDensity.compact,
                                label: const Text('Apply to all subjects', style: TextStyle(fontSize: 10.5)),
                                selected: _applyRelativeToAll,
                                onSelected: (v) => setState(() => _applyRelativeToAll = v),
                              ),
                            OutlinedButton(
                              onPressed: uniqueMarkerLabels.isEmpty ? null : _addPrePostMarkerPair,
                              child: const Text('+ [-120..0 & 0..120]', style: TextStyle(fontSize: 11)),
                            ),
                          ],
                          FilledButton.icon(
                            onPressed: _addSegmentFromControls,
                            icon: const Icon(Icons.add, size: 15),
                            label: const Text('Add Segment'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Expanded(
                        flex: 3,
                        child: Container(
                          decoration: BoxDecoration(
                            border: Border.all(color: const Color(0xFFCBD5E1)),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: ListView.builder(
                            itemCount: rec.segments.length,
                            itemExtent: 32,
                            itemBuilder: (_, idx) {
                              final seg = rec.segments[idx];
                              final win = seg.resolveWindow(rec.markers);
                              final nEp = win == null
                                  ? 0
                                  : rec.countEpochsInWindow(win.$1, win.$2);
                              final col = MlShapJobRunner.segmentPalette[idx % MlShapJobRunner.segmentPalette.length];
                              return Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 10),
                                child: Row(
                                  children: [
                                    Container(width: 10, height: 10, color: col),
                                    const SizedBox(width: 8),
                                    SizedBox(
                                      width: 130,
                                      child: Text(
                                        seg.state,
                                        style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    Expanded(
                                      child: Text(
                                        seg.mode == 'manual'
                                            ? 'Manual: ${seg.startS.toStringAsFixed(1)}–${seg.endS.toStringAsFixed(1)} s'
                                            : 'Marker "${seg.markerDesc}" [${seg.offsetStartS.toStringAsFixed(0)}..${seg.offsetEndS.toStringAsFixed(0)} s]'
                                                '${win != null ? " → ${win.$1.toStringAsFixed(1)}–${win.$2.toStringAsFixed(1)} s" : " (marker missing)"}',
                                        style: const TextStyle(fontSize: 11),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    Text(
                                      '$nEp ep',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: nEp >= 5
                                            ? const Color(0xFF16A34A)
                                            : const Color(0xFFDC2626),
                                      ),
                                    ),
                                    IconButton(
                                      icon: const Icon(Icons.delete_outline, size: 15),
                                      onPressed: () => setState(() => rec.segments.removeAt(idx)),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildSettingsTab() {
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        const Text(
          'Post-Feature-Extraction ML, Out-of-Sample SHAP & Crossnobis Configuration',
          style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 14,
          runSpacing: 12,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 230,
              child: DropdownButtonFormField<String>(
                initialValue: _spatialMode,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Spatial Aggregation',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                items: const [
                  DropdownMenuItem(
                    value: '4_region',
                    child: Text('4-Region (Frontal/Central/Parietal/Occipital) + Global'),
                  ),
                  DropdownMenuItem(
                    value: 'per_channel',
                    child: Text('Per-Channel (All electrodes)'),
                  ),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => _spatialMode = v);
                },
              ),
            ),
            SizedBox(
              width: 170,
              child: DropdownButtonFormField<int>(
                initialValue: _nBlocks,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Temporal Block CV Folds',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                items: const [
                  DropdownMenuItem(value: 3, child: Text('3-Fold Block CV')),
                  DropdownMenuItem(value: 5, child: Text('5-Fold Block CV')),
                  DropdownMenuItem(value: 10, child: Text('10-Fold Block CV')),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => _nBlocks = v);
                },
              ),
            ),
            SizedBox(
              width: 210,
              child: DropdownButtonFormField<int>(
                initialValue: _nPerms,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Block Permutations',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                items: const [
                  DropdownMenuItem(value: 0, child: Text('Off (Fastest)')),
                  DropdownMenuItem(value: 50, child: Text('50 permutations')),
                  DropdownMenuItem(value: 200, child: Text('200 permutations (Standard)')),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => _nPerms = v);
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _outDirCtrl,
                decoration: const InputDecoration(
                  labelText: 'Output Folder',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton.icon(
              onPressed: () async {
                final dir = await FilePicker.getDirectoryPath(
                  dialogTitle: 'Select Output Directory',
                );
                if (dir != null) setState(() => _outDirCtrl.text = dir);
              },
              icon: const Icon(Icons.folder_open, size: 16),
              label: const Text('Browse…'),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            FilledButton.icon(
              onPressed: _running ? null : _runPipeline,
              icon: _running
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.play_arrow),
              label: Text(_running ? 'Running ML & SHAP…' : 'Run ML & SHAP Analysis'),
            ),
            if (_running && _cancelJob != null) ...[
              const SizedBox(width: 8),
              TextButton.icon(
                onPressed: () => _cancelJob?.call(),
                icon: const Icon(Icons.stop, size: 16),
                label: const Text('Cancel'),
              ),
            ],
            const SizedBox(width: 12),
            Expanded(
              child: Text(_statusMsg, style: const TextStyle(fontSize: 12)),
            ),
          ],
        ),
        if (_running || _progress > 0) ...[
          const SizedBox(height: 10),
          LinearProgressIndicator(value: _progress),
        ],
        if (_logs.isNotEmpty) ...[
          const SizedBox(height: 12),
          Container(
            height: 220,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: const Color(0xFF0F172A),
              borderRadius: BorderRadius.circular(6),
            ),
            child: ListView(
              children: [
                for (final l in _logs)
                  Text(
                    l,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11,
                      color: Color(0xFFE2E8F0),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildResultsTab() {
    if (_mlResult == null) {
      final detected = discoverSavedMlSummaryPath(
        [for (final r in _recordings) r.csvPath],
        outputDir: _outDirCtrl.text,
      );
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Run the ML & SHAP pipeline in Tab 2 to view results and interactive figures.'),
            const SizedBox(height: 12),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                if (detected != null)
                  FilledButton.icon(
                    onPressed: () => _loadSavedMlResults(detected),
                    icon: const Icon(Icons.restore, size: 16),
                    label: const Text('Reload Saved Results'),
                  ),
                OutlinedButton.icon(
                  onPressed: () => _loadSavedMlResults(),
                  icon: const Icon(Icons.folder_open, size: 16),
                  label: const Text('Load Saved summary.json…'),
                ),
              ],
            ),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.all(14),
      child: MlShapResultsViewer(result: _mlResult!),
    );
  }

  List<double> _smoothSeries(List<double> raw, int win) {
    if (raw.isEmpty || win <= 1) return List<double>.from(raw);
    final half = win ~/ 2;
    return List<double>.generate(raw.length, (i) {
      var sum = 0.0;
      var cnt = 0;
      for (var k = math.max(0, i - half); k <= math.min(raw.length - 1, i + half); k++) {
        if (raw[k].isFinite) {
          sum += raw[k];
          cnt++;
        }
      }
      return cnt > 0 ? sum / cnt : double.nan;
    });
  }
}

class _FeatureSegmentPainter extends CustomPainter {
  const _FeatureSegmentPainter({
    required this.epochStartsS,
    required this.values,
    required this.minTimeS,
    required this.maxTimeS,
    required this.markers,
    required this.segments,
    required this.dragStartS,
    required this.dragEndS,
    required this.selectedMarkerDesc,
    required this.featureLabel,
  });

  final List<double> epochStartsS;
  final List<double> values;
  final double minTimeS;
  final double maxTimeS;
  final List<MlMarkerItem> markers;
  final List<MlSegmentSpec> segments;
  final double? dragStartS;
  final double? dragEndS;
  final String? selectedMarkerDesc;
  final String featureLabel;

  @override
  void paint(Canvas canvas, Size size) {
    const padL = 52.0;
    const padR = 14.0;
    const padT = 22.0;
    const padB = 24.0;
    final plotW = math.max(1.0, size.width - padL - padR);
    final plotH = math.max(1.0, size.height - padT - padB);
    final tSpan = math.max(1e-6, maxTimeS - minTimeS);
    double xOf(double s) => padL + (((s - minTimeS) / tSpan).clamp(0.0, 1.0)) * plotW;

    for (var i = 0; i < segments.length; i++) {
      final win = segments[i].resolveWindow(markers);
      if (win == null) continue;
      final x0 = xOf(win.$1);
      final x1 = xOf(win.$2);
      final col = MlShapJobRunner.segmentPalette[i % MlShapJobRunner.segmentPalette.length];
      canvas.drawRect(
        Rect.fromLTRB(x0, padT, x1, padT + plotH),
        Paint()..color = col.withValues(alpha: 0.16),
      );
      canvas.drawLine(Offset(x0, padT), Offset(x0, padT + plotH), Paint()..color = col..strokeWidth = 1.4);
      canvas.drawLine(Offset(x1, padT), Offset(x1, padT + plotH), Paint()..color = col..strokeWidth = 1.4);
      final tp = TextPainter(
        text: TextSpan(
          text: segments[i].state,
          style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: col),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(((x0 + x1) / 2 - tp.width / 2).clamp(padL, padL + plotW - tp.width), padT + 2));
    }

    if (dragStartS != null && dragEndS != null) {
      final x0 = xOf(math.min(dragStartS!, dragEndS!));
      final x1 = xOf(math.max(dragStartS!, dragEndS!));
      canvas.drawRect(
        Rect.fromLTRB(x0, padT, x1, padT + plotH),
        Paint()..color = const Color(0xFFF59E0B).withValues(alpha: 0.25),
      );
    }

    for (final m in markers) {
      if (m.startSeconds < minTimeS || m.startSeconds > maxTimeS) continue;
      final xm = xOf(m.startSeconds);
      final isSel = m.description == selectedMarkerDesc;
      canvas.drawLine(
        Offset(xm, padT),
        Offset(xm, padT + plotH),
        Paint()
          ..color = isSel ? const Color(0xFFDC2626) : const Color(0xFF64748B).withValues(alpha: 0.65)
          ..strokeWidth = isSel ? 1.8 : 1.0,
      );
      final tp = TextPainter(
        text: TextSpan(
          text: m.description,
          style: TextStyle(
            fontSize: 9,
            fontWeight: isSel ? FontWeight.bold : FontWeight.normal,
            color: isSel ? const Color(0xFFDC2626) : const Color(0xFF475569),
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset((xm + 2).clamp(padL, padL + plotW - tp.width), padT + plotH - 14));
    }

    final finiteVals = values.where((v) => v.isFinite).toList();
    if (finiteVals.isNotEmpty && epochStartsS.length == values.length) {
      var yMin = finiteVals.reduce(math.min);
      var yMax = finiteVals.reduce(math.max);
      if ((yMax - yMin).abs() < 1e-9) {
        yMin -= 1;
        yMax += 1;
      }
      final pad = (yMax - yMin) * 0.1;
      yMin -= pad;
      yMax += pad;
      double yOf(double v) => padT + plotH * (1.0 - (v - yMin) / (yMax - yMin));

      final path = Path();
      var started = false;
      for (var i = 0; i < values.length; i++) {
        if (!values[i].isFinite) {
          started = false;
          continue;
        }
        final pt = Offset(xOf(epochStartsS[i]), yOf(values[i]));
        if (!started) {
          path.moveTo(pt.dx, pt.dy);
          started = true;
        } else {
          path.lineTo(pt.dx, pt.dy);
        }
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = const Color(0xFF0F172A)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6,
      );

      for (final yVal in [yMax, (yMin + yMax) / 2, yMin]) {
        final tp = TextPainter(
          text: TextSpan(
            text: yVal.toStringAsFixed(2),
            style: const TextStyle(fontSize: 9, color: Color(0xFF64748B)),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, Offset(4, yOf(yVal) - tp.height / 2));
      }
    }

    canvas.drawRect(
      Rect.fromLTWH(padL, padT, plotW, plotH),
      Paint()
        ..color = const Color(0xFFCBD5E1)
        ..style = PaintingStyle.stroke,
    );

    final titleTp = TextPainter(
      text: TextSpan(
        text: '$featureLabel — Drag to mark manual segment, or click marker to anchor',
        style: const TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.bold,
          color: Color(0xFF0F172A),
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    titleTp.paint(canvas, Offset(padL, 3));

    for (final s in [minTimeS, (minTimeS + maxTimeS) / 2, maxTimeS]) {
      final tp = TextPainter(
        text: TextSpan(
          text: '${s.round()} s',
          style: const TextStyle(fontSize: 9.5, color: Color(0xFF64748B)),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(xOf(s) - tp.width / 2, padT + plotH + 5));
    }
  }

  @override
  bool shouldRepaint(covariant _FeatureSegmentPainter oldDelegate) => true;
}

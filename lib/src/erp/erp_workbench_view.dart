import '../theme.dart';
import 'erp_core_presets.dart';
import 'erp_image_panel.dart';
import 'ersp_itc_panel.dart';
import 'interactive_erp_session.dart';
import 'axis_controls.dart';
import 'dart:io';
import 'dart:isolate';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import '../models.dart';
import '../recording_details.dart';
import '../group_statistics.dart';
import '../filtered_file_picker.dart';
import 'workbench_service.dart';
import 'workbench_event_counts.dart';
import 'analysis_output.dart';
import 'workbench_figures.dart';
import 'workbench_report.dart';
import 'stim_epochs.dart' show markerListContains;
import 'task_guides.dart';
import 'protocol_tools.dart';
import 'review_workspace.dart';
import 'review_math.dart';
import 'channel_grid.dart';
import 'topo_channel_selector.dart';
import 'publication_plots.dart';
import 'batch_file_selector.dart';
import 'grand_average_dialog.dart';
import 'factor_grouping_designer.dart';
import 'grouped_grand_average_plot.dart';
import 'erp_component_spec.dart';
import 'erp_cache_recompute.dart';
import 'unfold_sim_studio.dart';
import '../recording_loader.dart';

String _explicitErpTaskLabel(String v, {bool batchMode = false}) => switch (v) {
  'Auto' => batchMode
      ? 'Auto — Detect ERP CORE task per file'
      : 'Auto — Suggest from active recording',
  'P3' => 'P300 — Oddball (Target vs Standard)',
  'MMN' => 'MMN — Mismatch Negativity (Deviant vs Standard)',
  'N170' => 'N170 — Faces vs Objects',
  'N2pc' => 'N2pc — Lateralized Visual Attention',
  'N400' => 'N400 — Semantic Congruence',
  'LRP' => 'LRP — Lateralized Readiness Potential',
  'ERN' => 'ERN — Error-Related Negativity',
  'Custom' => 'Custom — Define own conditions & windows',
  _ => v,
};

class ErpConditionConfig {
  ErpConditionConfig({
    required this.name,
    List<String>? codes,
    List<String>? savedGroups,
  }) : codes = codes != null ? List<String>.from(codes) : [],
       savedGroups = savedGroups != null ? List<String>.from(savedGroups) : [],
       nameController = TextEditingController(text: name),
       codesController = TextEditingController(text: (codes ?? []).join(', '));

  String name;
  List<String> codes;
  List<String> savedGroups;
  final TextEditingController nameController;
  final TextEditingController codesController;

  void dispose() {
    nameController.dispose();
    codesController.dispose();
  }
}

/// Top-level worker to read & decode a small batch of `.ccserp` / `erp_results.json`
/// files off the UI isolate without capturing Flutter `State` or `BuildContext`.
Future<List<Map<String, dynamic>>> _decodeErpChunkInWorker(
  ({List<String> paths, bool stripGroups, bool folderSessions}) args,
) async {
  final out = <Map<String, dynamic>>[];
  for (final p in args.paths) {
    try {
      final content = await File(p).readAsString();
      final val = Map<String, dynamic>.from(jsonDecode(content) as Map);
      if (val['schema'] == 'ccs-erp-workbench-v1') {
        if (args.stripGroups) {
          // mergeErpResults recomputes grand-average groups from `files`, so
          // dropping per-file `groups` avoids holding duplicate wave arrays.
          val.remove('groups');
        }
        if (args.folderSessions) {
          final session = File(p).parent.uri.pathSegments.where((part) => part.isNotEmpty).last;
          for (final file in val['files'] as List? ?? const []) {
            if (file is Map) file['session'] = session;
          }
        }
        out.add(val);
      }
    } catch (_) {}
  }
  return out;
}

/// Top-level `Isolate.run` boundaries prevent Dart closures in Stateful widgets
/// from capturing `this` (`State` -> `BuildContext` -> `WidgetsFlutterBinding`).
Future<List<Map<String, dynamic>>> decodeErpChunkInIsolate(
  List<String> paths,
  bool stripGroups, {
  bool folderSessions = false,
}) => Isolate.run(
      () => _decodeErpChunkInWorker((paths: paths, stripGroups: stripGroups, folderSessions: folderSessions)),
    );

Future<Map<String, dynamic>> mergeErpResultsInIsolate(
  List<Map<String, dynamic>> resultsList,
) => Isolate.run(() => _ErpWorkbenchViewState.mergeErpResults(resultsList));

/// Top-level worker to read, decode, and merge saved `.ccserp` / `erp_results.json`
/// files off the UI isolate without capturing Flutter `State` or `BuildContext`.
Future<({Map<String, dynamic> merged, int loadedFiles})> loadErpFolderInWorker(
  List<String> candidatePaths, {
  SendPort? progress,
  bool folderSessions = false,
}) async {
  // If a folder contains both a combined `erp_results.ccserp` (which can be
  // hundreds of MB) AND per-recording `*_erp_results.ccserp` files, load the
  // per-recording files in parallel instead of decoding the huge combined file
  // on top of them.
  var paths = candidatePaths;
  final perFile = candidatePaths.where((p) {
    final name = p.split(RegExp(r'[\\/]')).last.toLowerCase();
    return name != 'erp_results.ccserp' && name != 'erp_results.json';
  }).toList();
  if (perFile.isNotEmpty) {
    paths = perFile;
  }
  final resultsList = <Map<String, dynamic>>[];
  // Bound disk concurrency while decoding on worker isolates. Results stay off
  // the UI isolate until the merged result is ready.
  const batchSize = 32;
  for (var start = 0; start < paths.length; start += batchSize) {
    final end = math.min(start + batchSize, paths.length);
    final batch = paths.sublist(start, end);
    final workers = math.min(4, batch.length);
    final chunkSize = (batch.length / workers).ceil();
    final decoded = await Future.wait([
      for (var i = 0; i < batch.length; i += chunkSize)
        decodeErpChunkInIsolate(
          batch.sublist(i, math.min(i + chunkSize, batch.length)),
          paths.length > 1,
          folderSessions: folderSessions,
        ),
    ]);
    for (final chunk in decoded) {
      resultsList.addAll(chunk);
    }
    progress?.send({'progress': end / paths.length});
  }
  if (resultsList.isEmpty) {
    return (merged: <String, dynamic>{}, loadedFiles: 0);
  }
  if (folderSessions) {
    final grids = <String, String>{};
    for (final result in resultsList) {
      for (final file in (result['files'] as List? ?? const []).map(erpMap)) {
        final task = '${file['task'] ?? 'Custom'}';
        final signature = jsonEncode([
          file['times'],
          (file['condition_names'] as List? ?? const []).map((c) => '$c').toList()..sort(),
        ]);
        final previous = grids.putIfAbsent(task, () => signature);
        if (previous != signature) {
          throw const FormatException(
              'Session waveforms need matching sample times and stimulus conditions. Re-epoch the recordings with common settings before pooling.');
        }
      }
    }
  }
  final merged = _ErpWorkbenchViewState.mergeErpResults(resultsList);
  return (merged: merged, loadedFiles: resultsList.length);
}

Future<void> _loadErpFolderWorker((SendPort, List<String>, bool) args) async {
  try {
    final result = await loadErpFolderInWorker(args.$2, progress: args.$1, folderSessions: args.$3);
    Isolate.exit(args.$1, {
      'merged': result.merged,
      'loadedFiles': result.loadedFiles,
    });
  } catch (error) {
    args.$1.send({'error': error.toString()});
  }
}

class ErpWorkbenchView extends StatefulWidget {
  const ErpWorkbenchView({
    super.key,
    this.activeRecording,
    this.config,
    this.extraFiles = const [],
    this.initialResultPath,
    this.batchMode = true,
    this.onPrepare,
    this.onOpenRecording,
    this.onOpenBatch,
    this.initialInspection,
    this.linkedReview = false,
    this.linkedOutputDirectory,
    this.stage1Builder,
    this.onRunPreprocessing,
    this.onCloseBatch,
    this.onEditEpochs,
    this.embeddedInEpochWorkspace = false,
    this.controlledTabIndex,
    this.onTabChanged,
    this.externalMeasurementWindow,
    this.onMeasurementWindowChanged,
    this.externalRoi,
    this.onRoiChanged,
    this.applyTransferredProtocol = false,
    this.compactLayout = false,
  });
  final EegRecording? activeRecording;
  final AnalysisConfig? config;
  final List<String> extraFiles;
  final String? initialResultPath;
  final bool batchMode;
  final bool compactLayout;
  final bool applyTransferredProtocol;
  final bool linkedReview;
  final String? linkedOutputDirectory;
  final Map<String, dynamic>? initialInspection;
  final VoidCallback? onOpenRecording;
  final VoidCallback? onPrepare, onOpenBatch;
  final Widget Function({VoidCallback? onNext, Future<void> Function()? onRun})? stage1Builder;
  final Future<List<String>> Function()? onRunPreprocessing;
  final VoidCallback? onCloseBatch;
  final VoidCallback? onEditEpochs;
  final bool embeddedInEpochWorkspace;
  final int? controlledTabIndex;
  final ValueChanged<int>? onTabChanged;
  final (double, double)? externalMeasurementWindow;
  final ValueChanged<(double, double)>? onMeasurementWindowChanged;
  final String? externalRoi;
  final ValueChanged<String>? onRoiChanged;
  @override
  State<ErpWorkbenchView> createState() => _ErpWorkbenchViewState();
}

class _ErpWorkbenchViewState extends State<ErpWorkbenchView>
    with SingleTickerProviderStateMixin {
  Map<String, dynamic> _axisLimits = {};

  final _service = ErpWorkbenchService();
  final _paths = <String>[];
  final _subjects = <String, String>{};
  final _profiles = <String, Map<String, dynamic>>{};
  final _fileFactors = <String, Map<String, String>>{};
  final _excludedFactorFiles = <String>{};
  final _factorNames = <String>[];
  final _limit = TextEditingController(text: '0'),
      _output = TextEditingController(),
      _bin = TextEditingController(text: '20'),
      _reject = TextEditingController(text: '0'),
      _permutations = TextEditingController(text: '1000'),
      _metadata = TextEditingController(),
      _rtMin = TextEditingController(text: '200'),
      _rtMax = TextEditingController(text: '1000'),
      _folds = TextEditingController(text: '5'),
      _shrinkage = TextEditingController(text: '0.1'),
      _lsqrTolerance = TextEditingController(text: '1e-12'),
      _lsqrIterations = TextEditingController(text: '1000');
  final _a = TextEditingController(),
      _b = TextEditingController(),
      _roi = TextEditingController(),
      _epoch0 = TextEditingController(),
      _epoch1 = TextEditingController(),
      _base0 = TextEditingController(),
      _base1 = TextEditingController(),
      _window0 = TextEditingController(),
      _window1 = TextEditingController(),
      _markerSearch = TextEditingController(),
      _componentLabel = TextEditingController();
  late final TabController _tabs;
  bool _workflowCollapsed = false;
  bool get _compactWorkflow => widget.compactLayout || _workflowCollapsed;
  String
  _task = 'Auto',
  _eventSource = 'auto',
  _status =
      'Choose recordings, inspect the markers, then review the proposed analysis.',
  _component = '';
  bool _busy = false,
      _correct = true,
      _regression = false,
      _deconvolution = false,
      _decoding = false,
      _generalization = false,
      _exportTrials = false,
      _negativeUp = false,
      _significantOnly = true;
  double _progress = 0;
  double _displaySmoothing = 0;
  final _hover = ValueNotifier<double?>(null);
  final Map<String, String> _modelChannels = {}, _modelPredictors = {};
  Map<String, dynamic>? _inspection, _result, _profile;
  bool _regroupEpochs = false;
  final List<ErpConditionConfig> _conditions = [];
  final Map<String, String> _participantGroups = {};
  String _gallerySearch = '';
  final int _activeStage = 0; // 0 = All stages, 1..4 = focused modular stage
  String? _primaryPlotChannel; // null = Task ROI average, or specific channel name
  String? _erpSplitByFactor; // null = Collapsed Grand Avg, or factor name (Group, Session, etc.)
  bool _showAxisLimits = false;
  bool _showButterfly = false;
  bool _showChannelMath = false;
  String _butterflyCondition = 'difference';
  String _lateralPreset = 'N2pc';
  String? _mathChanA;
  String? _mathChanB;
  List<double>? _dragWindowSec;
  double? _dragStartSec;
  Map<String, dynamic>? _withinStats;
  bool _withinStatsBusy = false;
  final String _withinStatsContrast = 'conditions';

  // Uniform 4-Stage Batch Workspace state
  Isolate? _folderLoader;
  ReceivePort? _folderPort;

  void _cancelWork() {
    if (_folderPort != null) {
      _folderLoader?.kill(priority: Isolate.immediate);
      _folderPort?.sendPort.send({'cancelled': true});
    } else {
      _service.cancel();
    }
  }

  int _batchActiveStage = 0;
  bool _stage4ExportComponentCsv = true;
  bool _stage4ExportSvg = true;
  bool _stage4ExportGaWaves = true;
  final Set<String> _measures = {for (final m in kErpMeasureSpecs) m.key};
  bool _stage4AutoOpenStats = false;
  final List<String> _prepFiles = [];

  ErpWaveformCache? _waveformCache;
  final List<ErpComponentSpec> _components = [];
  String? _primaryGroupFactor;
  final Map<String, Set<String>> _excludedLevelsByFactor = {};
  String? _resultsGroupFilter;
  String? _focusedGridChannel;
  EegRecording? _lazySubjectRecording;
  String? _lazySubjectPath;
  bool _lazyRecBusy = false;
  bool _erpPrepFilter = true;
  bool _erpPrepBadChannels = true;
  bool _erpPrepRereference = true;
  bool _erpPrepGedai = true;



  List<String> get _savedA =>
      _conditions.isNotEmpty ? _conditions[0].savedGroups : [];
  List<String> get _savedB =>
      _conditions.length > 1 ? _conditions[1].savedGroups : [];

  bool get _isPrepared =>
      !widget.batchMode && (widget.activeRecording?.isEpoched ?? false) ||
      _scanFiles.isNotEmpty && _scanFiles.every((f) => f['is_epoched'] == true);

  int _conditionTrialCount(ErpConditionConfig c) {
    final selected = _isPrepared
        ? c.savedGroups
        : c.codesController.text.split(',').map((s) => s.trim());
    return _scanFiles.fold<int>(0, (n, f) => n + workbenchConditionCount(
      erpMap(f['marker_counts']), selected, savedEpochs: _isPrepared,
    ));
  }

  int _savedGroupTrialCount(String group) => _scanFiles.fold<int>(
        0,
        (n, f) => n + (erpMap(f['marker_counts'])[group] as num? ?? 0).toInt(),
      );

  bool _isConditionEmpty(ErpConditionConfig c) =>
      _isPrepared
          ? (c.savedGroups.isEmpty || _conditionTrialCount(c) == 0)
          : (c.codesController.text.trim().isEmpty || _conditionTrialCount(c) == 0);

  List<ErpConditionConfig> get _emptyConditions =>
      _conditions.where(_isConditionEmpty).toList();

  List<ErpConditionConfig> get _validConditions =>
      _conditions.where((c) => !_isConditionEmpty(c)).toList();

  bool get _canRun =>
      !_busy &&
      _selectedPaths.isNotEmpty &&
      _inspection != null &&
      (widget.batchMode || _isPrepared) &&
      (!_isPrepared || _profile != null) &&
      _validConditions.isNotEmpty &&
      _timingIssue == null;
  String? get _timingIssue {
    if (!_isPrepared || _profile == null) return null;
    final lo = double.tryParse(_epoch0.text),
        hi = double.tryParse(_epoch1.text);
    final a = double.tryParse(_base0.text),
        b = double.tryParse(_base1.text),
        x = double.tryParse(_window0.text),
        y = double.tryParse(_window1.text);
    if ([lo, hi, a, b, x, y].contains(null))
      return 'Enter valid baseline and measurement times.';
    if (a! < lo! || b! > hi! || x! < lo || y! > hi || a >= b || x >= y)
      return 'Baseline or measurement window exceeds the saved trials. Adjust the window or return to Preprocess for wider epochs.';
    return null;
  }

  List<String> get _savedGroups =>
      {for (final f in _scanFiles) ...erpMap(f['marker_counts']).keys}.toList()
        ..sort();
  String? _file;
  List<Map<String, dynamic>> get _scanFiles =>
      ((_inspection?['files'] as List?) ?? []).map(erpMap).toList();
  List<Map<String, dynamic>> get _groups =>
      ((_result?['groups'] as List?) ?? []).map(erpMap).toList();
  List<Map<String, dynamic>> get _results =>
      ((_result?['files'] as List?) ?? []).map(erpMap).toList();
  String? _taskFromPath(String path) {
    for (final part in path.split(RegExp(r'[/\\]')).reversed) {
      for (final token in part.toUpperCase().split(RegExp(r'[^A-Z0-9]+'))) {
        if ([
          'N170',
          'N2PC',
          'N400',
          'MMN',
          'ERN',
          'LRP',
          'P3',
          'P300',
        ].contains(token))
          return token == 'P300'
              ? 'P3'
              : token == 'N2PC'
              ? 'N2pc'
              : token;
      }
    }
    return null;
  }

  Map<String, String> _describeRecording(Map<String, dynamic> f) {
    final path = (f['path'] as String?) ?? '';
    final fileName = path.split(RegExp(r'[/\\]')).last;
    var stem = fileName.replaceAll(
      RegExp(r'\.(edf|bdf|set|vhdr|ccserp|json|csv)$', caseSensitive: false),
      '',
    );
    stem = stem.replaceAll(
      RegExp(r'-epo_clean$|_cleaned$|_clean$', caseSensitive: false),
      '',
    );

    bool isMetaToken(String tok) {
      final lower = tok.toLowerCase();
      final isDate =
          RegExp(r'\d{2}\.\d{2}\.\d{4}|\d{4}-\d{2}-\d{2}|\d{8}').hasMatch(tok);
      final isTaskOrSession = lower.startsWith('ses') ||
          lower.startsWith('task') ||
          lower.startsWith('run') ||
          lower.startsWith('clean') ||
          lower.startsWith('raw') ||
          lower.startsWith('epo') ||
          const {
            'ern',
            'lrp',
            'mmn',
            'n170',
            'n2pc',
            'n400',
            'p3',
            'p300',
          }.contains(lower);
      return isDate || isTaskOrSession;
    }

    var subject = (f['subject'] as String?)?.trim() ?? '';
    final parts = stem.split('_').where((s) => s.isNotEmpty).toList();
    if (subject.isEmpty ||
        subject == 'unknown' ||
        RegExp(r'^\d+$').hasMatch(subject)) {
      if (parts.isNotEmpty &&
          RegExp(r'^\d+$').hasMatch(parts.first) &&
          parts.length > 1) {
        final hasNamedSubjectAfter = parts.skip(1).any((t) => !isMetaToken(t));
        if (hasNamedSubjectAfter) {
          final namedTokens = <String>[];
          for (final p in parts.skip(1)) {
            if (isMetaToken(p) && namedTokens.isNotEmpty) break;
            if (!isMetaToken(p)) {
              namedTokens.add(p);
              if (namedTokens.length >= 2) break;
            }
          }
          if (namedTokens.isNotEmpty) {
            subject = namedTokens.join('_');
          }
        } else {
          subject = 'Subj ${parts.first}';
        }
      } else if (parts.isNotEmpty) {
        final subTokens = <String>[];
        for (final p in parts) {
          if (isMetaToken(p) && subTokens.isNotEmpty) break;
          if (!isMetaToken(p)) {
            subTokens.add(p);
            if (subTokens.length >= 2) break;
          }
        }
        if (subTokens.isNotEmpty) subject = subTokens.join('_');
      }
    } else if (RegExp(r'^\d+$').hasMatch(subject)) {
      subject = 'Subj $subject';
    }
    if (subject.isEmpty) subject = 'Unknown';

    final rawSubj = subject.replaceFirst(RegExp(r'^Subj\s+'), '');
    var sessionPart = stem;
    if (sessionPart.startsWith('${rawSubj}_')) {
      sessionPart = sessionPart.substring(rawSubj.length + 1);
    } else if (sessionPart.startsWith(RegExp(r'^\d+_'))) {
      sessionPart = sessionPart.replaceFirst(RegExp(r'^\d+_'), '');
    }
    if (sessionPart.startsWith('${subject}_')) {
      sessionPart = sessionPart.substring(subject.length + 1);
    } else if (sessionPart == subject || sessionPart == rawSubj) {
      sessionPart = (f['task'] as String?) ?? 'Session 1';
    }
    sessionPart = sessionPart.replaceAll('_', ' ').replaceAll('-', ' ').trim();
    if (sessionPart.isEmpty) {
      sessionPart = (f['task'] as String?) ?? 'Session 1';
    }

    return {
      'path': path,
      'fileName': fileName,
      'stem': stem,
      'subject': subject,
      'session': '${f['session'] ?? sessionPart}',
      'label': '$subject · ${f['session'] ?? sessionPart}',
    };
  }

  Widget _buildActiveRecordingIdentityCard(
    Map<String, dynamic> d,
    List<Map<String, dynamic>> current,
  ) {
    if (_file == null) {
      return Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: CcsTheme.resolve(const Color(0xFFFFFFFF), background: true),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Colors.cyan.withValues(alpha: 0.3)),
        ),
        child: Row(
          children: [
             Icon(Icons.groups, size: 18, color: CcsTheme.resolve(const Color(0xFF0284C7))),
            const SizedBox(width: 8),
             Text(
              'Grand Average',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 13,
                color: CcsTheme.resolve(const Color(0xFF0284C7)),
              ),
            ),
            const SizedBox(width: 12),
            Text(
              '${d['n_files'] ?? current.length} recording(s) across ${d['n_subjects'] ?? current.length} subject(s)',
              style:  TextStyle(fontSize: 12, color: CcsTheme.resolve(Color(0xFF475569))),
            ),
            if (current.isNotEmpty) ...[
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Select any recording above to inspect individual traces.',
                  textAlign: TextAlign.right,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: CcsTheme.resolve(Color(0xFF475569))),
                ),
              ),
            ],
          ],
        ),
      );
    }

    final activeFile = current.firstWhere(
      (f) => f['path'] == _file,
      orElse: () => current.first,
    );
    final info = _describeRecording(activeFile);
    final idx = current.indexWhere((f) => f['path'] == _file);

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: CcsTheme.resolve(const Color(0xFFF0F4F8), background: true),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0xFF0284C7).withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: CcsTheme.resolve(Colors.cyan.withValues(alpha: 0.2), background: true),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  'Recording ${idx + 1} of ${current.length}',
                  style:  TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: CcsTheme.resolve(const Color(0xFF0284C7)),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: CcsTheme.resolve(Colors.amber.withValues(alpha: 0.15), background: true),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  'Subject: ${info['subject']}',
                  style:  TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: CcsTheme.resolve(const Color(0xFFD97706)),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: CcsTheme.resolve(Colors.blue.withValues(alpha: 0.15), background: true),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  'Session: ${info['session']}',
                  style:  TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: CcsTheme.resolve(const Color(0xFF3B6EA5)),
                  ),
                ),
              ),
              const Spacer(),
              FilledButton.tonalIcon(
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                ),
                onPressed: () => setState(() => _file = null),
                icon: const Icon(Icons.arrow_back, size: 14),
                label: const Text('Back to Grand Average', style: TextStyle(fontSize: 11)),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
               Icon(Icons.description_outlined, size: 14, color: CcsTheme.resolve(Colors.grey)),
              const SizedBox(width: 6),
              Expanded(
                child: Tooltip(
                  message: info['path'] ?? '',
                  child: Text(
                    '${info['fileName']}  ·  ${activeFile['n_a'] ?? 0} trials (${erpMap(d['profile'])['a_name'] ?? 'A'}), ${activeFile['n_b'] ?? 0} trials (${erpMap(d['profile'])['b_name'] ?? 'B'})',
                    style:  TextStyle(fontSize: 11, color: CcsTheme.resolve(Color(0xFF475569))),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  List<String> get _selectedPaths => _paths
      .where(
        (p) =>
            !_excludedFactorFiles.contains(p) &&
            (!widget.batchMode ||
                _task == 'Auto' ||
                _task == 'Custom' ||
                _taskFromPath(p) == null ||
                _taskFromPath(p) == _task),
      )
      .toList();
  List<Map<String, dynamic>> get _inputs => [
    for (final p in _selectedPaths) {
      'path': p,
      'subject': _subjects[p] ?? '',
      'group': _participantGroups[_subjects[p] ?? ''] ?? '',
    },
  ];
  @override
  void initState() {
    super.initState();
    _tabs = TabController(
      length: 5,
      vsync: this,
      initialIndex: (widget.controlledTabIndex ?? 0).clamp(0, 4),
    );
    _tabs.addListener(() {
      if (!_tabs.indexIsChanging) {
        widget.onTabChanged?.call(_tabs.index);
      }
    });
    _restoreProtocol();
    if (widget.externalMeasurementWindow != null) {
      _window0.text = '${widget.externalMeasurementWindow!.$1.round()}';
      _window1.text = '${widget.externalMeasurementWindow!.$2.round()}';
    }
    if (widget.externalRoi != null && widget.externalRoi!.isNotEmpty) {
      _primaryPlotChannel = widget.externalRoi;
    }
    if (widget.initialResultPath != null) {
      final result = Map<String, dynamic>.from(
        jsonDecode(File(widget.initialResultPath!).readAsStringSync()) as Map,
      );
      _result = result;
      _batchActiveStage = 3;
      _component = _groups.isEmpty ? '' : _groups.first['task'] as String;
      _output.text = File(widget.initialResultPath!).parent.path;
      _syncStateFromLoadedErpResults(result);
    }
    final active = widget.activeRecording;
    if (active != null && File(active.path).existsSync())
      _paths.add(active.path);
    for (final path in (widget.batchMode ? widget.extraFiles : <String>[])) {
      if ((path.toLowerCase().endsWith('.edf') ||
              path.toLowerCase().endsWith('.fif') ||
              path.toLowerCase().endsWith('.xdf') ||
              (path.toLowerCase().endsWith('.ccseeg.json') ||
                  path.toLowerCase().endsWith('.ccseeg'))) &&
          File(path).existsSync() &&
          !_paths.contains(path))
        _paths.add(path);
    }
    if (widget.initialInspection != null) {
      _inspection = widget.initialInspection;
      final profiles = _scanFiles
          .map((f) => erpMap(f['profile']))
          .where((p) => p.isNotEmpty)
          .toList();
      if (profiles.isNotEmpty) _fillProfile(profiles.first);
      _restoreProtocol();
      if (!widget.batchMode)
        _status = 'Choose saved groups A/B and review the ROI/window.';
    }
    if (widget.batchMode && widget.initialInspection != null && _result == null && _paths.isNotEmpty) {
      _batchActiveStage = _isPrepared ? 2 : 1;
    }
    if (_result == null && _paths.isNotEmpty && widget.initialInspection == null)
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        await _inspect();
        if (mounted && widget.batchMode && _inspection != null && _result == null) {
          setState(() => _batchActiveStage = _isPrepared ? 2 : 1);
        }
      });
    if (widget.linkedReview && widget.initialInspection != null) {
      _output.text = widget.linkedOutputDirectory ?? '';
      _inspection = widget.initialInspection;
      final p = erpMap(_scanFiles.first['profile']);
      _task = p['task'] as String? ?? 'Custom';
      _fillProfile(p);
      // Inspection defaults must not overwrite the live review's window.
      if (widget.externalMeasurementWindow case final w?) {
        _window0.text = '${w.$1.round()}';
        _window1.text = '${w.$2.round()}';
        _components.clear();
      }
      _regroupEpochs = false;
      _reject.text = '0';
      _status = 'Using the accepted trials and condition groups from your review.';
      if (widget.initialResultPath == null) {
        WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted && _canRun) _run(); });
      }
    }

  }

  @override
  void didUpdateWidget(covariant ErpWorkbenchView old) {
    super.didUpdateWidget(old);
    if (widget.controlledTabIndex != null &&
        widget.controlledTabIndex != _tabs.index &&
        widget.controlledTabIndex! >= 0 &&
        widget.controlledTabIndex! < _tabs.length) {
      _tabs.animateTo(widget.controlledTabIndex!);
    }
    if (widget.externalMeasurementWindow != null &&
        widget.externalMeasurementWindow != old.externalMeasurementWindow) {
      final w = widget.externalMeasurementWindow!;
      final w0 = '${w.$1.round()}';
      final w1 = '${w.$2.round()}';
      if (_window0.text != w0 || _window1.text != w1) {
        _window0.text = w0;
        _window1.text = w1;
        if (widget.linkedReview) _components.clear();
        if (_canRun && !_busy) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _canRun && !_busy) _run();
          });
        }
      }
    }
    if (widget.externalRoi != null &&
        widget.externalRoi != old.externalRoi &&
        widget.externalRoi != _primaryPlotChannel) {
      _primaryPlotChannel = widget.externalRoi;
    }
    if (!widget.batchMode &&
        old.activeRecording?.path != widget.activeRecording?.path) {
      _paths.clear();
      _task = 'Auto';
      _regroupEpochs = false;
      _savedA.clear();
      _savedB.clear();
      _inspection = null;
      _result = null;
      _fillProfile(null);
      final active = widget.activeRecording;
      if (active != null && File(active.path).existsSync()) {
        _paths.add(active.path);
        WidgetsBinding.instance.addPostFrameCallback((_) => _inspect());
      }
    }
  }

  @override
  void dispose() {
    _folderLoader?.kill(priority: Isolate.immediate);
    _folderPort?.close();
    _service.cancel();
    for (final c in _conditions) {
      c.dispose();
    }
    for (final c in [
      _limit,
      _output,
      _bin,
      _reject,
      _permutations,
      _metadata,
      _rtMin,
      _rtMax,
      _folds,
      _shrinkage,
      _lsqrTolerance,
      _lsqrIterations,
      _a,
      _b,
      _roi,
      _epoch0,
      _epoch1,
      _base0,
      _base1,
      _window0,
      _window1,
      _markerSearch,
      _componentLabel,
    ]) {
      c.dispose();
    }
    _hover.dispose();
    _tabs.dispose();
    super.dispose();
  }

  Map<String, dynamic> _options({bool inspection = false}) {
    final options = <String, dynamic>{
      'task': _task,
      'regroup_epochs': _regroupEpochs,
      'event_source': _eventSource,
      'correct_only': _correct,
      'bin_ms': double.tryParse(_bin.text) ?? 20,
      'reject_uv': double.tryParse(_reject.text) ?? 0,
      'permutations': int.tryParse(_permutations.text) ?? 1000,
      'regression': _regression,
      'deconvolution': _deconvolution,
      'decoding': _decoding,
      'temporal_generalization': _generalization,
      'export_trial_measurements': _exportTrials,
      'trial_metadata_path': _metadata.text.trim(),
      'profile_overrides': _profiles,
      'response_min': (double.tryParse(_rtMin.text) ?? 200) / 1000,
      'response_max': (double.tryParse(_rtMax.text) ?? 1000) / 1000,
      'folds': int.tryParse(_folds.text) ?? 5,
      'decode_shrinkage': double.tryParse(_shrinkage.text) ?? 0.1,
      'lsqr_tolerance': double.tryParse(_lsqrTolerance.text) ?? 1e-12,
      'lsqr_iterations': int.tryParse(_lsqrIterations.text) ?? 1000,
    };
    // Refreshing the inventory must not replace a reviewed custom mapping with
    // the filename-derived preset or a blank Custom profile.
    if (inspection && _task == 'Custom' && _profile != null) {
      options['profile_override'] = {..._profile!, 'conditions': [
        for (final c in _conditions) {
          'name': c.nameController.text.trim(),
          'codes': c.codesController.text.split(',').map((v) => v.trim()).where((v) => v.isNotEmpty).toList(),
        },
      ]};
    }
    if (!inspection && _profile != null) {
      final p = Map<String, dynamic>.from(_profile!);
      List<String> list(TextEditingController c) => c.text
          .split(',')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
      double number(TextEditingController c) => double.parse(c.text) / 1000;
      p['component_name'] = _componentLabel.text.trim();
      final valid = _comparisonOrderedConditions();
      p['conditions'] = [
        for (final c in (valid.isNotEmpty ? valid : _conditions))
          {
            'name': c.nameController.text.trim().isNotEmpty
                ? c.nameController.text.trim()
                : c.name,
            'codes': _isPrepared
                ? c.savedGroups
                : c.codesController.text
                      .split(',')
                      .map((s) => s.trim())
                      .where((s) => s.isNotEmpty)
                      .toList(),
          },
      ];
      if (valid.isNotEmpty) {
        final c0 = valid[0];
        p['a_name'] = c0.nameController.text.trim().isNotEmpty
            ? c0.nameController.text.trim()
            : c0.name;
        p['a_codes'] = _isPrepared ? c0.savedGroups : list(c0.codesController);
        p['saved_a_groups'] = p['a_codes'];
      } else {
        p['a_codes'] = _isPrepared ? _savedA : list(_a);
        p['saved_a_groups'] = p['a_codes'];
        if (_isPrepared) p['a_name'] = _savedA.join(' + ');
      }
      if (valid.length > 1) {
        final c1 = valid[1];
        p['b_name'] = c1.nameController.text.trim().isNotEmpty
            ? c1.nameController.text.trim()
            : c1.name;
        p['b_codes'] = _isPrepared ? c1.savedGroups : list(c1.codesController);
        p['saved_b_groups'] = p['b_codes'];
      } else {
        p['b_codes'] = _isPrepared ? _savedB : list(_b);
        p['saved_b_groups'] = p['b_codes'];
        if (_isPrepared) p['b_name'] = _savedB.join(' + ');
      }
      p['roi'] = list(_roi);
      p['epoch'] = [number(_epoch0), number(_epoch1)];
      p['baseline'] = [number(_base0), number(_base1)];
      p['window'] = [number(_window0), number(_window1)];
      if (_components.isNotEmpty) {
        p['components'] = [for (final c in _components) c.toRustJson()];
      }
      final epoching = widget.config?.stimEpochSpec;
      if (!_isPrepared &&
          !widget.batchMode &&
          epoching != null &&
          (p['task'] == 'Custom' || p['task'] == null)) {
        List<String> expand(String key) => [
          for (final code in (p[key] as List).cast<String>())
            ...epoching.markerGroups[code] ?? [code],
        ];
        p['saved_a_groups'] = p['a_codes'];
        p['saved_b_groups'] = p['b_codes'];
        p['a_codes'] = expand('a_codes');
        p['b_codes'] = expand('b_codes');
      }
      options['profile_override'] = p;
    }
    if (!inspection && widget.config != null) {
      widget.config!.erpAnalysisProtocol = Map<String, dynamic>.from(options)
        ..remove('trial_metadata_path');
    }
    return options;
  }

  void _restoreProtocol() {
    final options = widget.config?.erpAnalysisProtocol;
    if (options == null || options.isEmpty) return;
    _task = options['task'] as String? ?? 'Auto';
    _eventSource = options['event_source'] as String? ?? 'auto';
    _regroupEpochs = options['regroup_epochs'] == true;
    _correct = options['correct_only'] != false;
    _regression = options['regression'] == true;
    _deconvolution = options['deconvolution'] == true;
    _decoding = options['decoding'] == true;
    _generalization = options['temporal_generalization'] == true;
    _exportTrials = options['export_trial_measurements'] == true;
    for (final pair in <String, TextEditingController>{
      'bin_ms': _bin,
      'reject_uv': _reject,
      'permutations': _permutations,
      'folds': _folds,
      'decode_shrinkage': _shrinkage,
      'lsqr_tolerance': _lsqrTolerance,
      'lsqr_iterations': _lsqrIterations,
    }.entries) {
      if (options[pair.key] != null) pair.value.text = '${options[pair.key]}';
    }
    if (options['response_min'] is num)
      _rtMin.text = '${(options['response_min'] as num) * 1000}';
    if (options['response_max'] is num)
      _rtMax.text = '${(options['response_max'] as num) * 1000}';
    _profiles
      ..clear()
      ..addAll({
        for (final e in (options['profile_overrides'] as Map? ?? {}).entries)
          e.key.toString(): Map<String, dynamic>.from(e.value as Map),
      });
    final profile = options['profile_override'];
    if (profile is Map) _fillProfile(Map<String, dynamic>.from(profile));
  }

  void _fillProfile(Map<String, dynamic>? p) {
    _profile = p;
    if (p == null) return;
    for (final c in _conditions) {
      c.dispose();
    }
    _conditions.clear();
    final condList = p['conditions'] as List?;
    if (condList != null && condList.isNotEmpty) {
      for (final item in condList) {
        final m = erpMap(item);
        final name = m['name']?.toString() ?? 'Condition';
        final cds = (m['codes'] as List? ?? []).cast<String>();
        final sg = _isPrepared
            ? _savedGroups.where((g) => markerListContains(cds, g)).toList()
            : <String>[];
        _conditions.add(
          ErpConditionConfig(name: name, codes: cds, savedGroups: sg),
        );
      }
    } else {
      final aName = p['a_name']?.toString() ?? 'Class A';
      final bName = p['b_name']?.toString() ?? 'Class B';
      final aCodes = (p['a_codes'] as List? ?? []).cast<String>();
      final bCodes = (p['b_codes'] as List? ?? []).cast<String>();
      final aSaved = _isPrepared
          ? _savedGroups
                .where(
                  (g) => markerListContains(
                    ((p['saved_a_groups'] ?? aCodes) as List).cast<String>(),
                    g,
                  ),
                )
                .toList()
          : <String>[];
      final bSaved = _isPrepared
          ? _savedGroups
                .where(
                  (g) => markerListContains(
                    ((p['saved_b_groups'] ?? bCodes) as List).cast<String>(),
                    g,
                  ),
                )
                .toList()
          : <String>[];
      _conditions.add(
        ErpConditionConfig(name: aName, codes: aCodes, savedGroups: aSaved),
      );
      _conditions.add(
        ErpConditionConfig(name: bName, codes: bCodes, savedGroups: bSaved),
      );

      if (_isPrepared && _savedGroups.length > 2) {
        final assigned = {...aSaved, ...bSaved};
        for (final g in _savedGroups) {
          if (!assigned.contains(g)) {
            _conditions.add(
              ErpConditionConfig(name: g, codes: [g], savedGroups: [g]),
            );
          }
        }
      }
    }
    _componentLabel.text =
        p['component_name'] as String? ?? (p['task'] as String? ?? 'Custom');
    if (_conditions.isNotEmpty) _a.text = _conditions[0].codes.join(', ');
    if (_conditions.length > 1) _b.text = _conditions[1].codes.join(', ');
    _roi.text = ((p['roi'] as List?) ?? const []).join(', ');
    void pair(String key, TextEditingController a, TextEditingController b) {
      final v = erpNumbers(p[key]);
      if (v.length >= 2) {
        a.text = (v[0] * 1000).toStringAsFixed(0);
        b.text = (v[1] * 1000).toStringAsFixed(0);
      }
    }

    pair('epoch', _epoch0, _epoch1);
    pair('baseline', _base0, _base1);
    pair('window', _window0, _window1);
  }

  Future<void> _inspect() async {
    if (_inputs.isEmpty) return;
    setState(() {
      _busy = true;
      _status = 'Reading markers and task suggestions…';
    });
    try {
      final scan = await _service.execute(
        _inputs,
        _options(inspection: true),
        _output.text,
        inspect: true,
      );
      if (!mounted) return;
      setState(() {
        _inspection = scan;
        for (final f in _scanFiles) {
          if (f['subject'] != null)
            _subjects[f['path'] as String] = f['subject'] as String;
          if (f['group'] != null && (f['group'] as String).isNotEmpty) {
            final s = f['subject'] as String;
            if (!_participantGroups.containsKey(s)) {
              _participantGroups[s] = f['group'] as String;
            }
          }
        }
        final profiles = _scanFiles
            .map((f) => erpMap(f['profile']))
            .where((p) => p.isNotEmpty)
            .toList();
        final tasks = profiles.map((p) => p['task']).toSet();
        if (tasks.length == 1) {
          _fillProfile(profiles.first);
        } else if (_task != 'Auto' && erpCorePresets.containsKey(_task)) {
          _fillProfile(Map<String, dynamic>.from(erpCorePresets[_task]!));
        } else {
          _fillProfile(null);
        }
        if ((widget.applyTransferredProtocol ||
                (!widget.batchMode &&
                    (tasks.isEmpty ||
                        (tasks.length == 1 && tasks.first == 'Custom')))) &&
            (widget.config?.erpAnalysisProtocol.isNotEmpty ?? false)) {
          _restoreProtocol();
        }
        _status = _isPrepared
            ? (_profile == null
                  ? 'Saved trial metadata needs attention. Open Recording history or choose a complete signal/metadata pair.'
                  : 'Ready: ${_conditions.length} conditions · ${_roi.text} · ${_window0.text}–${_window1.text} ms')
            : 'Review suggested classes and timing before running. ${_scanFiles.where((f) => f['error'] != null).length} input(s) need attention.';
      });
    } catch (e) {
      if (mounted) setState(() => _status = 'Marker inspection failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static Map<String, dynamic> mergeErpResults(
    List<Map<String, dynamic>> resultsList,
  ) {
    if (resultsList.isEmpty) return {};
    if (resultsList.length == 1) return resultsList.first;

    final allFiles = <Map<String, dynamic>>[];
    final seenPaths = <String>{};
    final allFailures = <Map<String, dynamic>>[];

    for (final res in resultsList) {
      final files = ((res['files'] as List?) ?? []).map(erpMap);
      for (final f in files) {
        final p = f['path']?.toString() ?? '';
        if (p.isNotEmpty && !seenPaths.contains(p)) {
          seenPaths.add(p);
          allFiles.add(f);
        } else if (p.isEmpty) {
          allFiles.add(f);
        }
      }
      final fails = ((res['failures'] as List?) ?? []).map(erpMap);
      allFailures.addAll(fails);
    }

    final tasks =
        allFiles.map((f) => f['task']?.toString() ?? 'Custom').toSet();
    final mergedGroups = <Map<String, dynamic>>[];

    for (final task in tasks) {
      final taskFiles = allFiles
          .where((f) => (f['task']?.toString() ?? 'Custom') == task)
          .toList();
      if (taskFiles.isEmpty) continue;

      final first = taskFiles.first;
      final times = erpNumbers(first['times']);
      final nTimes = times.length;
      final labels = (first['labels'] as List? ?? []).cast<String>();
      final conditionNames =
          (first['condition_names'] as List? ?? []).cast<String>();

      final subjects = taskFiles
          .map((f) => f['subject']?.toString() ?? 'subj')
          .toSet()
          .toList();

      final condWaves = <String, List<double>>{};
      final condSems = <String, List<double>>{};
      for (final cond in conditionNames) {
        final subWaves = <List<double>>[];
        for (final f in taskFiles) {
          final cw = f['condition_waves'];
          if (cw is Map && cw[cond] != null) {
            subWaves.add(erpNumbers(cw[cond]));
          }
        }
        if (subWaves.isNotEmpty) {
          final avgWave = List<double>.filled(nTimes, 0.0);
          for (var t = 0; t < nTimes; t++) {
            var sum = 0.0;
            var count = 0;
            for (final w in subWaves) {
              if (t < w.length) {
                sum += w[t];
                count++;
              }
            }
            avgWave[t] = count > 0 ? sum / count : 0.0;
          }
          condWaves[cond] = avgWave;

          final semWave = List<double>.filled(nTimes, 0.0);
          if (subWaves.length > 1) {
            for (var t = 0; t < nTimes; t++) {
              var sumSq = 0.0;
              var count = 0;
              for (final w in subWaves) {
                if (t < w.length) {
                  final diff = w[t] - avgWave[t];
                  sumSq += diff * diff;
                  count++;
                }
              }
              if (count > 1) {
                final variance = sumSq / (count - 1);
                semWave[t] = math.sqrt(variance / count);
              }
            }
          }
          condSems[cond] = semWave;
        }
      }

      final aWaves = taskFiles
          .map((f) => erpNumbers(f['a']))
          .where((w) => w.length == nTimes)
          .toList();
      final bWaves = taskFiles
          .map((f) => erpNumbers(f['b']))
          .where((w) => w.length == nTimes)
          .toList();
      final diffWaves = taskFiles
          .map((f) => erpNumbers(f['difference']))
          .where((w) => w.length == nTimes)
          .toList();

      List<double> avgA = List<double>.filled(nTimes, 0.0);
      List<double> avgB = List<double>.filled(nTimes, 0.0);
      List<double> avgDiff = List<double>.filled(nTimes, 0.0);
      List<double> semDiff = List<double>.filled(nTimes, 0.0);

      if (aWaves.isNotEmpty) {
        for (var t = 0; t < nTimes; t++) {
          avgA[t] =
              aWaves.map((w) => w[t]).reduce((x, y) => x + y) / aWaves.length;
        }
      }
      if (bWaves.isNotEmpty) {
        for (var t = 0; t < nTimes; t++) {
          avgB[t] =
              bWaves.map((w) => w[t]).reduce((x, y) => x + y) / bWaves.length;
        }
      }
      if (diffWaves.isNotEmpty) {
        for (var t = 0; t < nTimes; t++) {
          avgDiff[t] =
              diffWaves.map((w) => w[t]).reduce((x, y) => x + y) /
              diffWaves.length;
        }
        if (diffWaves.length > 1) {
          for (var t = 0; t < nTimes; t++) {
            final m = avgDiff[t];
            final sumSq = diffWaves
                .map((w) => (w[t] - m) * (w[t] - m))
                .reduce((x, y) => x + y);
            semDiff[t] = math.sqrt(
              sumSq / ((diffWaves.length - 1) * diffWaves.length),
            );
          }
        }
      }

      final channelConds = <String, List<List<double>>>{};
      for (final cond in conditionNames) {
        final chGrids = <List<List<double>>>[];
        for (final f in taskFiles) {
          final cc = f['channel_conditions'];
          if (cc is Map && cc[cond] is List) {
            final list2d = (cc[cond] as List).map(erpNumbers).toList();
            if (list2d.isNotEmpty) chGrids.add(list2d);
          }
        }
        if (chGrids.isNotEmpty) {
          final nCh = chGrids.first.length;
          final avgGrid = List.generate(nCh, (ch) {
            return List.generate(nTimes, (t) {
              var sum = 0.0;
              var cnt = 0;
              for (final g in chGrids) {
                if (ch < g.length && t < g[ch].length) {
                  sum += g[ch][t];
                  cnt++;
                }
              }
              return cnt > 0 ? sum / cnt : 0.0;
            });
          });
          channelConds[cond] = avgGrid;
        }
      }

      List<double> avgTopoForKey(String key) {
        final topos = taskFiles
            .map((f) => erpNumbers(f[key]))
            .where((v) => v.isNotEmpty)
            .toList();
        if (topos.isEmpty) return [];
        final nCh = topos.first.length;
        return List.generate(nCh, (ch) {
          var sum = 0.0;
          var cnt = 0;
          for (final td in topos) {
            if (ch < td.length) {
              sum += td[ch];
              cnt++;
            }
          }
          return cnt > 0 ? sum / cnt : 0.0;
        });
      }

      final avgTopoA = avgTopoForKey('topo_a');
      final avgTopoB = avgTopoForKey('topo_b');
      final avgTopoDiff = avgTopoForKey('topo_difference');

      final profile = erpMap(first['profile']);
      final win = erpNumbers(profile['window']);
      final pol = (profile['polarity'] as num?)?.toDouble() ?? 1.0;
      final grandDiffMeas = win.length == 2
          ? reviewMeasures(times, avgDiff, win[0], win[1], pol)
          : <String, double?>{};

      final grandCondMeas = <String, Map<String, double?>>{};
      for (final cond in conditionNames) {
        if (condWaves[cond] != null && win.length == 2) {
          grandCondMeas[cond] = reviewMeasures(
            times,
            condWaves[cond]!,
            win[0],
            win[1],
            pol,
          );
        }
      }

      mergedGroups.add({
        'task': task,
        'component_name': task,
        'times': times,
        'bin_times': first['bin_times'] ?? [],
        'n_files': taskFiles.length,
        'n_subjects': subjects.length,
        'subjects': subjects,
        'labels': labels,
        'a': avgA,
        'b': avgB,
        'difference': avgDiff,
        'sem_difference': semDiff,
        'condition_names': conditionNames,
        'condition_waves': condWaves,
        'condition_sems': condSems,
        'channel_conditions': channelConds,
        'gfp_a': first['gfp_a'] ?? [],
        'gfp_b': first['gfp_b'] ?? [],
        'topo_a': avgTopoA,
        'topo_b': avgTopoB,
        'topo_difference': avgTopoDiff,
        'topo_p_fwer': [],
        'topo_t': [],
        'spatiotemporal_p_fwer': [],
        'spatiotemporal_t': [],
        'statistics': first['statistics'] ?? [],
        'profile': profile,
        'grand_difference_measurements': grandDiffMeas,
        'grand_condition_measurements': grandCondMeas,
        'warning': '',
      });
    }

    return {
      'schema': 'ccs-erp-workbench-v1',
      'output': resultsList.first['output'] ?? '',
      'options': resultsList.first['options'] ?? {},
      'files': allFiles,
      'groups': mergedGroups,
      'failures': allFailures,
    };
  }

  void _syncStateFromLoadedErpResults(Map<String, dynamic> merged) {
    final files = (merged['files'] as List? ?? const []).map(erpMap).toList();
    _paths
      ..clear()
      ..addAll(files.map((f) => '${f['path'] ?? ''}').where((path) => path.isNotEmpty).toSet());
    _subjects.clear();
    _participantGroups.clear();
    _fileFactors.clear();
    _factorNames.clear();
    _excludedFactorFiles.clear();
    _excludedLevelsByFactor.clear();
    _primaryGroupFactor = null;
    _erpSplitByFactor = null;
    _resultsGroupFilter = null;
    _inspection = null;
    _waveformCache = null;
    _previewInputKey = null;
    _reviewedAverage = null;
    _differenceA = null;
    _differenceB = null;
    _task = merged['options'] is Map
        ? '${(merged['options'] as Map)['task'] ?? 'Auto'}'
        : 'Auto';

    for (final f in files) {
      final path = '${f['path'] ?? ''}';
      final subject = '${f['subject'] ?? ''}';
      if (path.isNotEmpty && subject.isNotEmpty) _subjects[path] = subject;
      final session = '${f['session'] ?? ''}'.trim();
      if (path.isNotEmpty && session.isNotEmpty) {
        _fileFactors[path] = {'Session': session};
      }
      final group = '${f['group'] ?? ''}'.trim();
      if (subject.isNotEmpty && group.isNotEmpty) {
        _participantGroups.putIfAbsent(subject, () => group);
      }
    }
    if (files.isNotEmpty) {
      final first = files.first;
      final rawProf = first['profile'];
      if (rawProf is Map) {
        final prof = Map<String, dynamic>.from(rawProf);
        if ((prof['roi'] as List? ?? const []).isEmpty && first['roi'] is List) {
          prof['roi'] = first['roi'];
        }
        if ((prof['window'] as List? ?? const []).length < 2 &&
            first['window'] is List &&
            (first['window'] as List).length >= 2) {
          prof['window'] = first['window'];
        }
        _fillProfile(prof);
      }
      final rawSpecs =
          (first['component_specs'] as List?) ??
          (rawProf is Map ? rawProf['components'] as List? : null);
      if (rawSpecs != null && rawSpecs.length >= 2) {
        _components
          ..clear()
          ..addAll([
            for (var i = 0; i < rawSpecs.length; i++)
              if (rawSpecs[i] is Map)
                ErpComponentSpec.fromJson(
                  Map<String, dynamic>.from(rawSpecs[i] as Map),
                  index: i,
                ),
          ]);
      } else {
        _components.clear();
      }
      if ((_roi.text.trim().isEmpty || _window0.text.trim().isEmpty) &&
          first['component_measurements'] is List &&
          (first['component_measurements'] as List).isNotEmpty) {
        final cm = erpMap((first['component_measurements'] as List).first);
        if (_roi.text.trim().isEmpty && cm['roi'] is List) {
          _roi.text = (cm['roi'] as List).join(', ');
        }
        final win = erpNumbers(cm['window']);
        if (win.length >= 2) {
          _window0.text = (win[0] * 1000.0).toStringAsFixed(0);
          _window1.text = (win[1] * 1000.0).toStringAsFixed(0);
        }
      }
    }
    if (_fileFactors.isNotEmpty) _factorNames.add('Session');
    if (_availableSplitFactors(files).contains('Session')) {
      _erpSplitByFactor = 'Session';
    }
    _storeWaveformCache(files);
  }

  Future<void> _openResult() async {
    final picked = await pickFilteredFiles(
      context,
      dialogTitle: 'Open saved ERP analyses from one or more folders',
      type: FileType.custom,
      allowedExtensions: ['ccserp', 'json'],
      allowMultiple: true,
    );
    if (picked == null || picked.files.isEmpty || !mounted) return;
    try {
      final validFiles = picked.files
          .where((f) => f.path != null)
          .map((f) => f.path!)
          .toList();
      if (validFiles.isEmpty) return;

      final resultsList = <Map<String, dynamic>>[];
      for (final path in validFiles) {
        final content = await File(path).readAsString();
        final val = Map<String, dynamic>.from(jsonDecode(content) as Map);
        if (val['schema'] == 'ccs-erp-workbench-v1') {
          resultsList.add(val);
        }
      }

      if (resultsList.isEmpty) {
        throw const FormatException(
          'No valid ccs-erp-workbench-v1 ERP results found in selected file(s).',
        );
      }

      final merged = mergeErpResults(resultsList);
      if (!mounted) return;
      setState(() {
        _result = merged;
        _syncStateFromLoadedErpResults(merged);
        _batchActiveStage = 3;
        _component = _groups.isEmpty ? '' : _groups.first['task'] as String;
        _file = null;
        _output.text = File(validFiles.first).parent.path;
        final nF = (merged['files'] as List? ?? []).length;
        _status =
            'Loaded $nF recording(s) across ${resultsList.length} ERP result file(s).';
      });
    } catch (e) {
      if (mounted) setState(() => _status = '$e');
    }
  }

  Future<void> _openResultFolder({String? directory}) async {
    final dirPath = directory ?? await pickDirectorySafe(
      dialogTitle: 'Open an ERP analysis or a parent folder of sessions',
      currentDirectory: _output.text,
      fallbackFilePath: _paths.firstOrNull,
    );
    if (dirPath == null || !mounted) return;
    // Group models use the compact measurement table, not saved waveforms.
    final tables = <String>[];
    for (final folder in [Directory(dirPath), Directory('$dirPath/Group_Statistics'), Directory('$dirPath/Details/Group_Statistics')]) {
      if (!await folder.exists()) continue;
      await for (final entry in folder.list(followLinks: false)) {
        if (entry is File && entry.path.endsWith('_conditions_group_input.csv')) {
          tables.add(entry.path);
        }
      }
    }
    tables.sort();
    if (!mounted) return;
    if (tables.isNotEmpty) {
      final choice = await showDialog<String>(context: context, builder: (ctx) => SimpleDialog(
        title: const Text('What would you like to open?'),
        children: [
          const Padding(padding: EdgeInsets.all(16), child: Text('Group statistics only needs the measurement table. Waveform viewing loads the larger saved ERP files.')),
          for (final table in tables) SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, table),
            child: Text('Group statistics (fast) — ${File(table).uri.pathSegments.last}'),
          ),
          SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 'waveforms'), child: const Text('Load full ERP waveforms')),
          SimpleDialogOption(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        ],
      ));
      if (choice == null || !mounted) return;
      if (choice != 'waveforms') {
        await Navigator.of(context).push(MaterialPageRoute(builder: (_) => Scaffold(
          appBar: AppBar(title: const Text('ERP group analysis')),
          body: GroupStatisticsWorkbench(initialCsvPath: choice),
        )));
        return;
      }
    }
    setState(() {
      _busy = true;
      _status = 'Scanning $dirPath for saved ERP results…';
    });
    try {
      final dir = Directory(dirPath);
      Future<List<String>> savedFiles(Directory folder) async {
        if (!await folder.exists()) return [];
        final paths = await folder.list(followLinks: false).where((entry) {
          final name = entry.path.toLowerCase();
          return entry is File && (name.endsWith('.ccserp') ||
              (name.endsWith('.json') && name.contains('erp_results')));
        }).map((entry) => entry.path).toList();
        return paths..sort();
      }

      var candidates = await savedFiles(dir);
      var folderSessions = false;
      if (candidates.isEmpty) {
        candidates = await savedFiles(Directory('$dirPath/Details/Recordings'));
      }

      if (candidates.isEmpty) {
        final sessions = <String>[];
        await for (final child in dir.list(followLinks: false)) {
          if (child is! Directory || child.uri.pathSegments.contains('Details')) continue;
          for (final name in ['erp_results.ccserp', 'erp_results.json']) {
            final analysis = File('${child.path}/$name');
            if (await analysis.exists()) {
              sessions.add(analysis.path);
              break;
            }
          }
        }
        candidates = sessions..sort();
        folderSessions = sessions.isNotEmpty;
      }

      if (candidates.isEmpty) {
        if (mounted) {
          setState(
            () => _status =
                'No saved ERP waveforms (.ccserp or erp_results.json) found in $dirPath. '
                'Measurement CSVs and PDF reports cannot restore waveform plots. '
                'Load the original saved waveform files, or recreate averages from the cleaned EEG using the original event mapping and trial settings.',
          );
        }
        return;
      }

      var paths = candidates;
      final perFile = candidates.where((p) {
        final name = p.split(RegExp(r'[\\/]')).last.toLowerCase();
        return name != 'erp_results.ccserp' && name != 'erp_results.json';
      }).toList();
      if (perFile.isNotEmpty) {
        paths = perFile;
      }

      final port = ReceivePort();
      _folderPort = port;
      _folderLoader = await Isolate.spawn(_loadErpFolderWorker, (
        port.sendPort,
        paths,
        folderSessions,
      ));
      Map<String, dynamic>? completed;
      await for (final message in port) {
        final event = Map<String, dynamic>.from(message as Map);
        if (!mounted || event['cancelled'] == true) {
          if (mounted)
            setState(() => _status = 'ERP folder loading cancelled.');
          return;
        }
        if (event.containsKey('progress')) {
          setState(() {
            _progress = (event['progress'] as double) * .95;
            _status = _progress >= .95
                ? 'Merging saved ERP results…'
                : 'Loading saved ERP results: ${(event['progress'] * paths.length).round()} / ${paths.length} file(s)…';
          });
        } else {
          completed = event;
          break;
        }
      }
      if (completed == null || !mounted) return;
      if (completed.containsKey('error'))
        throw StateError(completed['error'].toString());
      final merged = Map<String, dynamic>.from(completed['merged'] as Map);
      final loadedCount = completed['loadedFiles'] as int;
      if (merged.isEmpty) {
        setState(() => _status = 'No valid ERP results in $dirPath');
        return;
      }
      setState(() {
        _result = merged;
        _syncStateFromLoadedErpResults(merged);
        _batchActiveStage = 3;
        _component = _groups.isEmpty ? '' : _groups.first['task'] as String;
        _file = null;
        _output.text = dirPath;
        final nF = (merged['files'] as List? ?? []).length;
        _status =
            'Loaded $nF recording(s) from $loadedCount ERP file(s) in $dirPath.';
      });
    } catch (e) {
      if (mounted) setState(() => _status = 'Error loading ERP folder: $e');
    } finally {
      _folderLoader?.kill(priority: Isolate.immediate);
      _folderLoader = null;
      _folderPort?.close();
      _folderPort = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addFolder({bool replaceInputs = false}) async {
    final directory = await FilePicker.getDirectoryPath();
    if (directory == null || !mounted) return;
    try {
      final allFiles = discoverErpRecordings(directory, firstSubjects: 0);
      if (allFiles.isEmpty) {
        final saved = !await Directory(directory)
            .list(followLinks: false)
            .where(
              (entry) =>
                  entry is File &&
                  (entry.path.toLowerCase().endsWith('.ccserp') ||
                      entry.path.endsWith('erp_results.json')),
            )
            .isEmpty;
        if (!mounted) return;
        if (saved) {
          final open = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('Saved ERP results found'),
              content: const Text(
                'Measure ERP needs EEG recordings or saved epochs. This folder contains completed ERP results. Open Results & groups to plot or compare them.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('Open Results & groups'),
                ),
              ],
            ),
          );
          if (open == true && mounted)
            await _openResultFolder(directory: directory);
        } else {
          setState(
            () => _status =
                'No EEG recordings or saved epochs found in $directory. Completed .ccserp results belong in Results & groups.',
          );
        }
        return;
      }
      final limit = int.tryParse(_limit.text) ?? 0;
      final selection = await BatchFileSelectionDialog.show(
        context,
        initialFiles: allFiles,
        rootDirectory: directory,
        existingPaths: _paths,
        initialSubjectLimit: limit,
        title: 'Select Recordings from Folder',
      );
      if (selection == null || !mounted) return;
      setState(() {
        if (replaceInputs || selection.replaceExisting) {
          _inspection = null; _waveformCache = null;
          _subjects.clear(); _participantGroups.clear(); _fileFactors.clear();
          _excludedFactorFiles.clear(); _excludedLevelsByFactor.clear(); _factorNames.clear(); _primaryGroupFactor = null;
          _paths
            ..clear()
            ..addAll(selection.selectedFiles);
        } else {
          for (final p in selection.selectedFiles) {
            if (!_paths.contains(p)) _paths.add(p);
          }
        }
        _result = null;
      });
      await _inspect();
    } catch (e) {
      if (mounted) setState(() => _status = '$e');
    }
  }

  Future<void> _openUnfoldSim() async {
    final simPath = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const UnfoldSimStudio()),
    );
    if (simPath != null && mounted) {
      if (widget.batchMode) {
        setState(() {
          if (!_paths.contains(simPath)) _paths.add(simPath);
          _result = null;
        });
        await _inspect();
      } else {
        setState(() {
          _paths
            ..clear()
            ..add(simPath);
          _result = null;
        });
        await _inspect();
      }
    }
  }

  Future<void> _addFiles() async {
    final picked = await pickFilteredFiles(
      context,
      allowMultiple: true,
      type: FileType.custom,
      allowedExtensions: ['edf', 'fif', 'ccseeg', 'json'],
      recordingsOnly: true,
    );
    if (picked == null || !mounted) return;
    setState(() {
      for (final f in picked.files) {
        if (f.path != null && !_paths.contains(f.path)) _paths.add(f.path!);
      }
      _result = null;
    });
    await _inspect();
  }

  void _clearAllBatchErp() {
    setState(() {
      _prepFiles.clear();
      _paths.clear();
      _subjects.clear();
      _fileFactors.clear();
      _participantGroups.clear();
      _excludedFactorFiles.clear();
      _excludedLevelsByFactor.clear();
      _factorNames.clear();
      _primaryGroupFactor = null;
      _inspection = null;
      _result = null;
      _waveformCache = null;
      _components.clear();
      _file = null;
      _component = '';
      _resultsGroupFilter = null;
      _focusedGridChannel = null;
      _lazySubjectRecording = null;
      _lazySubjectPath = null;
      _lazyRecBusy = false;
      _fillProfile(null);
      _batchActiveStage = 0;
      _status = 'Cleared all batch files and ERP results.';
    });
  }

  List<ErpComponentSpec> _activeComponents() {
    final roi = _roi.text
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    final w0 = double.tryParse(_window0.text) ?? 250.0;
    final w1 = double.tryParse(_window1.text) ?? 500.0;
    final pol = (_profile?['polarity'] as num?)?.toDouble() ?? 1.0;
    if (_components.length >= 2) {
      return List<ErpComponentSpec>.from(_components);
    }
    if (_components.length == 1) {
      return [
        _components.first.copyWith(
          windowStartMs: math.min(w0, w1),
          windowEndMs: math.max(w0, w1),
          polarity: pol < 0 ? -1.0 : 1.0,
          roiChannels: roi.isEmpty ? _components.first.roiChannels : roi,
        ),
      ];
    }
    final rawName = _componentLabel.text.trim();
    final taskName = _profile?['task']?.toString() ?? 'Custom';
    return [
      ErpComponentSpec(
        name: rawName.isNotEmpty
            ? rawName
            : (taskName == 'Custom' ? 'Component' : taskName),
        windowStartMs: math.min(w0, w1),
        windowEndMs: math.max(w0, w1),
        polarity: pol < 0 ? -1.0 : 1.0,
        roiChannels: roi.isEmpty ? const ['Cz'] : roi,
      ),
    ];
  }

  String _waveformCacheKey() {
    final condSig = _conditions
        .map(
          (c) =>
              '${c.name}:${_isPrepared ? c.savedGroups.join("+") : c.codesController.text.trim()}',
        )
        .join('|');
    final pair = _comparisonOrderedConditions().take(2).map((c) => c.nameController.text).join('|');
    return '$pair|$_task|$_eventSource|$_regroupEpochs|$_correct|${_reject.text.trim()}|$_isPrepared|$condSig';
  }

  bool _cacheCoversInputs(List<Map<String, dynamic>> inputs) {
    final cache = _waveformCache;
    if (cache == null || cache.cacheKey != _waveformCacheKey()) return false;
    final cachedPaths = {for (final f in cache.files) '${f['path'] ?? ''}'};
    return inputs.every((inp) => cachedPaths.contains('${inp['path'] ?? ''}'));
  }

  void _storeWaveformCache(List<Map<String, dynamic>> files) {
    if (files.isEmpty) return;
    final key = _waveformCacheKey();
    final existing = _waveformCache?.cacheKey == key
        ? _waveformCache!.files
        : const <Map<String, dynamic>>[];
    final byPath = <String, Map<String, dynamic>>{
      for (final f in existing)
        if ('${f['path'] ?? ''}'.isNotEmpty) '${f['path']}': f,
      for (final f in files)
        if ('${f['path'] ?? ''}'.isNotEmpty) '${f['path']}': f,
    };
    _waveformCache = ErpWaveformCache(
      cacheKey: key,
      files: byPath.values.toList(),
      cachedAt: DateTime.now(),
      epochStartMs: double.tryParse(_epoch0.text),
      epochEndMs: double.tryParse(_epoch1.text),
      baselineStartMs: double.tryParse(_base0.text),
      baselineEndMs: double.tryParse(_base1.text),
    );
  }

  Future<void> _writeComponentMeasurementsCsv(
    Map<String, dynamic> result,
    String outDir,
  ) async {
    if (outDir.isEmpty) return;
    await Directory(outDir).create(recursive: true);
    String csvCell(dynamic v) => '"${'$v'.replaceAll('"', '""')}"';
    final files = ((result['files'] as List?) ?? []).map(erpMap).toList();
    final sb = StringBuffer(
      'subject,group,task,file,component,roi,window_start_ms,window_end_ms,polarity,condition,n_trials,mean_uv,signed_auc_uv_s,positive_auc_uv_s,negative_auc_uv_s,peak_amplitude_uv,peak_latency_s,fractional_area_latency_s,fractional_peak_latency_s\n',
    );
    for (final f in files) {
      final subj = '${f['subject'] ?? ''}';
      final grp = (_participantGroups[subj] ?? '${f['group'] ?? ''}').trim();
      final task = '${f['task'] ?? ''}';
      final path = '${f['path'] ?? ''}';
      final compRows = (f['component_measurements'] as List?) ?? const [];
      for (final rawCm in compRows) {
        final cm = erpMap(rawCm);
        final win = erpNumbers(cm['window']);
        final w0Ms = win.isNotEmpty ? (win.first * 1000.0).round() : 0;
        final w1Ms = win.length > 1 ? (win[1] * 1000.0).round() : w0Ms;
        final roiList = (cm['roi'] as List? ?? const []).join(' ');
        final m = erpMap(cm['measures']);
        sb.writeln(
          [
            csvCell(subj),
            csvCell(grp.isEmpty ? 'Unknown' : grp),
            csvCell(task),
            csvCell(path),
            csvCell(cm['component'] ?? ''),
            csvCell(roiList),
            w0Ms,
            w1Ms,
            cm['polarity'] ?? 1,
            csvCell(cm['condition'] ?? ''),
            cm['n_trials'] ?? 0,
            m['mean'] ?? '',
            m['signed_auc'] ?? '',
            m['positive_auc'] ?? '',
            m['negative_auc'] ?? '',
            m['peak_amplitude'] ?? '',
            m['peak_latency'] ?? '',
            m['fractional_area_latency'] ?? '',
            m['fractional_peak_latency'] ?? '',
          ].join(','),
        );
      }
    }
    await File(
      '$outDir${Platform.pathSeparator}erp_component_measurements.csv',
    ).writeAsString(sb.toString());
  }

  Future<void> _runStage4PostActions(
    Map<String, dynamic> result,
    String outDir,
  ) async {
    if (outDir.isEmpty) return;
    await Directory(outDir).create(recursive: true);
    if (_stage4ExportComponentCsv) {
      await _writeComponentMeasurementsCsv(result, outDir);
    }
    final files = ((result['files'] as List?) ?? []).map(erpMap).toList();
    final groups = ((result['groups'] as List?) ?? []).map(erpMap).toList();
    if (_stage4ExportGaWaves && groups.isNotEmpty) {
      final g = groups.firstWhere(
        (e) => e['task'] == _component,
        orElse: () => groups.first,
      );
      final times = erpNumbers(g['times']);
      final condNames = (g['condition_names'] as List? ?? const [])
          .map((e) => '$e')
          .toList();
      final condWaves = erpMap(g['condition_waves']);
      final diff = erpNumbers(g['difference']);
      final cols = [
        'time_ms',
        for (final c in condNames) c,
        if (diff.isNotEmpty) 'B_minus_A',
      ];
      final sb = StringBuffer('${cols.join(',')}\n');
      for (var t = 0; t < times.length; t++) {
        final row = <String>[(times[t] * 1000.0).toStringAsFixed(2)];
        for (final c in condNames) {
          final w = erpNumbers(condWaves[c]);
          row.add(t < w.length ? w[t].toStringAsFixed(6) : '');
        }
        if (diff.isNotEmpty) {
          row.add(t < diff.length ? diff[t].toStringAsFixed(6) : '');
        }
        sb.writeln(row.join(','));
      }
      await File(
        '$outDir${Platform.pathSeparator}erp_grand_average_waveforms.csv',
      ).writeAsString(sb.toString());
    }
    if (_stage4ExportSvg && files.isNotEmpty && groups.isNotEmpty) {
      final g = groups.firstWhere(
        (e) => e['task'] == _component,
        orElse: () => groups.first,
      );
      final condNames = (g['condition_names'] as List? ?? const [])
          .map((e) => '$e')
          .where((e) => e.isNotEmpty)
          .toList();
      final prof = erpMap(g['profile']);
      final roi = (prof['roi'] as List? ?? const ['Cz'])
          .map((e) => '$e')
          .where((e) => e.isNotEmpty)
          .toList();
      final grpSet = <String>{};
      for (final f in files) {
        if (_excludedFactorFiles.contains('${f['path'] ?? ''}')) continue;
        final s = '${f['subject'] ?? ''}';
        final label = (_participantGroups[s] ?? '${f['group'] ?? ''}').trim();
        grpSet.add(label.isEmpty ? 'Unknown' : label);
      }
      final grpList = grpSet.toList()..sort();
      final compDefs = [
        for (final c in _activeComponents())
          ErpComponentDef(
            name: c.name,
            startMs: c.windowStartMs,
            endMs: c.windowEndMs,
            polarity: c.polarity,
            calloutElectrode:
                c.roiChannels.isNotEmpty ? c.roiChannels.first : 'Cz',
          ),
      ];
      if (condNames.isNotEmpty &&
          roi.isNotEmpty &&
          grpList.isNotEmpty &&
          compDefs.isNotEmpty) {
        final fig1Svg = generateWaveformGridSvg(
          files: files,
          groups: grpList,
          participantGroups: _participantGroups,
          fileFactors: _fileFactors,
          conditions: condNames,
          electrodes: roi,
          components: compDefs,
          negativeUp: _negativeUp,
          monochrome: false,
          showSem: true,
          showCallouts: true,
        );
        await File(
          '$outDir${Platform.pathSeparator}erp_figure_1_waveforms.svg',
        ).writeAsString(fig1Svg);
        final fig3Svg = generateInteractionPlotSvg(
          files: files,
          groups: grpList,
          participantGroups: _participantGroups,
          fileFactors: _fileFactors,
          conditions: condNames,
          electrodes: roi,
          component: compDefs.first,
          metric: 'mean',
          monochrome: false,
        );
        await File(
          '$outDir${Platform.pathSeparator}erp_figure_3_interaction.svg',
        ).writeAsString(fig3Svg);
      }
    }
    await organizeErpAnalysisOutput(outDir, result);
    if (_stage4AutoOpenStats && mounted && _component.isNotEmpty) {
      await _groupModels(difference: false);
    }
  }

  Future<void> _fastRecomputeFromCache({String? reason}) async {
    final cache = _waveformCache;
    if (cache == null || cache.files.isEmpty) return;
    final sw = Stopwatch()..start();
    final activeTask = _component.isNotEmpty
        ? _component
        : (_profile?['task']?.toString() ?? 'Custom');
    final comps = _activeComponents();
    final recomputed = ErpCacheRecompute.recomputeErpResultsFromCache(
      cachedFiles: cache.files,
      task: activeTask,
      components: comps,
      participantGroups: _participantGroups,
      excludedFiles: _excludedFactorFiles,
      viewEpochStartMs: double.tryParse(_epoch0.text),
      viewEpochEndMs: double.tryParse(_epoch1.text),
      baselineStartMs: double.tryParse(_base0.text),
      baselineEndMs: double.tryParse(_base1.text),
    );
    sw.stop();
    if (!mounted) return;
    setState(() {
      _result = recomputed;
      _component = _groups.isEmpty
          ? activeTask
          : '${_groups.first['task'] ?? activeTask}';
      if (_file != null &&
          (_excludedFactorFiles.contains(_file) ||
              !_results.any((f) => f['path'] == _file))) {
        _file = null;
      }
      _status =
          '${reason ?? 'Recomputed'} from cache in ${sw.elapsedMilliseconds} ms (${_results.length} active file(s), ${comps.length} component(s)).';
    });
    final outDir = _output.text.trim();
    if (outDir.isNotEmpty) {
      await _writeComponentMeasurementsCsv(recomputed, outDir);
      await organizeErpAnalysisOutput(outDir, recomputed);
    }
  }

  Future<bool> _openFactorGroupingDesigner(List<String> candidatePaths) async {
    if (candidatePaths.isEmpty) return false;
    final res = await FactorGroupingDesignerDialog.show(
      context,
      filePaths: candidatePaths,
      initialFileFactors: {
        for (final p in candidatePaths)
          p: {
            if (_subjects[p] != null) 'Subject': _subjects[p]!,
            ...?_fileFactors[p],
          },
      },
      initialParticipantGroups: _participantGroups,
      initialExcludedFiles: _excludedFactorFiles,
      initialPrimaryGroupFactor: _primaryGroupFactor,
    );
    if (res == null || !mounted) return false;
    setState(() {
      _fileFactors
        ..clear()
        ..addAll(res.fileFactors);
      _excludedFactorFiles
        ..clear()
        ..addAll(res.excludedFiles);
      _factorNames
        ..clear()
        ..addAll(res.factorNames);
      _participantGroups
        ..clear()
        ..addAll(res.participantGroups);
      for (final entry in res.fileFactors.entries) {
        final subject = entry.value['Subject']?.trim();
        if (subject != null && subject.isNotEmpty)
          _subjects[entry.key] = subject;
      }
      _primaryGroupFactor = res.primaryGroupFactor;
      _excludedLevelsByFactor
        ..clear()
        ..addAll(res.excludedLevelsByFactor);
      final pgf = _primaryGroupFactor;
      if (pgf != null && pgf.isNotEmpty) {
        final distinct = <String>{
          for (final p in candidatePaths)
            if (!res.excludedFiles.contains(p))
              if ((res.fileFactors[p]?[pgf] ?? '').trim().isNotEmpty)
                res.fileFactors[p]![pgf]!.trim(),
        };
        if (distinct.length >= 2) {
          _erpSplitByFactor = pgf;
        }
      }
      if (_resultsGroupFilter != null &&
          !_participantGroups.values.contains(_resultsGroupFilter)) {
        _resultsGroupFilter = null;
      }
      _status =
          'Configured ${res.factorNames.length} factor(s) across ${candidatePaths.length - res.excludedFiles.length} active file(s).';
    });
    if (_waveformCache != null && _result != null) {
      await _fastRecomputeFromCache(reason: 'Updated groups & exclusions');
    }
    return true;
  }

  List<String> _availableSplitFactors(List<Map<String, dynamic>> current) {
    final levelSets = <String, Set<String>>{};
    for (final f in current) {
      final path = '${f['path'] ?? ''}';
      final fMap = _fileFactors[path];
      if (fMap != null) {
        for (final entry in fMap.entries) {
          if (entry.key == 'Subject') continue;
          final val = entry.value.trim();
          if (val.isNotEmpty) {
            levelSets.putIfAbsent(entry.key, () => {}).add(val);
          }
        }
      }
      final subj = '${f['subject'] ?? ''}';
      final grp = (_participantGroups[subj] ?? '${f['group'] ?? ''}').trim();
      if (grp.isNotEmpty) {
        levelSets.putIfAbsent('Group', () => {}).add(grp);
      }
    }
    return [
      for (final entry in levelSets.entries)
        if (entry.value.length >= 2) entry.key,
    ];
  }

  ErpConditionConfig? _differenceA;
  ErpConditionConfig? _differenceB;
  String? _reviewedAverage;
  String? _previewInputKey;

  List<ErpConditionConfig> _comparisonOrderedConditions() {
    final valid = _validConditions;
    if (!valid.contains(_differenceA) || !valid.contains(_differenceB) ||
        identical(_differenceA, _differenceB)) return valid;
    return [
      _differenceA!, _differenceB!,
      ...valid.where((condition) =>
          condition != _differenceA && condition != _differenceB),
    ];
  }

  String _averageReviewKey() =>
      '${_waveformCacheKey()}|${_selectedPaths.join("|")}|${_epoch0.text}|${_epoch1.text}|${_base0.text}|${_base1.text}';

  Widget _differencePicker() {
    final choices = _validConditions;
    if (choices.length < 2 || _task == 'Auto') return const SizedBox.shrink();
    final ordered = _comparisonOrderedConditions();
    return Wrap(
      spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        const Text('Difference (B − A)'),
        for (final index in [1, 0])
          SizedBox(width: 190, child: DropdownButton<ErpConditionConfig>(
            isExpanded: true,
            value: ordered[index],
            items: [
              for (final condition in choices)
                DropdownMenuItem(value: condition,
                  child: Text(condition.nameController.text.trim(), overflow: TextOverflow.ellipsis)),
            ],
            onChanged: _busy ? null : (choice) {
              if (choice == null) return;
              setState(() {
                if (index == 0) {
                  _differenceA = choice;
                  _differenceB = choice == ordered[1] ? ordered[0] : ordered[1];
                } else {
                  _differenceB = choice;
                  _differenceA = choice == ordered[0] ? ordered[1] : ordered[0];
                }
              });
            },
          )),
      ],
    );
  }

  Future<void> _openGrandAverageLocalizer() async {
    final candidatePaths = _selectedPaths
        .where(
          (p) =>
              !widget.batchMode ||
              _task == 'Auto' ||
              _task == 'Custom' ||
              _taskFromPath(p) == null ||
              _taskFromPath(p) == _task,
        )
        .toList();
    final candidateInputs = [
      for (final p in candidatePaths)
        {
          'path': p,
          'subject': _subjects[p] ?? '',
          'group': _participantGroups[_subjects[p] ?? ''] ?? '',
        },
    ];
    List<Map<String, dynamic>> previewFiles = [];
    final reviewingSavedResults = _batchActiveStage == 3 && _result != null;
    if ((_previewInputKey == _averageReviewKey() || reviewingSavedResults) &&
        _cacheCoversInputs(candidateInputs.isNotEmpty ? candidateInputs : _inputs)) {
      final selected = candidateInputs.isNotEmpty ? candidatePaths.toSet() : _selectedPaths.toSet();
      previewFiles = _waveformCache!.files.where((f) => selected.contains(f['path'])).toList();
    } else {
      final runInputs = candidateInputs.isNotEmpty ? candidateInputs : _inputs;
      if (runInputs.isEmpty) {
        if (mounted) {
          setState(
            () => _status =
                'Select recordings in Stage 2 before computing Grand Average.',
          );
        }
        return;
      }
      setState(() {
        _busy = true;
        _progress = 0;
        _status = 'Computing grand-average review…';
      });
      final tempDir = await Directory.systemTemp.createTemp('ccs_erp_ga_');
      try {
        final opts = _options()..['grand_average_preview'] = true;
        final res = await _service.execute(
          runInputs,
          opts,
          tempDir.path,
          progress: (p, m) {
            if (mounted) {
              setState(() {
                _progress = p;
                _status = m;
              });
            }
          },
        );
        previewFiles = (res['files'] as List? ?? [])
            .map((e) => erpMap(e))
            .toList();
        _storeWaveformCache(previewFiles);
        _previewInputKey = _averageReviewKey();
      } catch (e) {
        if (mounted) setState(() => _status = 'Grand Average failed: $e');
        return;
      } finally {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
        if (mounted) setState(() => _busy = false);
      }
    }
    if (previewFiles.isEmpty || !mounted) return;
    final sel = await GrandAverageLocalizerDialog.show(
      context,
      files: previewFiles,
      participantGroups: _participantGroups,
      initialRoi: _roi.text,
      initialStartMs: double.tryParse(_window0.text) ?? 200,
      initialEndMs: double.tryParse(_window1.text) ?? 500,
      initialPolarity: (_profile?['polarity'] as num?)?.toDouble() ?? 1.0,
      negativeUp: _negativeUp,
      initialComponents: _activeComponents(),
      initialEpochMinMs: double.tryParse(_epoch0.text),
      initialEpochMaxMs: double.tryParse(_epoch1.text),
      initialBaselineStartMs: double.tryParse(_base0.text),
      initialBaselineEndMs: double.tryParse(_base1.text),
      initialExcludedFiles: _excludedFactorFiles,
      onConfigureFactors: (_) async {
        final src = candidatePaths.isNotEmpty ? candidatePaths : _paths;
        final ok = await _openFactorGroupingDesigner(src);
        if (!ok) return null;
        return (
          groups: Map<String, String>.from(_participantGroups),
          excludedFiles: Set<String>.from(_excludedFactorFiles),
        );
      },
    );
    if (sel == null || !mounted) return;
    setState(() {
      _roi.text = sel.roi;
      _window0.text = sel.startMs.round().toString();
      _window1.text = sel.endMs.round().toString();
      if (_profile != null) {
        _profile!['polarity'] = sel.polarity;
      }
      if (sel.components.isNotEmpty) {
        _components
          ..clear()
          ..addAll(sel.components);
      }
      if (sel.epochMinMs != null) {
        _epoch0.text = sel.epochMinMs!.round().toString();
      }
      if (sel.epochMaxMs != null) {
        _epoch1.text = sel.epochMaxMs!.round().toString();
      }
      if (sel.baselineStartMs != null) {
        _base0.text = sel.baselineStartMs!.round().toString();
      }
      if (sel.baselineEndMs != null) {
        _base1.text = sel.baselineEndMs!.round().toString();
      }
      if (sel.updatedParticipantGroups != null) {
        _participantGroups
          ..clear()
          ..addAll(sel.updatedParticipantGroups!);
      }
      if (sel.updatedExcludedFiles != null) {
        _excludedFactorFiles
          ..clear()
          ..addAll(sel.updatedExcludedFiles!);
      }
      _reviewedAverage = _averageReviewKey();
      _status =
          'Applied Grand Average (${_components.isNotEmpty ? "${_components.length} component(s)" : sel.roi}, ${sel.startMs.round()}–${sel.endMs.round()} ms).';
    });
    if (_result != null && _waveformCache != null) {
      await _fastRecomputeFromCache(
        reason: 'Updated components, epochs & groups',
      );
    }
  }

  Future<void> _exportLinkedResults() async {
    final destination = await pickDirectorySafe(
      dialogTitle: 'Export ERP measurements and report',
      currentDirectory: _output.text,
      fallbackFilePath: _paths.firstOrNull,
    );
    if (destination == null) return;
    var count = 0;
    await for (final file in Directory(_output.text).list()) {
      if (file is! File || !['.csv', '.pdf', '.ccserp', '.png', '.svg'].any(file.path.endsWith)) continue;
      final target = '$destination${Platform.pathSeparator}${file.uri.pathSegments.last}';
      if (File(target).absolute.path != file.absolute.path) await file.copy(target);
      count++;
    }
    if (mounted) setState(() => _status = 'Exported $count ERP result files to $destination');
  }

  bool _hasMissingInputFiles() {
    if (_inputs.isEmpty) return false;
    return _inputs.any((inp) {
      final p = '${inp['path'] ?? ''}'.trim();
      return p.isEmpty || !File(p).existsSync();
    });
  }

  bool _canRecomputeFromLoadedWaveforms() {
    final cache = _waveformCache;
    if (cache == null || cache.files.isEmpty) return false;
    final hasWaves = cache.files.any((f) {
      final cc = f['channel_conditions'];
      final cw = f['condition_waves'];
      final ca = f['channel_a'];
      return (cc is Map && cc.isNotEmpty) ||
          (cw is Map && cw.isNotEmpty) ||
          (ca is List && ca.isNotEmpty);
    });
    if (!hasWaves) return false;
    // Whenever original recordings live on another machine (e.g. Y:\... on macOS),
    // always re-measure directly from loaded .ccserp waveforms rather than failing in the engine.
    if (_hasMissingInputFiles()) return true;
    return _cacheCoversInputs(_inputs);
  }

  Future<void> _run() async {
    final start = double.tryParse(_window0.text), end = double.tryParse(_window1.text);
    if (start != null && end != null && start < end) {
      widget.onMeasurementWindowChanged?.call((start, end));
    }
    final empty = _emptyConditions;
    if (empty.isNotEmpty) {
      final valid = _validConditions;
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Missing epochs in protocol'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'The following ${empty.length} condition(s) have 0 matching epochs in this recording:',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              for (final ec in empty)
                Padding(
                  padding: const EdgeInsets.only(left: 8, bottom: 4),
                  child: Text(
                    '• ${ec.name.isNotEmpty ? ec.name : "Condition"} (0 trials; expected: ${ec.codes.isNotEmpty ? ec.codes.join(", ") : "no groups assigned"})',
                    style:  TextStyle(color: CcsTheme.resolve(Color(0xFFB45309))),
                  ),
                ),
              const SizedBox(height: 12),
              Text(
                'Analysis will proceed with the available ${valid.length} condition(s):\n'
                '${valid.map((v) => "• ${v.name} (${_conditionTrialCount(v)} trials)").join("\n")}',
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Review Conditions'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Skip & Run'),
            ),
          ],
        ),
      );
      if (proceed != true || !mounted) return;
      setState(() {
        for (final ec in empty) {
          _conditions.remove(ec);
          ec.dispose();
        }
      });
    }
    if (_output.text.trim().isEmpty) {
      // Outputs are always saved: default to an ERP_Results folder beside the
      // first input recording instead of asking every time.
      final first = _paths.firstOrNull ?? _prepFiles.firstOrNull;
      if (first != null) {
        _output.text =
            '${File(first).parent.path}${Platform.pathSeparator}ERP_Results';
      } else {
        final path = await pickDirectorySafe(
          dialogTitle: 'Choose ERP results folder',
        );
        if (path == null || !mounted) return;
        _output.text = path;
      }
    }
    Map<String, dynamic> options;
    try {
      options = _options();
    } catch (e) {
      setState(() => _status = 'Check timing values: $e');
      return;
    }
    if (_canRecomputeFromLoadedWaveforms()) {
      setState(() {
        _busy = true;
        _progress = 0.2;
        _status = 'Re-measuring saved ERP waveforms…';
      });
      try {
        final sw = Stopwatch()..start();
        final outPath = _output.text.trim();
        final activeTask = _component.isNotEmpty
            ? _component
            : (_profile?['task']?.toString() ?? 'Custom');
        final recomputed = ErpCacheRecompute.recomputeErpResultsFromCache(
          cachedFiles: _waveformCache!.files,
          task: activeTask,
          components: _activeComponents(),
          participantGroups: _participantGroups,
          excludedFiles: _excludedFactorFiles,
          viewEpochStartMs: double.tryParse(_epoch0.text),
          viewEpochEndMs: double.tryParse(_epoch1.text),
          baselineStartMs: double.tryParse(_base0.text),
          baselineEndMs: double.tryParse(_base1.text),
        );
        sw.stop();
        if (!mounted) return;
        setState(() {
          _result = recomputed;
          _batchActiveStage = 3;
          _file = null;
          _resultsGroupFilter = null;
          _focusedGridChannel = null;
          _component = _groups.isEmpty
              ? activeTask
              : '${_groups.first['task'] ?? activeTask}';
          _progress = 0.8;
          _status = 'Writing updated ERP report and measurement tables…';
        });
        await writeErpWorkbenchReport(recomputed, outPath);
        await _runStage4PostActions(recomputed, outPath);
        if (mounted) {
          setState(
            () => _status =
                'Re-measured ${_results.length} saved recording(s) (${start?.round() ?? _window0.text}–${end?.round() ?? _window1.text} ms, ROI: ${_roi.text.trim()}) in ${sw.elapsedMilliseconds} ms.',
          );
        }
      } catch (e) {
        if (mounted) setState(() => _status = 'Re-measurement failed: $e');
      } finally {
        if (mounted) setState(() => _busy = false);
      }
      return;
    }
    if (_hasMissingInputFiles()) {
      setState(
        () => _status =
            'Source recording files were not found on this computer, and no saved ERP waveforms (.ccserp) are loaded for offline re-measurement.',
      );
      return;
    }
    setState(() {
      _busy = true;
      _progress = 0;
      _status = 'Running ERP analysis…';
    });
    try {
      final result = await _service.execute(
        _inputs,
        options,
        _output.text.trim(),
        progress: (p, message) {
          if (mounted)
            setState(() {
              _progress = p;
              _status = message;
            });
        },
      );
      if (!mounted) return;
      setState(() {
        _result = result;
        _storeWaveformCache(_results);
        _batchActiveStage = 3;
        _file = null;
        _resultsGroupFilter = null;
        _focusedGridChannel = null;
        _component = _groups.isEmpty ? '' : _groups.first['task'] as String;
        _status = 'Writing the compact report…';
      });
      final outPath = _output.text.trim();
      await writeErpWorkbenchReport(result, outPath);
      await _runStage4PostActions(result, outPath);
      if (mounted)
        setState(
          () => _status =
              'Finished: ${_results.length} recordings; ${(result['failures'] as List).length} need attention. Report, waveforms and group tables saved to $outPath.',
        );
    } catch (e) {
      if (mounted) setState(() => _status = 'Analysis stopped: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveFileReport(Map<String, dynamic> file) async {
    final directory = await pickDirectorySafe(dialogTitle: 'Save report for this recording');
    if (directory == null || !mounted) return;
    try {
      final snapshot = ErpCacheRecompute.recomputeErpResultsFromCache(
        cachedFiles: [file],
        task: _component.isEmpty ? 'Custom' : _component,
        components: _activeComponents(),
        participantGroups: _participantGroups,
        excludedFiles: const {},
        viewEpochStartMs: double.tryParse(_epoch0.text),
        viewEpochEndMs: double.tryParse(_epoch1.text),
        baselineStartMs: double.tryParse(_base0.text),
        baselineEndMs: double.tryParse(_base1.text),
      );
      final stem = File('${file['path']}').uri.pathSegments.last.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
      final path = await writeErpWorkbenchReport(snapshot, directory, filename: '${stem}_report.pdf');
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Saved PDF report: $path')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not save report: $e')));
    }
  }

  Widget _field(TextEditingController c, String label, {String? helper}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 9),
        child: TextField(
          controller: c,
          enabled: !_busy,
          decoration: InputDecoration(
            labelText: label,
            helperText: helper,
            helperMaxLines: 3,
            isDense: true,
            border: const OutlineInputBorder(),
          ),
        ),
      );
  Widget _pair(
    String label,
    TextEditingController a,
    TextEditingController b,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label),
      const SizedBox(height: 5),
      Row(
        children: [
          Expanded(child: _field(a, 'Start (ms)')),
          const SizedBox(width: 8),
          Expanded(child: _field(b, 'End (ms)')),
        ],
      ),
    ],
  );
  Widget _card(String title, List<Widget> children) => Card(
    margin: const EdgeInsets.only(bottom: 12),
    child: title == '3  Analyses' && !widget.batchMode
        ? ExpansionTile(
            title: const Text(
              'Advanced analyses (optional)',
              style: TextStyle(fontSize: 14),
            ),
            children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: children,
                ),
              ),
            ],
          )
        : Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(height: 10),
                ...children,
              ],
            ),
          ),
  );
  Widget _buildErpCorePresetBar() {
    const tasks = [
      'Auto',
      'P3',
      'MMN',
      'N170',
      'N2pc',
      'N400',
      'ERN',
      'LRP',
      'Custom',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
         Text(
          'ERP-CORE Paradigm Presets',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.bold,
            color: CcsTheme.resolve(const Color(0xFF0284C7)),
          ),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 5,
          runSpacing: 5,
          children: [
            for (final t in tasks)
              ChoiceChip(
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                label: Text(
                  t == 'Auto' ? 'Auto-detect' : t,
                  style: const TextStyle(fontSize: 11),
                ),
                selected: _task == t,
                onSelected: _busy
                    ? null
                    : (sel) {
                        if (!sel) return;
                        setState(() {
                          _task = t;
                          if (t == 'Custom') {
                            _regroupEpochs = false;
                          } else if (erpCorePresets.containsKey(t)) {
                            _fillProfile(
                              Map<String, dynamic>.from(erpCorePresets[t]!),
                            );
                          }
                        });
                        _inspect();
                      },
              ),
          ],
        ),
        if (_profile != null &&
            erpCorePresets.containsKey(_profile!['task'])) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: CcsTheme.resolve(Colors.cyan.withValues(alpha: 0.08), background: true),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: Colors.cyan.withValues(alpha: 0.25)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${_profile!['task']} Preset · ROI: ${(_profile!['roi'] as List).join(', ')} · Window: ${_window0.text} to ${_window1.text} ms · Epoch: ${_epoch0.text} to ${_epoch1.text} ms',
                  style:  TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: CcsTheme.resolve(const Color(0xFF0284C7)),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${_profile!['a_name']}: ${(_profile!['a_codes'] as List).take(6).join(', ')}${(_profile!['a_codes'] as List).length > 6 ? '…' : ''}   vs   ${_profile!['b_name']}: ${(_profile!['b_codes'] as List).take(6).join(', ')}${(_profile!['b_codes'] as List).length > 6 ? '…' : ''}',
                  style:  TextStyle(fontSize: 10, color: CcsTheme.resolve(Color(0xFF475569))),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _loadLazySubjectForErpImage(String path) async {
    if (_lazyRecBusy || path.isEmpty) return;
    if (_lazySubjectPath == path && _lazySubjectRecording != null) return;
    setState(() {
      _lazyRecBusy = true;
    });
    try {
      final loaded = await RecordingLoader().load(path);
      final rec = loaded.isEpoched ? await RecordingLoader().loadFull(loaded) : loaded;
      if (!mounted) return;
      setState(() {
        _lazySubjectPath = path;
        _lazySubjectRecording = rec;
      });
    } catch (e) {
      if (mounted) {
        setState(() => _status = 'Could not load subject epochs for ERPimage: $e');
      }
    } finally {
      if (mounted) setState(() => _lazyRecBusy = false);
    }
  }

  Future<void> _runWithinSubjectStats(
    Map<String, dynamic> d,
    List<Map<String, dynamic>> current,
  ) async {
    final activeRec = widget.activeRecording;
    final recPath = _file ?? activeRec?.path ?? (current.isNotEmpty ? current.first['path']?.toString() : null);
    if (recPath == null || recPath.isEmpty || _withinStatsBusy) return;

    final profile = erpMap(d['profile']);
    final roi = (profile['roi'] as List? ?? []).map((e) => e.toString()).toList();
    final win = erpNumbers(profile['window']);
    final base = erpNumbers(profile['baseline']);
    final winStartMs = win.length == 2 ? win[0] * 1000.0 : (double.tryParse(_window0.text) ?? 300.0);
    final winEndMs = win.length == 2 ? win[1] * 1000.0 : (double.tryParse(_window1.text) ?? 600.0);
    final baseStartMs = base.length == 2 ? base[0] * 1000.0 : (double.tryParse(_base0.text) ?? -200.0);
    final baseEndMs = base.length == 2 ? base[1] * 1000.0 : (double.tryParse(_base1.text) ?? 0.0);

    // Resolve trial indices by condition from activeRecording if matching path, else label fallback
    final condATrials = <int>[];
    final condBTrials = <int>[];
    final aName = profile['a_name']?.toString() ?? (_conditions.isNotEmpty ? _conditions[0].name : 'A');
    final bName = profile['b_name']?.toString() ?? (_conditions.length > 1 ? _conditions[1].name : 'B');
    final aLabels = _savedA.isNotEmpty ? _savedA : [aName];
    final bLabels = _savedB.isNotEmpty ? _savedB : [bName];
    if (activeRec != null && activeRec.path == recPath && activeRec.isEpoched && activeRec.epochLabels != null) {
      for (var i = 0; i < activeRec.epochLabels!.length; i++) {
        final lbl = activeRec.epochLabels![i];
        if (_savedA.contains(lbl) || lbl == aName) {
          condATrials.add(i);
        } else if (_savedB.contains(lbl) || lbl == bName) {
          condBTrials.add(i);
        }
      }
    }

    setState(() => _withinStatsBusy = true);
    try {
      final res = await _service.runWithinErpStats({
        'recording_path': recPath,
        'channel_name': _focusedGridChannel ?? _primaryPlotChannel ?? 'ROI',
        'roi_channels': roi,
        'condition_a_trials': condATrials,
        'condition_b_trials': _withinStatsContrast == 'baseline' ? <int>[] : condBTrials,
        'condition_a_labels': aLabels,
        'condition_b_labels': _withinStatsContrast == 'baseline' ? <String>[] : bLabels,
        if (activeRec != null && activeRec.path == recPath && activeRec.epochTmin != null)
          'epoch_tmin_ms': activeRec.epochTmin! * 1000.0,
        'window_start_ms': winStartMs,
        'window_end_ms': winEndMs,
        'baseline_start_ms': baseStartMs,
        'baseline_end_ms': baseEndMs,
        'n_perm': 400,
      });
      if (!mounted) return;
      setState(() => _withinStats = res);
    } catch (e) {
      if (mounted) {
        setState(() => _status = 'Within-subject stats failed: $e');
      }
    } finally {
      if (mounted) setState(() => _withinStatsBusy = false);
    }
  }

  Map<String, List<double>> _extractButterflyChannelWaves(
    Map<String, dynamic> d,
    List<Map<String, dynamic>> current,
  ) {
    final labels = (d['labels'] as List? ?? []).cast<String>();
    final activeFile = current.firstWhere(
      (f) => _file == null || f['path'] == _file,
      orElse: () => d,
    );
    final chA = erpMap(activeFile['channel_a'] ?? d['channel_a']);
    final chB = erpMap(activeFile['channel_b'] ?? d['channel_b']);
    final chDiff = erpMap(activeFile['channel_difference'] ?? d['channel_difference']);
    final rawWaves = erpMap(activeFile['channel_waves'] ?? d['channel_waves']);
    final out = <String, List<double>>{};
    for (final ch in labels) {
      List<double> w;
      if (_butterflyCondition == 'a') {
        w = erpNumbers(chA[ch]);
        if (w.isEmpty) w = erpNumbers(erpMap(rawWaves[ch])['a']);
      } else if (_butterflyCondition == 'b') {
        w = erpNumbers(chB[ch]);
        if (w.isEmpty) w = erpNumbers(erpMap(rawWaves[ch])['b']);
      } else {
        w = erpNumbers(chDiff[ch]);
        if (w.isEmpty) {
          final a = chA[ch] != null ? erpNumbers(chA[ch]) : erpNumbers(erpMap(rawWaves[ch])['a']);
          final b = chB[ch] != null ? erpNumbers(chB[ch]) : erpNumbers(erpMap(rawWaves[ch])['b']);
          w = [
            for (var i = 0; i < math.min(a.length, b.length); i++) b[i] - a[i],
          ];
        }
      }
      if (w.isNotEmpty) out[ch] = w;
    }
    return out;
  }

  Widget _buildChannelMathSection(
    Map<String, dynamic> d,
    List<Map<String, dynamic>> current,
  ) {
    final labels = (d['labels'] as List? ?? []).cast<String>();
    final times = erpNumbers(d['times']);
    final activeFile = current.firstWhere(
      (f) => _file == null || f['path'] == _file,
      orElse: () => d,
    );
    final chA = erpMap(activeFile['channel_a'] ?? d['channel_a']);
    final chB = erpMap(activeFile['channel_b'] ?? d['channel_b']);
    final rawWaves = erpMap(activeFile['channel_waves'] ?? d['channel_waves']);
    final profile = erpMap(d['profile']);

    List<double> waveFor(String ch, String ab) {
      final primary = erpNumbers(ab == 'a' ? chA[ch] : chB[ch]);
      return primary.isNotEmpty
          ? primary
          : erpNumbers(erpMap(rawWaves[ch])[ab]);
    }

    String pick(List<String> candidates) {
      for (final c in candidates) {
        final m = labels.firstWhere((l) => l.toUpperCase() == c.toUpperCase(), orElse: () => '');
        if (m.isNotEmpty) return m;
      }
      return labels.isNotEmpty ? labels.first : '';
    }

    String chLeft, chRight;
    String title;
    if (_lateralPreset == 'N2pc') {
      chLeft = pick(['PO7', 'P7', 'O1']);
      chRight = pick(['PO8', 'P8', 'O2']);
      title = 'N2pc Lateralized Contrast ($chLeft vs $chRight)';
    } else if (_lateralPreset == 'LRP') {
      chLeft = pick(['C3', 'FC3', 'CP3']);
      chRight = pick(['C4', 'FC4', 'CP4']);
      title = 'LRP Lateralized Contrast ($chLeft vs $chRight)';
    } else {
      chLeft = _mathChanA ?? (labels.isNotEmpty ? labels.first : '');
      chRight = _mathChanB ?? (labels.length > 1 ? labels[1] : chLeft);
      title = 'Custom Channel Algebra ($chLeft − $chRight)';
    }

    final wLeftA = waveFor(chLeft, 'a');
    final wLeftB = waveFor(chLeft, 'b');
    final wRightA = waveFor(chRight, 'a');
    final wRightB = waveFor(chRight, 'b');
    final n = [times.length, wLeftA.length, wRightA.length, wLeftB.length, wRightB.length].reduce(math.min);

    final waveA = <double>[
      for (var i = 0; i < n; i++)
        _lateralPreset == 'Custom'
            ? (wLeftB[i] - wLeftA[i])
            : (wLeftA[i] + wRightB[i]) / 2.0,
    ];
    final waveB = <double>[
      for (var i = 0; i < n; i++)
        _lateralPreset == 'Custom'
            ? (wRightB[i] - wRightA[i])
            : (wRightA[i] + wLeftB[i]) / 2.0,
    ];
    final diff = <double>[
      for (var i = 0; i < n; i++)
        _lateralPreset == 'Custom' ? (waveA[i] - waveB[i]) : (waveB[i] - waveA[i]),
    ];

    return Card(
      margin: const EdgeInsets.only(top: 10),
      color: CcsTheme.resolve(const Color(0xFFF0F4F8), background: true),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 10,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                 Icon(Icons.compare_arrows, size: 16, color: CcsTheme.resolve(const Color(0xFFD97706))),
                Text(title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'N2pc', label: Text('N2pc (PO7/PO8)')),
                    ButtonSegment(value: 'LRP', label: Text('LRP (C3/C4)')),
                    ButtonSegment(value: 'Custom', label: Text('Custom Ch A−B')),
                  ],
                  selected: {_lateralPreset},
                  onSelectionChanged: (v) => setState(() => _lateralPreset = v.first),
                ),
                if (_lateralPreset == 'Custom' && labels.isNotEmpty) ...[
                  DropdownButton<String>(
                    value: labels.contains(chLeft) ? chLeft : labels.first,
                    items: [for (final l in labels) DropdownMenuItem(value: l, child: Text(l))],
                    onChanged: (v) => setState(() => _mathChanA = v),
                  ),
                  const Text('−'),
                  DropdownButton<String>(
                    value: labels.contains(chRight) ? chRight : labels.first,
                    items: [for (final l in labels) DropdownMenuItem(value: l, child: Text(l))],
                    onChanged: (v) => setState(() => _mathChanB = v),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 8),
            if (n >= 2)
              SizedBox(
                height: 220,
                width: double.infinity,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: ScientificPlotSurface(child: CustomPaint(
                    painter: ErpWorkbenchWavePainter(
                      {
                        'times': times.take(n).toList(),
                        'a': waveA,
                        'b': waveB,
                        'difference': diff,
                        'profile': {
                          ...profile,
                          'a_name': _lateralPreset == 'Custom'
                              ? '$chLeft (B−A)'
                              : 'Ipsilateral ($chLeft/$chRight)',
                          'b_name': _lateralPreset == 'Custom'
                              ? '$chRight (B−A)'
                              : 'Contralateral',
                        },
                      },
                      negativeUp: _negativeUp,
                    ),
                  )),
                ),
              )
            else
              const Text('Channel waveforms unavailable for lateralized computation.', style: TextStyle(fontSize: 12)),
          ],
        ),
      ),
    );
  }

  Widget _buildMultiConditionTopoSection(
    Map<String, dynamic> d,
    List<Map<String, dynamic>> current,
    Set<String> highlightChannels,
  ) {
    final activeFiles = current
        .where((f) => _file == null || f['path'] == _file)
        .toList();
    final topoItems = extractErpConditionTopos(d, files: activeFiles);
    final profile = erpMap(d['profile']);
    final win = erpNumbers(profile['window']);
    final winLabel = win.length == 2
        ? '${(win[0] * 1000).round()}–${(win[1] * 1000).round()} ms'
        : 'component window';

    if (topoItems.isEmpty) {
      return Card(
        margin: const EdgeInsets.only(top: 10),
        elevation: 0,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Component-Window Topographies ($winLabel)',
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 240,
                width: 320,
                child: ScientificPlotSurface(child: CustomPaint(
                  painter: ErpWorkbenchTopoPainter(
                    d,
                    selectedChannels: highlightChannels,
                  ),
                )),
              ),
            ],
          ),
        ),
      );
    }

    return Card(
      margin: const EdgeInsets.only(top: 10),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: CcsTheme.resolve(const Color(0xFFCBD5E1), border: true)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                 Icon(
                  Icons.blur_circular,
                  size: 16,
                  color: CcsTheme.resolve(const Color(0xFF0284C7)),
                ),
                const SizedBox(width: 8),
                Text(
                  'Component-Window Scalp Topographies ($winLabel)',
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Condition and difference maps share a symmetric µV scale',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: CcsTheme.resolve(Color(0xFF475569))),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            LayoutBuilder(
              builder: (context, constraints) {
                final count = topoItems.length;
                final panelWidth = math.max(
                  220.0,
                  math.min(
                    310.0,
                    (constraints.maxWidth - (count - 1) * 10) / count,
                  ),
                );
                return Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    for (final item in topoItems)
                      Container(
                        width: panelWidth,
                        height: 235,
                        decoration: BoxDecoration(
                          color: CcsTheme.resolve(Colors.white, background: true),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: item['is_diff'] == true
                                ? const Color(0xFF64748B)
                                : const Color(0xFFCBD5E1),
                            width: item['is_diff'] == true ? 1.5 : 1.0,
                          ),
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(5),
                          child: ScientificPlotSurface(child: CustomPaint(
                            painter: ErpWorkbenchTopoPainter(
                              d,
                              valueKey: item['key'] as String,
                              customTitle: item['title'] as String,
                              valuesOverride:
                                  (item['values'] as List).cast<double>(),
                              scaleOverride: (item['scale'] as num).toDouble(),
                              showPValues: item['is_diff'] == true,
                              selectedChannels: highlightChannels,
                            ),
                          )),
                        ),
                      ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
  Widget _check(String text, bool value, void Function(bool) set) =>
      CheckboxListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: Text(text),
        value: value,
        onChanged: _busy ? null : (v) => setState(() => set(v ?? false)),
      );
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final showStage1 = !widget.batchMode || _activeStage == 0 || _activeStage == 1;
      final showStage2 = !widget.batchMode || _activeStage == 0 || _activeStage == 2;
      final showStage3 = !widget.batchMode || _activeStage == 0 || _activeStage == 3;
      final showStage4 = !widget.batchMode || _activeStage == 0 || _activeStage == 4;
      final settings = SingleChildScrollView(
        padding: const EdgeInsets.all(12),
        child: Column(
          children: [
            if (widget.config != null && !widget.linkedReview)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text('Protocol', style: TextStyle(fontSize: 13)),
                children: [
                  ProtocolTools(
                    config: widget.config!,
                    beforeSave: () {
                      _options();
                    },
                    onChanged: () => setState(_restoreProtocol),
                  ),
                ],
              ),
            if (!widget.batchMode && showStage1 && !widget.linkedReview)
              _card('1  Recording', [
                Text(
                  widget.activeRecording?.path.split(RegExp(r'[/\\]')).last ??
                      'Open a recording',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                Text(
                  _isPrepared
                      ? '${widget.activeRecording?.epochCount ?? 0} trials ready · use saved conditions below'
                      : 'Create event trials in Epochs first',
                  style: const TextStyle(fontSize: 11),
                ),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    TextButton.icon(
                      onPressed: _busy ? null : widget.onOpenRecording,
                      icon: const Icon(Icons.folder_open, size: 16),
                      label: const Text('Open EEG / epochs'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _openResult,
                      icon: const Icon(Icons.history, size: 16),
                      label: const Text('Load ERP (.ccserp)'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _openResultFolder,
                      icon: const Icon(Icons.folder_open, size: 16),
                      label: const Text('Load ERP Folder'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _addFiles,
                      icon: const Icon(Icons.add, size: 16),
                      label: const Text('Add EEG Files / Epochs'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _addFolder,
                      icon: const Icon(Icons.folder_open, size: 16),
                      label: const Text('Add Folder'),
                    ),
                    if (widget.activeRecording != null)
                      IconButton(
                        tooltip: 'Recording history',
                        icon: const Icon(Icons.history, size: 18),
                        onPressed: () => showRecordingDetails(
                          context,
                          widget.activeRecording!,
                        ),
                      ),
                    IconButton(
                      tooltip: 'Edit trial groups and windows in Epochs',
                      onPressed: widget.onPrepare,
                      icon: const Icon(Icons.content_cut, size: 18),
                    ),
                  ],
                ),
                if (_paths.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    '${_paths.length} recording(s) queued for ERP analysis',
                    style:  TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: CcsTheme.resolve(const Color(0xFF0284C7)),
                    ),
                  ),
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () => setState(() {
                            _paths.clear();
                            _excludedFactorFiles.clear();
                            _inspection = null;
                            _result = null;
                            _waveformCache = null;
                            _file = null;
                            _fillProfile(null);
                          }),
                    child: const Text(
                      'Clear queued files',
                      style: TextStyle(fontSize: 11),
                    ),
                  ),
                ],
                if (_results.isNotEmpty) ...[
                  const Divider(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        '${_results.length} loaded recording(s)',
                        style:  TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: CcsTheme.resolve(const Color(0xFF0284C7)),
                        ),
                      ),
                      TextButton(
                        onPressed: _busy
                            ? null
                            : () => setState(() {
                                _result = null;
                                _file = null;
                              }),
                        child:  Text(
                          'Clear all ERP files',
                          style: TextStyle(
                            fontSize: 11,
                            color: CcsTheme.resolve(const Color(0xFFDC2626)),
                          ),
                        ),
                      ),
                    ],
                  ),
                  SizedBox(
                    height: math.min(180, _results.length * 44.0),
                    child: ListView.builder(
                      itemCount: _results.length,
                      itemBuilder: (context, idx) {
                        final rf = _results[idx];
                        final info = _describeRecording(rf);
                        final isSel = rf['path'] == _file;
                        return InkWell(
                          onTap: () => setState(() => _file = rf['path'] as String),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                            margin: const EdgeInsets.only(bottom: 2),
                            decoration: BoxDecoration(
                              color: CcsTheme.resolve(isSel ? Colors.cyan.withValues(alpha: 0.15) : Colors.transparent, background: true),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(
                                color: isSel ? const Color(0xFF0284C7) : const Color(0xFFE2E8F0),
                                width: isSel ? 1 : 0.5,
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  isSel ? Icons.radio_button_checked : Icons.radio_button_off,
                                  size: 14,
                                  color: CcsTheme.resolve(isSel ? const Color(0xFF0284C7) : Colors.grey),
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '#${idx + 1}: ${info['subject']} · ${info['session']}',
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: isSel ? FontWeight.bold : FontWeight.normal,
                                          color: CcsTheme.resolve(isSel ? const Color(0xFF0F172A) : const Color(0xFF475569)),
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      Text(
                                        info['fileName'] ?? '',
                                        style:  TextStyle(fontSize: 9, color: CcsTheme.resolve(Colors.grey)),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ])
            else if (showStage1)
              _card(widget.batchMode ? '1  Batch inputs' : '1  Active recording', [
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    TextButton.icon(
                      onPressed: _busy ? null : _openResult,
                      icon: const Icon(Icons.history),
                      label: const Text('Open saved ERP results…'),
                    ),
                    if (widget.batchMode)
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _openResultFolder,
                        icon: const Icon(Icons.folder_open, size: 16),
                        label: const Text('Load ERP Results Folder…'),
                      ),
                  ],
                ),
                if (widget.batchMode) ...[
                  const Text(
                    'Start from continuous recordings with events, or reuse saved epoched condition files.',
                  ),
                  const SizedBox(height: 10),
                  _field(
                    _limit,
                    'First N participants on folder import (0 = all)',
                    helper:
                        'Cleaned EDF counterparts are preferred; raw and cleaned copies are not counted twice.',
                  ),
                  Wrap(
                    spacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _addFiles,
                        icon: const Icon(Icons.add),
                        label: const Text('Files'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _addFolder,
                        icon: const Icon(Icons.folder_open),
                        label: const Text('Folder'),
                      ),
                      if (_paths.isNotEmpty)
                        TextButton(
                          onPressed: _busy
                              ? null
                              : () => setState(() {
                                  _paths.clear();
                                  _excludedFactorFiles.clear();
                                  _inspection = null;
                                  _result = null;
                                  _waveformCache = null;
                                  _file = null;
                                  _fillProfile(null);
                                }),
                          child: const Text('Clear'),
                        ),
                    ],
                  ),
                ] else ...[
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _openResult,
                        icon: const Icon(Icons.history, size: 16),
                        label: const Text('Open saved ERP (.ccserp)…'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _openResultFolder,
                        icon: const Icon(Icons.folder_open, size: 16),
                        label: const Text('Open ERP folder…'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _addFiles,
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('Open epoched EEG files…'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _addFolder,
                        icon: const Icon(Icons.folder_open, size: 16),
                        label: const Text('Open recordings folder…'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _openUnfoldSim,
                        icon: const Icon(Icons.science_outlined, size: 16),
                        label: const Text('Simulate (UnfoldSim)…'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  TextButton.icon(
                    onPressed: _busy ? null : widget.onOpenRecording,
                    icon: const Icon(Icons.folder_open),
                    label: const Text('Open continuous recording…'),
                  ),
                  Text(
                    widget.activeRecording?.path.split(RegExp(r'[/\\]')).last ??
                        'No recording selected',
                  ),
                  Text(
                    _isPrepared
                        ? 'Saved trials are reused. Select condition groups below; no marker selection or epoching is repeated.'
                        : 'Create event-based trials in Epochs before comparing ERP groups here.',
                  ),
                  if (!_isPrepared)
                    OutlinedButton.icon(
                      onPressed: widget.onPrepare,
                      icon: const Icon(Icons.cut),
                      label: const Text('Go to event epoching'),
                    ),
                  if (_isPrepared)
                    TextButton(
                      onPressed: widget.onPrepare,
                      child: const Text(
                        'Change event groups / trial window in Epochs',
                      ),
                    ),
                  TextButton(
                    onPressed: widget.onOpenBatch,
                    child: const Text('Multiple recordings → Batch Workspace'),
                  ),
                ],
                if (widget.batchMode)
                  Text('${_selectedPaths.length} recordings selected'),
                if (widget.batchMode && _paths.isNotEmpty)
                  TextButton(
                    onPressed: _busy ? null : _reviewInputs,
                    child: const Text('Review files and participant IDs…'),
                  ),
              ]),
            if (showStage2 && widget.linkedReview)
              _card('ERP measurements', [
                const Text('Uses the accepted trials from Epochs & ERP. Return to trial review to change inclusion.'),
                const SizedBox(height: 8),
                for (final c in _validConditions) Text('${c.name}: ${_conditionTrialCount(c)} trials'),
                const Divider(),
                _field(_roi, 'Measurement channels / ROI'),
                _pair('Measurement window', _window0, _window1),
                TextButton.icon(onPressed: _busy || _result == null ? null : _exportLinkedResults,
                  icon: const Icon(Icons.save_alt), label: const Text('Export results…')),
                Text('Trial window: ${_epoch0.text} to ${_epoch1.text} ms'),
              ]),
            if (showStage2 && !widget.linkedReview)
              _card(_isPrepared ? '2  Compare conditions' : '2  Task and event markers', [
                if (!_isPrepared) ...[
                  _buildErpCorePresetBar(),
                  const SizedBox(height: 10),
                ],
                if (!_isPrepared)
                  DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: _eventSource,
                  decoration: const InputDecoration(
                    labelText: 'Event timing source',
                  ),
                  items: const [
                    DropdownMenuItem(
                      value: 'auto',
                      child: Text('Sidecar preferred, otherwise native events'),
                    ),
                    DropdownMenuItem(
                      value: 'sidecar',
                      child: Text('EEGLAB .evt sidecar only'),
                    ),
                    DropdownMenuItem(
                      value: 'native',
                      child: Text('EDF annotations / Status only'),
                    ),
                  ],
                  onChanged: _busy
                      ? null
                      : (v) {
                          setState(() => _eventSource = v!);
                          _inspect();
                        },
                ),

              DropdownButtonFormField<String>(
                key: ValueKey('erp-task-$_task'),
                initialValue: _task,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'ERP task / preset template',
                ),
                items: [
                  'Auto',
                  'MMN',
                  'N170',
                  'N2pc',
                  'N400',
                  'P3',
                  'LRP',
                  'ERN',
                  'Custom',
                ]
                    .map(
                      (v) => DropdownMenuItem(
                        value: v,
                        child: Text(
                          _explicitErpTaskLabel(v, batchMode: widget.batchMode),
                        ),
                      ),
                    )
                    .toList(),
                onChanged: _busy
                    ? null
                    : (v) {
                        setState(() {
                          _task = v!;
                          if (v == 'Custom') _regroupEpochs = false;
                        });
                        _inspect();
                      },
              ),
              const SizedBox(height: 10),
              if (_profile != null)
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: const Text(
                    'Component guide',
                    style: TextStyle(fontSize: 12),
                  ),
                  children: [
                    Text(
                      erpTaskGuides[_profile!['task']] ??
                          erpTaskGuides['Custom']!,
                    ),
                  ],
                ),
              if (!_isPrepared)
                const Text(
                  'Continuous-input marker definitions are configured here because no saved trial groups exist yet.',
                ),
              if (widget.batchMode && _scanFiles.isNotEmpty) ...[
                const SizedBox(height: 8),
                for (final task
                    in _scanFiles
                        .map((f) => erpMap(f['profile'])['task'])
                        .whereType<String>()
                        .toSet())
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      '$task · ${_scanFiles.where((f) => erpMap(f['profile'])['task'] == task).length} recordings',
                    ),
                    subtitle: Text(() {
                      final p = erpMap(
                        _scanFiles.firstWhere(
                          (f) => erpMap(f['profile'])['task'] == task,
                        )['profile'],
                      );
                      final w = erpNumbers(p['window']);
                      return '${(p['roi'] as List).join(', ')} · ${(w.first * 1000).round()}–${(w.last * 1000).round()} ms';
                    }()),
                    trailing: TextButton(
                      onPressed: _busy
                          ? null
                          : () {
                              setState(() => _task = task);
                              _inspect();
                            },
                      child: const Text('Review'),
                    ),
                  ),
              ],
              if (_isPrepared && _profile == null)
                _check('Use task presets', _regroupEpochs, (v) {
                  _regroupEpochs = v;
                  _inspect();
                }),
              if (_profile != null) ...[
                const SizedBox(height: 8),
                _field(_componentLabel, 'Component name'),
                if (_isPrepared) ...[
                  if (_scanFiles.any((f) => f['can_regroup'] == true) &&
                      _profile!['task'] != 'Custom')
                    _check('Regroup using task event codes', _regroupEpochs, (
                      v,
                    ) {
                      _regroupEpochs = v;
                      _inspect();
                    }),
                  if (_regroupEpochs)
                    const Text(
                      'Suggested groups are reconstructed from the original saved locking event of each existing trial. No re-epoching is performed.',
                      style: TextStyle(fontSize: 11),
                    ),
                  _buildConditionEditor(),
                ] else ...[
                  _buildConditionEditor(),
                ],
                _field(
                  _roi,
                  _profile!['lateralized'] == true
                      ? 'Left ROI, right ROI'
                      : 'Electrodes / ROI',
                ),
                if (_profile!['lateralized'] == true)
                  const Text(
                    'Conventional traces: ipsilateral vs contralateral. Original side classes are used for models/decoding.',
                  ),
                if (widget.batchMode)
                  TextButton.icon(
                    onPressed: _busy
                        ? null
                        : () {
                            try {
                              final p = erpMap(_options()['profile_override']);
                              setState(() {
                                _profiles[p['task'] as String] = p;
                                _status =
                                    'Saved ${p['task']} settings for mixed-task batches.';
                              });
                            } catch (e) {
                              setState(() => _status = 'Check settings: $e');
                            }
                          },
                    icon: const Icon(Icons.save),
                    label: const Text('Keep task settings for mixed batches'),
                  ),
                if (!_isPrepared)
                  _pair('Epoch', _epoch0, _epoch1)
                else
                  Text(
                    'Saved trial window: ${_epoch0.text} to ${_epoch1.text} ms (preserved)',
                  ),
                _pair('Baseline', _base0, _base1),
                _pair('Measurement window', _window0, _window1),
                DropdownButtonFormField<double>(
                  initialValue: (_profile!['polarity'] as num).toDouble(),
                  decoration: const InputDecoration(
                    labelText: 'Component polarity',
                  ),
                  items: const [
                    DropdownMenuItem(value: -1, child: Text('Negative')),
                    DropdownMenuItem(value: 1, child: Text('Positive')),
                  ],
                  onChanged: _busy
                      ? null
                      : (v) => setState(() => _profile!['polarity'] = v!),
                ),
              ] else if (_scanFiles.isNotEmpty && widget.batchMode)
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text(
                    'Mixed-task batch uses each reviewed task preset. Select a task above to edit its event/timing rules.',
                  ),
                ),
              if (!_isPrepared)
                _check(
                  'Require correct stimulus responses (where applicable)',
                  _correct,
                  (v) => _correct = v,
                ),
              if (!_isPrepared)
                ExpansionTile(
                  title: const Text('Behavior and timing notes'),
                  children: const [
                    Text(
                      'ERP CORE stimulus tasks default to correct responses 200–1000 ms after the event (editable under solver/response parameters). MMN has no response filter. ERN includes correct and error responses; LRP uses correct left/right responses. No LCD-delay adjustment or extra filtering is applied automatically.',
                    ),
                  ],
                ),
            ]),
            if (showStage3)
              _card('3  Analyses', [
              ExpansionTile(
                title: const Text('Solver, decoding and response parameters'),
                children: [
                  if (!_isPrepared)
                    _pair('Response association window', _rtMin, _rtMax),
                  _field(_folds, 'Blocked decoding folds (2–20)'),
                  _field(_shrinkage, 'LDA shrinkage (0–1)'),
                  if (!_isPrepared)
                    _field(_lsqrTolerance, 'Overlap solver tolerance'),
                  if (!_isPrepared)
                    _field(
                      _lsqrIterations,
                      'Overlap solver maximum iterations',
                    ),
                ],
              ),

              const Text(
                'Always: mean, peak amplitude/latency, signed and positive/negative AUC, fractional-area/peak latency, GFP, paired subject statistics, corrected topography and TANOVA.',
              ),
              _check(
                'Export individual-trial measurements (advanced)',
                _exportTrials,
                (v) => _exportTrials = v,
              ),
              const Text(
                'Standard ERP measurements use participant/condition averages (erp_measurements.csv). Trial exports are optional for trial-level models; individual-trial peaks are noise-sensitive.',
              ),
              const SizedBox(height: 9),
              _field(
                _reject,
                'Amplitude rejection threshold (µV; 0 = off)',
                helper:
                    'Use preprocessed inputs or clean recordings in the Preprocess module first.',
              ),
              _field(_bin, 'Model / statistical time-bin width (ms)'),
              if (widget.batchMode)
                _field(_permutations, 'Group sign-flip permutations'),
              _check(
                'Regression ERP (multichannel OLS)',
                _regression,
                (v) => _regression = v,
              ),
              if (_regression)
                _field(
                  _metadata,
                  'Optional trial predictor CSV path',
                  helper:
                      'file,event_index followed by numeric predictors. Intercept, class and complete RT are included automatically.',
                ),
              if (!_isPrepared)
                _check(
                  'Overlap correction (Unfold-style FIR / LSQR)',
                  _deconvolution,
                  (v) => _deconvolution = v,
                ),
              if (_deconvolution)
                const Text(
                  'Continuous-data model with class and nuisance stimulus/response events. This is the stick-basis subset, not the entire Unfold toolbox; inspect convergence and exclusions separately.',
                ),
              _check(
                'Time-resolved neural decoding (shrinkage LDA)',
                _decoding,
                (v) => _decoding = v,
              ),
              if (_decoding) ...[
                _check(
                  'Temporal generalization (train time × test time)',
                  _generalization,
                  (v) => _generalization = v,
                ),
                const Text(
                  'Contiguous test folds; overlapping epoch samples are purged from training. Scaling is fitted on training data. Descriptive scores are not a significance test.',
                ),
              ],
            ]),
            if (widget.batchMode && showStage4)
              _card('4  Run and export', [
                if (_timingIssue != null)
                  Text(
                    _timingIssue!,
                    style:  TextStyle(color: CcsTheme.resolve(const Color(0xFFD97706))),
                  ),
                _field(_output, 'Output folder'),
                OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () async {
                          final path = await pickDirectorySafe(
                            dialogTitle: 'Choose output folder',
                            currentDirectory: _output.text,
                            fallbackFilePath: _paths.firstOrNull ?? _prepFiles.firstOrNull,
                          );
                          if (path != null && mounted)
                            setState(() => _output.text = path);
                        },
                  icon: const Icon(Icons.folder_open),
                  label: const Text('Choose output folder'),
                ),
                const SizedBox(height: 8),
                FilledButton.icon(
                  onPressed: _canRun ? _run : null,
                  icon: const Icon(Icons.play_arrow),
                  label: Text('Analyse ${_selectedPaths.length} recording(s)'),
                ),
                const SizedBox(height: 8),
                SelectableText(
                  _busy || !_isPrepared
                      ? _status
                      : (_canRun
                            ? 'Ready: ${_conditions.length} conditions · ${_roi.text} · ${_window0.text}–${_window1.text} ms'
                            : 'Choose saved groups for each condition before averaging.'),
                ),
                if (_result != null)
                  TextButton.icon(
                    onPressed: () => Process.run(
                      Platform.isMacOS
                          ? 'open'
                          : Platform.isWindows
                          ? 'explorer'
                          : 'xdg-open',
                      [_output.text],
                    ),
                    icon: const Icon(Icons.folder),
                    label: const Text('Open results folder'),
                  ),
              ]),
          ],
        ),
      );
      final panel = widget.batchMode
          ? settings
          : Column(
              children: [
                Expanded(child: settings),
                Padding(
                  padding: const EdgeInsets.all(10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_timingIssue != null)
                        Text(
                          _timingIssue!,
                          style:  TextStyle(
                            fontSize: 11,
                            color: CcsTheme.resolve(const Color(0xFFD97706)),
                          ),
                        ),
                      Row(
                        children: [
                          IconButton(
                            tooltip: _output.text.isEmpty
                                ? 'Choose results folder'
                                : _output.text,
                            icon: const Icon(Icons.folder_open),
                            onPressed: _busy
                                ? null
                                : () async {
                                    final path = await pickDirectorySafe(
                                      dialogTitle: 'Choose results folder',
                                      currentDirectory: _output.text,
                                      fallbackFilePath:
                                          widget.activeRecording?.path ??
                                          _paths.firstOrNull,
                                    );
                                    if (path != null && mounted)
                                      setState(() => _output.text = path);
                                  },
                          ),
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: _busy
                                  ? () => _service.cancel()
                                  : _canRun
                                  ? _run
                                  : null,
                              icon: Icon(
                                _busy ? Icons.stop : Icons.play_arrow,
                                size: 17,
                              ),
                              label: Text(
                                _busy ? 'Cancel' : widget.linkedReview ? 'Update measurements' : 'Average & analyse ERP',
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (_busy) LinearProgressIndicator(value: _progress),
                      Text(
                        _busy
                            ? _status
                            : (_emptyConditions.isNotEmpty
                                ? 'Ready: ${_validConditions.length} active condition(s) (${_emptyConditions.length} empty condition(s) can be skipped).'
                                : _status),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10,
                          color: CcsTheme.resolve(_emptyConditions.isNotEmpty && !_busy
                              ? const Color(0xFFB45309)
                              : null),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            );
      final results = _resultsPane();
      if (widget.embeddedInEpochWorkspace) {
        return results;
      }
      final body = constraints.maxWidth < 850
          ? Column(
              children: [
                Expanded(child: panel),
                SizedBox(height: constraints.maxHeight * .45, child: results),
              ],
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(width: 375, child: panel),
                const VerticalDivider(width: 1),
                Expanded(child: results),
              ],
            );
      if (widget.batchMode) {
        return _buildUniformErpBatchWorkspace(constraints, results);
      }
      return body;
    },
  );

  Future<void> _runErpStage1Only() async {
    if (_busy) return;
    if (widget.onRunPreprocessing != null) {
      setState(() {
        _busy = true;
        _status = 'Running Stage 1 Preprocessing…';
      });
      try {
        final written = await widget.onRunPreprocessing!();
        if (written.isNotEmpty && mounted) {
          setState(() {
            _paths
              ..clear()
              ..addAll(written);
            _result = null;
            _inspection = null;
            _waveformCache = null;
            _excludedFactorFiles.clear();
          });
          await _inspect();
          if (mounted && _inspection != null) setState(() {
            _batchActiveStage = _isPrepared ? 2 : 1;
            _status = _isPrepared
                ? 'Cleaned epochs are ready. Choose conditions and the ERP measurement window.'
                : 'Preprocessing saved. Next: review task events and condition labels.';
          });
        }
        if (written.isEmpty && mounted) setState(() => _status = 'No cleaned recordings were produced. Review the preprocessing log or load cleaned EEG directly in Events & trials.');
      } catch (e) {
        if (mounted) setState(() => _status = 'Preprocessing failed: $e');
      } finally {
        if (mounted) setState(() => _busy = false);
      }
      return;
    }
    if (_prepFiles.isNotEmpty) {
      setState(() {
        _paths
          ..clear()
          ..addAll(_prepFiles);
        _result = null;
      });
      await _inspect();
    }
  }

  Future<void> _resumeStage(int stage, {bool folder = false}) async {
    if (_busy) return;
    final picked = folder
        ? null
        : await pickFilteredFiles(
            context,
            allowMultiple: true,
            type: FileType.custom,
            allowedExtensions: ['edf', 'fif', 'ccseeg', 'json'],
            recordingsOnly: true,
            dialogTitle: stage == 2
                ? 'Open saved epochs for ERP measurement'
                : 'Open cleaned EEG for task events',
          );
    if (!mounted) return;
    if (folder) {
      setState(() {
        _batchActiveStage = stage;
      });
      await _addFolder(replaceInputs: true);
    } else {
      if (picked == null || picked.files.isEmpty) return;
      final paths = picked.files
          .map((f) => f.path)
          .whereType<String>()
          .toList();
      if (paths.isEmpty) return;
      setState(() {
        _paths
          ..clear()
          ..addAll(paths);
        _inspection = null;
        _result = null;
        _waveformCache = null;
        _subjects.clear();
        _fileFactors.clear();
        _participantGroups.clear();
        _excludedFactorFiles.clear();
        _excludedLevelsByFactor.clear();
        _factorNames.clear();
        _primaryGroupFactor = null;
        _batchActiveStage = stage;
      });
      await _inspect();
    }
    if (!mounted || _inspection == null) return;
    setState(() {
      if (stage == 2 && !_isPrepared) {
        _batchActiveStage = 1;
        _status =
            'Continuous EEG detected. Define task events here before measuring the ERP.';
      } else {
        _batchActiveStage = stage;
        _status = _isPrepared
            ? 'Saved epochs loaded. Existing trial boundaries and condition labels will be reused.'
            : 'Cleaned recordings loaded. Review task events, then continue to ERP measurement.';
      }
    });
  }

  Future<void> _continueToEvents() async {
    if (_busy) return;
    if (_paths.isEmpty) {
      await _resumeStage(1);
      return;
    }
    if (_inspection == null) await _inspect();
    if (mounted && _inspection != null)
      setState(() => _batchActiveStage = _isPrepared ? 2 : 1);
  }

  Future<void> _openBatchGroupStatistics() async {
    if (_result != null && _component.isNotEmpty) {
      await _groupModels(difference: false);
    } else {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => Scaffold(
            appBar: AppBar(title: const Text('ERP group analysis')),
            body: const GroupStatisticsWorkbench(),
          ),
        ),
      );
    }
  }

  Widget _buildErpStepStrip(int step, bool hasResults) {
    const titles = [
      'Prepare EEG',
      'Epoch events',
      'Review grand average',
      'Results & groups',
    ];
    const subtitles = [
      'Preprocess raw files',
      'Define events & trials',
      'Choose a window and ROI',
      'Group stats · figures',
    ];
    const guides = [
      'Add your recordings and preprocess them. Already cleaned or epoched? Jump straight to step 2 or 3.',
      'Choose the events and name each condition (epoching). The same definitions are applied to every file.',
      'Inspect grouped grand-average waveforms, drag to set windows and ROIs for one or several components, then measure all files. Everything is saved automatically.',
      'Run statistics on all measures, then explore and export publication-ready waveform, topography and measure plots.',
    ];
    final done = [
      _paths.isNotEmpty || hasResults,
      (_inspection != null && _paths.isNotEmpty) || hasResults,
      hasResults,
      false,
    ];
    final completed = done.where((d) => d).length;
    return Container(
      color: CcsTheme.resolve(Colors.white, background: true),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              for (var i = 0; i < titles.length; i++) ...[
                Expanded(
                  child: InkWell(
                    key: ValueKey('erp-stage-$i'),
                    borderRadius: BorderRadius.circular(8),
                    onTap: _busy
                        ? null
                        : () => setState(() => _batchActiveStage = i),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: CcsTheme.resolve(step == i
                            ? const Color(0xFFDBEAFE)
                            : Colors.transparent, background: true),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: step == i
                              ? const Color(0xFF2563EB)
                              : const Color(0xFFE2E8F0),
                        ),
                      ),
                      child: Row(
                        children: [
                          CircleAvatar(
                            radius: 12,
                            backgroundColor: CcsTheme.resolve(done[i]
                                ? const Color(0xFF16A34A)
                                : step == i
                                ? const Color(0xFF2563EB)
                                : const Color(0xFF94A3B8), background: true),
                            child: done[i] && step != i
                                ?  Icon(
                                    Icons.check,
                                    size: 14,
                                    color: CcsTheme.resolve(Colors.white),
                                  )
                                : Text(
                                    '${i + 1}',
                                    style:  TextStyle(
                                      color: CcsTheme.resolve(Colors.white),
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  titles[i],
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: step == i
                                        ? FontWeight.bold
                                        : FontWeight.w600,
                                    color: CcsTheme.resolve(const Color(0xFF0F172A)),
                                  ),
                                ),
                                Text(
                                  subtitles[i],
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style:  TextStyle(
                                    fontSize: 10.5,
                                    color: CcsTheme.resolve(Color(0xFF475569)),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                if (i < titles.length - 1)
                   Padding(
                    padding: EdgeInsets.symmetric(horizontal: 2),
                    child: Icon(
                      Icons.chevron_right,
                      size: 18,
                      color: CcsTheme.resolve(Color(0xFF94A3B8)),
                    ),
                  ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: completed / titles.length,
                    minHeight: 6,
                    backgroundColor: CcsTheme.resolve(const Color(0xFFE2E8F0), background: true),
                    color: CcsTheme.resolve(const Color(0xFF16A34A)),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Text(
                'Step ${step + 1} of ${titles.length} · $completed done',
                style:  TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: CcsTheme.resolve(Color(0xFF334155)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
               Icon(
                Icons.lightbulb_outline,
                size: 15,
                color: CcsTheme.resolve(Color(0xFFD97706)),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  guides[step],
                  style:  TextStyle(
                    fontSize: 12,
                    color: CcsTheme.resolve(Color(0xFF334155)),
                  ),
                ),
              ),
            ],
          ),
          const Divider(height: 14),
        ],
      ),
    );
  }

  Widget _buildUniformErpBatchWorkspace(
    BoxConstraints constraints,
    Widget resultsPane,
  ) {
    final step = _batchActiveStage.clamp(0, 3);
    final hasResults = _result != null;
    Widget stageBody;
    switch (step) {
      case 0:
        stageBody = _buildErpStage1Card(onNext: _continueToEvents);
      case 1:
        stageBody = _buildErpStage2Card(
          onPrevious: () => setState(() => _batchActiveStage = 0),
          onNext: _inspection == null || _paths.isEmpty
              ? null
              : () => setState(() => _batchActiveStage = 2),
        );
      case 2:
        stageBody = _buildErpStage3Card(
          onPrevious: () => setState(() => _batchActiveStage = 1),
          onNext: hasResults
              ? () => setState(() {
                  _batchActiveStage = 3;
                })
              : null,
        );
      default:
        stageBody = hasResults
            ? resultsPane
            : Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 680),
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Text(
                            'Continue from saved results',
                            style: TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 12),
                          const Text(
                            'For group comparisons, open the compact measurement table. To inspect ERP traces, open saved waveform results. Neither route repeats preprocessing or epoching.',
                          ),
                          const SizedBox(height: 20),
                          FilledButton.icon(
                            onPressed: _busy ? null : _openBatchGroupStatistics,
                            icon: const Icon(Icons.groups),
                            label: const Text('Group Statistics'),
                          ),
                          const SizedBox(height: 10),
                          OutlinedButton.icon(
                            onPressed: _busy ? null : _openResultFolder,
                            icon: const Icon(Icons.folder_open),
                            label: const Text('Load Saved ERP Folder…'),
                          ),
                          TextButton(
                            onPressed: _busy ? null : _openResult,
                            child: const Text(
                              'Open individual ERP result files…',
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
    }
    final description = switch (step) {
      0 =>
        'Start here for raw EEG. For cleaned EEG, go to Epoch events. For saved epochs, go to Review grand average.',
      1 =>
        _paths.isEmpty
            ? 'Load cleaned continuous EEG here, or use the recordings carried forward from Prepare EEG.'
            : '${_selectedPaths.length} recordings carried forward. Review stimulus events and trial definitions; participant cohorts are assigned later.',
      2 =>
        _isPrepared
            ? '${_selectedPaths.length} saved-epoch recordings ready. Reuse their trials; choose conditions, channels and a measurement window.'
            : 'Review the condition averages, choose a window and ROI, then measure.',
      _ =>
        hasResults
            ? 'Review the measured waveforms or continue to statistics.'
            : 'Load existing ERP results or a measurement table; earlier stages are not required.',
    };
    return Container(
      color: CcsTheme.resolve(const Color(0xFFF0F4F8), background: true),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    'ERP batch workflow',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                  ),
                ),
                if (_busy)
                  TextButton.icon(
                    onPressed: _cancelWork,
                    icon: const Icon(Icons.stop_circle),
                    label: const Text('Cancel'),
                  ),
                OutlinedButton.icon(
                  key: const ValueKey('erp-open-saved-analysis'),
                  onPressed: _busy ? null : _openResultFolder,
                  icon: const Icon(Icons.folder_open, size: 18),
                  label: const Text('Open saved ERP analysis…'),
                ),
                if (!widget.compactLayout)
                  IconButton(
                    key: const ValueKey('erp-toggle-workflow'),
                    tooltip: _workflowCollapsed ? 'Show workflow controls' : 'Hide workflow controls',
                    icon: Icon(_workflowCollapsed ? Icons.expand_more : Icons.expand_less),
                    onPressed: () => setState(() => _workflowCollapsed = !_workflowCollapsed),
                  ),
                TextButton(
                  onPressed: _busy ? null : _clearAllBatchErp,
                  child: const Text('Start over'),
                ),
                if (widget.onCloseBatch != null)
                  IconButton(
                    onPressed: _busy ? null : widget.onCloseBatch,
                    icon: const Icon(Icons.close),
                    tooltip: 'Close batch',
                  ),
              ],
            ),
          ),
          if (_busy) const LinearProgressIndicator(),
          if (_status.isNotEmpty && (!_compactWorkflow || _busy || _status.contains('failed')))
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 3),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _status,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style:  TextStyle(fontSize: 12, color: CcsTheme.resolve(Color(0xFF475569))),
                ),
              ),
            ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!_compactWorkflow) _buildErpStepStrip(step, hasResults),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (!_compactWorkflow) Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(description),
                      ),
                      if (step == 1 || step == 2)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Wrap(
                            spacing: 8,
                            children: [
                              OutlinedButton.icon(
                                onPressed: _busy
                                    ? null
                                    : () => _resumeStage(step),
                                icon: const Icon(Icons.file_open_outlined),
                                label: Text(
                                  step == 1
                                      ? 'Load cleaned EEG…'
                                      : 'Load saved epochs…',
                                ),
                              ),
                              TextButton.icon(
                                onPressed: _busy
                                    ? null
                                    : () => _resumeStage(step, folder: true),
                                icon: const Icon(Icons.folder_open),
                                label: const Text('Choose recording folder…'),
                              ),
                              if (_paths.isNotEmpty)
                                TextButton(
                                  onPressed: _busy ? null : _reviewInputs,
                                  child: Text(
                                    'Review ${_selectedPaths.length} input files…',
                                  ),
                                ),
                            ],
                          ),
                        ),
                      if (step == 2)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  'Save analysis: ${_output.text.isEmpty ? "ERP_Results folder beside the first recording" : _output.text}',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              TextButton(
                                onPressed: _busy
                                    ? null
                                    : () async {
                                        final path = await pickDirectorySafe(
                                          dialogTitle:
                                              'ERP measurement output folder',
                                          currentDirectory: _output.text,
                                          fallbackFilePath: _paths.firstOrNull,
                                        );
                                        if (path != null && mounted)
                                          setState(() => _output.text = path);
                                      },
                                child: const Text('Change output folder…'),
                              ),
                            ],
                          ),
                        ),
                      if (step == 2)
                         Padding(
                          padding: EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                          child: Text('One saved analysis for reopening, a PDF report and a measurement table. Supporting exports are kept in Details.',
                            style: TextStyle(fontSize: 11, color: CcsTheme.resolve(Color(0xFF475569)))),
                        ),
                      if (step == 3 && hasResults)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Wrap(
                            spacing: 8,
                            children: [
                              FilledButton.icon(
                                onPressed: _busy
                                    ? null
                                    : _openBatchGroupStatistics,
                                icon: const Icon(Icons.groups),
                                label: const Text(
                                  'Continue to statistics…',
                                ),
                              ),
                              TextButton(
                                onPressed: _busy ? null : _openGrandAverageLocalizer,
                                child: const Text('Review averages / re-measure…'),
                              ),
                            ],
                          ),
                        ),
                      const SizedBox(height: 8),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                          child: IgnorePointer(
                            ignoring: _busy,
                            child: stageBody,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _erpBatchCardShell({
    required String title,
    required IconData icon,
    required Color color,
    required List<Widget> children,
    required String runLabel,
    required VoidCallback? onRun,
    bool stageEnabled = true,
    ValueChanged<bool>? onStageEnabledChanged,
    VoidCallback? onPrevious,
    VoidCallback? onNext,
    String nextLabel = 'Continue',
  }) {
    const cardColor = Color(0xFFFFFFFF);
    const borderColor = Color(0xFFCBD5E1);
    const textMuted = Color(0xFF475569);

    return Material(
      color: CcsTheme.resolve(cardColor, background: true),
      borderRadius: BorderRadius.circular(8),
      clipBehavior: Clip.antiAlias,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: borderColor),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: CcsTheme.resolve(color.withValues(alpha: 0.08), background: true),
                border:  Border(bottom: BorderSide(color: CcsTheme.resolve(borderColor, border: true))),
              ),
              child: Row(
                children: [
                  Icon(icon, size: 16, color: CcsTheme.resolve(stageEnabled ? color : textMuted)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: CcsTheme.resolve(stageEnabled ? color : textMuted),
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  if (onStageEnabledChanged != null)
                    InkWell(
                      onTap: _busy ? null : () => onStageEnabledChanged(!stageEnabled),
                      borderRadius: BorderRadius.circular(12),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: CcsTheme.resolve(stageEnabled
                              ? color.withValues(alpha: 0.18)
                              : const Color(0xFFF0F4F8), background: true),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: stageEnabled
                                ? color.withValues(alpha: 0.7)
                                : borderColor,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              stageEnabled ? Icons.check_circle : Icons.do_not_disturb_on,
                              size: 13,
                              color: CcsTheme.resolve(stageEnabled ? color : textMuted),
                            ),
                            const SizedBox(width: 4),
                            Text(
                              stageEnabled ? 'Enabled' : 'Skip Stage',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: CcsTheme.resolve(stageEnabled ? color : textMuted),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(12),
                children: children,
              ),
            ),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration:  BoxDecoration(
                border: Border(top: BorderSide(color: CcsTheme.resolve(borderColor, border: true))),
              ),
              child: Row(
                children: [
                  if (onPrevious != null) ...[
                    OutlinedButton.icon(
                      onPressed: onPrevious,
                      icon: const Icon(Icons.arrow_back, size: 14),
                      label: const Text('Previous', style: TextStyle(fontSize: 11)),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: onRun,
                      icon: const Icon(Icons.play_arrow, size: 15),
                      label: Text(
                        runLabel,
                        style: const TextStyle(fontSize: 11.5),
                        overflow: TextOverflow.ellipsis,
                      ),
                      style: FilledButton.styleFrom(
                        backgroundColor: CcsTheme.resolve(color, background: true),
                        foregroundColor: CcsTheme.resolve(Colors.white),
                        disabledBackgroundColor: const Color(0xFFE2E8F0),
                        padding: const EdgeInsets.symmetric(vertical: 10),
                      ),
                    ),
                  ),
                  if (onNext != null) ...[
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: onNext,
                      icon: const Icon(Icons.arrow_forward, size: 14),
                      label: Text(nextLabel, style: const TextStyle(fontSize: 11)),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildErpStage1Card({VoidCallback? onNext}) {
    if (widget.stage1Builder != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextButton.icon(
            onPressed: _busy ? null : () => _resumeStage(1),
            icon: const Icon(Icons.skip_next),
            label: const Text('Already cleaned? Load EEG and define events…'),
          ),
          Expanded(child: widget.stage1Builder!(onNext: onNext, onRun: _runErpStage1Only)),
        ],
      );
    }
    const accentPurple = Color(0xFF8B5CF6);
    const borderColor = Color(0xFFCBD5E1);
    const textMuted = Color(0xFF475569);

    return _erpBatchCardShell(
      title: 'Stage 1: Preprocessing',
      icon: Icons.cleaning_services,
      color: accentPurple,
      onNext: onNext,
      runLabel: 'Run Preprocessing Only',
      onRun: !_busy && _prepFiles.isNotEmpty ? _runErpStage1Only : null,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Files (${_prepFiles.length})',
              style:  TextStyle(
                color: CcsTheme.resolve(textMuted),
                fontSize: 10,
                fontWeight: FontWeight.bold,
              ),
            ),
            Row(
              children: [
                TextButton(
                  onPressed: _busy
                      ? null
                      : () async {
                          final directory = await FilePicker.getDirectoryPath();
                          if (directory == null || !mounted) return;
                          final allFiles = discoverErpRecordings(
                            directory,
                            firstSubjects: 0,
                          );
                          if (allFiles.isEmpty || !mounted) return;
                          final limit = int.tryParse(_limit.text) ?? 0;
                          final selection = await BatchFileSelectionDialog.show(
                            context,
                            initialFiles: allFiles,
                            rootDirectory: directory,
                            existingPaths: _prepFiles,
                            initialSubjectLimit: limit,
                            title: 'Select Preprocessing Files',
                          );
                          if (selection == null || !mounted) return;
                          setState(() {
                            if (selection.replaceExisting) {
                              _prepFiles
                                ..clear()
                                ..addAll(selection.selectedFiles);
                            } else {
                              for (final f in selection.selectedFiles) {
                                if (!_prepFiles.contains(f)) {
                                  _prepFiles.add(f);
                                }
                              }
                            }
                          });
                        },
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(64, 24),
                  ),
                  child: const Text('Add Folder', style: TextStyle(fontSize: 11)),
                ),
                TextButton(
                  onPressed: _busy
                      ? null
                      : () async {
                          final picked = await pickFilteredFiles(
                            context,
                            allowMultiple: true,
                            type: FileType.custom,
                            allowedExtensions: ['edf', 'fif', 'ccseeg', 'json'],
                            recordingsOnly: true,
                          );
                          if (picked == null || !mounted) return;
                          setState(() {
                            for (final f in picked.files) {
                              if (f.path != null && !_prepFiles.contains(f.path)) {
                                _prepFiles.add(f.path!);
                              }
                            }
                          });
                        },
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(40, 24),
                  ),
                  child: const Text('Add', style: TextStyle(fontSize: 11)),
                ),
                TextButton(
                  onPressed: _busy || _prepFiles.isEmpty
                      ? null
                      : () => setState(() => _prepFiles.clear()),
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(40, 24),
                  ),
                  child:  Text(
                    'Clear',
                    style: TextStyle(color: CcsTheme.resolve(Colors.red), fontSize: 11),
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 4),
        Container(
          height: 110,
          decoration: BoxDecoration(
            color: CcsTheme.resolve(const Color(0xFFF0F4F8), background: true),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: borderColor),
          ),
          child: _prepFiles.isEmpty
              ?  Center(
                  child: Text(
                    'No raw files queued for preprocessing',
                    style: TextStyle(color: CcsTheme.resolve(textMuted), fontSize: 11),
                  ),
                )
              : ListView.builder(
                  itemCount: _prepFiles.length,
                  itemBuilder: (context, idx) => ListTile(
                    dense: true,
                    visualDensity: VisualDensity.compact,
                    title: Text(
                      _prepFiles[idx].split(Platform.pathSeparator).last,
                      style: const TextStyle(fontSize: 11),
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: IconButton(
                      icon: const Icon(Icons.close, size: 13),
                      onPressed: _busy
                          ? null
                          : () => setState(() => _prepFiles.removeAt(idx)),
                    ),
                  ),
                ),
        ),
        const SizedBox(height: 10),
         Text(
          'BATCH PARAMETERS · SHARED WITH SINGLE RECORDING',
          style: TextStyle(
            color: CcsTheme.resolve(textMuted),
            fontSize: 9.5,
            fontWeight: FontWeight.bold,
            letterSpacing: 0.6,
          ),
        ),
        const SizedBox(height: 6),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          initiallyExpanded: true,
          title: const Text(
            '1. Channel setup & montage',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
          ),
          subtitle:  Text(
            'Standard 10-20 / ERP-CORE montage & non-EEG channel exclusion',
            style: TextStyle(fontSize: 10.5, color: CcsTheme.resolve(textMuted)),
          ),
          children: [
            _check(
              'Interpolate bad channels automatically',
              _erpPrepBadChannels,
              (v) => _erpPrepBadChannels = v,
            ),
            _check(
              'Re-reference to Average / Linked Mastoids',
              _erpPrepRereference,
              (v) => _erpPrepRereference = v,
            ),
          ],
        ),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          initiallyExpanded: true,
          title: const Text(
            '2. Filtering & signal preparation',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
          ),
          subtitle:  Text(
            'ERP bandpass 0.1–30.0 Hz · Line noise notch · GEDAI cleaning',
            style: TextStyle(fontSize: 10.5, color: CcsTheme.resolve(textMuted)),
          ),
          children: [
            _check(
              'ERP bandpass filter (0.1–30.0 Hz, zero-phase)',
              _erpPrepFilter,
              (v) => _erpPrepFilter = v,
            ),
            _check(
              'GEDAI / ocular & muscle artifact removal',
              _erpPrepGedai,
              (v) => _erpPrepGedai = v,
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildErpStage2Card({VoidCallback? onPrevious, VoidCallback? onNext}) {
    const accentGreen = Color(0xFF10B981);

    return _erpBatchCardShell(
      title: 'Review task events & trial definitions',
      icon: Icons.flag_outlined,
      color: accentGreen,
      onPrevious: onPrevious,
      onNext: onNext,
      nextLabel: 'Continue to grand average review',
      runLabel: _inspection == null ? 'Inspect task events' : 'Refresh event inspection',
      onRun: !_busy && _paths.isNotEmpty ? _inspect : null,
      children: [
        _card('Event definitions', [
          if (!_isPrepared) ...[
            _buildErpCorePresetBar(),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              isExpanded: true,
              initialValue: _eventSource,
              decoration: const InputDecoration(
                labelText: 'Event timing source',
              ),
              items: const [
                DropdownMenuItem(
                  value: 'auto',
                  child: Text('Sidecar preferred, otherwise native events'),
                ),
                DropdownMenuItem(
                  value: 'sidecar',
                  child: Text('EEGLAB .evt sidecar only'),
                ),
                DropdownMenuItem(
                  value: 'native',
                  child: Text('EDF annotations / Status only'),
                ),
              ],
              onChanged: _busy
                  ? null
                  : (v) {
                      setState(() => _eventSource = v!);
                      _inspect();
                    },
            ),
          ],
          DropdownButtonFormField<String>(
            key: ValueKey('erp-task-$_task'),
            initialValue: _task,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'ERP task / preset template',
            ),
            items: [
              'Auto',
              'MMN',
              'N170',
              'N2pc',
              'N400',
              'P3',
              'LRP',
              'ERN',
              'Custom',
            ]
                .map(
                  (v) => DropdownMenuItem(
                    value: v,
                    child: Text(_explicitErpTaskLabel(v, batchMode: true)),
                  ),
                )
                .toList(),
            onChanged: _busy
                ? null
                : (v) {
                    setState(() {
                      _task = v!;
                      if (v == 'Custom') _regroupEpochs = false;
                    });
                    _inspect();
                  },
          ),
          const SizedBox(height: 8),
          if (_profile != null)
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text(
                'Component guide',
                style: TextStyle(fontSize: 12),
              ),
              children: [
                Text(
                  erpTaskGuides[_profile!['task']] ?? erpTaskGuides['Custom']!,
                ),
              ],
            ),
          if (_scanFiles.isNotEmpty) ...[
            const SizedBox(height: 6),
            for (final task in _scanFiles
                .map((f) => erpMap(f['profile'])['task'])
                .whereType<String>()
                .toSet())
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  '$task · ${_scanFiles.where((f) => erpMap(f['profile'])['task'] == task).length} recordings',
                ),
                subtitle: Text(() {
                  final p = erpMap(
                    _scanFiles.firstWhere(
                      (f) => erpMap(f['profile'])['task'] == task,
                    )['profile'],
                  );
                  final w = erpNumbers(p['window']);
                  return '${(p['roi'] as List).join(', ')} · ${(w.first * 1000).round()}–${(w.last * 1000).round()} ms';
                }()),
                trailing: TextButton(
                  onPressed: _busy
                      ? null
                      : () {
                          setState(() => _task = task);
                          _inspect();
                        },
                  child: const Text('Review'),
                ),
              ),
          ],
          if (_profile != null) ...[
            const SizedBox(height: 8),
            _field(_componentLabel, 'Component name'),
            _buildConditionEditor(),
            _differencePicker(),
          ],
          if (!_isPrepared)
            _check(
              'Require correct stimulus responses (where applicable)',
              _correct,
              (v) => _correct = v,
            ),
        ]),
      ],
    );
  }

  Widget _buildErpStage3Card({VoidCallback? onPrevious, VoidCallback? onNext}) {
    const accentAmber = Color(0xFFF59E0B);
    final reviewed = _reviewedAverage == _averageReviewKey();

    return _erpBatchCardShell(
      title: 'Review grand average and measure',
      icon: Icons.analytics_outlined,
      color: accentAmber,
      onPrevious: onPrevious,
      onNext: onNext,
      runLabel: reviewed
          ? 'Measure ERP for ${_selectedPaths.length} recording(s)'
          : 'Review grand average…',
      onRun: !_canRun ? null : reviewed ? _run : _openGrandAverageLocalizer,
      children: [
        if (_paths.isEmpty) const Padding(padding: EdgeInsets.all(12), child: Text('To review .ccserp files, use Open saved ERP analysis above. To measure saved EEG epochs, use Load saved epochs. For continuous EEG, return to Events & trials.')),
        if (_paths.isNotEmpty) ...[
          const Text('Choose the difference, then review the condition averages. Select the electrodes and time window before measuring.'),
          _differencePicker(),
          Text('ROI: ${_roi.text} · Window: ${_window0.text}–${_window1.text} ms'),
          if (reviewed) TextButton(
            onPressed: _busy ? null : _openGrandAverageLocalizer,
            child: const Text('Edit reviewed window and ROI…'),
          ),
        ],
        ExpansionTile(title: const Text('Output options'), children: [
          _check('Component measurement CSV', _stage4ExportComponentCsv, (v) => _stage4ExportComponentCsv = v),
          _check('Waveform SVG figures', _stage4ExportSvg, (v) => _stage4ExportSvg = v),
          _check('Grand-average waveform CSV', _stage4ExportGaWaves, (v) => _stage4ExportGaWaves = v),
          _check('Open statistics when measuring finishes', _stage4AutoOpenStats, (v) => _stage4AutoOpenStats = v),
        ]),

        ExpansionTile(title: const Text('Edit timing and electrodes manually'), children: [
          _field(
            _roi,
            _profile?['lateralized'] == true
                ? 'Left ROI, right ROI'
                : 'Electrodes / ROI',
          ),
          if (!_isPrepared)
            _pair('Epoch', _epoch0, _epoch1)
          else
            Text(
              'Saved trial window: ${_epoch0.text} to ${_epoch1.text} ms (preserved)',
            ),
          const SizedBox(height: 6),
          _pair('Baseline', _base0, _base1),
          const SizedBox(height: 6),
          _pair('Measurement window', _window0, _window1),
          const SizedBox(height: 6),
          if (_profile != null)
            DropdownButtonFormField<double>(
              initialValue: (_profile!['polarity'] as num).toDouble(),
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Expected component polarity (peak sign)',
              ),
              items: const [
                DropdownMenuItem(
                  value: -1,
                  child: Text('Negative-going peak (N1, N170, N2, MMN, N400)'),
                ),
                DropdownMenuItem(
                  value: 1,
                  child: Text('Positive-going peak (P1, P2, P300, LPP)'),
                ),
              ],
              onChanged: _busy
                  ? null
                  : (v) => setState(() => _profile!['polarity'] = v!),
            ),
          const SizedBox(height: 10),
          if (_components.isNotEmpty) ...[
              Text(
                'Defined ERP Components (${_components.length}):',
                style:  TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: CcsTheme.resolve(const Color(0xFF0284C7)),
                ),
              ),
              const SizedBox(height: 4),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final c in _components)
                    Chip(
                      visualDensity: VisualDensity.compact,
                      label: Text(
                        '${c.name}: ${c.windowStartMs.round()}–${c.windowEndMs.round()} ms (${c.roiChannels.join(",")})',
                        style: const TextStyle(fontSize: 10.5),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
            ],
            if (_profile == null && _scanFiles.isEmpty) ...[
              const SizedBox(height: 8),
              _pair('Measurement window', _window0, _window1),
            ],
            if (_waveformCache != null && _result != null) ...[
              const SizedBox(height: 6),
              SizedBox(
                width: double.infinity,
                child: FilledButton.tonalIcon(
                  onPressed: _busy
                      ? null
                      : () => _fastRecomputeFromCache(
                          reason: 'Fast cache recompute',
                        ),
                  icon: const Icon(Icons.bolt, size: 16),
                  label: const Text(
                    'Fast Recompute (from cache · ms)',
                    style: TextStyle(fontSize: 11.5),
                  ),
                ),
              ),
            ],
          ]),
        ExpansionTile(title: const Text('Measures and advanced models'), children: [
          const Text(
            'All measures are extracted for every component, condition and participant and passed to the statistics step. Untick any you do not need.',
            style: TextStyle(fontSize: 11),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 2,
            children: [
              for (final m in kErpMeasureSpecs)
                FilterChip(
                  visualDensity: VisualDensity.compact,
                  label: Text(m.label, style: const TextStyle(fontSize: 11)),
                  selected: _measures.contains(m.key),
                  onSelected: _busy
                      ? null
                      : (v) => setState(() {
                          if (v) {
                            _measures.add(m.key);
                          } else if (_measures.length > 1) {
                            _measures.remove(m.key);
                          }
                        }),
                ),
            ],
          ),
          const SizedBox(height: 8),
          _field(
            _reject,
            'Amplitude rejection threshold (µV; 0 = off)',
            helper: 'Use Stage 1 Preprocessing or amplitude rejection.',
          ),
          _field(_bin, 'Model / statistical time-bin width (ms)'),
          _field(_permutations, 'Group sign-flip permutations'),
          _check(
            'Regression ERP (multichannel OLS)',
            _regression,
            (v) => _regression = v,
          ),
          if (_regression)
            _field(
              _metadata,
              'Optional trial predictor CSV path',
            ),
          if (!_isPrepared)
            _check(
              'Overlap correction (Unfold-style FIR / LSQR)',
              _deconvolution,
              (v) => _deconvolution = v,
            ),
          _check(
            'Time-resolved neural decoding (shrinkage LDA)',
            _decoding,
            (v) => _decoding = v,
          ),
          if (_decoding)
            _check(
              'Temporal generalization (train time × test time)',
              _generalization,
              (v) => _generalization = v,
            ),
          _check(
            'Export individual-trial measurements (advanced)',
            _exportTrials,
            (v) => _exportTrials = v,
          ),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text(
              'Solver, decoding and response parameters',
              style: TextStyle(fontSize: 12),
            ),
            children: [
              if (!_isPrepared)
                _pair('Response association window', _rtMin, _rtMax),
              _field(_folds, 'Blocked decoding folds (2–20)'),
              _field(_shrinkage, 'LDA shrinkage (0–1)'),
              if (!_isPrepared) ...[
                _field(_lsqrTolerance, 'Overlap solver tolerance'),
                _field(_lsqrIterations, 'Overlap solver maximum iterations'),
              ],
            ],
          ),
        ]),
      ],
    );
  }

  Future<void> _reviewInputs() async {
    final kept = Set<String>.from(_paths);
    final filterCtrl = TextEditingController();
    await showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) {
          final q = filterCtrl.text.trim().toLowerCase();
          final visible = _paths
              .where(
                (p) =>
                    q.isEmpty ||
                    p.toLowerCase().contains(q) ||
                    (_subjects[p] ?? '').toLowerCase().contains(q),
              )
              .toList();
          return AlertDialog(
            title: Row(
              children: [
                const Expanded(
                  child: Text('Recordings and participant IDs'),
                ),
                Text(
                  '${kept.length} / ${_paths.length} selected',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
            content: SizedBox(
              width: 820,
              height: 480,
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: filterCtrl,
                          decoration: const InputDecoration(
                            prefixIcon: Icon(Icons.search, size: 18),
                            labelText: 'Filter recordings or participant IDs',
                            isDense: true,
                            border: OutlineInputBorder(),
                          ),
                          onChanged: (_) => update(() {}),
                        ),
                      ),
                      const SizedBox(width: 8),
                      TextButton(
                        onPressed: () => update(() => kept.addAll(visible)),
                        child: const Text('Select all'),
                      ),
                      TextButton(
                        onPressed: () => update(() => kept.removeAll(visible)),
                        child: const Text('Deselect all'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: ListView.builder(
                      itemCount: visible.length,
                      itemBuilder: (context, i) {
                        final path = visible[i];
                        final scan = _scanFiles
                            .where((f) => f['path'] == path)
                            .firstOrNull;
                        return CheckboxListTile(
                          value: kept.contains(path),
                          controlAffinity: ListTileControlAffinity.leading,
                          onChanged: (v) => update(() {
                            if (v == true) {
                              kept.add(path);
                            } else {
                              kept.remove(path);
                            }
                          }),
                          title: Text(path.split(Platform.pathSeparator).last),
                          subtitle: Text(
                            scan?['error']?.toString() ??
                                '${scan?['marker_source'] ?? 'Inspect to read markers'} · ${scan?['event_count'] ?? 0} events\nTiming comparison: ${_timingSummary(scan?['timing_audit'])}',
                          ),
                          secondary: SizedBox(
                            width: 150,
                            child: TextFormField(
                              initialValue: _subjects[path] ?? '',
                              decoration: const InputDecoration(
                                labelText: 'Participant ID',
                                isDense: true,
                              ),
                              onChanged: (v) => _subjects[path] = v.trim(),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton.icon(
                onPressed: () async {
                  Navigator.pop(context);
                  await _addFiles();
                },
                icon: const Icon(Icons.add, size: 16),
                label: const Text('+ Files'),
              ),
              TextButton.icon(
                onPressed: () async {
                  Navigator.pop(context);
                  await _addFolder();
                },
                icon: const Icon(Icons.folder_open, size: 16),
                label: const Text('+ Folder'),
              ),
              FilledButton(
                onPressed: () {
                  _paths.removeWhere((p) => !kept.contains(p));
                  Navigator.pop(context);
                },
                child: Text('Done (${kept.length})'),
              ),
            ],
          );
        },
      ),
    );
    filterCtrl.dispose();
    if (mounted) setState(() {});
  }

  Future<void> _reviewMarkers() async {
    final counts = <String, int>{};
    for (final f in _scanFiles) {
      erpMap(
        f['marker_counts'],
      ).forEach((k, v) => counts[k] = (counts[k] ?? 0) + (v as num).toInt());
    }
    await showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('Detected marker assignments'),
          content: SizedBox(
            width: 650,
            height: 470,
            child: Column(
              children: [
                TextField(
                  controller: _markerSearch,
                  decoration: const InputDecoration(labelText: 'Find marker'),
                  onChanged: (_) => update(() {}),
                ),
                Expanded(
                  child: ListView(
                    children: [
                      for (final key in counts.keys.where(
                        (k) => k.toLowerCase().contains(
                          _markerSearch.text.toLowerCase(),
                        ),
                      ))
                        ListTile(
                          title: Text('$key · ${counts[key]} events'),
                          trailing: SegmentedButton<String>(
                            segments: [
                              for (final c in _conditions)
                                ButtonSegment(
                                  value: c.name,
                                  label: Text(
                                    c.name.length > 8
                                        ? '${c.name.substring(0, 7)}…'
                                        : c.name,
                                    style: const TextStyle(fontSize: 11),
                                  ),
                                ),
                              const ButtonSegment(
                                value: '-',
                                label: Text(
                                  'Ignore',
                                  style: TextStyle(fontSize: 11),
                                ),
                              ),
                            ],
                            selected: {
                              () {
                                for (final c in _conditions) {
                                  final list = c.codesController.text
                                      .split(',')
                                      .map((s) => s.trim());
                                  if (list.contains(key)) return c.name;
                                }
                                return '-';
                              }(),
                            },
                            onSelectionChanged: (v) {
                              final sel = v.first;
                              for (final c in _conditions) {
                                final list = c.codesController.text
                                    .split(',')
                                    .map((s) => s.trim())
                                    .where((s) => s != key && s.isNotEmpty)
                                    .toList();
                                if (c.name == sel) {
                                  list.add(key);
                                }
                                c.codesController.text = list.join(', ');
                              }
                              update(() {});
                            },
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Use these assignments'),
            ),
          ],
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  Map<String, dynamic> get _display {
    if (_file != null) {
      return _results.firstWhere((f) => f['path'] == _file, orElse: () => {});
    }
    return _groups.firstWhere((g) => g['task'] == _component, orElse: () => {});
  }

  Future<void> _writeGroupModelsCsv(
    String path, {
    bool difference = false,
  }) async {
    if (_result == null || _component.isEmpty) return;
    final dir = Directory(File(path).parent.path);
    await dir.create(recursive: true);
    String quote(dynamic v) => '"${v.toString().replaceAll('"', '""')}"';
    final extraFactorCols = <String>{
      for (final f in _fileFactors.values)
        for (final k in f.keys)
          if (!const {'subject', 'group', 'subjid', 'filename', 'participant_id'}
              .contains(k.toLowerCase()))
            k,
    }.toList()
      ..sort();
    final lines = <String>[
      [
        'filename',
        'subjid',
        'group',
        ...extraFactorCols,
        'condn',
        'component',
        'Chan',
        'Epoch',
        'epoch_label',
        'Condition',
        for (final m in kErpMeasureSpecs)
          if (_measures.contains(m.key)) m.column,
      ].join(','),
    ];
    List<dynamic> measureVals(Map<String, dynamic> m) => [
      for (final spec in kErpMeasureSpecs)
        if (_measures.contains(spec.key))
          m[spec.key] is num ? (m[spec.key] as num) * spec.scale : '',
    ];
    final taskFiles = _results
        .where(
          (f) =>
              f['task'] == _component &&
              !_excludedFactorFiles.contains('${f['path'] ?? ''}'),
        )
        .toList();
    final hasMultiComp =
        _components.length > 1 ||
        taskFiles.any(
          (f) =>
              ((f['component_measurements'] as List?) ?? const []).isNotEmpty,
        );
    for (final file in taskFiles) {
      final profile = erpMap(file['profile']);
      final filePath = '${file['path'] ?? ''}';
      final fFactors = _fileFactors[filePath] ?? const <String, String>{};
      final subjid = file['subject'].toString();
      final groupVal =
          (fFactors['Group'] ??
                  fFactors['group'] ??
                  _participantGroups[subjid] ??
                  '${file['group'] ?? ''}')
              .trim();
      final effGrp = groupVal.isEmpty ? 'Unknown' : groupVal;
      final extraVals = [
        for (final col in extraFactorCols) quote(fFactors[col] ?? 'Unknown'),
      ];
      final compMeas = (file['component_measurements'] as List?) ?? const [];
      if (hasMultiComp && compMeas.isNotEmpty) {
        for (final rawCm in compMeas) {
          final cm = erpMap(rawCm);
          final cond = '${cm['condition'] ?? ''}';
          if (difference && cond != 'B_minus_A') continue;
          if (!difference && cond == 'B_minus_A') continue;
          final label = cond == 'B_minus_A' ? 'B - A' : cond;
          final roiJoin = ((cm['roi'] as List?) ?? const []).join('+');
          final compName = '${cm['component'] ?? _component}';
          final m = erpMap(cm['measures']);
          lines.add(
            [
              quote(file['path']),
              quote(subjid),
              quote(effGrp),
              ...extraVals,
              quote(file['task']),
              quote(compName),
              quote(roiJoin),
              '1',
              quote(label),
              quote(label),
              ...measureVals(m),
            ].join(','),
          );
        }
        continue;
      }
      final condNames =
          (file['condition_names'] as List?)?.cast<String>() ?? [];
      final keys = difference
          ? ['B_minus_A']
          : (condNames.isNotEmpty ? condNames : ['A', 'B']);
      final compName = _components.isNotEmpty
          ? _components.first.name
          : (_componentLabel.text.trim().isNotEmpty
                ? _componentLabel.text.trim()
                : '${file['task']}');

      for (final key in keys) {
        final m = erpMap(erpMap(file['measurements'])[key]);
        final label = difference
            ? 'B - A'
            : (condNames.contains(key)
                  ? key
                  : (profile['lateralized'] == true
                        ? (key == 'A' ? 'Ipsilateral' : 'Contralateral')
                        : profile[key == 'A' ? 'a_name' : 'b_name']));
        lines.add(
          [
            quote(file['path']),
            quote(file['subject']),
            quote(effGrp),
            ...extraVals,
            quote(file['task']),
            quote(compName),
            quote(((profile['roi'] as List?) ?? const []).join('+')),
            '1',
            quote(label),
            quote(label),
            ...measureVals(m),
          ].join(','),
        );
      }
    }
    await File(path).writeAsString('${lines.join('\n')}\n');
  }

  Future<void> _groupModels({bool difference = false}) async {
    if (_result == null || _component.isEmpty) return;
    final files = _results.where((f) => f['task'] == _component &&
        !_excludedFactorFiles.contains('${f['path']}'));
    final definitions = {
      for (final file in files)
        () {
          final profile = erpMap(file['profile']);
          final roi = (profile['roi'] as List? ?? []).map((v) => '$v'.toUpperCase()).toList()..sort();
          return jsonEncode([roi, profile['window'], profile['baseline'],
          profile['polarity'], profile['components']]);
        }(),
    };
    if (_availableSplitFactors(files.toList()).contains('Session') &&
        definitions.length > 1) {
      await showDialog<void>(context: context, builder: (ctx) => AlertDialog(
        title: const Text('Use a common measurement across sessions'),
        content: const Text('These sessions were measured with different settings. Review the averages and re-measure with the same electrodes, window and peak sign before comparing sessions.'),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
      ));
      return;
    }
    final path =
        '${_output.text}/Details/Group_Statistics/ERP_${_component}_${difference ? 'difference' : 'conditions'}_group_input.csv';
    await _writeGroupModelsCsv(path, difference: difference);
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) => Scaffold(
          appBar: AppBar(
            title: const Text('ERP statistics'),
          ),
          body: GroupStatisticsWorkbench(initialCsvPath: path, fromErpReview: true),
        ),
      ),
    );
  }

  Future<void> _showSubjectPickerDialog(
    BuildContext context,
    List<Map<String, dynamic>> current,
    Map<String, dynamic> d,
  ) async {
    final queryCtrl = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) {
          final q = queryCtrl.text.trim().toLowerCase();
          final matches = <int>[];
          for (var i = 0; i < current.length; i++) {
            final rf = current[i];
            final info = _describeRecording(rf);
            final subj = info['subject'] ?? '';
            final grp = (_participantGroups[subj] ?? '${rf['group'] ?? ''}').trim();
            final hay =
                '${info['subject']} ${info['session']} ${info['fileName']} $grp'
                    .toLowerCase();
            if (q.isEmpty || hay.contains(q)) {
              matches.add(i);
            }
          }
          return AlertDialog(
            title: Row(
              children: [
                 Icon(Icons.person_search, size: 20, color: CcsTheme.resolve(const Color(0xFF0284C7))),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Select Subject / Session (${current.length} files)',
                    style: const TextStyle(fontSize: 16),
                  ),
                ),
                TextButton.icon(
                  onPressed: () {
                    setState(() => _file = null);
                    Navigator.pop(ctx);
                  },
                  icon:  Icon(Icons.star, size: 15, color: CcsTheme.resolve(const Color(0xFFD97706))),
                  label: const Text('Grand Average'),
                ),
              ],
            ),
            content: SizedBox(
              width: 560,
              height: 440,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: queryCtrl,
                    autofocus: true,
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search, size: 18),
                      hintText: 'Search participant ID, session, group, or file…',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (_) => update(() {}),
                  ),
                  const SizedBox(height: 8),
                  ListTile(
                    dense: true,
                    selected: _file == null,
                    leading:  Icon(Icons.groups, color: CcsTheme.resolve(const Color(0xFF0284C7))),
                    title: Text(
                      '★ Grand Average (${d['n_subjects'] ?? current.length} subj · ${current.length} files)',
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5),
                    ),
                    onTap: () {
                      setState(() => _file = null);
                      Navigator.pop(ctx);
                    },
                  ),
                  const Divider(height: 8),
                  Expanded(
                    child: ListView.builder(
                      itemCount: matches.length,
                      itemBuilder: (_, mIdx) {
                        final idx = matches[mIdx];
                        final rf = current[idx];
                        final path = '${rf['path'] ?? ''}';
                        final info = _describeRecording(rf);
                        final subj = info['subject'] ?? '';
                        final grp = (_participantGroups[subj] ?? '${rf['group'] ?? ''}').trim();
                        final effGrp = grp.isEmpty ? 'Unknown' : grp;
                        return ListTile(
                          dense: true,
                          selected: _file == path,
                          leading: Text('#${idx + 1}', style: const TextStyle(fontSize: 11)),
                          title: Text(
                            '${info['subject']} · ${info['session']}',
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                          ),
                          subtitle: Text(
                            '${info['fileName']}',
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 10.5),
                          ),
                          trailing: Chip(
                            visualDensity: VisualDensity.compact,
                            label: Text(effGrp, style: const TextStyle(fontSize: 10)),
                          ),
                          onTap: () {
                            setState(() {
                              _file = path;
                              if (_lazySubjectPath != path) {
                                _lazySubjectRecording = null;
                              }
                            });
                            Navigator.pop(ctx);
                          },
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Close'),
              ),
            ],
          );
        },
      ),
    );
    queryCtrl.dispose();
  }

  ({
    Map<String, dynamic> modelFile,
    int nDecodeSubj,
    double? decodeMeanAuc,
    double? decodeSemAuc,
    double? decodePValue,
    int nRegSubj,
    int nDeconvSubj,
  })
  _aggregateGroupModelFile(
    List<Map<String, dynamic>> current,
    Map<String, dynamic> d,
  ) {
    if (_file != null || current.length <= 1) {
      final f = _file == null ? (current.isEmpty ? <String, dynamic>{} : current.first) : d;
      return (
        modelFile: f,
        nDecodeSubj: f['decoding'] is Map ? 1 : 0,
        decodeMeanAuc: null,
        decodeSemAuc: null,
        decodePValue: null,
        nRegSubj: f['regression'] is Map ? 1 : 0,
        nDeconvSubj: f['deconvolution'] is Map ? 1 : 0,
      );
    }

    final base = current.first;
    final out = <String, dynamic>{
      ...d,
      'subject': 'Grand Average (${d['n_subjects'] ?? current.length} subj)',
      'profile': erpMap(base['profile']),
      'labels': d['labels'] ?? base['labels'],
    };

    // Aggregate decoding across subjects
    final win0Sec = (double.tryParse(_window0.text) ?? 300.0) / 1000.0;
    final win1Sec = (double.tryParse(_window1.text) ?? 600.0) / 1000.0;
    final decBySubj = <String, List<Map<String, dynamic>>>{};
    for (final f in current) {
      if (f['decoding'] is Map) {
        final s = '${f['subject'] ?? f['path'] ?? ''}'.trim();
        decBySubj.putIfAbsent(s, () => []).add(erpMap(f['decoding']));
      }
    }
    double? meanWinAuc;
    double? semWinAuc;
    double? pWinAuc;
    if (decBySubj.isNotEmpty) {
      final firstDec = decBySubj.values.first.first;
      final times = erpNumbers(firstDec['times']);
      final nT = times.length;
      final decChannels = (firstDec['channels'] as List?)?.cast<String>() ?? <String>[];
      final subjAucs = <List<double>>[];
      final subjWins = <double>[];
      for (final sDecs in decBySubj.values) {
        final ws = [for (final m in sDecs) erpNumbers(m['auc'])].where((a) => a.length == nT).toList();
        if (ws.isEmpty) continue;
        final sMean = List<double>.generate(nT, (t) {
          var s = 0.0;
          for (final w in ws) {
            s += w[t];
          }
          return s / ws.length;
        });
        subjAucs.add(sMean);
        var sum = 0.0;
        var cnt = 0;
        for (var t = 0; t < nT; t++) {
          if (times[t] >= win0Sec && times[t] <= win1Sec) {
            sum += sMean[t];
            cnt++;
          }
        }
        if (cnt > 0) subjWins.add(sum / cnt);
      }
      if (subjAucs.isNotEmpty) {
        final gaAuc = List<double>.generate(nT, (t) {
          var s = 0.0;
          for (final w in subjAucs) {
            s += w[t];
          }
          return s / subjAucs.length;
        });
        // Paired sign-flip permutation p-value vs 0.5
        if (subjWins.length >= 2) {
          final m = subjWins.reduce((a, b) => a + b) / subjWins.length;
          meanWinAuc = m;
          var sq = 0.0;
          for (final v in subjWins) {
            sq += (v - m) * (v - m);
          }
          semWinAuc = math.sqrt((sq / (subjWins.length - 1)) / subjWins.length);
          final rng = math.Random(42);
          final obsDiff = (m - 0.5).abs();
          var ge = 0;
          const nPerm = 1000;
          for (var p = 0; p < nPerm; p++) {
            var s = 0.0;
            for (final v in subjWins) {
              s += (rng.nextBool() ? 1.0 : -1.0) * (v - 0.5);
            }
            if ((s / subjWins.length).abs() >= obsDiff - 1e-12) ge++;
          }
          pWinAuc = (ge + 1) / (nPerm + 1);
        } else if (subjWins.length == 1) {
          meanWinAuc = subjWins.first;
        }
        out['decoding'] = {
          ...firstDec,
          'auc': gaAuc,
          'folds_used': '${firstDec['folds_used'] ?? ''} (N=${subjAucs.length} subj)',
        };
        if (decChannels.isNotEmpty && d['topo_difference'] is List) {
          out['topo_difference'] = d['topo_difference'];
        }
      }
    }

    // Aggregate regression & deconvolution coefficients across subjects
    int nRegSubj = 0;
    int nDeconvSubj = 0;
    for (final key in ['regression', 'deconvolution']) {
      final bySubj = <String, List<Map<String, dynamic>>>{};
      for (final f in current) {
        if (f[key] is Map) {
          final s = '${f['subject'] ?? f['path'] ?? ''}'.trim();
          bySubj.putIfAbsent(s, () => []).add(erpMap(f[key]));
        }
      }
      if (bySubj.isEmpty) continue;
      if (key == 'regression') nRegSubj = bySubj.length;
      if (key == 'deconvolution') nDeconvSubj = bySubj.length;
      final firstM = bySubj.values.first.first;
      final times = erpNumbers(firstM['times']);
      final channels = (firstM['channels'] as List? ?? const []).cast<String>();
      final predictors = (firstM['predictors'] as List? ?? const []).cast<String>();
      final nP = predictors.length;
      final nC = channels.length;
      final nT = times.length;
      if (nP == 0 || nC == 0 || nT == 0) continue;

      final accum = List.generate(
        nP,
        (_) => List.generate(nC, (_) => List<double>.filled(nT, 0.0)),
      );
      var usedSubj = 0;
      for (final sMaps in bySubj.values) {
        final sAccum = List.generate(
          nP,
          (_) => List.generate(nC, (_) => List<double>.filled(nT, 0.0)),
        );
        var sUsed = 0;
        for (final m in sMaps) {
          final coeff = m['coefficients'] as List?;
          if (coeff == null || coeff.length != nP) continue;
          var ok = true;
          for (var p = 0; p < nP; p++) {
            final chRows = coeff[p] as List?;
            if (chRows == null || chRows.length != nC) {
              ok = false;
              break;
            }
          }
          if (!ok) continue;
          for (var p = 0; p < nP; p++) {
            final chRows = coeff[p] as List;
            for (var c = 0; c < nC; c++) {
              final vec = erpNumbers(chRows[c]);
              for (var t = 0; t < nT && t < vec.length; t++) {
                sAccum[p][c][t] += vec[t];
              }
            }
          }
          sUsed++;
        }
        if (sUsed > 0) {
          for (var p = 0; p < nP; p++) {
            for (var c = 0; c < nC; c++) {
              for (var t = 0; t < nT; t++) {
                accum[p][c][t] += sAccum[p][c][t] / sUsed;
              }
            }
          }
          usedSubj++;
        }
      }
      if (usedSubj > 0) {
        final meanCoeffs = [
          for (var p = 0; p < nP; p++)
            [
              for (var c = 0; c < nC; c++)
                [for (var t = 0; t < nT; t++) accum[p][c][t] / usedSubj],
            ],
        ];
        out[key] = {
          ...firstM,
          'method': '${firstM['method'] ?? key} (Grand Average N=$usedSubj participants)',
          'coefficients': meanCoeffs,
        };
      }
    }

    // Attach grand channel_a / channel_b / channel_difference if present
    final gaCondCh = erpMap(d['channel_conditions']);
    final condNames = (d['condition_names'] as List? ?? const []).cast<String>();
    final refCh = base['labels'] as List? ?? const [];
    final labels = (d['labels'] as List? ?? refCh).cast<String>();
    if (condNames.isNotEmpty && gaCondCh[condNames.first] is List) {
      final aGrid = gaCondCh[condNames.first] as List;
      out['channel_a'] = {
        for (var i = 0; i < labels.length && i < aGrid.length; i++)
          labels[i]: aGrid[i],
      };
      if (condNames.length >= 2 && gaCondCh[condNames[1]] is List) {
        final bGrid = gaCondCh[condNames[1]] as List;
        out['channel_b'] = {
          for (var i = 0; i < labels.length && i < bGrid.length; i++)
            labels[i]: bGrid[i],
        };
      }
    }
    return (
      modelFile: out,
      nDecodeSubj: decBySubj.length,
      decodeMeanAuc: meanWinAuc,
      decodeSemAuc: semWinAuc,
      decodePValue: pWinAuc,
      nRegSubj: nRegSubj,
      nDeconvSubj: nDeconvSubj,
    );
  }

  Future<void> _chooseRecordedEventCodes() async {
    final available = _savedGroups;
    if (available.isEmpty || _profile == null) return;
    String? find(String code) => available.where((v) => workbenchEventCode(v) == code).firstOrNull;
    String? standard = find('51'), deviant = find('52');
    final mapping = await showDialog<List<String>>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, update) => AlertDialog(
        title: const Text('Choose the recorded stimulus codes'),
        content: SizedBox(width: 480, child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Confirm which events are Standard and Deviant for your experiment. The current channels and time windows will be retained.'),
          const SizedBox(height: 16),
          for (final isStandard in [true, false]) Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: DropdownButtonFormField<String>(
              isExpanded: true,
              initialValue: isStandard ? standard : deviant,
              decoration: InputDecoration(labelText: isStandard ? 'Standard event' : 'Deviant event'),
              items: [for (final label in available) DropdownMenuItem(value: label,
                child: Text('$label (${_savedGroupTrialCount(label)} events)'))],
              onChanged: (v) => update(() { if (isStandard) { standard = v; } else { deviant = v; } }),
            ),
          ),
        ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: standard == null || deviant == null || standard == deviant
            ? null : () => Navigator.pop(context, [standard!, deviant!]),
            child: const Text('Apply event mapping')),
        ],
      )),
    );
    if (mapping == null || !mounted) return;
    setState(() {
      final profile = <String, dynamic>{..._profile!,
        'task': 'Custom', 'a_name': 'Standard', 'b_name': 'Deviant',
        'a_codes': [mapping[0]], 'b_codes': [mapping[1]],
        'conditions': [
          {'name': 'Standard', 'codes': [mapping[0]]},
          {'name': 'Deviant', 'codes': [mapping[1]]},
        ],
      };
      _task = 'Custom';
      _regroupEpochs = false;
      _profiles.clear();
      _fillProfile(profile);
      _status = 'Recorded events mapped: Standard ${mapping[0]}, Deviant ${mapping[1]}. Review timing, then continue.';
    });
  }

  Widget _buildConditionEditor() {
    final emptyConditions = _emptyConditions;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Conditions (${_conditions.length})',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            TextButton.icon(
              onPressed: _busy
                  ? null
                  : () {
                      setState(() {
                        final nextIdx = _conditions.length + 1;
                        _conditions.add(
                          ErpConditionConfig(
                            name: 'Condition $nextIdx',
                            codes: [],
                            savedGroups: [],
                          ),
                        );
                      });
                    },
              icon: const Icon(Icons.add, size: 16),
              label: const Text('Add Condition'),
            ),
          ],
        ),
        if (!_isPrepared && _savedGroups.isNotEmpty)
          OutlinedButton.icon(
            key: const ValueKey('erp-choose-recorded-events'),
            onPressed: _busy ? null : _chooseRecordedEventCodes,
            icon: const Icon(Icons.edit_note),
            label: const Text('Choose recorded event codes…'),
          ),
        if (emptyConditions.isNotEmpty) ...[
          Container(
            margin: const EdgeInsets.only(top: 4, bottom: 8),
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: CcsTheme.resolve(Colors.amber.withValues(alpha: 0.12), background: true),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: Colors.amber.shade700.withValues(alpha: 0.5)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.warning_amber_rounded, size: 18, color: CcsTheme.resolve(Color(0xFFB45309))),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _isPrepared
                            ? '${emptyConditions.length} condition(s) have 0 matching epochs in these recordings:'
                            : '${emptyConditions.length} condition(s) have no matching events in these recordings:',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: CcsTheme.resolve(Color(0xFFB45309)),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                for (final ec in emptyConditions)
                  Padding(
                    padding: const EdgeInsets.only(left: 24, bottom: 2),
                    child: Text(
                      '• ${ec.name.isNotEmpty ? ec.name : "Condition"} (${_isPrepared ? "0 epochs" : "0 events"})',
                      style:  TextStyle(fontSize: 11, color: CcsTheme.resolve(Color(0xFF475569))),
                    ),
                  ),
                const SizedBox(height: 6),
                if (!_isPrepared)
                   Padding(
                    padding: EdgeInsets.only(bottom: 6),
                    child: Text(
                      'A task suggested from a filename does not identify your stimulus codes. '
                      'ERP-CORE MMN uses 80/70; for a different experiment choose Custom and assign the recorded event codes. '
                      'Event counts are candidates; accepted trial counts are calculated after epoching and rejection.',
                      style: TextStyle(fontSize: 11, color: CcsTheme.resolve(Color(0xFF475569))),
                    ),
                  ),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      ),
                      onPressed: _busy
                          ? null
                          : () {
                              setState(() {
                                for (final ec in emptyConditions) {
                                  _conditions.remove(ec);
                                  ec.dispose();
                                }
                              });
                            },
                      icon: const Icon(Icons.playlist_remove, size: 14),
                      label: Text(
                        'Skip empty (${emptyConditions.length}) & proceed',
                        style: const TextStyle(fontSize: 11),
                      ),
                    ),
                    if (_savedGroups.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          'Available in recording: ${_savedGroups.map((g) => "$g (×${_savedGroupTrialCount(g)})").join(", ")}',
                          style:  TextStyle(fontSize: 10, color: CcsTheme.resolve(Color(0xFF64748B))),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
        for (var i = 0; i < _conditions.length; i++) _buildConditionCard(i),
        if (!_isPrepared)
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 8),
            child: OutlinedButton.icon(
              onPressed: _busy ? null : _reviewMarkers,
              icon: const Icon(Icons.flag),
              label: const Text('Assign from detected markers…'),
            ),
          ),
        if (_conditions.isEmpty || _validConditions.isEmpty)
           Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text(
              'Add at least one condition with epochs to run analysis.',
              style: TextStyle(color: CcsTheme.resolve(const Color(0xFFD97706)), fontSize: 11),
            ),
          ),
      ],
    );
  }

  Widget _buildConditionCard(int index) {
    final c = _conditions[index];
    final count = _conditionTrialCount(c);
    final isEmpty = _isConditionEmpty(c);
    return Card(
      key: ValueKey(c),
      margin: const EdgeInsets.symmetric(vertical: 4),
      elevation: 0,
      color: CcsTheme.resolve(isEmpty
          ? Colors.amber.withValues(alpha: 0.05)
          : Theme.of(context).colorScheme.surfaceContainerHighest, background: true),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(6),
        side: BorderSide(
          color: CcsTheme.resolve(isEmpty
              ? Colors.amber.shade700
              : Theme.of(context).colorScheme.outlineVariant, border: true),
          width: isEmpty ? 1.5 : 1.0,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isEmpty)
              Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: CcsTheme.resolve(Colors.amber.withValues(alpha: 0.2), background: true),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Row(
                  children: [
                    Icon(Icons.warning_amber_rounded, size: 14, color: CcsTheme.resolve(Color(0xFFB45309))),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        _isPrepared ? '0 matching epochs in recording' : 'No matching events in recording',
                        style: TextStyle(fontSize: 10, color: CcsTheme.resolve(Color(0xFFB45309)), fontWeight: FontWeight.bold),
                      ),
                    ),
                    if (_conditions.length > 1)
                      InkWell(
                        onTap: _busy
                            ? null
                            : () {
                                setState(() {
                                  _conditions.removeAt(index).dispose();
                                });
                              },
                        child:  Padding(
                          padding: EdgeInsets.symmetric(horizontal: 4),
                          child: Text(
                            'Skip condition',
                            style: TextStyle(fontSize: 10, color: CcsTheme.resolve(Color(0xFFB45309)), decoration: TextDecoration.underline),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: c.nameController,
                    decoration: InputDecoration(
                      labelText: 'Condition ${index + 1} Name',
                      isDense: true,
                    ),
                    onChanged: (v) {
                      c.name = v.trim();
                      setState(() {});
                    },
                  ),
                ),
                if (index > 0)
                  IconButton(
                    tooltip:
                        'Move condition earlier; first condition is the difference reference',
                    icon: const Icon(Icons.arrow_upward, size: 17),
                    onPressed: _busy
                        ? null
                        : () => setState(() {
                            _conditions.insert(
                              index - 1,
                              _conditions.removeAt(index),
                            );
                          }),
                  ),
                if (_conditions.length > 1)
                  IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    tooltip: 'Remove condition',
                    onPressed: _busy
                        ? null
                        : () {
                            setState(() {
                              _conditions.removeAt(index).dispose();
                            });
                          },
                  ),
              ],
            ),
            const SizedBox(height: 6),
            if (_isPrepared) ...[
              Text(
                c.savedGroups.isEmpty
                    ? (c.name.isNotEmpty ? c.name : 'not selected')
                    : c.savedGroups.join(' + '),
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 12,
                ),
              ),
              const SizedBox(height: 4),
              ExpansionTile(
                key: ValueKey('groups-${identityHashCode(c)}'),
                initiallyExpanded: c.savedGroups.isEmpty,
                tilePadding: EdgeInsets.zero,
                title: Text(
                  c.savedGroups.isEmpty
                      ? 'Choose saved groups (0 epochs)'
                      : '$count trials · edit groups',
                  style: TextStyle(
                    fontSize: 11,
                    color: CcsTheme.resolve(isEmpty ? const Color(0xFFB45309) : null),
                  ),
                ),
                children: [
                  if (_savedGroups.isNotEmpty)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text(
                          'Available epoch groups in recording:',
                          style: TextStyle(fontSize: 10, color: CcsTheme.resolve(Color(0xFF475569))),
                        ),
                      ),
                    ),
                  Wrap(
                    spacing: 4,
                    runSpacing: 4,
                    children: [
                      for (final g in _savedGroups)
                        FilterChip(
                          label: Text(
                            '$g ×${_savedGroupTrialCount(g)}',
                          ),
                          selected: c.savedGroups.contains(g),
                          onSelected: _busy
                              ? null
                              : (sel) {
                                  setState(() {
                                    if (sel) {
                                      c.savedGroups.add(g);
                                      for (
                                        var other = 0;
                                        other < _conditions.length;
                                        other++
                                      ) {
                                        if (other != index) {
                                          _conditions[other].savedGroups.remove(
                                            g,
                                          );
                                        }
                                      }
                                      if (c.name.startsWith('Condition ') ||
                                          c.name.isEmpty) {
                                        c.name = c.savedGroups.join(' + ');
                                        c.nameController.text = c.name;
                                      }
                                    } else {
                                      c.savedGroups.remove(g);
                                      if (c.savedGroups.isNotEmpty) {
                                        c.name = c.savedGroups.join(' + ');
                                        c.nameController.text = c.name;
                                      }
                                    }
                                  });
                                },
                        ),
                    ],
                  ),
                ],
              ),
            ] else ...[
              TextField(
                controller: c.codesController,
                decoration: InputDecoration(
                  labelText:
                      '${c.name.isEmpty ? "Condition ${index + 1}" : c.name} Event Codes (comma-separated)',
                  isDense: true,
                ),
                onChanged: (_) => setState(() {}),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildIndividualErpGallery(
    List<Map<String, dynamic>> current,
    Map<String, dynamic> d,
  ) {
    final filter = _gallerySearch.trim().toLowerCase();
    final visible = filter.isEmpty
        ? current
        : current
              .where(
                (f) =>
                    f['subject'].toString().toLowerCase().contains(filter) ||
                    (_participantGroups[f['subject'].toString()] ?? '')
                        .toLowerCase()
                        .contains(filter),
              )
              .toList();

    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  decoration: const InputDecoration(
                    hintText: 'Search participants by ID or Group…',
                    prefixIcon: Icon(Icons.search, size: 18),
                    isDense: true,
                  ),
                  onChanged: (v) => setState(() => _gallerySearch = v),
                ),
              ),
              const SizedBox(width: 16),
              Text(
                'Showing ${visible.length} of ${current.length} participants',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(width: 12),
              OutlinedButton.icon(
                onPressed: () {
                  final paths = current
                      .map((f) => '${f['path'] ?? ''}')
                      .where((p) => p.isNotEmpty)
                      .toList();
                  _openFactorGroupingDesigner(
                    paths.isNotEmpty ? paths : _paths,
                  );
                },
                icon: const Icon(Icons.account_tree_outlined, size: 16),
                label: const Text('Factor & Grouping Designer…'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Expanded(
            child: GridView.builder(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 380,
                mainAxisExtent: 210,
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
              ),
              itemCount: visible.length,
              itemBuilder: (ctx, i) {
                final f = visible[i];
                final subjid = f['subject'].toString();
                final grp = _participantGroups[subjid] ?? 'Unassigned';
                final isSelected = _file == f['path'];

                final measurements = erpMap(f['measurements']);
                final condNames =
                    (f['condition_names'] as List?)?.cast<String>() ?? [];
                final primaryCond = condNames.isNotEmpty
                    ? condNames.first
                    : 'A';
                final m = erpMap(
                  measurements[primaryCond] ??
                      (measurements.isNotEmpty
                          ? measurements.values.first
                          : null),
                );

                return Card(
                  elevation: isSelected ? 4 : 1,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                    side: BorderSide(
                      color: CcsTheme.resolve(isSelected
                          ? const Color(0xFF2563EB)
                          : Colors.grey.shade300, border: true),
                      width: isSelected ? 2 : 1,
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              subjid,
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 14,
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: CcsTheme.resolve(grp.toLowerCase().contains('med')
                                    ? Colors.purple.shade50
                                    : (grp.toLowerCase().contains('con')
                                          ? Colors.blue.shade50
                                          : Colors.grey.shade100), background: true),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: grp.toLowerCase().contains('med')
                                      ? Colors.purple.shade300
                                      : (grp.toLowerCase().contains('con')
                                            ? Colors.blue.shade300
                                            : Colors.grey.shade400),
                                ),
                              ),
                              child: Text(
                                grp,
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.bold,
                                  color: CcsTheme.resolve(grp.toLowerCase().contains('med')
                                      ? Colors.purple.shade800
                                      : (grp.toLowerCase().contains('con')
                                            ? Colors.blue.shade800
                                            : Colors.grey.shade800)),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Expanded(
                          child: Container(
                            decoration: BoxDecoration(
                              color: CcsTheme.resolve(Colors.white, background: true),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(color: Colors.grey.shade200),
                            ),
                            child: ScientificPlotSurface(child: CustomPaint(
                              size: Size.infinite,
                              painter: ErpWorkbenchWavePainter({
                                ...f,
                                'times': f['times'],
                                'condition_names': f['condition_names'],
                                'condition_waves': f['condition_waves'],
                                'profile': f['profile'],
                              }, negativeUp: _negativeUp),
                            )),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'Peak: ${m['peak_amplitude'] != null ? (m['peak_amplitude'] as num).toStringAsFixed(1) : "—"} µV @ ${m['peak_latency'] != null ? ((m['peak_latency'] as num) * 1000).toStringAsFixed(0) : "—"} ms',
                              style:  TextStyle(
                                fontSize: 11,
                                color: CcsTheme.resolve(Colors.black87),
                              ),
                            ),
                            TextButton(
                              style: TextButton.styleFrom(
                                padding: EdgeInsets.zero,
                                visualDensity: VisualDensity.compact,
                              ),
                              onPressed: () {
                                setState(() {
                                  _file = f['path'] as String;
                                  _tabs.animateTo(0);
                                });
                              },
                              child: const Text(
                                'Inspect →',
                                style: TextStyle(fontSize: 12),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _resultsPane() {
    if (_groups.isEmpty)
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(30),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.show_chart, size: 64),
              const SizedBox(height: 16),
              const Text(
                'ERP results',
                style: TextStyle(fontSize: 25, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              Text(
                widget.batchMode
                    ? 'Choose a task folder, review the input type and task definitions, then run the batch.'
                    : _isPrepared
                    ? widget.linkedReview ? 'Using the accepted trials and conditions from your review. Measurements are being prepared.' : '${widget.activeRecording?.epochCount ?? 0} trials ready.\nChoose conditions and a measurement window at left, then Average & analyse ERP.'
                    : '1. Define locking events and named groups in the Epochs step.\n2. Save event epochs (with cleaning if needed).\n3. Select saved groups A/B here, review the task and window, then average.',
                textAlign: TextAlign.center,
              ),
              if ((_result?['failures'] as List? ?? []).isNotEmpty)
                SelectableText(
                  const JsonEncoder.withIndent(
                    '  ',
                  ).convert(_result!['failures']),
                ),
            ],
          ),
        ),
      );
    final unfilteredCurrent = _results
        .where(
          (f) =>
              f['task'] == _component &&
              !_excludedFactorFiles.contains('${f['path'] ?? ''}'),
        )
        .toList();
    final availableGroups = <String>{
      for (final f in unfilteredCurrent)
        () {
          final s = '${f['subject'] ?? ''}';
          final g = (_participantGroups[s] ?? '${f['group'] ?? ''}').trim();
          return g.isEmpty ? 'Unknown' : g;
        }(),
    }.toList()
      ..sort();
    final activeGroupFilter = availableGroups.contains(_resultsGroupFilter)
        ? _resultsGroupFilter
        : null;
    final current = activeGroupFilter == null
        ? unfilteredCurrent
        : unfilteredCurrent.where((f) {
            final s = '${f['subject'] ?? ''}';
            final g = (_participantGroups[s] ?? '${f['group'] ?? ''}').trim();
            return (g.isEmpty ? 'Unknown' : g) == activeGroupFilter;
          }).toList();
    final d = (_file == null && activeGroupFilter != null && current.isNotEmpty)
        ? erpMap(
            (ErpCacheRecompute.recomputeErpResultsFromCache(
                  cachedFiles: current,
                  task: _component,
                  components: _activeComponents(),
                  participantGroups: _participantGroups,
                  excludedFiles: const {},
                )['groups'] as List)
                .first,
          )
        : _display;
    final groupModelSummary = _aggregateGroupModelFile(current, d);
    final modelFile = groupModelSummary.modelFile;
    final activeFiles = current
        .where((f) => _file == null || f['path'] == _file)
        .toList();
    final comparisonFiles = _file == null
        ? current
        : current.where((f) => f['subject'] == d['subject']).toList();
    final comparisonFactor = _file == null ? _erpSplitByFactor : 'Session';
    final allLabels = activeFiles.isNotEmpty
        ? (activeFiles.first['labels'] as List? ?? []).cast<String>()
        : (d['labels'] as List? ?? []).cast<String>();
    final roiLabels = (erpMap(d['profile'])['roi'] as List? ?? [])
        .cast<String>();
    final selectedOrFocused = _focusedGridChannel ?? _primaryPlotChannel;
    final effectivePlotChannel =
        selectedOrFocused != null &&
                allLabels.any(
                  (l) => l.toUpperCase() == selectedOrFocused.toUpperCase(),
                )
            ? allLabels.firstWhere(
                (l) => l.toUpperCase() == selectedOrFocused.toUpperCase(),
              )
            : null;
    final primaryWaveSource = effectivePlotChannel != null && activeFiles.isNotEmpty
        ? buildErpChannelSelectionWaveData(
            files: activeFiles,
            profile: erpMap(d['profile']),
            targetChannels: [effectivePlotChannel],
            smoothingMs: _displaySmoothing,
            axisLimits: _axisLimits,
          )
        : smoothedErpDisplay({
            ...d,
            ..._axisLimits,
          }, _displaySmoothing);
    final highlightedOnTopo = effectivePlotChannel != null
        ? {effectivePlotChannel}
        : roiLabels.toSet();

    return Column(
      children: [
        if (!widget.embeddedInEpochWorkspace)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: CcsTheme.resolve(const Color(0xFFF0F4F8), background: true),
            border: Border(
              bottom: BorderSide(color: CcsTheme.resolve(const Color(0xFFE2E8F0), border: true)),
            ),
          ),
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 155,
                child: DropdownButtonFormField<String>(
                  initialValue: _component,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'ERP Task / Component',
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 7,
                    ),
                    border: OutlineInputBorder(),
                  ),
                  items: _groups
                      .map(
                        (g) => DropdownMenuItem(
                          value: g['task'] as String,
                          child: Text(
                            '${g['task']}',
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (v) => setState(() {
                    _component = v!;
                    _file = null;
                  }),
                ),
              ),
              if (availableGroups.length >= 2)
                SizedBox(
                  width: 168,
                  child: DropdownButtonFormField<String?>(
                    key: ValueKey('res_grp_$activeGroupFilter'),
                    initialValue: activeGroupFilter,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Cohort / Group Filter',
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 7,
                      ),
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      DropdownMenuItem<String?>(
                        value: null,
                        child: Text(
                          'All groups (${unfilteredCurrent.length})',
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11.5),
                        ),
                      ),
                      for (final g in availableGroups)
                        DropdownMenuItem<String?>(
                          value: g,
                          child: Text(
                            g,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11.5),
                          ),
                        ),
                    ],
                    onChanged: (v) => setState(() {
                      _resultsGroupFilter = v;
                      if (_file != null &&
                          v != null &&
                          !unfilteredCurrent.any((f) {
                            if (f['path'] != _file) return false;
                            final s = '${f['subject'] ?? ''}';
                            final grp =
                                (_participantGroups[s] ?? '${f['group'] ?? ''}')
                                    .trim();
                            return (grp.isEmpty ? 'Unknown' : grp) == v;
                          })) {
                        _file = null;
                      }
                    }),
                  ),
                ),
              SegmentedButton<bool>(
                showSelectedIcon: false,
                style: SegmentedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  textStyle: const TextStyle(fontSize: 11.5),
                ),
                segments: [
                  ButtonSegment(
                    value: false,
                    icon: const Icon(Icons.groups, size: 14),
                    label: Text(
                      'Across subjects (${d['n_subjects'] ?? current.length})',
                    ),
                  ),
                  const ButtonSegment(
                    value: true,
                    icon: Icon(Icons.person_outline, size: 14),
                    label: Text('Within subject'),
                  ),
                ],
                selected: {_file != null},
                onSelectionChanged: current.isEmpty
                    ? null
                    : (sel) {
                        final wantWithin = sel.first;
                        if (!wantWithin) {
                          setState(() => _file = null);
                        } else if (_file == null) {
                          setState(() => _file = '${current.first['path']}');
                        }
                      },
              ),
              if (_file != null && current.isNotEmpty)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 230),
                  child: OutlinedButton.icon(
                    onPressed: () => _showSubjectPickerDialog(context, current, d),
                    icon:  Icon(Icons.person_search, size: 15, color: CcsTheme.resolve(Color(0xFF0284C7))),
                    label: Text(
                      () {
                        final f = current.firstWhere(
                          (e) => e['path'] == _file,
                          orElse: () => current.first,
                        );
                        final info = _describeRecording(f);
                        return '${info['subject']} · ${info['session']} ▾';
                      }(),
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11.5),
                    ),
                  ),
                ),
              if (allLabels.isNotEmpty)
                SizedBox(
                  width: 175,
                  child: DropdownButtonFormField<String?>(
                    key: ValueKey('hdr_ch_$effectivePlotChannel'),
                    initialValue: effectivePlotChannel,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Plotted Electrode / ROI',
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 7,
                      ),
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      DropdownMenuItem<String?>(
                        value: null,
                        child: Text(
                          'ROI (${roiLabels.isEmpty ? "All" : roiLabels.join("+")})',
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11.5),
                        ),
                      ),
                      for (final ch in allLabels)
                        DropdownMenuItem<String?>(
                          value: ch,
                          child: Text(
                            ch,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11.5),
                          ),
                        ),
                    ],
                    onChanged: (v) => setState(() {
                      _focusedGridChannel = null;
                      _primaryPlotChannel = v;
                    }),
                  ),
                ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                decoration: BoxDecoration(
                  color: CcsTheme.resolve(const Color(0xFFF8F9FB), background: true),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: const Color(0xFFCBD5E1)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.chevron_left, size: 18),
                      tooltip: 'Previous recording',
                      onPressed: current.isEmpty
                          ? null
                          : () {
                              if (_file == null) {
                                setState(
                                  () => _file = current.last['path'] as String,
                                );
                              } else {
                                final idx = current.indexWhere(
                                  (f) => f['path'] == _file,
                                );
                                if (idx <= 0) {
                                  setState(() => _file = null);
                                } else {
                                  setState(
                                    () => _file =
                                        current[idx - 1]['path'] as String,
                                  );
                                }
                              }
                            },
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Text(
                        _file == null
                            ? 'Grand Avg (${current.length})'
                            : () {
                                final idx = current.indexWhere(
                                  (f) => f['path'] == _file,
                                );
                                return 'File ${idx + 1} of ${current.length}';
                              }(),
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.chevron_right, size: 18),
                      tooltip: 'Next recording',
                      onPressed: current.isEmpty
                          ? null
                          : () {
                              if (_file == null) {
                                setState(
                                  () => _file = current.first['path'] as String,
                                );
                              } else {
                                final idx = current.indexWhere(
                                  (f) => f['path'] == _file,
                                );
                                if (idx >= current.length - 1) {
                                  setState(() => _file = null);
                                } else {
                                  setState(
                                    () => _file =
                                        current[idx + 1]['path'] as String,
                                  );
                                }
                              }
                            },
                    ),
                  ],
                ),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: current.isEmpty
                    ? null
                    : () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => ErpReviewWorkspace(
                            files: current,
                            task: _component,
                            output: _output.text,
                            initialParticipantGroups: _participantGroups,
                            initialExcludedFiles: _excludedFactorFiles,
                            components: _activeComponents(),
                          ),
                        ),
                      ),
                icon: const Icon(Icons.tune, size: 15),
                label: const Text(
                  'Interactive batch review',
                  style: TextStyle(fontSize: 12),
                ),
              ),
              PopupMenuButton<String>(
                tooltip: 'Group statistics, participant labels & LMM/GLM models',
                onSelected: (action) {
                  if (action == 'factor_designer') {
                    final paths = current
                        .map((f) => '${f['path'] ?? ''}')
                        .where((p) => p.isNotEmpty)
                        .toList();
                    _openFactorGroupingDesigner(
                      paths.isNotEmpty ? paths : _paths,
                    );
                  } else if (action == 'cond_models') {
                    _groupModels();
                  } else if (action == 'diff_models') {
                    _groupModels(difference: true);
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(
                    value: 'factor_designer',
                    child: ListTile(
                      dense: true,
                      leading: Icon(Icons.account_tree_outlined, size: 18),
                      title: Text('Factor & Grouping Designer…'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'cond_models',
                    child: ListTile(
                      dense: true,
                      leading: Icon(Icons.groups, size: 18),
                      title: Text('Condition Group Models (LMM/GLM)'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'diff_models',
                    child: ListTile(
                      dense: true,
                      leading: Icon(Icons.compare_arrows, size: 18),
                      title: Text('Difference-Wave Group Models'),
                    ),
                  ),
                ],
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: const Color(0xFFCBD5E1)),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.groups_outlined, size: 15),
                      SizedBox(width: 6),
                      Text('Groups & Models', style: TextStyle(fontSize: 12)),
                      SizedBox(width: 4),
                      Icon(Icons.arrow_drop_down, size: 16),
                    ],
                  ),
                ),
              ),
              PopupMenuButton<String>(
                tooltip: 'Load or add ERP recordings and results',
                enabled: !_busy,
                onSelected: (action) {
                  if (action == 'load_ccserp') {
                    _openResult();
                  } else if (action == 'load_folder') {
                    _openResultFolder();
                  } else if (action == 'add_files') {
                    _addFiles();
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(
                    value: 'load_ccserp',
                    child: ListTile(
                      dense: true,
                      leading: Icon(Icons.file_open, size: 18),
                      title: Text('Load ERP (.ccserp)…'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'load_folder',
                    child: ListTile(
                      dense: true,
                      leading: Icon(Icons.folder_open, size: 18),
                      title: Text('Load ERP Folder…'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'add_files',
                    child: ListTile(
                      dense: true,
                      leading: Icon(Icons.add_to_photos, size: 18),
                      title: Text('Add EEG Files…'),
                    ),
                  ),
                ],
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: const Color(0xFFCBD5E1)),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.folder_open_outlined, size: 15),
                      SizedBox(width: 6),
                      Text('Load / Add', style: TextStyle(fontSize: 12)),
                      SizedBox(width: 4),
                      Icon(Icons.arrow_drop_down, size: 16),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        if (!(widget.embeddedInEpochWorkspace && widget.controlledTabIndex != null))
        TabBar(
          controller: _tabs,
          isScrollable: true,
          tabs: const [
            Tab(text: 'ERP & Topo'),
            Tab(text: 'ERPimage'),
            Tab(text: 'ERSP & ITC'),
            Tab(text: 'rERP & ML'),
            Tab(text: 'Measurements & Export'),
          ],
        ),
        Expanded(
          child: TabBarView(
            controller: _tabs,
            children: [
              SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!widget.embeddedInEpochWorkspace)
                      _buildActiveRecordingIdentityCard(d, current),
                    // Compact single-row Channel Selector & Display Controls Bar
                    Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: CcsTheme.resolve(const Color(0xFFFFFFFF), background: true),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: const Color(0xFFE2E8F0)),
                      ),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                           Icon(
                            Icons.sensors,
                            size: 15,
                            color: CcsTheme.resolve(const Color(0xFF0284C7)),
                          ),
                           Text(
                            'Primary Plot Channel:',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: CcsTheme.resolve(const Color(0xFF0284C7)),
                            ),
                          ),
                          ChoiceChip(
                            visualDensity: VisualDensity.compact,
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            label: Text(
                              'Task ROI (${roiLabels.isEmpty ? "All" : roiLabels.join(", ")})',
                              style: const TextStyle(fontSize: 11),
                            ),
                            selected: effectivePlotChannel == null,
                            onSelected: (_) => setState(() {
                              _focusedGridChannel = null;
                              _primaryPlotChannel = null;
                            }),
                          ),
                          for (final ch in <String>{
                            ...roiLabels,
                            for (final std in [
                              'Fz',
                              'FCz',
                              'Cz',
                              'CPz',
                              'Pz',
                              'Oz',
                              'PO7',
                              'PO8',
                              'C3',
                              'C4',
                            ])
                              if (allLabels.any(
                                (l) => l.toUpperCase() == std.toUpperCase(),
                              ))
                                allLabels.firstWhere(
                                  (l) => l.toUpperCase() == std.toUpperCase(),
                                ),
                          })
                            ChoiceChip(
                              visualDensity: VisualDensity.compact,
                              materialTapTargetSize:
                                  MaterialTapTargetSize.shrinkWrap,
                              label: Text(
                                ch,
                                style: const TextStyle(fontSize: 11),
                              ),
                              selected: effectivePlotChannel?.toUpperCase() ==
                                  ch.toUpperCase(),
                              onSelected: (sel) => setState(() {
                                _focusedGridChannel = null;
                                _primaryPlotChannel = sel ? ch : null;
                              }),
                            ),
                          if (allLabels.isNotEmpty)
                            SizedBox(
                              height: 28,
                              child: DropdownButton<String?>(
                                value: effectivePlotChannel,
                                hint: const Text(
                                  'All channels…',
                                  style: TextStyle(fontSize: 11),
                                ),
                                underline: const SizedBox.shrink(),
                                items: [
                                  DropdownMenuItem<String?>(
                                    value: null,
                                    child: Text(
                                      'ROI (${roiLabels.join(", ")})',
                                      style: const TextStyle(fontSize: 11),
                                    ),
                                  ),
                                  for (final l in allLabels)
                                    DropdownMenuItem<String?>(
                                      value: l,
                                      child: Text(
                                        l,
                                        style: const TextStyle(fontSize: 11),
                                      ),
                                    ),
                                ],
                                onChanged: (v) => setState(() {
                                  _focusedGridChannel = null;
                                  _primaryPlotChannel = v;
                                }),
                              ),
                            ),
                          const SizedBox(width: 8),
                          FilterChip(
                            visualDensity: VisualDensity.compact,
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            label: const Text(
                              'Negative up',
                              style: TextStyle(fontSize: 11),
                            ),
                            selected: _negativeUp,
                            onSelected: (v) => setState(() => _negativeUp = v),
                          ),
                          SizedBox(
                            height: 28,
                            child: DropdownButton<double>(
                              value: _displaySmoothing,
                              underline: const SizedBox.shrink(),
                              items: [
                                for (final ms in [0.0, 8.0, 16.0, 24.0, 40.0])
                                  DropdownMenuItem(
                                    value: ms,
                                    child: Text(
                                      ms == 0
                                          ? 'Smoothing off'
                                          : 'Smooth ${ms.round()} ms',
                                      style: const TextStyle(fontSize: 11),
                                    ),
                                  ),
                              ],
                              onChanged: (v) =>
                                  setState(() => _displaySmoothing = v!),
                            ),
                          ),
                          ActionChip(
                            visualDensity: VisualDensity.compact,
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            avatar: Icon(
                              _showAxisLimits
                                  ? Icons.expand_less
                                  : Icons.straighten,
                              size: 14,
                            ),
                            label: const Text(
                              'Axis limits',
                              style: TextStyle(fontSize: 11),
                            ),
                            onPressed: () => setState(
                              () => _showAxisLimits = !_showAxisLimits,
                            ),
                          ),
                          FilterChip(
                            visualDensity: VisualDensity.compact,
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            label: const Text(
                              'Butterfly',
                              style: TextStyle(fontSize: 11),
                            ),
                            selected: _showButterfly,
                            onSelected: (v) =>
                                setState(() => _showButterfly = v),
                          ),
                          FilterChip(
                            visualDensity: VisualDensity.compact,
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            label: const Text(
                              'Channel Math (N2pc/LRP)',
                              style: TextStyle(fontSize: 11),
                            ),
                            selected: _showChannelMath,
                            onSelected: (v) =>
                                setState(() => _showChannelMath = v),
                          ),
                          ActionChip(
                            visualDensity: VisualDensity.compact,
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            avatar: _withinStatsBusy
                                ? const SizedBox(
                                    width: 12,
                                    height: 12,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.query_stats, size: 14),
                            label: const Text(
                              'Run Permutation & eTFCE',
                              style: TextStyle(fontSize: 11),
                            ),
                            onPressed: _withinStatsBusy
                                ? null
                                : () => _runWithinSubjectStats(d, current),
                          ),
                          Builder(
                            builder: (context) {
                              final nSubj = current
                                  .map((f) => '${f['subject'] ?? f['path']}')
                                  .toSet()
                                  .length;
                              final within = _file != null;
                              final splitFactors = within
                                  ? const <String>[]
                                  : _availableSplitFactors(current);
                              final activeSplit =
                                  splitFactors.contains(_erpSplitByFactor)
                                  ? _erpSplitByFactor
                                  : null;
                              return Tooltip(
                                message: within
                                    ? 'Within-subject view: averaged trials of ONE recording. Choose "All participants" in the recording picker to see the grand average.'
                                    : 'Grand average = each participant averaged first, then participants averaged (equal weight per participant). Split by a factor to overlay cohorts.',
                                child: Container(
                                  height: 30,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: CcsTheme.resolve(const Color(0xFFF1F5F9), background: true),
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(
                                      color: const Color(0xFFCBD5E1),
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        within
                                            ? Icons.person_outline
                                            : Icons.groups_2_outlined,
                                        size: 15,
                                        color: CcsTheme.resolve(const Color(0xFF334155)),
                                      ),
                                      const SizedBox(width: 6),
                                      if (within)
                                         Text(
                                          'Within-subject: this recording only',
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: CcsTheme.resolve(Color(0xFF0F172A)),
                                          ),
                                        )
                                      else ...[
                                        Text(
                                          'Grand average of $nSubj participant${nSubj == 1 ? '' : 's'} · ',
                                          style:  TextStyle(
                                            fontSize: 11,
                                            color: CcsTheme.resolve(Color(0xFF0F172A)),
                                          ),
                                        ),
                                        if (splitFactors.isEmpty)
                                           Text(
                                            'all pooled',
                                            style: TextStyle(
                                              fontSize: 11,
                                              color: CcsTheme.resolve(Color(0xFF0F172A)),
                                            ),
                                          )
                                        else
                                          DropdownButton<String?>(
                                            value: activeSplit,
                                            isDense: true,
                                            underline: const SizedBox.shrink(),
                                            style:  TextStyle(
                                              fontSize: 11,
                                              color: CcsTheme.resolve(Color(0xFF0F172A)),
                                            ),
                                            items: [
                                              const DropdownMenuItem<String?>(
                                                value: null,
                                                child: Text(
                                                  'all pooled (one curve per condition)',
                                                ),
                                              ),
                                              for (final sf in splitFactors)
                                                DropdownMenuItem<String?>(
                                                  value: sf,
                                                  child: Text(
                                                    'split by $sf (overlay levels)',
                                                  ),
                                                ),
                                            ],
                                            onChanged: (v) => setState(
                                              () => _erpSplitByFactor = v,
                                            ),
                                          ),
                                      ],
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                    if (_showAxisLimits)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: ErpAxisControls(
                          onChanged: (v) => setState(() => _axisLimits = v),
                        ),
                      ),
                    // Grouped Grand Average Plot when a split factor is selected
                    if (comparisonFactor != null &&
                        _availableSplitFactors(comparisonFiles).contains(comparisonFactor))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Builder(
                          builder: (context) {
                            final win = erpNumbers(erpMap(d['profile'])['window']);
                            final w0Ms = win.length == 2 ? win[0] * 1000.0 : 200.0;
                            final w1Ms = win.length == 2 ? win[1] * 1000.0 : 500.0;
                            return GroupedGrandAveragePlot(
                              participantLabel: _file == null ? null : '${d['subject']}',
                              files: comparisonFiles,
                              splitFactor: comparisonFactor,
                              fileFactors: _fileFactors,
                              participantGroups: _participantGroups,
                              selectedChannel: effectivePlotChannel,
                              roiLabels: roiLabels,
                              windowStartMs: w0Ms,
                              windowEndMs: w1Ms,
                              negativeUp: _negativeUp,
                              axisLimits: _axisLimits,
                              smoothingMs: _displaySmoothing,
                            );
                          },
                        ),
                      ),
                    // Primary ERP Waveform Card
                    Container(
                      decoration: BoxDecoration(
                        color: CcsTheme.resolve(Colors.white, background: true),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: const Color(0xFFCBD5E1)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 6,
                            ),
                            decoration:  BoxDecoration(
                              color: CcsTheme.resolve(Color(0xFFF1F5F9), background: true),
                              borderRadius: BorderRadius.vertical(
                                top: Radius.circular(7),
                              ),
                            ),
                            child: Row(
                              children: [
                                Text(
                                  effectivePlotChannel != null
                                      ? 'Electrode: $effectivePlotChannel'
                                      : 'ROI Average: ${roiLabels.join(", ")}',
                                  style:  TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 12,
                                    color: CcsTheme.resolve(Color(0xFF0F172A)),
                                  ),
                                ),
                                if (_focusedGridChannel != null) ...[
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: CcsTheme.resolve(const Color(0xFFE0F2FE), background: true),
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                        color: const Color(0xFF0284C7),
                                      ),
                                    ),
                                    child:  Text(
                                      'Enlarged from Grid',
                                      style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w600,
                                        color: CcsTheme.resolve(Color(0xFF0369A1)),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  TextButton(
                                    style: TextButton.styleFrom(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                        vertical: 2,
                                      ),
                                      minimumSize: Size.zero,
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                    ),
                                    onPressed: () => setState(() {
                                      _focusedGridChannel = null;
                                      _primaryPlotChannel = null;
                                    }),
                                    child: const Text(
                                      'Back to ROI',
                                      style: TextStyle(fontSize: 11),
                                    ),
                                  ),
                                ],
                                const SizedBox(width: 8),
                                OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: CcsTheme.resolve(const Color(0xFF0F172A)),
                                    side:  BorderSide(color: CcsTheme.resolve(Color(0xFFCBD5E1), border: true)),
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                    minimumSize: Size.zero,
                                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  icon: const Icon(Icons.radar, size: 13),
                                  label: const Text('Select from Topoplot', style: TextStyle(fontSize: 11)),
                                  onPressed: () {
                                    final topoVals = erpNumbers(d['topo_difference']);
                                    final topoLabels = (d['labels'] as List? ?? []).cast<String>();
                                    final valMap = <String, double>{
                                      for (var i = 0; i < topoLabels.length && i < topoVals.length; i++)
                                        topoLabels[i]: topoVals[i],
                                    };
                                    showDialog<void>(
                                      context: context,
                                      builder: (ctx) => AlertDialog(
                                        title: const Text('Select Electrode from Topoplot'),
                                        content: TopoChannelSelector(
                                          availableChannels: allLabels,
                                          selectedChannels: highlightedOnTopo,
                                          multiSelect: false,
                                          channelValues: valMap,
                                          size: 280,
                                          onSelectChannel: (ch) {
                                            setState(() => _primaryPlotChannel = ch);
                                            Navigator.pop(ctx);
                                          },
                                        ),
                                        actions: [
                                          TextButton(
                                            onPressed: () {
                                              setState(() => _primaryPlotChannel = null);
                                              Navigator.pop(ctx);
                                            },
                                            child: const Text('Reset to ROI'),
                                          ),
                                          TextButton(
                                            onPressed: () => Navigator.pop(ctx),
                                            child: const Text('Close'),
                                          ),
                                        ],
                                      ),
                                    );
                                  },
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Text(
                                    'Comparison: ${erpMap(d['profile'])['b_name']} − ${erpMap(d['profile'])['a_name']} · Measurement window: ${() {
                                      final w = erpNumbers(erpMap(d['profile'])['window']);
                                      return w.length == 2 ? '${(w[0] * 1000).round()} to ${(w[1] * 1000).round()} ms' : '';
                                    }()} · Drag on plot to adjust window',
                                    style:  TextStyle(
                                      fontSize: 11,
                                      color: CcsTheme.resolve(Color(0xFF475569)),
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          SizedBox(
                            height: 295,
                            width: double.infinity,
                            child: ClipRRect(
                              borderRadius: const BorderRadius.vertical(
                                bottom: Radius.circular(7),
                              ),
                              child: LayoutBuilder(
                                builder: (context, constraints) {
                                  final times = erpNumbers(primaryWaveSource['times']);
                                  final xl = erpNumbers(primaryWaveSource['x_limits']);
                                  final xMin = xl.length == 2 && xl[1] > xl[0]
                                      ? xl[0]
                                      : (times.isNotEmpty ? times.first : -0.2);
                                  final xMax = xl.length == 2 && xl[1] > xl[0]
                                      ? xl[1]
                                      : (times.isNotEmpty ? times.last : 0.8);
                                  double dxToSec(double dx) {
                                    final plotW = math.max(1.0, constraints.maxWidth - 82.0);
                                    final frac = ((dx - 62.0) / plotW).clamp(0.0, 1.0);
                                    return xMin + frac * (xMax - xMin);
                                  }
                                  final sigList = (_withinStats?['sig_mask_waveform'] as List?)
                                      ?.map((e) => e == true)
                                      .toList();
                                  return MouseRegion(
                                    cursor: SystemMouseCursors.resizeLeftRight,
                                    onHover: (e) => _hover.value = e.localPosition.dx,
                                    onExit: (_) => _hover.value = null,
                                    child: GestureDetector(
                                      onHorizontalDragStart: (det) {
                                        final t0 = dxToSec(det.localPosition.dx);
                                        setState(() {
                                          _dragStartSec = t0;
                                          _dragWindowSec = [t0, t0];
                                        });
                                      },
                                      onHorizontalDragUpdate: (det) {
                                        if (_dragStartSec == null) return;
                                        final t1 = dxToSec(det.localPosition.dx);
                                        setState(() {
                                          _dragWindowSec = [_dragStartSec!, t1];
                                        });
                                      },
                                      onHorizontalDragEnd: (_) {
                                        final w = _dragWindowSec;
                                        if (w != null && (w[1] - w[0]).abs() > 0.015) {
                                          final sMs = (math.min(w[0], w[1]) * 1000).round();
                                          final eMs = (math.max(w[0], w[1]) * 1000).round();
                                          _window0.text = '$sMs';
                                          _window1.text = '$eMs';
                                          widget.onMeasurementWindowChanged?.call(
                                            (sMs.toDouble(), eMs.toDouble()),
                                          );
                                          setState(() {
                                            _dragStartSec = null;
                                            _dragWindowSec = null;
                                          });
                                          _run();
                                        } else {
                                          setState(() {
                                            _dragStartSec = null;
                                            _dragWindowSec = null;
                                          });
                                        }
                                      },
                                      child: ValueListenableBuilder<double?>(
                                        valueListenable: _hover,
                                        builder: (context, hover, child) => ScientificPlotSurface(child: CustomPaint(
                                          painter: ErpWorkbenchWavePainter(
                                            primaryWaveSource,
                                            negativeUp: _negativeUp,
                                            hoverX: hover,
                                            dragWindowSec: _dragWindowSec,
                                            sigMask: sigList,
                                          ),
                                        )),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (_withinStats != null) ...[
                      Card(
                        margin: const EdgeInsets.only(top: 8),
                        color: CcsTheme.resolve(const Color(0xFFF0F4F8), background: true),
                        child: Padding(
                          padding: const EdgeInsets.all(10),
                          child: Wrap(
                            spacing: 12,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                               Icon(Icons.check_circle, size: 16, color: CcsTheme.resolve(const Color(0xFF16A34A))),
                              Text(
                                'Within-Subject Stats (${_withinStats!['contrast_label']} · ${_withinStats!['channel_label']}):',
                                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                              ),
                              for (final cl in (_withinStats!['clusters'] as List? ?? []))
                                Chip(
                                  visualDensity: VisualDensity.compact,
                                  label: Text(
                                    '${((cl['start_sec'] as num) * 1000).round()}–${((cl['end_sec'] as num) * 1000).round()} ms (p=${(cl['p_value'] as num).toStringAsFixed(3)})',
                                    style: TextStyle(
                                      fontSize: 10,
                                      color: CcsTheme.resolve((cl['p_value'] as num) <= 0.05 ? const Color(0xFF16A34A) : const Color(0xFF475569)),
                                    ),
                                  ),
                                ),
                              Builder(
                                builder: (_) {
                                  final chLabels = (_withinStats!['channel_labels'] as List? ?? []).cast<String>();
                                  final chP = (_withinStats!['channel_p_etfce'] as List? ?? []).cast<num>();
                                  final sigCh = [
                                    for (var i = 0; i < math.min(chLabels.length, chP.length); i++)
                                      if (chP[i] <= 0.05) '${chLabels[i]} (p=${chP[i].toStringAsFixed(3)})',
                                  ];
                                  return Text(
                                    sigCh.isEmpty
                                        ? 'eTFCE window: no channel p ≤ 0.05'
                                        : 'eTFCE sig channels: ${sigCh.join(', ')}',
                                    style:  TextStyle(fontSize: 11, color: CcsTheme.resolve(const Color(0xFF0284C7))),
                                  );
                                },
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                    if (_showButterfly) ...[
                      Card(
                        margin: const EdgeInsets.only(top: 10),
                        color: CcsTheme.resolve(Colors.white, background: true),
                        child: Padding(
                          padding: const EdgeInsets.all(10),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Wrap(
                                spacing: 10,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                   Text(
                                    'Butterfly Plot & Global Field Power (GFP)',
                                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: CcsTheme.resolve(Color(0xFF0F172A))),
                                  ),
                                  SegmentedButton<String>(
                                    segments: [
                                      ButtonSegment(value: 'a', label: Text('${erpMap(d['profile'])['a_name'] ?? 'Cond A'}')),
                                      ButtonSegment(value: 'b', label: Text('${erpMap(d['profile'])['b_name'] ?? 'Cond B'}')),
                                      const ButtonSegment(value: 'difference', label: Text('Diff (B − A)')),
                                    ],
                                    selected: {_butterflyCondition},
                                    onSelectionChanged: (v) => setState(() => _butterflyCondition = v.first),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              SizedBox(
                                height: 240,
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    Expanded(
                                      child: MouseRegion(
                                        onHover: (e) => _hover.value = e.localPosition.dx,
                                        onExit: (_) => _hover.value = null,
                                        child: ValueListenableBuilder<double?>(
                                          valueListenable: _hover,
                                          builder: (context, hover, _) => ScientificPlotSurface(child: CustomPaint(
                                            painter: ErpButterflyPainter(
                                              axisLimits: _axisLimits,
                                              times: erpNumbers(primaryWaveSource['times']),
                                              channelWaves: _extractButterflyChannelWaves(d, current),
                                              highlightedChannel: effectivePlotChannel ?? (roiLabels.isNotEmpty ? roiLabels.first : null),
                                              negativeUp: _negativeUp,
                                              windowSec: erpNumbers(erpMap(d['profile'])['window']),
                                              hoverX: hover,
                                            ),
                                            child: const SizedBox.expand(),
                                          )),
                                        ),
                                      ),
                                    ),
                                    if (allLabels.length >= 4) ...[
                                      const SizedBox(width: 10),
                                      Container(
                                        width: 210,
                                        padding: const EdgeInsets.all(6),
                                        decoration: BoxDecoration(
                                          color: CcsTheme.resolve(const Color(0xFFF0F4F8), background: true),
                                          borderRadius: BorderRadius.circular(8),
                                        ),
                                        child: Column(
                                          children: [
                                            Text(
                                              'Channel: ${effectivePlotChannel ?? (roiLabels.isNotEmpty ? roiLabels.first : allLabels.first)}',
                                              style:  TextStyle(
                                                fontSize: 11,
                                                fontWeight: FontWeight.bold,
                                                color: CcsTheme.resolve(const Color(0xFF0284C7)),
                                              ),
                                            ),
                                            const SizedBox(height: 4),
                                            Expanded(
                                              child: FittedBox(
                                                child: TopoChannelSelector(
                                                  availableChannels: allLabels,
                                                  selectedChannels: {
                                                    if (effectivePlotChannel != null)
                                                      effectivePlotChannel
                                                    else if (roiLabels.isNotEmpty)
                                                      roiLabels.first,
                                                  },
                                                  multiSelect: false,
                                                  size: 180,
                                                  onSelectChannel: (ch) {
                                                    setState(() => _primaryPlotChannel = ch);
                                                    widget.onRoiChanged?.call(ch);
                                                  },
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                    if (_showChannelMath) _buildChannelMathSection(d, current),
                    // Side-by-Side Condition A, Condition B, and Difference (B - A) Topographies
                    _buildMultiConditionTopoSection(
                      d,
                      current,
                      {
                        ...highlightedOnTopo,
                        if (_withinStats != null)
                          for (var i = 0;
                              i <
                                  math.min(
                                    (_withinStats!['channel_labels'] as List? ?? []).length,
                                    (_withinStats!['channel_p_etfce'] as List? ?? []).length,
                                  );
                              i++)
                            if ((_withinStats!['channel_p_etfce'][i] as num) <= 0.05)
                              _withinStats!['channel_labels'][i].toString(),
                      },
                    ),
                    // Multi-Channel Waveform Grid with Region Presets & Electrode Selector Chips
                    ExpansionTile(
                      title: const Text('Waveforms by electrode'),
                      children: [
                    ErpChannelGrid(
                      files: activeFiles,
                      profile: erpMap(d['profile']),
                      negativeUp: _negativeUp,
                      smoothingMs: _displaySmoothing,
                      axisLimits: _axisLimits,
                      focusedChannel: effectivePlotChannel,
                      onFocusChannel: (ch) =>
                          setState(() => _focusedGridChannel = ch),
                    ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    ExpansionTile(
                      title: const Text('Group Statistics & Spatiotemporal t-Map', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                      children: [
                        Padding(
                          padding: const EdgeInsets.all(8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('${d['warning'] ?? 'Participant-level descriptive map; select Group for population statistics.'}'),
                              if (d['statistics'] is List)
                                _table(
                                  ['Measure', 'N', 'Difference', 'p', 'q (FDR)'],
                                  [
                                    for (final s in (d['statistics'] as List).map(erpMap))
                                      [s['metric'], s['n_subjects'], s['mean_difference'], s['p'], s['q_fdr']],
                                  ],
                                  shrink: true,
                                ),
                              Text('TANOVA GMD ${d['tanova_gmd'] ?? '—'} · p ${d['tanova_p'] ?? '—'}'),
                              SwitchListTile(
                                title: const Text('Mask channel-time maps at corrected p ≤ .05'),
                                value: _significantOnly,
                                onChanged: (v) => setState(() => _significantOnly = v),
                              ),
                              if (erpNumbers(d['spatiotemporal_t']).isNotEmpty)
                                SizedBox(
                                  height: 280,
                                  width: double.infinity,
                                  child: ScientificPlotSurface(child: CustomPaint(
                                    painter: ErpWorkbenchHeatPainter(
                                      _statValues(d, 'spatiotemporal_t', 'spatiotemporal_p_fwer'),
                                      (d['labels'] as List).length,
                                      (d['bin_times'] as List).length,
                                    ),
                                  )),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              Builder(
                builder: (context) {
                  final condNames =
                      (d['condition_names'] as List? ??
                              [
                                erpMap(d['profile'])['a_name'] ?? 'Cond A',
                                erpMap(d['profile'])['b_name'] ?? 'Cond B',
                              ])
                          .map((e) => '$e')
                          .where((e) => e.isNotEmpty)
                          .toList();
                  final win0 = double.tryParse(_window0.text) ?? 300.0;
                  final win1 = double.tryParse(_window1.text) ?? 600.0;
                  if (_file == null && current.length > 1) {
                    return GroupErpImagePanel(
                      files: current,
                      participantGroups: _participantGroups,
                      conditions: condNames,
                      labels: allLabels,
                      selectedChannel: effectivePlotChannel ?? 'ROI',
                      onChannelChanged: (ch) => setState(() {
                        _focusedGridChannel = null;
                        _primaryPlotChannel = ch == 'ROI' ? null : ch;
                      }),
                      windowStartMs: win0,
                      windowEndMs: win1,
                      onSelectFile: (path) {
                        setState(() {
                          _file = path;
                          _focusedGridChannel = null;
                          if (_lazySubjectPath != path) {
                            _lazySubjectRecording = null;
                          }
                        });
                        _loadLazySubjectForErpImage(path);
                      },
                    );
                  }
                  final widgetRec = widget.activeRecording;
                  final targetPath = _file ?? widgetRec?.path;
                  final activeRec = (widgetRec != null &&
                          widgetRec.isEpoched &&
                          (widgetRec.pointsPerEpoch ?? 0) > 0 &&
                          (targetPath == null || widgetRec.path == targetPath))
                      ? widgetRec
                      : (_lazySubjectRecording != null &&
                              _lazySubjectPath == targetPath &&
                              _lazySubjectRecording!.isEpoched &&
                              (_lazySubjectRecording!.pointsPerEpoch ?? 0) > 0)
                          ? _lazySubjectRecording
                          : null;
                  if (activeRec == null) {
                    return Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _lazyRecBusy
                                ? 'Loading trial epochs for ERPimage…'
                                : (targetPath != null
                                      ? 'Single-trial ERPimage is loaded on demand to save memory.'
                                      : 'ERPimage requires an active epoched recording.'),
                            style:  TextStyle(color: CcsTheme.resolve(Color(0xFF475569))),
                          ),
                          const SizedBox(height: 10),
                          if (_lazyRecBusy)
                            const SizedBox(
                              width: 220,
                              child: LinearProgressIndicator(),
                            )
                          else
                            Wrap(
                              spacing: 10,
                              children: [
                                if (targetPath != null &&
                                    File(targetPath).existsSync())
                                  FilledButton.icon(
                                    onPressed: () =>
                                        _loadLazySubjectForErpImage(targetPath),
                                    icon: const Icon(Icons.download, size: 16),
                                    label: const Text(
                                      'Load Trial Epochs for ERPimage',
                                    ),
                                  ),
                                if (current.length > 1)
                                  OutlinedButton.icon(
                                    onPressed: () =>
                                        setState(() => _file = null),
                                    icon: const Icon(Icons.groups, size: 16),
                                    label: const Text(
                                      'View Group ERPimage (All Participants)',
                                    ),
                                  ),
                                if (widget.onEditEpochs != null)
                                  OutlinedButton.icon(
                                    onPressed: widget.onEditEpochs,
                                    icon: const Icon(Icons.view_list, size: 16),
                                    label: const Text(
                                      'Open Trial Review & ERPimage',
                                    ),
                                  ),
                              ],
                            ),
                        ],
                      ),
                    );
                  }
                  final imgSession = InteractiveErpSession(activeRec);
                  final chName = effectivePlotChannel ??
                      (roiLabels.isNotEmpty ? roiLabels.first : activeRec.labels.first);
                  final chIdx = math.max(
                    0,
                    activeRec.labels.indexWhere(
                      (l) => l.toUpperCase() == chName.toUpperCase(),
                    ),
                  );
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                        child: Wrap(
                          spacing: 10,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              'Accepted Epochs: ${activeRec.epochCount} trials · Channel: ${activeRec.labels[chIdx]}',
                              style:  TextStyle(fontSize: 12, color: CcsTheme.resolve(Color(0xFF475569))),
                            ),
                            if (current.length > 1)
                              OutlinedButton.icon(
                                onPressed: () => setState(() => _file = null),
                                icon: const Icon(Icons.groups, size: 14),
                                label: const Text(
                                  'Back to Group ERPimage',
                                  style: TextStyle(fontSize: 11),
                                ),
                              ),
                            if (widget.onEditEpochs != null)
                              OutlinedButton.icon(
                                onPressed: widget.onEditEpochs,
                                icon: const Icon(Icons.tune, size: 14),
                                label: const Text('Modify Epoch Selection in Trial Review', style: TextStyle(fontSize: 11)),
                              ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: ErpImagePanel(
                          session: imgSession,
                          channelIndex: chIdx,
                          trialIndices: List<int>.generate(activeRec.epochCount, (i) => i),
                          windowStartMs: win0,
                          windowEndMs: win1,
                          onTopoWindowChanged: (w) {
                            _window0.text = '${w.$1.round()}';
                            _window1.text = '${w.$2.round()}';
                            widget.onMeasurementWindowChanged?.call(w);
                            _run();
                          },
                          onToggleReject: (_, _) {
                            widget.onEditEpochs?.call();
                          },
                        ),
                      ),
                    ],
                  );
                },
              ),
              // Tab 2: ERSP & ITC
              Builder(
                builder: (context) {
                  final activeRec = widget.activeRecording;
                  final profile = erpMap(d['profile']);
                  final aName = profile['a_name']?.toString() ?? (_conditions.isNotEmpty ? _conditions[0].name : 'Condition A');
                  final bName = profile['b_name']?.toString() ?? (_conditions.length > 1 ? _conditions[1].name : 'Condition B');
                  final condATrials = <int>[];
                  final condBTrials = <int>[];
                  final recPath = _file ?? activeRec?.path ?? (current.isNotEmpty ? current.first['path']?.toString() : null);
                  if (activeRec != null &&
                      activeRec.path == recPath &&
                      activeRec.isEpoched &&
                      activeRec.epochLabels != null) {
                    for (var i = 0; i < activeRec.epochLabels!.length; i++) {
                      final lbl = activeRec.epochLabels![i];
                      if (_savedA.contains(lbl) || lbl == aName) {
                        condATrials.add(i);
                      } else if (_savedB.contains(lbl) || lbl == bName) {
                        condBTrials.add(i);
                      }
                    }
                  }
                  final win0 = double.tryParse(_window0.text) ?? 300.0;
                  final win1 = double.tryParse(_window1.text) ?? 600.0;
                  return ErspItcPanel(
                    recordingPath: recPath,
                    labels: allLabels,
                    roiLabels: roiLabels,
                    conditionATrials: condATrials,
                    conditionBTrials: condBTrials,
                    conditionAName: aName,
                    conditionBName: bName,
                    conditionALabels: _savedA.isNotEmpty ? _savedA : [aName],
                    conditionBLabels: _savedB.isNotEmpty ? _savedB : [bName],
                    groupMode: _file == null && current.length > 1,
                    batchFiles: current,
                    participantGroups: _participantGroups,
                    excludedFiles: _excludedFactorFiles,
                    epochTminMs: activeRec?.epochTmin != null ? activeRec!.epochTmin! * 1000.0 : null,
                    outputDirectory: _output.text,
                    onEditEpochs: widget.onEditEpochs,
                    initialChannel: effectivePlotChannel ?? (roiLabels.isNotEmpty ? 'ROI' : null),
                    topoStartMs: win0,
                    topoEndMs: win1,
                    onTopoWindowChanged: (w) {
                      _window0.text = '${w.$1.round()}';
                      _window1.text = '${w.$2.round()}';
                      widget.onMeasurementWindowChanged?.call(w);
                      _run();
                    },
                    onChannelChanged: (ch) {
                      if (ch != 'ROI' && allLabels.contains(ch)) {
                        setState(() {
                          _focusedGridChannel = null;
                          _primaryPlotChannel = ch;
                        });
                        widget.onRoiChanged?.call(ch);
                      } else if (ch == 'ROI') {
                        setState(() {
                          _focusedGridChannel = null;
                          _primaryPlotChannel = null;
                        });
                      }
                    },
                  );
                },
              ),
              // Tab 3: rERP & ML (Unified Comparison with Conventional ERP)
              SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Card(
                      color: CcsTheme.resolve(const Color(0xFFF0F4F8), background: true),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                 Icon(Icons.compare_arrows, color: CcsTheme.resolve(const Color(0xFF0284C7)), size: 18),
                                const Text(
                                  'rERP & ML Decoding Compared to Conventional ERP',
                                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                                ),
                                Chip(
                                  label: Text(
                                    'Window: ${_window0.text}–${_window1.text} ms · ROI: ${effectivePlotChannel ?? (roiLabels.isEmpty ? "All" : roiLabels.join(", "))}',
                                    style: const TextStyle(fontSize: 11),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                             Text(
                              '• rERP (Regression ERP) estimates the µV effect of each condition after accounting for covariates & overlapping events—compare it directly on the same µV scale against Conventional ERP.\n'
                              '• ML Decoding (Shrinkage LDA) measures how reliably all channels together distinguish Condition B from A at each timepoint (AUC 0.50 = chance, > 0.60 = strong separation).',
                              style: TextStyle(fontSize: 11, color: CcsTheme.resolve(Color(0xFF475569))),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (_file == null && current.length > 1)
                      Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: CcsTheme.resolve(const Color(0xFFF0FDFA), background: true),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: const Color(0xFF0F766E).withValues(alpha: 0.35),
                          ),
                        ),
                        child: Wrap(
                          spacing: 12,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                             Icon(
                              Icons.groups,
                              size: 16,
                              color: CcsTheme.resolve(const Color(0xFF0F766E)),
                            ),
                            Text(
                              'Group Aggregation: rERP (${groupModelSummary.nRegSubj} subj) · Deconv (${groupModelSummary.nDeconvSubj} subj) · ML Decoding (${groupModelSummary.nDecodeSubj} subj)',
                              style:  TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: CcsTheme.resolve(const Color(0xFF0F766E)),
                              ),
                            ),
                            if (groupModelSummary.decodeMeanAuc != null)
                              Text(
                                'Window AUC: ${groupModelSummary.decodeMeanAuc!.toStringAsFixed(3)}'
                                '${groupModelSummary.decodeSemAuc != null ? " ± ${groupModelSummary.decodeSemAuc!.toStringAsFixed(3)}" : ""}'
                                '${groupModelSummary.decodePValue != null ? " (sign-flip vs 0.50: p=${groupModelSummary.decodePValue!.toStringAsFixed(4)})" : ""}',
                                style:  TextStyle(
                                  fontSize: 11.5,
                                  color: CcsTheme.resolve(const Color(0xFF1E293B)),
                                ),
                              ),
                          ],
                        ),
                      ),
                    _models(modelFile),
                    const Divider(height: 24),
                    Card(
                      color: CcsTheme.resolve(const Color(0xFFFFFFFF), background: true),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Wrap(
                          spacing: 12,
                          runSpacing: 8,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                             Icon(Icons.psychology, color: CcsTheme.resolve(const Color(0xFF0284C7)), size: 18),
                            const Text(
                              'ML-Based ERP Decoding (Shrinkage LDA)',
                              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                            ),
                            FilterChip(
                              label: const Text('Temporal generalization matrix', style: TextStyle(fontSize: 11)),
                              selected: _generalization,
                              onSelected: _busy ? null : (v) => setState(() => _generalization = v),
                            ),
                            FilledButton.icon(
                              onPressed: _busy
                                  ? null
                                  : () {
                                      setState(() => _decoding = true);
                                      _run();
                                    },
                              icon: const Icon(Icons.play_arrow, size: 16),
                              label: Text(modelFile['decoding'] is Map ? 'Re-run ML Decoding' : 'Run ML Decoding'),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (modelFile['decoding'] is Map) ...[
                      Builder(
                        builder: (context) {
                          final dec = erpMap(modelFile['decoding']);
                          final aucs = erpNumbers(dec['auc']);
                          final times = erpNumbers(dec['times']);
                          final win0Sec = (double.tryParse(_window0.text) ?? 300.0) / 1000.0;
                          final win1Sec = (double.tryParse(_window1.text) ?? 600.0) / 1000.0;
                          var peakAuc = 0.5;
                          var peakMs = 0;
                          var peakIdx = 0;
                          var winSum = 0.0;
                          var winCnt = 0;
                          for (var i = 0; i < math.min(aucs.length, times.length); i++) {
                            if (aucs[i] > peakAuc) {
                              peakAuc = aucs[i];
                              peakMs = (times[i] * 1000).round();
                              peakIdx = i;
                            }
                            if (times[i] >= win0Sec && times[i] <= win1Sec) {
                              winSum += aucs[i];
                              winCnt++;
                            }
                          }
                          final winMeanAuc = winCnt > 0 ? winSum / winCnt : peakAuc;
                          final decChannels = (dec['channels'] as List?)?.cast<String>() ?? allLabels;
                          final patterns = dec['channel_patterns'] as List?;
                          final topoValues = (patterns != null && peakIdx < patterns.length && patterns[peakIdx] is List)
                              ? erpNumbers(patterns[peakIdx])
                              : erpNumbers(d['topo_difference']);
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                spacing: 10,
                                runSpacing: 6,
                                children: [
                                  Chip(label: Text('Window (${_window0.text}–${_window1.text} ms) Mean AUC: ${winMeanAuc.toStringAsFixed(3)}')),
                                  Chip(label: Text('Peak AUC: ${peakAuc.toStringAsFixed(3)} @ $peakMs ms')),
                                  Chip(label: Text('CV Folds: ${dec['folds_used']}')),
                                  const Chip(label: Text('Chance: 0.500')),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    flex: 3,
                                    child: SizedBox(
                                      height: 330,
                                      child: ScientificPlotSurface(child: CustomPaint(
                                        painter: ErpWorkbenchWavePainter(
                                          {
                                            ...dec,
                                            'window': [win0Sec, win1Sec],
                                            'x_limits': [(double.tryParse(_epoch0.text) ?? (times.first * 1000)) / 1000, (double.tryParse(_epoch1.text) ?? (times.last * 1000)) / 1000],
                                            ..._axisLimits,
                                          },
                                          decode: true,
                                        ),
                                      )),
                                    ),
                                  ),
                                  if (decChannels.length >= 4 && topoValues.length == decChannels.length) ...[
                                    const SizedBox(width: 12),
                                    Container(
                                      width: 240,
                                      height: 330,
                                      padding: const EdgeInsets.all(8),
                                      decoration: BoxDecoration(
                                        color: CcsTheme.resolve(Colors.white, background: true),
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(color: const Color(0xFFCBD5E1)),
                                      ),
                                      child: ScientificPlotSurface(child: CustomPaint(
                                        painter: ErpWorkbenchTopoPainter(
                                          {
                                            'labels': decChannels,
                                            'profile': erpMap(d['profile']),
                                          },
                                          valuesOverride: topoValues,
                                          customTitle: 'ML amplitude map (µV; separate from AUC) @ $peakMs ms (B − A µV)',
                                          showPValues: false,
                                        ),
                                        child: const SizedBox.expand(),
                                      )),
                                    ),
                                  ],
                                ],
                              ),
                            ],
                          );
                        },
                      ),
                      if (erpMap(modelFile['decoding'])['generalization_auc'] is List) ...[
                        const SizedBox(height: 10),
                        const Text(
                          'Temporal generalization: rows=train time, columns=test time; blue < .5, white=.5, red > .5.',
                        ),
                        SizedBox(
                          height: 320,
                          width: double.infinity,
                          child: ScientificPlotSurface(child: CustomPaint(
                            painter: ErpWorkbenchHeatPainter(
                              erpNumbers(erpMap(modelFile['decoding'])['generalization_auc']),
                              (erpMap(modelFile['decoding'])['times'] as List).length,
                              (erpMap(modelFile['decoding'])['times'] as List).length,
                              probability: true,
                            ),
                          )),
                        ),
                      ],
                    ] else
                       Padding(
                        padding: EdgeInsets.all(16),
                        child: Text(
                          'Click "Run ML Decoding" above to train a cross-validated Shrinkage LDA classifier across all channels at every time point.',
                          style: TextStyle(color: CcsTheme.resolve(Color(0xFF475569))),
                        ),
                      ),
                  ],
                ),
              ),
              // Tab 4: Measurements & Export
              SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _table(
                      [
                        'Participant',
                        'Condition',
                        'Mean µV',
                        'AUC µV s',
                        'Peak µV',
                        'Peak ms',
                        '50% area ms',
                      ],
                      [
                        for (final f in current)
                          for (final item in erpMap(f['measurements']).entries.where(
                            (e) =>
                                f['condition_names'] is! List ||
                                !(const ['A', 'B'].contains(e.key)),
                          ))
                            [
                              f['subject'],
                              item.key == 'B_minus_A'
                                  ? '${erpMap(f['profile'])['b_name']} − ${erpMap(f['profile'])['a_name']}'
                                  : item.key,
                              erpMap(item.value)['mean'],
                              erpMap(item.value)['signed_auc'],
                              erpMap(item.value)['peak_amplitude'],
                              (erpMap(item.value)['peak_latency'] as num?)
                                  ?.toDouble()
                                  .times1000,
                              (erpMap(item.value)['fractional_area_latency'] as num?)
                                  ?.toDouble()
                                  .times1000,
                            ],
                      ],
                      shrink: true,
                    ),
                    const SizedBox(height: 12),
                    ExpansionTile(
                      title: const Text('Quality, Trial Counts & Timing Summary', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                      children: [
                        Padding(
                          padding: const EdgeInsets.all(8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              for (final f in current) ...[
                                Text(
                                  'Participant ${f['subject']} · ${f['n_a']}/${f['n_b']} accepted',
                                  style: const TextStyle(fontWeight: FontWeight.bold),
                                ),
                                Text(
                                  'Source: ${f['marker_source']}\nExcluded: behavior ${f['rejected_behavior']}, edge ${f['rejected_boundary']}, amplitude ${f['rejected_amplitude']}',
                                ),
                                if (f['timing_audit'] is Map)
                                  Text('Timing comparison: ${_timingSummary(f['timing_audit'])}'),
                                for (final w in (f['warnings'] as List? ?? [])) Text('• $w'),
                                const Divider(),
                              ],
                              for (final fail in (_result?['failures'] as List? ?? []).map(erpMap))
                                Text('${fail['path']}: ${fail['error']}'),
                            ],
                          ),
                        ),
                      ],
                    ),
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.picture_as_pdf),
                      title: const Text('Per-recording PDF report'),
                      subtitle: const Text('Current accepted trials, baseline and measurement components'),
                      trailing: PopupMenuButton<Map<String, dynamic>>(
                        enabled: !_busy,
                        tooltip: 'Choose a recording and save its report',
                        onSelected: _saveFileReport,
                        itemBuilder: (_) => [for (final file in current)
                          PopupMenuItem(value: file, child: Text(File('${file['path']}').uri.pathSegments.last)),
                        ],
                        child: const Padding(padding: EdgeInsets.all(12), child: Text('Save PDF…')),
                      ),
                    ),
                    ExpansionTile(
                      title: const Text('Individual ERPs', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                      children: [
                        SizedBox(height: 420, child: _buildIndividualErpGallery(current, d)),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                             Text(
                              'Step 4 · Group Statistics & Publication Figures',
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.bold,
                                color: CcsTheme.resolve(Color(0xFF0F172A)),
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'All measurement tables, grand-average waveforms, SVG figures and PDF reports have been saved to ${_output.text.isEmpty ? "the output folder" : _output.text}. Continue to Group Statistics for mixed-effects stats and interactive publication waveform, topography & measure plots.',
                              style:  TextStyle(
                                fontSize: 12,
                                color: CcsTheme.resolve(Color(0xFF475569)),
                              ),
                            ),
                            const SizedBox(height: 10),
                            FilledButton.icon(
                              onPressed: _busy ? null : _openBatchGroupStatistics,
                              icon: const Icon(Icons.groups, size: 17),
                              label: const Text('Open Group Statistics & Publication Figures →'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _table(
    List<String> headings,
    List<List<dynamic>> rows, {
    bool shrink = false,
  }) {
    final table = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        columns: headings.map((h) => DataColumn(label: Text(h))).toList(),
        rows: rows
            .take(150)
            .map(
              (r) => DataRow(
                cells: r
                    .map(
                      (v) => DataCell(
                        Text(
                          v is num
                              ? v.toStringAsFixed(4)
                              : v?.toString() ?? '—',
                        ),
                      ),
                    )
                    .toList(),
              ),
            )
            .toList(),
      ),
    );
    return shrink
        ? table
        : SingleChildScrollView(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (rows.length > 150)
                  const Text(
                    'Showing 150 rows; all measurements are exported.',
                  ),
                table,
              ],
            ),
          );
  }

  String _timingSummary(dynamic audit) {
    final m = erpMap(audit);
    if (m.isEmpty) return 'not available';
    return m.entries.map((e) => '${e.key}: ${e.value}').join(' · ');
  }

  List<double> _statValues(Map<String, dynamic> d, String tKey, String pKey) {
    final t = erpNumbers(d[tKey]), p = erpNumbers(d[pKey]);
    if (!_significantOnly) return t;
    return [
      for (var i = 0; i < t.length; i++)
        i < p.length && p[i] <= .05 ? t[i] : 0.0,
    ];
  }

  Widget _models(Map<String, dynamic> file) => SingleChildScrollView(
    padding: const EdgeInsets.all(14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Card(
          color: CcsTheme.resolve(const Color(0xFFFFFFFF), background: true),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                 Row(
                  children: [
                    Icon(Icons.auto_graph, color: CcsTheme.resolve(const Color(0xFFD97706)), size: 18),
                    SizedBox(width: 8),
                    Text(
                      'Guided rERP & Overlap-Corrected ERP Builder',
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                 Text(
                  'Regression ERP (rERP) estimates condition & covariate betas across all channels. Overlap correction (Unfold-style FIR/LSQR) deconvolves adjacent overlapping stimulus/response events. Compare the rERP beta directly against the Conventional Average ERP below.',
                  style: TextStyle(fontSize: 11, color: CcsTheme.resolve(Color(0xFF475569))),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilterChip(
                      label: const Text('Regression ERP (multichannel OLS)', style: TextStyle(fontSize: 11)),
                      selected: _regression,
                      onSelected: _busy ? null : (v) => setState(() => _regression = v),
                    ),
                    FilterChip(
                      label: const Text('Overlap correction (Unfold FIR/LSQR)', style: TextStyle(fontSize: 11)),
                      selected: _deconvolution,
                      onSelected: _busy ? null : (v) => setState(() => _deconvolution = v),
                    ),
                    FilledButton.icon(
                      onPressed: _busy
                          ? null
                          : () {
                              setState(() {
                                if (!_regression && !_deconvolution) {
                                  _regression = true;
                                }
                              });
                              _run();
                            },
                      icon: const Icon(Icons.play_arrow, size: 16),
                      label: const Text('Run rERP & Compare'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _openUnfoldSim,
                      icon: const Icon(Icons.science_outlined, size: 16),
                      label: const Text('Simulate (UnfoldSim)…'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'Participant ${file['subject'] ?? ''}; all channel/time coefficients are in JSON.',
          style:  TextStyle(fontSize: 11, color: CcsTheme.resolve(Color(0xFF475569))),
        ),
        for (final key in ['regression', 'deconvolution'])
          if (file[key] is Map) ...[
            const SizedBox(height: 18),
            Text(
              key == 'regression' ? 'Regression ERP (rERP)' : 'Overlap-Corrected ERP (Unfold FIR/LSQR)',
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
            ),
            Text('${erpMap(file[key])['method']}', style: const TextStyle(fontSize: 12)),
            Text(
              'Predictors: ${(erpMap(file[key])['predictors'] as List).join(' | ')}',
              style:  TextStyle(fontSize: 12, color: CcsTheme.resolve(Color(0xFF475569))),
            ),
            if (key == 'deconvolution')
              Text(
                'Events per category: ${erpMap(file[key])['event_counts']}. Solver converged for ${(erpMap(file[key])['solver'] as List).where((s) => erpMap(s)['converged'] == true).length}/${(erpMap(file[key])['solver'] as List).length} channels.',
                style:  TextStyle(fontSize: 12, color: CcsTheme.resolve(Color(0xFF475569))),
              ),
            const SizedBox(height: 8),
            Builder(
              builder: (context) {
                final m = erpMap(file[key]);
                final coefficients = m['coefficients'] as List;
                final channels = (m['channels'] as List).cast<String>();
                final predictors = (m['predictors'] as List).cast<String>();
                final preferred = (erpMap(file['profile'])['roi'] as List).first
                    .toString();
                final selectedChannel = channels.contains(_modelChannels[key])
                    ? _modelChannels[key]!
                    : channels.firstWhere(
                        (l) => l.toUpperCase() == preferred.toUpperCase(),
                        orElse: () => channels.first,
                      );
                final selectedPredictor =
                    predictors.contains(_modelPredictors[key])
                    ? _modelPredictors[key]!
                    : predictors[predictors.length > 1 ? 1 : 0];
                final c = channels.indexOf(selectedChannel);
                final beta = erpNumbers(
                  (coefficients[predictors.indexOf(selectedPredictor)]
                      as List)[c],
                );
                // Extract matching Conventional Average ERP on the same channel for direct visual comparison
                final convA = erpNumbers(erpMap(file['channel_a'])[selectedChannel]);
                final convB = erpNumbers(erpMap(file['channel_b'])[selectedChannel]);
                final convDiffDirect = erpNumbers(erpMap(file['channel_difference'])[selectedChannel]);
                final convDiff = convDiffDirect.isNotEmpty
                    ? convDiffDirect
                    : [
                        for (var i = 0; i < math.min(convA.length, convB.length); i++)
                          convB[i] - convA[i],
                      ];
                final convTimes = erpNumbers(file['times']);
                final modelTimes = erpNumbers(m['times']);
                // Model bins can differ from conventional sample times. Align by
                // time rather than suppressing the comparison or plotting class A.
                final useConv = resampleErpWave(convTimes, convDiff, modelTimes);

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 12,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        DropdownButton<String>(
                          value: selectedChannel,
                          items: [
                            for (final l in channels)
                              DropdownMenuItem(value: l, child: Text(l)),
                          ],
                          onChanged: (v) =>
                              setState(() => _modelChannels[key] = v!),
                        ),
                        DropdownButton<String>(
                          value: selectedPredictor,
                          items: [
                            for (final p in predictors)
                              DropdownMenuItem(value: p, child: Text(p)),
                          ],
                          onChanged: (v) =>
                              setState(() => _modelPredictors[key] = v!),
                        ),
                         Text(
                          'Blue: rERP Beta · Red: Conventional ERP (B − A)',
                          style: TextStyle(fontSize: 11, color: CcsTheme.resolve(const Color(0xFF0284C7))),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Builder(
                      builder: (context) {
                        final predIdx = predictors.indexOf(selectedPredictor);
                        final predCoeffs = coefficients[predIdx] as List;
                        final winStartS = (double.tryParse(_window0.text) ?? 300.0) / 1000.0;
                        final winEndS = (double.tryParse(_window1.text) ?? 600.0) / 1000.0;
                        final winIdx = <int>[
                          for (var t = 0; t < modelTimes.length; t++)
                            if (modelTimes[t] >= winStartS && modelTimes[t] <= winEndS) t,
                        ];
                        final activeIdx = winIdx.isEmpty
                            ? List<int>.generate(modelTimes.length, (i) => i)
                            : winIdx;
                        final rErpTopo = <double>[
                          for (var chIdx = 0; chIdx < channels.length; chIdx++)
                            () {
                              final series = erpNumbers(predCoeffs[chIdx]);
                              if (series.isEmpty || activeIdx.isEmpty) return 0.0;
                              var sum = 0.0;
                              var cnt = 0;
                              for (final ti in activeIdx) {
                                if (ti < series.length) {
                                  sum += series[ti];
                                  cnt++;
                                }
                              }
                              return cnt > 0 ? sum / cnt : 0.0;
                            }(),
                        ];
                        final sharedLimit = [...beta, ...useConv, ...rErpTopo].where((v) => v.isFinite).fold<double>(0.1, (a, b) => math.max(a, b.abs())) * 1.1;
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              flex: 3,
                              child: SizedBox(
                                height: 300,
                                child: ScientificPlotSurface(child: CustomPaint(
                                  painter: ErpWorkbenchWavePainter(
                                    {
                                      'times': m['times'],
                                      'a': beta,
                                      'b': useConv,
                                      'model_plot': true,
                                      'y_limits': [-sharedLimit, sharedLimit],
                                      'x_limits': [(double.tryParse(_epoch0.text) ?? (modelTimes.first * 1000)) / 1000, (double.tryParse(_epoch1.text) ?? (modelTimes.last * 1000)) / 1000],
                                      ..._axisLimits,
                                      'window': [winStartS, winEndS],
                                      'profile': {
                                        'a_name': 'rERP: $selectedPredictor',
                                        'b_name': 'Conventional ERP (B − A)',
                                      },
                                    },
                                    negativeUp: _negativeUp,
                                  ),
                                )),
                              ),
                            ),
                            if (channels.length >= 4 && rErpTopo.length == channels.length) ...[
                              const SizedBox(width: 12),
                              Container(
                                width: 240,
                                height: 300,
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color: CcsTheme.resolve(Colors.white, background: true),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(color: const Color(0xFFCBD5E1)),
                                ),
                                child: ScientificPlotSurface(child: CustomPaint(
                                  painter: ErpWorkbenchTopoPainter(
                                    {
                                      'labels': channels,
                                      'profile': erpMap(file['profile']),
                                    },
                                    valuesOverride: rErpTopo,
                                    scaleOverride: sharedLimit,
                                    customTitle:
                                        'rERP: $selectedPredictor (${(winStartS * 1000).round()}–${(winEndS * 1000).round()} ms)',
                                    showPValues: false,
                                    selectedChannels: {selectedChannel},
                                  ),
                                  child: const SizedBox.expand(),
                                )),
                              ),
                            ],
                          ],
                        );
                      },
                    ),
                  ],
                );
              },
            ),
            if (key == 'deconvolution') Text('${erpMap(file[key])['scope']}'),
          ],
        if (file['regression'] == null && file['deconvolution'] == null)
           Padding(
            padding: EdgeInsets.all(12),
            child: Text(
              'Select Regression ERP or Overlap Correction above and click "Run rERP & Compare" to inspect waveforms.',
              style: TextStyle(color: CcsTheme.resolve(Color(0xFF475569))),
            ),
          ),
      ],
    ),
  );
}

extension on double {
  double get times1000 => this * 1000;
}


/// One ERP measure that can be exported to the group-statistics table.
class ErpMeasureSpec {
  const ErpMeasureSpec(this.key, this.column, this.label, this.scale);
  final String key;
  final String column;
  final String label;
  final double scale;
}

/// All ERP measures; every one is enabled by default.
const List<ErpMeasureSpec> kErpMeasureSpecs = [
  ErpMeasureSpec('mean', 'mean_amplitude_ERP', 'Mean amplitude', 1),
  ErpMeasureSpec('peak_amplitude', 'peak_amplitude_ERP', 'Peak amplitude', 1),
  ErpMeasureSpec('peak_latency', 'peak_latency_ms_ERP', 'Peak latency', 1000),
  ErpMeasureSpec('signed_auc', 'signed_auc_ERP', 'Signed AUC', 1),
  ErpMeasureSpec('positive_auc', 'positive_auc_ERP', 'Positive AUC', 1),
  ErpMeasureSpec('negative_auc', 'negative_auc_ERP', 'Negative AUC', 1),
  ErpMeasureSpec(
    'fractional_area_latency',
    'fractional_area_latency_ms_ERP',
    '50% area latency',
    1000,
  ),
  ErpMeasureSpec(
    'fractional_peak_latency',
    'fractional_peak_latency_ms_ERP',
    '50% peak latency',
    1000,
  ),
];

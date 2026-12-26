import 'erp/workbench_service.dart' show discoverErpRecordings, extractRecordingSubject;
import 'recording_subject.dart';
import 'erp/interactive_erp_workspace.dart';
import 'erp/unfold_sim_studio.dart';
import 'erp/batch_file_selector.dart';
import 'source_review_workspace.dart';
import 'package:crypto/crypto.dart';
import 'reference_channel_picker.dart';
import 'preprocessing_preview.dart';
import 'ica_review.dart';
import 'batch_channels.dart';
import 'batch_channel_audit.dart';
import 'feature_window_warnings.dart';
import 'app_instance.dart';
import 'recording_details.dart';
import 'recording_save_dialog.dart';
import 'processing_progress.dart';
import 'xdf_loader.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'batch_progress_tracker.dart';
import 'vhdr_loader.dart' show VhdrMappingIssue, repairVhdrMapping;

import 'channel_types.dart';
import 'cache_cleaner.dart';
import 'topostats/topo_interp.dart' show isStandard1020Channel, topoPositions;
import 'eeg_viewer.dart';
import 'extraction_service.dart';
import 'media/media_sync_service.dart';
import 'media/synced_media_panel.dart';
import 'report/methodology_report.dart';
import 'models.dart';
import 'theme.dart';
import 'ui_settings.dart';
import 'topostats/topostats_batch.dart';
import 'report/feature_report.dart';
import 'topostats/topostats_engine.dart'
    show TopoStatsSettings, splitFeatureCsvLine;
import 'recording_loader.dart';
import 'recording_storage.dart';
import 'recording_preparation_dialog.dart';
import 'filtered_file_picker.dart';
import 'group_statistics.dart';
import 'processing_settings_dialog.dart';
import 'connectivity/connectivity_view.dart';
import 'erp/erp_workbench_view.dart';
import 'erp/group_compare/erp_batch_home.dart';
import 'batch_profiles.dart';
import 'erp/stim_epoch_panel.dart';
import 'epoch_service.dart';
import 'recording_transform.dart';
import 'erp/protocol_tools.dart';
import 'erp/output_naming.dart';
import 'topostats_analysis.dart';
import 'microstate_analysis.dart';
import 'physio_events.dart';
import 'physio_events_dialog.dart';
import 'marker_import_dialog.dart';
import 'ml_shap_workbench.dart';
import 'preprocessing_outcome_log.dart';
import 'update_checker.dart';

// ── Design tokens (CCS Studio Light Clinical palette) ──────────────────────
const _bgColor = CcsTheme.bg;
const _cardColor = CcsTheme.surface;
const _panelColor = CcsTheme.panel;
const _accentBlue = CcsTheme.accentBlue;
const _accentGreen = CcsTheme.accentGreen;
const _accentAmber = CcsTheme.accentAmber;
const _accentPurple = CcsTheme.accentPurple;
const _accentPink = CcsTheme.accentPink;
const _textColor = CcsTheme.text;
const _textSecondary = CcsTheme.textSecondary;
const _textMuted = CcsTheme.textMuted;
const _borderColor = CcsTheme.border;

const _rawExtensions = [
  'edf',
  'set',
  'fif',
  'mat',
  'vhdr',
  'xdf',
  'json',
  'ccseeg',
  'orb',
  'signal',
];
const _processedExtensions = ['ccseeg', 'json', 'fif', 'edf'];
const _anyInputExtensions = [
  'edf',
  'set',
  'fif',
  'mat',
  'vhdr',
  'xdf',
  'json',
  'ccseeg',
  'orb',
  'signal',
];

// ── Pipeline module definitions ───────────────────────────────────────
enum _Module {
  loadRaw,
  preprocess,
  epochs,
  sourceSpace,
  featureExtraction,
  plotsReport,
  erpAnalysis,
  topoStats,
  microstates,
  groupStatistics,
}

class _PipelinePreset {
  final String label;
  final String description;
  final IconData icon;
  final List<_Module> modules;
  const _PipelinePreset(this.label, this.description, this.icon, this.modules);
}

const _presets = <String, _PipelinePreset>{
  'continuous': _PipelinePreset(
    'Continuous EEG',
    'Clean, inspect, extract features, and report',
    Icons.multiline_chart,
    [
      _Module.loadRaw,
      _Module.preprocess,
      _Module.sourceSpace,
      _Module.featureExtraction,
      _Module.plotsReport,
      _Module.groupStatistics,
    ],
  ),
  'erp': _PipelinePreset(
    'ERP Analysis',
    'Epoch and analyse event responses',
    Icons.show_chart,
    [_Module.loadRaw, _Module.preprocess, _Module.epochs, _Module.erpAnalysis],
  ),
  'full': _PipelinePreset(
    'Full Pipeline',
    'All analysis modules in one workspace',
    Icons.account_tree,
    [
      _Module.loadRaw,
      _Module.preprocess,
      _Module.sourceSpace,
      _Module.featureExtraction,
      _Module.plotsReport,
      _Module.epochs,
      _Module.erpAnalysis,
      _Module.topoStats,
      _Module.microstates,
      _Module.groupStatistics,
    ],
  ),
  'microstates': _PipelinePreset(
    'EEG Microstates',
    'Canonical maps, dynamics, and sequence complexity',
    Icons.grain,
    [_Module.loadRaw, _Module.preprocess, _Module.microstates],
  ),
};

String _moduleLabel(_Module m) => switch (m) {
  _Module.groupStatistics => 'Group Statistics',
  _Module.loadRaw => 'Open Recording',
  _Module.epochs => 'Epochs',
  _Module.preprocess => 'Preprocess',
  _Module.sourceSpace => 'Source Space',
  _Module.featureExtraction => 'Feature Extraction',
  _Module.plotsReport => 'Plots & Report',
  _Module.erpAnalysis => 'Epochs & ERP',
  _Module.topoStats => 'TopoStats',
  _Module.microstates => 'Microstates',
};

String _moduleSubtitle(_Module m) => switch (m) {
  _Module.groupStatistics => 'Metadata, LMM / GLM, contrasts',
  _Module.loadRaw => 'Raw, preprocessed or saved epochs',
  _Module.epochs => 'Events → named condition trials',
  _Module.preprocess => 'Filter, re-reference, clean',
  _Module.sourceSpace => 'Minimum-norm source analysis',
  _Module.featureExtraction => 'Spectral, connectivity, non-linear',
  _Module.plotsReport => 'Topomaps & line plots',
  _Module.erpAnalysis => 'Event waveforms & stats',
  _Module.topoStats => 'e-TFCE & FDR topomaps',
  _Module.microstates => 'Segmentation, dynamics & complexity',
};

bool _isRunningUnderWidgetTest() =>
    WidgetsBinding.instance.runtimeType.toString().contains('Test');

class CcsEegApp extends StatelessWidget {
  const CcsEegApp({super.key});
  static final navigatorKey = GlobalKey<NavigatorState>();
  @override
  Widget build(BuildContext context) {
    if (!_isRunningUnderWidgetTest()) unawaited(UiSettings.instance.loadOnce());
    return ListenableBuilder(listenable: UiSettings.instance,
      builder: (context, _) {
        (context as Element).visitChildren(_refreshAppearance);
        return _buildApp(context);
      });
  }

  static void _refreshAppearance(Element element) {
    if (element is ComponentElement) element.markNeedsBuild();
    element.visitChildren(_refreshAppearance);
  }
  Widget _buildApp(BuildContext context) {
    final shortcuts = <ShortcutActivator, VoidCallback>{
      SingleActivator(
        LogicalKeyboardKey.keyN,
        meta: Platform.isMacOS,
        control: !Platform.isMacOS,
      ): () {
        unawaited(openAppInstance());
      },
    };

    final app = MaterialApp(
      navigatorKey: navigatorKey,
      debugShowCheckedModeBanner: false,
      title: 'CCS EEG Studio',
      theme: buildCcsLightTheme(accent: UiSettings.instance.accent),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(
          MediaQuery.textScalerOf(context).scale(1) * UiSettings.instance.textScale)),
        child: CallbackShortcuts(
        bindings: shortcuts,
        child: Focus(
          autofocus: true,
          child: child ?? const SizedBox.shrink(),
        ),
      )),
      home: const FeatureHome(),
    );

    if (Platform.isMacOS && !_isRunningUnderWidgetTest()) {
      return PlatformMenuBar(
        menus: [
          PlatformMenu(
            label: 'CCS EEG Studio',
            menus: [
              if (PlatformProvidedMenuItem.hasMenu(
                PlatformProvidedMenuItemType.about,
              ))
                const PlatformProvidedMenuItem(
                  type: PlatformProvidedMenuItemType.about,
                ),
              if (PlatformProvidedMenuItem.hasMenu(
                PlatformProvidedMenuItemType.servicesSubmenu,
              ))
                const PlatformProvidedMenuItem(
                  type: PlatformProvidedMenuItemType.servicesSubmenu,
                ),
              if (PlatformProvidedMenuItem.hasMenu(
                PlatformProvidedMenuItemType.hide,
              ))
                const PlatformProvidedMenuItem(
                  type: PlatformProvidedMenuItemType.hide,
                ),
              if (PlatformProvidedMenuItem.hasMenu(
                PlatformProvidedMenuItemType.hideOtherApplications,
              ))
                const PlatformProvidedMenuItem(
                  type: PlatformProvidedMenuItemType.hideOtherApplications,
                ),
              if (PlatformProvidedMenuItem.hasMenu(
                PlatformProvidedMenuItemType.showAllApplications,
              ))
                const PlatformProvidedMenuItem(
                  type: PlatformProvidedMenuItemType.showAllApplications,
                ),
              if (PlatformProvidedMenuItem.hasMenu(
                PlatformProvidedMenuItemType.quit,
              ))
                const PlatformProvidedMenuItem(
                  type: PlatformProvidedMenuItemType.quit,
                ),
            ],
          ),
          PlatformMenu(
            label: 'File',
            menus: [
              PlatformMenuItem(label: 'UI settings…', onSelected: () {
                final context = navigatorKey.currentContext;
                if (context != null) showUiSettings(context);
              }),
              PlatformMenuItem(
                label: 'New Instance',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyN,
                  meta: true,
                ),
                onSelected: () {
                  unawaited(openAppInstance());
                },
              ),
              PlatformMenuItem(
                label: 'Check & Clear Temporary Caches…',
                onSelected: () {
                  final context = navigatorKey.currentContext;
                  if (context != null) {
                    unawaited(showCacheCleanerDialog(context));
                  }
                },
              ),
            ],
          ),
          PlatformMenu(
            label: 'Window',
            menus: [
              if (PlatformProvidedMenuItem.hasMenu(
                PlatformProvidedMenuItemType.minimizeWindow,
              ))
                const PlatformProvidedMenuItem(
                  type: PlatformProvidedMenuItemType.minimizeWindow,
                ),
              if (PlatformProvidedMenuItem.hasMenu(
                PlatformProvidedMenuItemType.zoomWindow,
              ))
                const PlatformProvidedMenuItem(
                  type: PlatformProvidedMenuItemType.zoomWindow,
                ),
              if (PlatformProvidedMenuItem.hasMenu(
                PlatformProvidedMenuItemType.arrangeWindowsInFront,
              ))
                const PlatformProvidedMenuItem(
                  type: PlatformProvidedMenuItemType.arrangeWindowsInFront,
                ),
            ],
          ),
        ],
        child: app,
      );
    }

    return app;
  }
}

// ═══════════════════════════════════════════════════════════════════════════
//  App structure
// ═══════════════════════════════════════════════════════════════════════════
//
//  Single-workspace pipeline builder:
//
//    PIPELINE SIDEBAR    — Configurable flowchart of analysis modules.
//                         Preset pipelines: Continuous EEG, ERP, Full.
//    MAIN CONTENT AREA   — Shows the selected module's settings, viewer,
//                         or results.
//    BATCH PANEL          — Collapsible bottom panel for multi-file
//                         unattended execution of the configured pipeline.
//
//  Analysis modules (parallel, composable):
//    PREPROCESS & VIEW  — Load raw EEG, preprocess, inspect waveforms.
//    ERP ANALYSIS       — Open → optional cleaning → Epochs → ERP stats.
//    FEATURE ANALYSIS   — Preprocessed EEG → epoch-level features.
//    EEG MICROSTATES    — (Coming soon) Microstate segmentation.
//    PLOTS & REPORT     — Topomaps & line plots from feature CSVs.
//    TOPOSTATS          — e-TFCE & FDR topomaps.
//
// ═══════════════════════════════════════════════════════════════════════════

class FeatureHome extends StatefulWidget {
  const FeatureHome({super.key});
  @override
  State<FeatureHome> createState() => _FeatureHomeState();
}

/// Pipeline stage that produced the recording currently under analysis.
enum _Stage { raw, preprocessed, source, direct }

class _FeatureHomeState extends State<FeatureHome>
    with SingleTickerProviderStateMixin {
  final _loader = RecordingLoader();
  final _service = ExtractionService();

  /// Single source of truth for every analysis option, shared by both modes.
  final _cfg = AnalysisConfig();

  // ── Pipeline state ──────────────────────────────────────────────────────
  String _presetKey = 'continuous';
  late List<_Module> _pipeline;
  _Module _selectedModule = _Module.loadRaw;
  bool _sidebarCollapsed = false;
  bool _chromeCollapsed = false;
  bool get _panelsHidden => _sidebarCollapsed || _chromeCollapsed;
  bool _batchMaximized = false;
  String _batchProfile = 'EEG';
  bool _workspaceMaximized = false;
  bool _waveformMaximized = false;

  // ── Text controllers (bound to _cfg on change) ──────────────────────────
  final _start = TextEditingController(text: '0');
  final _end = TextEditingController(text: '120');
  final _bin = TextEditingController(text: '60');
  final _epoch = TextEditingController(text: '2');
  final _featureWindows = TextEditingController();
  final _epochOverlap = TextEditingController(text: '0');
  final _dfaWindow = TextEditingController(text: '60');
  final _prepOverlap = TextEditingController(text: '0');
  final _prepWindow = TextEditingController(text: '5');
  bool _batchPreprocessedInput = false;
  bool _batchStage1Enabled = true;
  bool _batchStage2Enabled = true;
  bool _batchStage3Enabled = true;
  bool _batchSkipExisting = false;
  String? _groupInputCsv;
  bool _batchOpenGroupAfter = true;
  final _batchSubjectLimit = TextEditingController(text: '0');
  final _gedaiEpoch = TextEditingController(text: '1');
  final _gedaiThreshold = TextEditingController(text: 'auto');
  final _exclude = TextEditingController(text: 'OBD, HRDT, ARSQ');
  final _preDownsample = TextEditingController(text: '250');
  final _preLow = TextEditingController(text: '0.5');
  final _preHigh = TextEditingController(text: '40');
  final _preNotch = TextEditingController(text: '50');
  final _topoWindows = TextEditingController(text: '2');
  final _smoothing = TextEditingController(text: '25');

  // ══ SINGLE-RECORDING MODE STATE ═════════════════════════════════════════
  //
  // One recording is under analysis at a time, while the files opened during
  // the session remain available as tabs in the viewer. This makes comparing
  // recordings explicit without confusing them with batch inputs.

  final List<EegRecording> _openedRecordings = [];

  /// Stage 1 input — the raw recording as loaded from disk.
  EegRecording? _raw;

  /// Stage 1 output.
  EegRecording? _preprocessed;
  PreprocessingPreview? _previewSession;
  EegRecording? _interactivePreview;
  EegRecording? _finalizedPreview;
  bool get _previewNeedsFinalizing =>
      _interactivePreview != null &&
      (_appliedPreviewSteps.isNotEmpty || _finalizedPreview != null) &&
      !identical(_finalizedPreview, _interactivePreview);
  final Map<String, Map<String, dynamic>> _appliedPreviewSteps = {};

  /// Steps ticked in the interactive panel to be run together with "Apply selected".
  final Set<String> _stepSelection = {};
  bool _keepPreprocessingCache = false;
  Future<void> _pendingPreviewDisposal = Future.value();
  List<PreprocessingOutcomeEntry> _lastBatchPreprocessOutcomes = const [];
  String? _lastBatchPreprocessCsvPath;

  /// Latest settings of every step card, collected while the panel is built.
  final Map<String, Map<String, dynamic>> _stepSettingsCache = {};

  /// Pipeline order of the interactive steps (applied in this order by the engine).
  static const List<String> _stepOrder = [
    'resample', 'filter', 'badchannels', 'ica', 'muscle', 'asr', 'gedai', 'interpolate', 'reference',
  ];

  /// Applies the exact set of ticked steps in one engine run (cached steps are reused).
  Future<bool> _applySelectedPreviewSteps() async {
    if (_running || _batchMaximized) return false;
    final baseline = _raw ?? _activeRecording;
    if (baseline == null) return false;
    _previewSession ??= PreprocessingPreview(baseline);
    final next = <String, Map<String, dynamic>>{};
    for (final id in _stepOrder) {
      if (!_stepSelection.contains(id)) continue;
      final st = _stepSettingsCache[id] ?? _appliedPreviewSteps[id];
      if (st != null) next[id] = Map<String, dynamic>.from(st);
    }
    setState(() {
      _running = true;
      _stopRequested = false;
      _progress = 0;
    });
    try {
      final result = await _previewSession!.compute(
        service: _service,
        steps: next,
        configuration: _cfg.toPreprocessingJson(),
        settings: _cfg
            .toPreprocessingOptions(nonEegChannels: _channels.nonEegChannels)
            .toJson(),
        onProgress: (p, m) {
          if (mounted) setState(() => _progress = p);
          _log(m);
        },
      );
      final saved = await _previewSession!.finalizedCopyFor(result);
      if (!mounted || _stopRequested) return false;
      setState(() {
        _appliedPreviewSteps
          ..clear()
          ..addAll(next);
        _stepSelection
          ..clear()
          ..addAll(next.keys);
        _interactivePreview = result;
        if (saved != null) {
          _preprocessed = saved;
          _finalizedPreview = result;
        }
        _source = null;
        _sourceInput = null;
        _selection = const ViewerSelection.empty();
      });
      if (next.isNotEmpty && result.provenance['summary'] is Map) {
        final outcomeEntry = PreprocessingOutcomeEntry.fromRecording(
          result,
          sourceInputPath: baseline.path,
        );
        for (final line in outcomeEntry.toLogLines()) {
          _log(line);
        }
      }
      return true;
    } catch (e) {
      _log('Interactive preprocessing failed; previous waveform retained: $e');
      return false;
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  void _resetInteractivePreview() {
    final previous = _previewSession;
    _previewSession = null;
    _interactivePreview = null;
    _finalizedPreview = null;
    _appliedPreviewSteps.clear();
    _stepSelection.clear();
    _stepSettingsCache.clear();
    if (previous != null) {
      final deleteCache = !_keepPreprocessingCache;
      _pendingPreviewDisposal = _pendingPreviewDisposal
          .then((_) => previous.dispose(deleteCache: deleteCache))
          .catchError((Object e) {
            _log('Could not remove temporary preprocessing cache: $e');
          });
    }
  }

  Future<void> _restoreInteractivePreview(
    EegRecording recording, {
    bool resume = false,
  }) async {
    final session = PreprocessingPreview(recording);
    _previewSession = session;
    setState(() => _running = true);
    try {
      await _pendingPreviewDisposal;
      if (!resume) {
        await session.initialize();
        if (!mounted || !identical(_previewSession, session)) return;
        setState(() {
          _interactivePreview = recording;
          _preprocessed = null;
          _finalizedPreview = null;
          _appliedPreviewSteps.clear();
          _stepSelection
            ..clear()
            ..addAll(
              configuredPreviewSteps(
                _cfg
                    .toPreprocessingOptions(
                      nonEegChannels: _channels.nonEegChannels,
                    )
                    .toJson(),
              ).keys,
            );
          _running = false;
        });
        _log(
          'Showing original input. Cached preprocessing is available only through Resume cached preview.',
        );
        return;
      }
      _log('Checking persistent preprocessing cache…');
      final result = await session.restore(
        service: _service,
        onProgress: (p, m) {
          if (mounted) setState(() => _progress = p);
          _log(m);
        },
      );
      final saved = result == null
          ? null
          : await session.finalizedCopyFor(result);
      if (!mounted || !identical(_previewSession, session)) return;
      if (result != null) {
        setState(() {
          _interactivePreview = result;
          if (saved != null) {
            _preprocessed = saved;
            _finalizedPreview = result;
          }
          _appliedPreviewSteps
            ..clear()
            ..addAll(session.restoredSteps);
          _stepSelection
            ..clear()
            ..addAll(session.restoredSteps.keys);
          _cfg.applyPreprocessingJson(session.restoredConfiguration);
          final excluded =
              (session.restoredSettings['non_eeg_channels'] as List? ?? [])
                  .cast<String>();
          if (session.restoredSettings.containsKey('non_eeg_channels'))
            for (final label in recording.labels) {
              _channels = _channels.withKind(
                label,
                excluded.contains(label) ? ChannelKind.other : ChannelKind.eeg,
              );
            }
        });
        _syncControllersFromConfig();
        _log(
          'Restored saved preprocessing state without rerunning the engine.',
        );
      }
      _log('Preprocessing cache: ${session.cachePath}');
    } catch (e) {
      _log('No reusable preprocessing cache: $e');
    } finally {
      if (mounted && identical(_previewSession, session))
        setState(() => _running = false);
    }
  }

  List<String> get _referenceCandidates =>
      (_previewSession?.baseline.labels ??
              _raw?.labels ??
              _activeRecording?.labels ??
              [])
          .where((s) => !_channels.nonEegChannels.contains(s))
          .toList();
  Map<String, dynamic> get _interactiveIcaSettings => {
    for (final e in _cfg.toPreprocessingOptions().toJson().entries)
      if (e.key.startsWith('ica_'))
        e.key: e.key == 'ica_method' && e.value == 'none' ? 'runica' : e.value,
  };

  /// Auto-detected (from the recording's provenance) plus manually marked bad channels.
  Set<String> get _viewerBadChannels {
    final auto = ((_activeRecording?.provenance['summary'] as Map?)?['bad_channels'] as List?)
            ?.map((e) => e.toString()) ??
        const <String>[];
    final repaired = _activeRecording?.interpolatedChannels.map((v) => v.toLowerCase()).toSet() ?? <String>{};
    return {...auto, ..._cfg.manualBadChannels}.where((v) => !repaired.contains(v.toLowerCase())).toSet();
  }

  /// Right-click in the waveform: mark / unmark a channel as bad. Manual marks feed the "Detect bad channels" step.
  void _toggleBadChannel(String label) {
    final manual = List<String>.from(_cfg.manualBadChannels);
    final lower = label.toLowerCase();
    if (manual.any((c) => c.toLowerCase() == lower)) {
      manual.removeWhere((c) => c.toLowerCase() == lower);
    } else {
      final auto = ((_activeRecording?.provenance['summary'] as Map?)?['bad_channels'] as List?)
              ?.map((e) => e.toString().toLowerCase()) ??
          const <String>[];
      if (auto.contains(lower)) {
        _log('$label was auto-detected as bad. Raise the detection ratio or turn off auto-detection to keep it.');
        return;
      }
      manual.add(label);
    }
    setState(() {
      _cfg.manualBadChannels = manual;
      _stepSelection.add('badchannels');
    });
    _log('Manual bad channels: ${manual.isEmpty ? "none" : manual.join(", ")}. Apply "Detect bad channels" (ticked) to use them.');
  }

  Future<void> _togglePreviewStep(
    String id,
    Map<String, dynamic> settings,
  ) async {
    if (_running || _batchMaximized) return;
    final baseline = _raw ?? _activeRecording;
    if (baseline == null) return;
    _previewSession ??= PreprocessingPreview(baseline);
    final next = Map<String, Map<String, dynamic>>.from(_appliedPreviewSteps);
    if (next.containsKey(id) &&
        preprocessingSettingsEqual(next[id], settings)) {
      next.remove(id);
    } else {
      next[id] = Map<String, dynamic>.from(settings);
    }
    setState(() {
      _running = true;
      _stopRequested = false;
      _progress = 0;
    });
    try {
      final result = await _previewSession!.compute(
        service: _service,
        steps: next,
        configuration: _cfg.toPreprocessingJson(),
        settings: _cfg
            .toPreprocessingOptions(nonEegChannels: _channels.nonEegChannels)
            .toJson(),
        onProgress: (p, m) {
          if (mounted) setState(() => _progress = p);
          _log(m);
        },
      );
      final saved = await _previewSession!.finalizedCopyFor(result);
      if (!mounted || _stopRequested) return;
      setState(() {
        _appliedPreviewSteps
          ..clear()
          ..addAll(next);
        _stepSelection
          ..clear()
          ..addAll(next.keys);
        _interactivePreview = result;
        if (saved != null) {
          _preprocessed = saved;
          _finalizedPreview = result;
        }
        _source = null;
        _sourceInput = null;
        _selection = const ViewerSelection.empty();
      });
    } catch (e) {
      _log('Interactive preprocessing failed; previous waveform retained: $e');
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Future<void> _saveInteractivePreview() async {
    final recording = _interactivePreview;
    if (recording == null || _running) return;
    final source = _previewSession?.baseline ?? recording;
    final path = await saveRecordingDialog(
      context,
      dialogTitle: 'Finalise preprocessing · save analysis copy',
      initialDirectory: File(source.path).parent.path,
      fileName: erpOutputName(
        source.path,
        extension: RecordingStorage.extension,
        epoched: recording.isEpoched,
        cleaned: true,
      ),
    );
    if (path == null || !mounted) return;
    if (File(path).absolute.path == File(source.path).absolute.path ||
        File(path).absolute.path == File(recording.path).absolute.path) {
      _log(
        'Choose a new output filename to preserve the original and cached recording.',
      );
      return;
    }
    setState(() {
      _running = true;
      _progress = .1;
      _logVisible = true;
    });
    try {
      _log('Finalising the displayed cached signal. No cleaning is repeated…');
      var outPath = path;
      EegRecording saved;
      try {
        saved = await _previewSession!.finalize(
          recording: recording,
          outputPath: outPath,
          steps: _appliedPreviewSteps,
        );
      } on FormatException catch (fe) {
        if (fe.message.contains('EDF header') &&
            outPath.toLowerCase().endsWith('.edf')) {
          outPath = '${outPath.substring(0, outPath.length - 4)}.ccseeg';
          _log(
            'EDF header cannot represent ${recording.sampleRate} Hz exactly — saving as CCSEEG: $outPath',
          );
          saved = await _previewSession!.finalize(
            recording: recording,
            outputPath: outPath,
            steps: _appliedPreviewSteps,
          );
        } else {
          rethrow;
        }
      }
      if (!mounted) return;
      setState(() {
        _preprocessed = saved;
        _directInput = null;
        _source = null;
        _sourceInput = null;
        _finalizedPreview = recording;
        _selection = const ViewerSelection.empty();
        _openedRecordings.removeWhere((r) => r.path == saved.path);
        _openedRecordings.add(saved);
        _progress = 1;
      });
      _log(
        '✓ Analysis copy ready: $outPath. Epochs, ERP, source analysis and features use this file.',
      );
      try {
        await MethodologyReport.writeParameterLogs(
          outputDir: File(outPath).parent,
          config: _cfg,
          inputFiles: [source.path],
          title: 'Single Recording Preprocessing',
        );
        _log('✓ Parameter log written (preprocessing_parameters.json, analysis_parameters_log.md)');
      } catch (e) {
        _log('⚠ Parameter log skipped: $e');
      }
    } catch (e) {
      _log('Could not finalise preprocessing: $e');
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Future<bool> _ensureFinalizedInput() async {
    if (!_previewNeedsFinalizing) return true;
    final apply = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Finalise preprocessing first'),
        content: const Text(
          'Save the displayed preprocessing as an analysis copy. The cached signal is reused; cleaning is not repeated. This copy will be used by all following steps.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Keep reviewing'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Finalise & continue…'),
          ),
        ],
      ),
    );
    if (apply != true || !mounted) return false;
    await _saveInteractivePreview();
    return !_previewNeedsFinalizing;
  }

  bool _batchStepEnabled(String id) => switch (id) {
    'resample' => _cfg.downsample,
    'filter' => _cfg.filter,
    'badchannels' => _cfg.badChannels,
    'ica' => _cfg.icaMethod != 'none',
    'muscle' => _cfg.muscleMethod != 'none',
    'asr' => _cfg.asrMode != 'off' && _cfg.asrMode != 'none',
    'gedai' => _cfg.gedai,
    'interpolate' => _cfg.interpolate,
    'reference' => _cfg.referenceMode != 'none',
    _ => false,
  };

  void _setBatchStepEnabled(String id, bool enabled) {
    setState(() {
      switch (id) {
        case 'resample':
          _cfg.downsample = enabled;
        case 'filter':
          _cfg.filter = enabled;
        case 'badchannels':
          _cfg.badChannels = enabled;
        case 'ica':
          _cfg.icaMethod = enabled ? 'runica' : 'none';
        case 'muscle':
          _cfg.muscleMethod = enabled ? 'bss_cca' : 'none';
        case 'asr':
          _cfg.asrMode = enabled ? 'correct' : 'off';
        case 'gedai':
          _cfg.gedai = enabled;
        case 'interpolate':
          _cfg.interpolate = enabled;
        case 'reference':
          _cfg.referenceMode = enabled ? 'average' : 'none';
      }
    });
  }

  Widget _previewStep(
    String id,
    String title,
    String summary,
    Map<String, dynamic> settings,
    List<Widget> children,
  ) {
    _stepSettingsCache[id] = settings;
    final batchEnabled = _batchMaximized ? _batchStepEnabled(id) : false;
    final applied = _appliedPreviewSteps.containsKey(id);
    final changed =
        applied &&
        !preprocessingSettingsEqual(_appliedPreviewSteps[id], settings);
    final pendingToggle = !_batchMaximized && (_stepSelection.contains(id) != applied);
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      shape: (!_batchMaximized && (applied || pendingToggle))
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(
                color: CcsTheme.resolve((changed || pendingToggle)
                    ? Colors.amber.withValues(alpha: 0.7)
                    : _accentGreen.withValues(alpha: 0.65), border: true),
                width: 1.2,
              ),
            )
          : null,
      child: ExpansionTile(
        key: ValueKey('interactive-step-$id'),
        initiallyExpanded: false,
        tilePadding: const EdgeInsets.symmetric(horizontal: 8),
        childrenPadding: const EdgeInsets.all(10),
        leading: _batchMaximized
            ? Icon(
                batchEnabled ? Icons.check_circle : Icons.remove_circle_outline,
                color: CcsTheme.resolve(batchEnabled ? _accentGreen : _textMuted),
                size: 20,
              )
            : Tooltip(
                message: applied
                    ? 'Applied to waveform (untick & Apply selected to disable)'
                    : 'Tick to include this step in Apply selected',
                child: Checkbox(
                  value: _stepSelection.contains(id),
                  onChanged: _running
                      ? null
                      : (v) => setState(() {
                          if (v == true) {
                            _stepSelection.add(id);
                          } else {
                            _stepSelection.remove(id);
                          }
                        }),
                  activeColor: CcsTheme.resolve(_accentGreen),
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                ),
              ),
        title: Text(
          title,
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
        subtitle: Text(
          _batchMaximized
              ? (batchEnabled ? 'Included · $summary' : 'Skipped · $summary')
              : applied
              ? (changed
                    ? 'Applied · settings changed'
                    : !_stepSelection.contains(id)
                    ? 'Applied · unticked (click Apply selected to disable)'
                    : id == 'ica' && _activeRecording != null
                    ? icaOcularOutcome(_activeRecording!)
                    : 'Applied to waveform')
              : _stepSelection.contains(id)
              ? 'Selected · click Apply selected to run'
              : summary,
          style: TextStyle(
            fontSize: 11,
            color: CcsTheme.resolve(_batchMaximized
                ? (batchEnabled ? _accentGreen : _textMuted)
                : (changed || pendingToggle)
                ? _accentAmber
                : applied
                ? _accentGreen
                : null),
          ),
        ),
        trailing: _batchMaximized
            ? Switch(
                value: batchEnabled,
                onChanged: _running
                    ? null
                    : (v) => _setBatchStepEnabled(id, v),
                activeThumbColor: _accentGreen,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              )
            : TextButton(
                onPressed:
                    _running || (_raw ?? _activeRecording) == null
                    ? null
                    : () => _togglePreviewStep(id, settings),
                child: Text(
                  changed
                      ? 'Update'
                      : applied
                      ? 'Disable'
                      : 'Apply',
                ),
              ),
        children: [
          ...children,
          if (changed)
            TextButton(
              onPressed: _running
                  ? null
                  : () => _togglePreviewStep(id, _appliedPreviewSteps[id]!),
              child: const Text('Disable applied version'),
            ),
        ],
      ),
    );
  }

  /// Stage 2 output (selected source inverse projection).
  EegRecording? _source;
  EegRecording? _sourceInput;

  /// A file loaded straight into Stage 3, bypassing Stages 1 and 2.
  ///
  /// This is tracked separately from [_raw] precisely so it does *not* show up
  /// in the Stage 1 file list — previously both went into one `_recordings`
  /// list, so loading a preprocessed file for extraction made it look like an
  /// unprocessed input queued for cleaning.
  EegRecording? _directInput;

  /// Stage 3 output.
  String? _featuresCsv;

  /// Stage 4 output directory.
  String? _plotsDir;
  List<String> _batchResultCsvs = [];

  /// Channel type assignment for the recording currently under analysis.
  ChannelTypeMap _channels = ChannelTypeMap.empty();

  ViewerSelection _selection = const ViewerSelection.empty();

  /// Resolved extraction input: explicit load > source > preprocessed > raw.
  EegRecording? get _activeRecording {
    if (_selectedModule == _Module.preprocess ||
        _selectedModule == _Module.loadRaw) {
      return identical(_finalizedPreview, _interactivePreview) &&
              _preprocessed != null
          ? _preprocessed
          : _interactivePreview ?? _directInput ?? _preprocessed ?? _raw;
    }
    return _directInput ?? _source ?? _preprocessed ?? _raw;
  }

  _Stage? get _activeStage {
    if (_directInput != null) return _Stage.direct;
    if (_source != null) return _Stage.source;
    if (_preprocessed != null) return _Stage.preprocessed;
    if (_raw != null) return _Stage.raw;
    return null;
  }

  /// Every distinct recording produced so far, for the viewer's stage switcher.
  List<EegRecording> get _stageRecordings {
    final result = <EegRecording>[];
    for (final recording in [
      if (_previewNeedsFinalizing) _interactivePreview,
      _directInput,
      _source,
      _preprocessed,
      _raw,
      ..._openedRecordings,
    ]) {
      if (recording != null &&
          !result.any((existing) => existing.path == recording.path)) {
        result.add(recording);
      }
    }
    return result;
  }

  // ══ BATCH MODE STATE ════════════════════════════════════════════════════

  final List<String> _batchPrepFiles = [];
  final List<String> _batchFeatFiles = [];
  final List<String> _batchPlotFiles = [];
  bool _batchFeatUsePrep = true;
  bool _batchPlotUseFeat = true;
  String? _batchPrepOutputDir;
  String? _batchFeatOutputDir;
  String? _batchPlotOutputDir;
  String? _batchGlobalOutputDir;
  int _batchActiveStage = 0;
  bool _batchTabbedView = true;

  String? get _effectiveBatchPrepOutputDir =>
      _batchPrepOutputDir ?? _batchGlobalOutputDir;
  String? get _effectiveBatchFeatOutputDir =>
      _batchFeatOutputDir ?? _batchGlobalOutputDir;
  String? get _effectiveBatchPlotOutputDir =>
      _batchPlotOutputDir ?? _batchGlobalOutputDir;

  /// Preprocessed files actually produced by the last Stage 1 batch run.
  ///
  /// Stage 2 used to *predict* these paths by string-rewriting the Stage 1
  /// inputs, which silently went wrong whenever a file failed or the output
  /// directory changed between runs.  Recording what was really written
  /// removes that guesswork.
  final List<String> _batchPrepOutputs = [];
  final List<String> _batchFeatOutputs = [];
  BatchChannelAudit? _batchChannelAudit;
  bool _batchChannelAuditLoading = false;
  String? _batchChannelAuditSignature;

  bool _running = false;
  bool _loadingRecording = false;
  String _loadingMessage = '';
  String _appVersion = '';
  double _progress = 0;
  bool _stopRequested = false;

  // ── Sub-accordion state ──────────────────────────────────────────────────
  bool _step1OptsExpanded = false;
  bool _step1EpochExpanded = false;
  bool _step3FeatExpanded = true;
  bool _step3OtherExpanded = false;
  bool _channelsExpanded = false;
  int _erpBatchTransferRevision = 0;
  List<String> _erpBatchTransferredFiles = const [];

  // ── Log panel ───────────────────────────────────────────────────────────
  bool _logVisible = false;
  bool _checkingForUpdates = false;
  final List<String> _logs = [];
  final ValueNotifier<int> _batchProgressPulse = ValueNotifier(0);
  final Map<String, String> _batchFileStatus = {};
  final List<String> _batchProgressLog = [];
  final List<VhdrMappingIssue> _batchVhdrIssues = [];
  BatchProgressTracker? _batchTracker;
  Timer? _batchTicker;
  String _batchRunTitle = '';
  String _batchCurrent = '';
  int _batchDone = 0;
  int _batchTotal = 0;
  int _batchFailed = 0;
  double _batchFileProgress = 0;
  bool _batchProgressActive = false;
  bool _batchProgressFinished = false;
  bool _batchCancelRequested = false;

  @override
  void initState() {
    super.initState();
    PackageInfo.fromPlatform()
        .then((info) {
          if (mounted) setState(() => _appVersion = 'v${info.version}');
        })
        .catchError((Object _) {});
    RecordingStorage.loadPreferences().then((_) {
      if (mounted) setState(() {});
    });
    _cfg.loadDefaultPipeline().then((loaded) {
      if (loaded && mounted) {
        _syncControllersFromConfig();
        setState(() {});
      }
    });
    _pipeline = List.of(_presets['continuous']!.modules);
    _selectedModule = _Module.loadRaw;
    _preLow.addListener(_syncConfigFromControllers);
    _preHigh.addListener(_syncConfigFromControllers);
    _preNotch.addListener(_syncConfigFromControllers);
    _preDownsample.addListener(_syncConfigFromControllers);
    _epoch.addListener(_syncConfigFromControllers);
    _epochOverlap.addListener(_syncConfigFromControllers);
    _dfaWindow.addListener(_syncConfigFromControllers);
    _prepOverlap.addListener(_syncConfigFromControllers);
    _prepWindow.addListener(_syncConfigFromControllers);
    _gedaiEpoch.addListener(_syncConfigFromControllers);
    _gedaiThreshold.addListener(_syncConfigFromControllers);
    _start.addListener(_syncConfigFromControllers);
    _end.addListener(_syncConfigFromControllers);
    _bin.addListener(_syncConfigFromControllers);
    _exclude.addListener(_syncConfigFromControllers);
    _topoWindows.addListener(_syncConfigFromControllers);
    _smoothing.addListener(_syncConfigFromControllers);
    _syncConfigFromControllers();
    if (!_isRunningUnderWidgetTest()) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(_checkStartupCachePrompt());
      });
    }
  }

  Set<String> _activeCacheProtectedPaths() => {
    if (_previewSession?.cachePath != null) _previewSession!.cachePath!,
    if (_raw != null) _raw!.path,
    if (_directInput != null) _directInput!.path,
    if (_preprocessed != null) _preprocessed!.path,
    if (_interactivePreview != null) _interactivePreview!.path,
  };

  List<String> _extraCacheRootsForActive() {
    final p = _raw?.path ?? _directInput?.path;
    if (p == null) return const [];
    final dir = '${File(p).parent.path}${Platform.pathSeparator}.ccs_eegstudio_cache';
    return Directory(dir).existsSync() ? [dir] : const [];
  }

  Future<void> _openCacheCleaner({
    CacheScanSummary? initialSummary,
    bool isStartupPrompt = false,
  }) async {
    if (!mounted) return;
    await showCacheCleanerDialog(
      context,
      initialSummary: initialSummary,
      activePaths: _activeCacheProtectedPaths(),
      extraCacheRoots: _extraCacheRootsForActive(),
      onLog: _log,
      isStartupPrompt: isStartupPrompt,
    );
  }

  Future<void> _checkStartupCachePrompt() async {
    try {
      final summary = await AppCacheCleaner.scan(
        activePaths: _activeCacheProtectedPaths(),
        extraCacheRoots: _extraCacheRootsForActive(),
      );
      if (!mounted) return;
      if (summary.totalBytes >= 50 * 1024 * 1024) {
        _log(
          'Found ${CacheScanSummary.formatBytes(summary.totalBytes)} of previous temporary caches.',
        );
        await _openCacheCleaner(
          initialSummary: summary,
          isStartupPrompt: true,
        );
      }
    } catch (_) {}
  }

  /// Pushes text-field values into the shared config.
  ///
  /// Numeric fields keep their previous value when the text is mid-edit and
  /// unparseable, so clearing a box to retype it doesn't momentarily reset the
  /// setting to a default.
  void _syncConfigFromControllers() {
    final gedaiEpoch = double.tryParse(_gedaiEpoch.text);
    _cfg
      ..gedaiThreshold = _gedaiThreshold.text.trim().toLowerCase()
      ..lowHz = _preLow.text.trim().isEmpty
          ? 0.0
          : (double.tryParse(_preLow.text) ?? _cfg.lowHz)
      ..highHz = _preHigh.text.trim().isEmpty
          ? 0.0
          : (double.tryParse(_preHigh.text) ?? _cfg.highHz)
      ..notchHz = _preNotch.text.trim().isEmpty
          ? 0.0
          : (double.tryParse(_preNotch.text) ?? _cfg.notchHz)
      ..downsampleFreq =
          double.tryParse(_preDownsample.text) ?? _cfg.downsampleFreq
      ..dfaFeiWindowSeconds = double.tryParse(_dfaWindow.text) ?? 60
      ..epochSeconds = double.tryParse(_epoch.text) ?? _cfg.epochSeconds
      ..epochOverlapSeconds = double.tryParse(_epochOverlap.text) ?? 0
      ..preprocessingOverlapSeconds = double.tryParse(_prepOverlap.text) ?? 0
      ..preprocessingEpochSeconds = double.tryParse(_prepWindow.text) ?? 5
      ..gedaiEpochSeconds =
          gedaiEpoch != null && gedaiEpoch.isFinite && gedaiEpoch > 0
          ? gedaiEpoch
          : _cfg.gedaiEpochSeconds
      ..startSeconds = double.tryParse(_start.text) ?? _cfg.startSeconds
      ..endSeconds = double.tryParse(_end.text) ?? _cfg.endSeconds
      ..binSeconds = double.tryParse(_bin.text) ?? _cfg.binSeconds
      ..nTopoWindows = int.tryParse(_topoWindows.text) ?? _cfg.nTopoWindows
      ..smoothingWindow = int.tryParse(_smoothing.text) ?? _cfg.smoothingWindow
      ..exclusions = _exclude.text
          .split(',')
          .map((x) => x.trim())
          .where((x) => x.isNotEmpty)
          .toList();
    setState(() {});
  }

  void _syncControllersFromConfig() {
    _preLow.text = _cfg.lowHz <= 0
        ? ''
        : (_cfg.lowHz == _cfg.lowHz.roundToDouble()
            ? _cfg.lowHz.toStringAsFixed(1)
            : _cfg.lowHz.toString());
    _preHigh.text = _cfg.highHz <= 0
        ? ''
        : (_cfg.highHz == _cfg.highHz.roundToDouble()
            ? _cfg.highHz.toStringAsFixed(0)
            : _cfg.highHz.toString());
    _preNotch.text = _cfg.notchHz <= 0
        ? ''
        : (_cfg.notchHz == _cfg.notchHz.roundToDouble()
            ? _cfg.notchHz.toStringAsFixed(0)
            : _cfg.notchHz.toString());
    _preDownsample.text = _cfg.downsampleFreq.round().toString();
    _dfaWindow.text = _cfg.dfaFeiWindowSeconds.round().toString();
    _epoch.text = _cfg.epochSeconds.toString();
    _epochOverlap.text = _cfg.epochOverlapSeconds.toString();
    _prepOverlap.text = _cfg.preprocessingOverlapSeconds.toString();
    _prepWindow.text = _cfg.preprocessingEpochSeconds.toString();
    _gedaiEpoch.text = _cfg.gedaiEpochSeconds.toString();
    _gedaiThreshold.text = _cfg.gedaiThreshold;
    _start.text = _cfg.startSeconds.toString();
    _end.text = _cfg.endSeconds.toString();
    _bin.text = _cfg.binSeconds.toString();
    _topoWindows.text = _cfg.nTopoWindows.toString();
    _smoothing.text = _cfg.smoothingWindow.toString();
    _exclude.text = _cfg.exclusions.join(', ');
  }

  Future<void> _savePreprocessingPipeline() async {
    _syncConfigFromControllers();
    _syncChannelsToConfig();
    final path = await FilePicker.saveFile(
      dialogTitle: 'Save preprocessing pipeline settings',
      fileName: 'preprocessing_pipeline.ccspipeline',
    );
    if (path == null) return;
    final targetPath =
        (path.toLowerCase().endsWith('.ccspipeline') ||
                path.toLowerCase().endsWith('.json'))
            ? path
            : '$path.ccspipeline';
    try {
      final file = File(targetPath);
      await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert(_cfg.toPreprocessingJson()),
      );
      await _cfg.saveDefaultPipeline();
      _log('Saved preprocessing pipeline to ${_shortName(targetPath)}');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Saved preprocessing protocol: ${_shortName(targetPath)}')),
        );
      }
    } catch (e) {
      _log('Failed to save pipeline: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to save protocol: $e')),
        );
      }
    }
  }

  Future<void> _loadPreprocessingPipeline() async {
    final pick = await pickFilteredFiles(
      context,
      dialogTitle: 'Select preprocessing pipeline or protocol',
      allowedExtensions: ['ccspipeline', 'ccsprotocol', 'ccschannels', 'json'],
    );
    final path = pick?.files.single.path;
    if (path == null) return;
    try {
      final file = File(path);
      final raw = jsonDecode(await file.readAsString());
      if (raw is! Map) {
        throw const FormatException('Protocol file must contain a JSON object.');
      }
      final json = Map<String, dynamic>.from(raw);
      setState(() {
        if (json['format'] == 'ccs-batch-channels-v1' &&
            json['channels'] is Map) {
          final names = {
            for (final e in (json['channels'] as Map).entries)
              '${e.key}': '${e.value ?? ''}',
          };
          _cfg
            ..batchChannelMapping = names
            ..batchChannelByIndex = {};
          _batchChannels = BatchChannels(names);
        } else if (json['schema'] == 'ccs-erp-protocol-v1') {
          applyErpProtocol(_cfg, json);
        } else {
          _cfg.applyPreprocessingJson(json);
        }
        _syncControllersFromConfig();
        _applyConfigChannelsToState();
      });
      await _cfg.saveDefaultPipeline();
      _log('Loaded preprocessing pipeline from ${_shortName(path)}');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Loaded protocol: ${_shortName(path)}')),
        );
      }
    } catch (e) {
      _log('Failed to load pipeline: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to load protocol: $e')),
        );
      }
    }
  }

  void _syncChannelsToConfig() {
    if (_channels.labels.isNotEmpty) {
      _cfg.channelKindOverrides = {
        ..._cfg.channelKindOverrides,
        ..._channels.overridesMap,
      };
      // Remove stale overrides for labels that were reset back to auto-detect.
      for (final l in _channels.labels) {
        if (_channels.kindOf(l) == classifyChannel(l)) {
          _cfg.channelKindOverrides.remove(l);
        }
      }
    }
    if (_batchChannels != null) {
      _cfg.batchChannelMapping = Map<String, String>.from(_batchChannels!.names);
      _cfg.batchChannelByIndex = Map<int, String>.from(_batchChannels!.byIndex);
    } else {
      _cfg.batchChannelMapping = {};
      _cfg.batchChannelByIndex = {};
    }
  }

  void _applyConfigChannelsToState() {
    if (_cfg.batchChannelMapping.isNotEmpty || _cfg.batchChannelByIndex.isNotEmpty) {
      _batchChannels = BatchChannels(
        Map<String, String>.from(_cfg.batchChannelMapping),
        byIndex: Map<int, String>.from(_cfg.batchChannelByIndex),
      );
    }
    if (_channels.labels.isNotEmpty) {
      _channels = ChannelTypeMap.autoDetect(_channels.labels)
          .applyOverrides(_cfg.channelKindOverrides);
    }
  }

  List<String> _resolveNonEegForRecording(
    EegRecording rec, {
    BatchChannelAudit? audit,
    bool mappedByBatchChannels = false,
  }) {
    var map = mappedByBatchChannels
        ? ChannelTypeMap(
            List.of(rec.labels),
            {for (final l in rec.labels) l: ChannelKind.eeg},
          )
        : ChannelTypeMap.autoDetect(rec.labels);
    map = map.applyOverrides(_cfg.channelKindOverrides);
    final nonEeg = List<String>.from(map.nonEegChannels);
    final seen = {for (final l in nonEeg) l.trim().toLowerCase()};
    if (_cfg.batchChannelPolicy == 'common_only' &&
        audit != null &&
        audit.commonChannels.isNotEmpty) {
      final commonLower = audit.commonChannelSetLower;
      for (final label in rec.labels) {
        final canon = suggestedEegName(
          label,
          existingLabels: rec.labels,
        ).trim().toLowerCase();
        if (!commonLower.contains(canon) &&
            seen.add(label.trim().toLowerCase())) {
          nonEeg.add(label);
        }
      }
    }
    return nonEeg;
  }

  List<String> get _activeBatchFiles =>
      _batchPrepFiles.isNotEmpty ? _batchPrepFiles : _batchFeatFiles;

  Future<BatchChannelAudit?> _refreshBatchChannelAudit({
    bool shuffleRandom = false,
    bool force = false,
    bool logToActivity = true,
  }) async {
    final files = List<String>.of(_activeBatchFiles);
    if (files.isEmpty) {
      if (mounted) {
        setState(() {
          _batchChannelAudit = null;
          _batchChannelAuditLoading = false;
          _batchChannelAuditSignature = null;
        });
      }
      return null;
    }
    final sig = (List<String>.of(files)..sort()).join('\n');
    if (!force &&
        !shuffleRandom &&
        _batchChannelAudit != null &&
        _batchChannelAuditSignature == sig) {
      return _batchChannelAudit;
    }
    final currentTemplatePath = _batchChannelAudit?.randomTemplate?.path;
    String? preferred;
    if (!shuffleRandom) {
      preferred = currentTemplatePath;
    } else if (files.length > 1 && currentTemplatePath != null) {
      final candidates = [
        for (final f in files)
          if (f != currentTemplatePath) f,
      ];
      if (candidates.isNotEmpty) {
        preferred = candidates[math.Random().nextInt(candidates.length)];
      }
    }
    if (mounted) {
      setState(() => _batchChannelAuditLoading = true);
    }
    try {
      final audit = await auditBatchChannels(
        files,
        preferredTemplatePath: preferred,
      );
      if (!mounted) return audit;
      setState(() {
        _batchChannelAudit = audit;
        _batchChannelAuditLoading = false;
        _batchChannelAuditSignature = sig;
        if (audit.randomTemplate != null &&
            (_batchMaximized || (_raw == null && _directInput == null))) {
          var next = ChannelTypeMap.autoDetect(audit.randomTemplate!.labels)
              .applyOverrides(_cfg.channelKindOverrides);
          if (_cfg.batchChannelPolicy == 'common_only' &&
              audit.commonChannels.isNotEmpty) {
            final commonLower = audit.commonChannelSetLower;
            for (final label in next.labels) {
              final canon = suggestedEegName(
                label,
                existingLabels: next.labels,
              ).trim().toLowerCase();
              if (!commonLower.contains(canon) && next.isEeg(label)) {
                final auto = classifyChannel(label);
                next = next.withKind(
                  label,
                  auto.isEeg ? ChannelKind.other : auto,
                );
              }
            }
          }
          _channels = next;
        }
      });
      if (logToActivity) {
        for (final line in audit.toLogLines()) {
          _log(line);
        }
      }
      return audit;
    } catch (e) {
      if (mounted) {
        setState(() => _batchChannelAuditLoading = false);
      }
      _log('⚠ Could not audit batch channels: $e');
      return null;
    }
  }

  void _applyBatchChannelPolicy(String policy) {
    final audit = _batchChannelAudit;
    setState(() {
      _cfg.batchChannelPolicy = policy;
      if (policy == 'common_only' && audit != null) {
        final commonLower = audit.commonChannelSetLower;
        for (final p in audit.channelPresences) {
          if (!commonLower.contains(p.canonicalLabel.toLowerCase())) {
            for (final v in p.rawVariants) {
              final auto = classifyChannel(v);
              _cfg.channelKindOverrides[v] =
                  (auto.isEeg ? ChannelKind.other : auto).name;
            }
            _cfg.channelKindOverrides[p.canonicalLabel] =
                (p.autoKind.isEeg ? ChannelKind.other : p.autoKind).name;
          }
        }
        if (_channels.labels.isNotEmpty) {
          var next = ChannelTypeMap.autoDetect(_channels.labels)
              .applyOverrides(_cfg.channelKindOverrides);
          for (final l in next.labels) {
            final canon = suggestedEegName(
              l,
              existingLabels: next.labels,
            ).trim().toLowerCase();
            if (!commonLower.contains(canon) && next.isEeg(l)) {
              final auto = classifyChannel(l);
              next = next.withKind(l, auto.isEeg ? ChannelKind.other : auto);
            }
          }
          _channels = next;
        }
      } else if (policy == 'all') {
        if (audit != null) {
          for (final p in audit.uncommonChannels) {
            if (p.autoKind.isEeg) {
              _cfg.channelKindOverrides.remove(p.canonicalLabel);
              for (final v in p.rawVariants) {
                _cfg.channelKindOverrides.remove(v);
              }
            }
          }
        }
        if (_channels.labels.isNotEmpty) {
          _channels = ChannelTypeMap.autoDetect(_channels.labels)
              .applyOverrides(_cfg.channelKindOverrides);
        }
      }
      _syncChannelsToConfig();
    });
  }

  Future<void> _showBatchChannelAuditDialog() async {
    final audit =
        _batchChannelAudit ?? await _refreshBatchChannelAudit(logToActivity: false);
    if (audit == null || !mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            Icon(
              audit.allSameChannelCount && audit.allSameLabels
                  ? Icons.verified_outlined
                  : Icons.warning_amber_rounded,
              color: CcsTheme.resolve(
                audit.allSameChannelCount && audit.allSameLabels
                    ? _accentGreen
                    : _accentAmber,
              ),
            ),
            const SizedBox(width: 8),
            const Expanded(child: Text('Batch Channel Consistency Audit')),
          ],
        ),
        content: SizedBox(
          width: 720,
          height: 500,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Scanned ${audit.validFileCount}/${audit.totalFiles} files'
                '${audit.randomTemplate != null ? ' · Random template: ${audit.randomTemplate!.fileName}' : ''}',
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  _badge(
                    audit.allSameChannelCount
                        ? 'Counts match'
                        : '${audit.channelCountGroups.length} count groups',
                    audit.allSameChannelCount ? _accentGreen : _accentAmber,
                  ),
                  _badge(
                    audit.allSameLabels
                        ? (audit.allSameOrder ? 'Labels & order match' : 'Same set, order differs')
                        : '${audit.commonChannels.length} common · ${audit.uncommonChannels.length} uncommon',
                    audit.allSameLabels ? _accentGreen : _accentAmber,
                  ),
                  _badge(
                    audit.allSameSampleRate ? 'Sample rate matches' : 'Sample rates differ',
                    audit.allSameSampleRate ? _accentGreen : _accentAmber,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                'Channel count distribution: ${audit.channelCountGroups.entries.map((e) => '${e.key} ch (${e.value.length})').join(', ')}',
                style: TextStyle(fontSize: 11, color: CcsTheme.resolve(_textSecondary)),
              ),
              Text(
                'Sample rates: ${audit.sampleRateCounts.entries.map((e) => '${e.key.toStringAsFixed(1)} Hz (${e.value})').join(', ')}',
                style: TextStyle(fontSize: 11, color: CcsTheme.resolve(_textSecondary)),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: Container(
                  decoration: BoxDecoration(
                    color: CcsTheme.resolve(_bgColor, background: true),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: _borderColor),
                  ),
                  child: ListView.separated(
                    padding: const EdgeInsets.all(8),
                    itemCount: audit.channelPresences.length,
                    separatorBuilder: (_, __) => Divider(
                      height: 1,
                      color: CcsTheme.resolve(_borderColor, border: true),
                    ),
                    itemBuilder: (_, idx) {
                      final p = audit.channelPresences[idx];
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          children: [
                            Expanded(
                              flex: 2,
                              child: Text(
                                p.canonicalLabel,
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            Expanded(
                              flex: 2,
                              child: Text(
                                p.rawVariants.join(', '),
                                style: TextStyle(
                                  fontSize: 10.5,
                                  color: CcsTheme.resolve(_textMuted),
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            _badge(
                              p.autoKind.label,
                              p.autoKind.isEeg ? _accentGreen : _accentAmber,
                            ),
                            const SizedBox(width: 6),
                            _badge(
                              '${p.presentInCount}/${p.totalFiles}',
                              p.isCommon ? _accentGreen : _accentAmber,
                            ),
                            if (p.missingInFiles.isNotEmpty) ...[
                              const SizedBox(width: 6),
                              Expanded(
                                flex: 3,
                                child: Text(
                                  'Missing: ${p.missingInFiles.take(3).join(', ')}${p.missingInFiles.length > 3 ? '…' : ''}',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    color: CcsTheme.resolve(_accentAmber),
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ] else
                              const Spacer(flex: 3),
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
        actions: [
          TextButton.icon(
            icon: const Icon(Icons.copy, size: 14),
            label: const Text('Copy report'),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: audit.toLogLines().join('\n')));
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Channel audit copied to clipboard.')),
              );
            },
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  EegRecording? _batchPrepEpochPreview;
  EegRecording? _batchFeatEpochPreview;

  EegRecording? get _prepEpochInput => _batchMaximized
      ? (_batchPrepFiles.contains(_batchPrepEpochPreview?.path)
            ? _batchPrepEpochPreview
            : null)
      : _activeRecording;

  bool get _featureInputEpoched {
    if (!_batchMaximized) return _activeRecording?.isEpoched ?? false;
    if (_batchFeatUsePrep && !_batchPreprocessedInput) {
      return (_prepEpochInput?.isEpoched ?? false) ||
          _cfg.stimEpochs ||
          _cfg.epochBeforeGedai;
    }
    return _batchFeatFiles.contains(_batchFeatEpochPreview?.path) &&
        (_batchFeatEpochPreview?.isEpoched ?? false);
  }

  Future<void> _inspectEpochInput({bool features = false}) async {
    final files = _batchMaximized
        ? (features ? _batchFeatFiles : _batchPrepFiles)
        : [if (_activeRecording != null) _activeRecording!.path];
    if (files.isEmpty) {
      _log('Add a recording first to inspect its events and saved epochs.');
      return;
    }
    var selected = files.first;
    Future<EegRecording> load(String path) => RecordingLoader().load(path);
    var future = load(selected);
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) => AlertDialog(
          title: Text(
            features
                ? 'Inspect feature input'
                : _cfg.stimEpochs
                ? 'Event trials & condition groups'
                : 'Inspect preprocessing input',
          ),
          content: SizedBox(
            width: 540,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_batchMaximized)
                    DropdownButtonFormField<String>(
                      initialValue: selected,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Representative recording',
                      ),
                      items: [
                        for (final path in files)
                          DropdownMenuItem(
                            value: path,
                            child: Text(
                              _shortName(path),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (path) {
                        if (path != null)
                          refresh(() {
                            selected = path;
                            future = load(path);
                          });
                      },
                    ),
                  FutureBuilder<EegRecording>(
                    future: future,
                    builder: (ctx, snapshot) {
                      if (snapshot.hasError)
                        return Text('Cannot inspect: ${snapshot.error}');
                      final rec = snapshot.data;
                      if (rec == null ||
                          snapshot.connectionState != ConnectionState.done) {
                        return const Padding(
                          padding: EdgeInsets.all(24),
                          child: Column(
                            children: [
                              CircularProgressIndicator(),
                              SizedBox(height: 12),
                              Text('Reading events and recording structure…'),
                            ],
                          ),
                        );
                      }
                      if (features) {
                        _batchFeatEpochPreview = rec;
                      } else {
                        _batchPrepEpochPreview = rec;
                      }
                      if (features || rec.isEpoched || !_cfg.stimEpochs)
                        return Text(
                          rec.isEpoched
                              ? '${rec.epochCount} saved epochs · ${rec.pointsPerEpoch! / rec.sampleRate} s each. Reuse them or subdivide within each parent trial.'
                              : 'Continuous recording. Choose continuous output, fixed windows or event trials in Preprocessing.',
                        );
                      return Column(
                        children: [
                          ProtocolTools(
                            config: _cfg,
                            onChanged: () => refresh(() {}),
                          ),
                          StimEpochPanel(
                            config: _cfg,
                            compact: true,
                            showEnableControl: false,
                            markers: rec.markers,
                            enabled: !_running,
                            onChanged: () => refresh(() {}),
                          ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Done'),
            ),
          ],
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  bool get _usesExistingEpochs => _prepEpochInput?.isEpoched ?? false;

  String? get _gedaiEpochError {
    if (!_cfg.gedai) return null;
    final threshold = _gedaiThreshold.text.trim().toLowerCase();
    final numeric = double.tryParse(threshold);
    if (!['auto', 'auto-', 'auto+'].contains(threshold) &&
        (numeric == null || !numeric.isFinite || numeric < 0 || numeric > 12)) {
      return 'Use auto, auto-, auto+, or a numeric threshold from 0 to 12.';
    }
    if (_cfg.stimEpochs || _usesExistingEpochs) return null;
    final value = double.tryParse(_gedaiEpoch.text);
    if (value == null || !value.isFinite || value <= 0) {
      return 'GEDAI epoch size must be greater than 0 seconds.';
    }
    return null;
  }

  @override
  void dispose() {
    _mediaController?.dispose();
    _resetInteractivePreview();
    for (final c in [
      _start,
      _end,
      _bin,
      _epoch,
      _featureWindows,
      _epochOverlap,
      _dfaWindow,
      _prepOverlap,
      _prepWindow,
      _batchSubjectLimit,
      _gedaiEpoch,
      _gedaiThreshold,
      _exclude,
      _preDownsample,
      _preLow,
      _preHigh,
      _preNotch,
      _topoWindows,
      _smoothing,
    ]) {
      c.dispose();
    }
    _loader.cancelPendingLoads();
    _batchTicker?.cancel();
    _batchProgressPulse.dispose();
    super.dispose();
  }

  void _log(String value) {
    if (value.isEmpty || !mounted) return;
    setState(() {
      _logs.add(value);
      if (_logs.length > 400) _logs.removeAt(0);
    });
    if (_batchProgressActive) {
      _batchProgressLog.add(value);
      if (_batchProgressLog.length > 1000) {
        _batchProgressLog.removeRange(0, 250);
      }
      _batchProgressPulse.value++;
    }
  }

  Future<void> _openAppInstance() async {
    try {
      await openAppInstance();
      _log('Opened another independent app instance.');
    } catch (error) {
      _log('Unable to open another instance: $error');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not open another instance: $error')),
        );
      }
    }
  }

  Future<void> _checkForUpdates() async {
    if (_checkingForUpdates) return;
    setState(() => _checkingForUpdates = true);
    _log('Checking GitHub for CCS EEG Studio updates…');
    try {
      final info = await UpdateChecker.check();
      if (!mounted) return;
      _log(
        info.hasUpdate
            ? 'Update ${info.latestVersion} is available.'
            : 'CCS EEG Studio ${info.currentVersion} is up to date.',
      );
      await showDialog<void>(
        context: context,
        builder: (_) => AppUpdateDialog(info: info),
      );
    } catch (error) {
      if (!mounted) return;
      _log('Update check failed: $error');
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title:  Row(
            children: [
              Icon(Icons.cloud_off, color: CcsTheme.resolve(_accentAmber)),
              SizedBox(width: 10),
              Text('Could not check for updates'),
            ],
          ),
          content: Text(
            '$error\n\nCheck your internet connection and try again.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Close'),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) setState(() => _checkingForUpdates = false);
    }
  }

  // ══════════════════════════════════════════════════════════════════════
  //  SINGLE-RECORDING MODE — file loading
  // ══════════════════════════════════════════════════════════════════════

  /// Opens a raw recording and keeps previously opened files available in the
  /// viewer switcher. Selecting a different input resets only derived outputs.
  Future<void> _loadRaw({_Module? destination}) async {
    final pick = await pickFilteredFiles(
      context,
      allowMultiple: false,
      type: FileType.custom,
      allowedExtensions: _rawExtensions,
      recordingsOnly: true,
    );
    if (pick == null || pick.files.isEmpty) return;
    final path = pick.files.first.path;
    if (path == null) return;
    await _openRecordingFromPath(path, destination: destination);
  }

  Future<void> _openRecordingFromPath(
    String path, {
    _Module? destination,
  }) async {
    if (!await _confirmLeaveRecording() || !mounted) return;
    setState(() {
      _running = true;
      _stopRequested = false;
      _progress = 0;
    });
    try {
      _log('Loading ${_shortName(path)}…');
      final rec = await _loadRecordingWithFeedback(path);
      if (_stopRequested || !mounted) return;
      _resetInteractivePreview();
      _restoreSavedEpochProtocol(rec);
      setState(() {
        for (final existing in _stageRecordings) {
          if (!_openedRecordings.any((r) => r.path == existing.path))
            _openedRecordings.add(existing);
        }
        _openedRecordings.removeWhere((item) => item.path == rec.path);
        _openedRecordings.add(rec);
        _raw = rec;
        _selectedModule = destination ?? _Module.loadRaw;
        _preprocessed = null;
        _source = null;
        _sourceInput = null;
        _directInput = null;
        final csv =
            '${File(rec.path).parent.path}${Platform.pathSeparator}${_stem(rec.path)}.features.csv';
        _featuresCsv = File(csv).existsSync() ? csv : null;
        final figures =
            '${File(rec.path).parent.path}${Platform.pathSeparator}Figures_TopoStats';
        _plotsDir = _featuresCsv != null && Directory(figures).existsSync()
            ? figures
            : null;
        _selection = const ViewerSelection.empty();
        _channels = ChannelTypeMap.autoDetect(rec.labels)
            .applyOverrides(_cfg.channelKindOverrides);
      });
      _logChannelDetection();
      _log('✓ Loaded ${_shortName(path)}');
      final repairs = rec.provenance['xdf_timestamp_repairs'];
      if (repairs is num && repairs > 0) _log('⚠ XDF: repaired $repairs timestamps around local reversals; timing repair is recorded in provenance.');
      final vhdrIssues = _extractVhdrIssues(rec);
      if (vhdrIssues.isNotEmpty) {
        for (final issue in vhdrIssues) {
          _log('⚠ BrainVision pointer mismatch auto-resolved: ${issue.summary}');
        }
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'BrainVision header pointer mismatch auto-resolved for ${_shortName(path)}.',
              ),
              action: SnackBarAction(
                label: 'Fix header…',
                onPressed: () => _showVhdrRepairDialog(vhdrIssues),
              ),
              duration: const Duration(seconds: 7),
            ),
          );
        }
      }
      await _restoreInteractivePreview(rec);
    } catch (e) {
      _log('✗ ERROR ${_shortName(path)}: $e');
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  List<VhdrMappingIssue> _extractVhdrIssues(EegRecording rec) {
    final raw = rec.provenance['vhdr_mapping_issues'];
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is Map)
          VhdrMappingIssue.fromJson(Map<String, dynamic>.from(item)),
    ];
  }

  Future<void> _showVhdrRepairDialog(List<VhdrMappingIssue> issues) async {
    final repairable = issues.where((i) => i.isResolved).toList();
    if (repairable.isEmpty || !mounted) return;
    final selected = List<bool>.filled(repairable.length, true);

    final proceed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: Theme.of(ctx).colorScheme.surface,
          title:  Row(
            children: [
              Icon(Icons.build_circle_outlined, color: CcsTheme.resolve(_accentAmber)),
              SizedBox(width: 8),
              Expanded(child: Text('BrainVision Header Mapping Repair')),
            ],
          ),
          content: SizedBox(
            width: 680,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                 Text(
                  'BrainVision .vhdr headers store internal DataFile= and MarkerFile= filenames. '
                  'When files are renamed on disk without updating inside the header, other tools fail to open them. '
                  'CCS EEG Studio auto-resolved these files in memory; optionally repair the header files below so they match:',
                  style: TextStyle(fontSize: 12.5, color: CcsTheme.resolve(_textSecondary)),
                ),
                const SizedBox(height: 12),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 280),
                  child: Container(
                    decoration: BoxDecoration(
                      color: CcsTheme.resolve(_bgColor, background: true),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: _borderColor),
                    ),
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: repairable.length,
                      separatorBuilder: (_, _) =>
                           Divider(height: 1, color: CcsTheme.resolve(_borderColor, border: true)),
                      itemBuilder: (_, idx) {
                        final issue = repairable[idx];
                        return CheckboxListTile(
                          dense: true,
                          value: selected[idx],
                          onChanged: (v) =>
                              setDialogState(() => selected[idx] = v ?? true),
                          title: Text(
                            '${issue.vhdrFileName} (${issue.kind})',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          subtitle: Text(
                            '"${issue.declaredName}"  →  "${issue.resolvedFileName ?? ""}"',
                            style:  TextStyle(
                              fontSize: 11,
                              color: CcsTheme.resolve(_accentAmber),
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
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Keep Untouched'),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.pop(ctx, true),
              icon: const Icon(Icons.auto_fix_high, size: 16),
              label: const Text('Repair Selected .vhdr/.vmrk'),
            ),
          ],
        ),
      ),
    );

    if (proceed != true || !mounted) return;
    var repaired = 0;
    for (var i = 0; i < repairable.length; i++) {
      if (!selected[i]) continue;
      try {
        await repairVhdrMapping(repairable[i]);
        repaired++;
        _log('✓ Repaired ${repairable[i].kind} in ${repairable[i].vhdrFileName} → ${repairable[i].resolvedFileName}');
      } catch (e) {
        _log('✗ Failed to repair ${repairable[i].vhdrFileName}: $e');
      }
    }
    if (repaired > 0 && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Repaired $repaired BrainVision header mapping(s).'),
        ),
      );
    }
  }

  Future<void> _removeOpenedRecording(EegRecording rec) async {
    if (_running) return;
    if ((_raw?.path == rec.path || _activeRecording?.path == rec.path) &&
        !await _confirmLeaveRecording())
      return;
    final remaining = _openedRecordings
        .where((item) => item.path != rec.path)
        .toList();
    if (remaining.isEmpty) {
      await _clearPipeline(confirmed: true);
      return;
    }
    setState(() {
      _openedRecordings
        ..clear()
        ..addAll(remaining);
    });
    if (_raw?.path == rec.path || _activeRecording?.path == rec.path) {
      _selectOpenedRecording(remaining.last, confirmed: true);
    }
  }

  void _clearAllBatchQueues() {
    if (_running) return;
    setState(() {
      _batchPrepFiles.clear();
      _batchPrepOutputs.clear();
      _batchFeatFiles.clear();
      _batchFeatOutputs.clear();
      _batchPlotFiles.clear();
      _batchResultCsvs.clear();
      _plotsDir = null;
      _groupInputCsv = null;
    });
    _log('Cleared EEG batch workspace file queues.');
  }

  void _restoreSavedEpochProtocol(EegRecording recording) {
    if (!recording.isEpoched) return;
    final embedded =
        recording.provenance['epoch_protocol'] ??
        (recording.provenance['preprocessing'] as Map?)?['stim_epochs_spec'];
    if (embedded is Map) {
      applyErpProtocol(_cfg, {...erpProtocolJson(_cfg), 'epoching': embedded});
      return;
    }
    for (final suffix in [
      '.ccspreparation',
      '.ccshistory',
      '.preparation.json',
      '.preprocessing.json',
    ]) {
      final file = File('${recording.path}$suffix');
      if (!file.existsSync()) continue;
      try {
        final saved = jsonDecode(file.readAsStringSync()) as Map;
        final spec =
            saved['epoch_protocol'] ??
            (saved['preprocessing'] as Map?)?['stim_epochs_spec'];
        if (spec is Map) {
          applyErpProtocol(_cfg, {...erpProtocolJson(_cfg), 'epoching': spec});
          return;
        }
      } catch (_) {
        /* Older files may have no reusable epoch settings. */
      }
    }
  }

  Future<void> _selectOpenedRecording(
    EegRecording recording, {
    bool keepModule = false,
    bool confirmed = false,
  }) async {
    if (identical(recording, _interactivePreview)) {
      setState(() {
        _directInput = null;
      });
      return;
    }
    if ((!confirmed && !await _confirmLeaveRecording()) || !mounted) return;
    _resetInteractivePreview();
    _restoreSavedEpochProtocol(recording);
    setState(() {
      if (_preprocessed?.path == recording.path) {
        _directInput = null;
      } else {
        _raw = recording;
        _directInput = recording;
      }
      _source = null;
      _sourceInput = null;
      if (!keepModule) {
        _selectedModule = _Module.loadRaw;
      }

      final csv =
          '${File(recording.path).parent.path}${Platform.pathSeparator}${_stem(recording.path)}.features.csv';
      _featuresCsv = File(csv).existsSync() ? csv : null;
      final figures =
          '${File(recording.path).parent.path}${Platform.pathSeparator}Figures_TopoStats';
      _plotsDir = _featuresCsv != null && Directory(figures).existsSync()
          ? figures
          : null;
      _selection = const ViewerSelection.empty();
      _channels = ChannelTypeMap.autoDetect(recording.labels)
          .applyOverrides(_cfg.channelKindOverrides);
    });
    _log('Active recording: ${_shortName(recording.path)}');
    if (_preprocessed?.path != recording.path) {
      unawaited(_restoreInteractivePreview(recording));
    }
    final unlocated = _unlocatedChannels(recording);
    if (unlocated.isNotEmpty && _promptedUnlocatedPath != recording.path) {
      _promptedUnlocatedPath = recording.path;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_promptUnlocatedChannels(recording, unlocated));
      });
    }
  }

  String? _promptedUnlocatedPath;

  List<String> _unlocatedChannels(EegRecording rec) {
    final types = ChannelTypeMap.autoDetect(rec.labels);
    final out = <String>[];
    for (final raw in rec.labels) {
      if (!types.kindOf(raw).isEeg ||
          !isStandard1020Channel(raw, contextLabels: rec.labels)) {
        out.add(raw);
      }
    }
    return out;
  }

  Future<void> _applyChannelMappingToActiveRecording(
    BatchChannels mapping,
  ) async {
    final active = _directInput ?? _raw;
    if (active == null) return;
    try {
      setState(() => _running = true);
      final full = await RecordingLoader().loadFull(active);
      final mapped = mapping.apply(full);
      final dir = Directory(
        '${Directory.systemTemp.path}${Platform.pathSeparator}ccs_mapped',
      );
      await dir.create(recursive: true);
      final stem = _stem(active.path);
      final outPath = '${dir.path}${Platform.pathSeparator}${stem}_eeg_mapped.fif';
      await RecordingStorage.save(mapped, outPath);
      final reloaded = await RecordingLoader().load(outPath);
      if (!mounted) return;
      _resetInteractivePreview();
      setState(() {
        if (_raw != null) {
          _raw = reloaded;
          _directInput = null;
        } else {
          _directInput = reloaded;
        }
        _preprocessed = null;
        _channels = ChannelTypeMap(
          List.of(reloaded.labels),
          {for (final l in reloaded.labels) l: ChannelKind.eeg},
        );
        _selection = const ViewerSelection.empty();
      });
      _syncChannelsToConfig();
      _log(
        '✓ Channel mapping applied: ${reloaded.labels.length}/${full.labels.length} channels kept (${reloaded.labels.join(', ')}).',
      );
      unawaited(_restoreInteractivePreview(reloaded));
    } catch (e) {
      if (mounted) _log('Could not apply channel mapping: $e');
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Future<void> _promptUnlocatedChannels(
    EegRecording rec,
    List<String> unlocated,
  ) async {
    if (!mounted || unlocated.isEmpty) return;
    final eegCount = rec.labels.length - unlocated.length;
    if (eegCount < 4) return;
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title:  Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: CcsTheme.resolve(_accentAmber)),
            SizedBox(width: 8),
            Expanded(child: Text('Non-EEG / Unlocated Channels Detected')),
          ],
        ),
        content: Text(
          '${unlocated.length} channel(s) have no standard 10-05 scalp location:\n\n'
          '${unlocated.join(', ')}\n\n'
          'Keeping non-EEG channels during ICA or GEDAI can prevent spatial leadfield cleaning. Exclude them from EEG preprocessing?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'keep'),
            child: const Text('Keep All'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.pop(ctx, 'map'),
            child: const Text('Open Channel Mapping…'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'exclude'),
            child: Text('Exclude ${unlocated.join(', ')}'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (action == 'exclude') {
      final unlocSet = unlocated.toSet();
      final net = detectMontageNet(rec.labels);
      final mapping = BatchChannels({
        for (final l in rec.labels)
          l: unlocSet.contains(l) ? '' : suggestedEegName(l, net: net),
      });
      setState(() => _batchChannels = mapping);
      await _applyChannelMappingToActiveRecording(mapping);
    } else if (action == 'map') {
      await _editBatchChannels();
    }
  }

  /// Loads a preprocessed file as the Stage 2 input, bypassing Stage 1.
  Future<void> _loadForSourceLocalisation() async {
    final pick = await pickFilteredFiles(
      context,
      allowMultiple: false,
      type: FileType.custom,
      allowedExtensions: _processedExtensions,
      recordingsOnly: true,
    );
    if (pick == null || pick.files.isEmpty) return;
    final path = pick.files.first.path;
    if (path == null) return;
    try {
      _log('Loading ${_shortName(path)} into Stage 2…');
      final rec = await _loadRecordingWithFeedback(path);
      _resetInteractivePreview();
      setState(() {
        _raw = rec;
        _preprocessed = rec;
        _source = null;
        _sourceInput = null;
        _directInput = null;
        _featuresCsv = null;
        _channels = _channels.rebaseOnto(rec.labels);
        _selection = const ViewerSelection.empty();
      });
      _log('✓ Stage 2 input: ${_shortName(path)}');
    } catch (e) {
      _log('✗ ERROR loading for Stage 2: $e');
    }
  }

  /// Loads a file straight into Stage 3 (feature extraction).
  ///
  /// Only one file — extracting features from many files is Batch mode's job,
  /// and mixing the two here is exactly what made the old flow confusing.
  Future<void> _loadForExtraction() async {
    final pick = await pickFilteredFiles(
      context,
      allowMultiple: false,
      type: FileType.custom,
      allowedExtensions: _anyInputExtensions,
      recordingsOnly: true,
    );
    if (pick == null || pick.files.isEmpty) return;
    final path = pick.files.first.path;
    if (path == null) return;
    try {
      _log('Loading ${_shortName(path)} into Stage 3…');
      final rec = await _loadRecordingWithFeedback(path);
      setState(() {
        _directInput = rec;
        _featuresCsv = null;
        _plotsDir = null;
        _channels = ChannelTypeMap.autoDetect(rec.labels)
            .applyOverrides(_cfg.channelKindOverrides);
        _selection = const ViewerSelection.empty();
      });
      _logChannelDetection();
      _log('✓ Stage 3 input: ${_shortName(path)}');
    } catch (e) {
      _log('✗ ERROR loading for Stage 3: $e');
    }
  }

  void _logChannelDetection() {
    final nonEeg = _channels.nonEegChannels;
    if (nonEeg.isEmpty) {
      _log('  All ${_channels.labels.length} channels detected as EEG.');
    } else {
      _log(
        '  ${_channels.eegCount} EEG, ${nonEeg.length} non-EEG '
        '(${nonEeg.take(8).join(', ')}${nonEeg.length > 8 ? '…' : ''})',
      );
    }
  }

  Future<EegRecording> _loadRecordingWithFeedback(String path) async {
    final wasRunning = _running;
    setState(() {
      _running = true;
      _loadingRecording = true;
      _stopRequested = false;
      _progress = 0;
      _loadingMessage = 'Opening ${_shortName(path)}…';
    });
    // Paint the busy controls before starting parsing/stream inspection.
    await Future<void>.delayed(Duration.zero);
    try {
      int? streamId;
      if (path.toLowerCase().endsWith('.xdf')) {
        final streams = await inspectXdfInWorker(path);
        if (_stopRequested || !mounted)
          throw StateError('File loading cancelled');
        if (streams.length > 1) {
          streamId = await showDialog<int>(
            context: context,
            builder: (ctx) => SimpleDialog(
              title: const Text('Choose the XDF signal stream'),
              children: [
                for (final stream in streams)
                  SimpleDialogOption(
                    onPressed: () => Navigator.pop(ctx, stream.id),
                    child: Text('$stream'),
                  ),
              ],
            ),
          );
          if (streamId == null)
            throw StateError('XDF stream selection cancelled');
        } else if (streams.length == 1) {
          streamId = streams.single.id;
        }
      }
      return await _loader.load(
        path,
        xdfStreamId: streamId,
        onProgress: (p, message) {
          if (mounted && _batchProgressActive) {
            // Loading is the first tenth of a file's work. Never report the
            // file complete merely because its input has finished loading.
            _updateBatchFile(path, 'Loading: $message', progress: (p ?? 0) * 0.1);
          }
          if (mounted)
            setState(() {
              _progress = p ?? 0;
              _loadingMessage = message;
            });
        },
      );
    } finally {
      if (mounted)
        setState(() {
          _running = wasRunning;
          _loadingRecording = false;
        });
    }
  }

  void _cancel() {
    setState(() => _stopRequested = true);
    if (_batchProgressActive) _batchCancelRequested = true;
    _loader.cancelPendingLoads();
    _service.cancel();
    _log('Stopping operation… wait for it to finish before restarting.');
  }

  Future<bool> _confirmLeaveRecording() async {
    if (!_previewNeedsFinalizing) return true;
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Save preprocessing before closing?'),
        content: const Text(
          'The displayed preprocessing steps have not been finalised to an analysis file. Save them before closing, or discard the preview. Temporary cache files are removed on close unless Keep cache is selected.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'cancel'),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'discard'),
            child: const Text('Discard preview'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'save'),
            child: const Text('Finalise & save…'),
          ),
        ],
      ),
    );
    if (action == 'save') {
      await _saveInteractivePreview();
      return !_previewNeedsFinalizing;
    }
    return action == 'discard';
  }

  Future<void> _clearPipeline({bool confirmed = false}) async {
    if (_running) return;
    if (!confirmed && !await _confirmLeaveRecording()) return;
    if (!mounted) return;
    _resetInteractivePreview();
    _mediaController?.dispose();
    _mediaController = null;
    setState(() {
      _raw = null;
      _openedRecordings.clear();
      _preprocessed = null;
      _source = null;
      _sourceInput = null;
      _directInput = null;
      _featuresCsv = null;
      _plotsDir = null;
      _groupInputCsv = null;
      _batchResultCsvs.clear();
      _showMediaPanel = false;
      _mediaCursorSec = null;
      _workspaceMaximized = false;
      _waveformMaximized = false;
      _selectedModule = _Module.loadRaw;
      _channels = ChannelTypeMap.empty();
      _selection = const ViewerSelection.empty();
    });
    await _pendingPreviewDisposal;
    try {
      final mappedDir = Directory(
        '${Directory.systemTemp.path}${Platform.pathSeparator}ccs_mapped',
      );
      if (mappedDir.existsSync()) {
        final summary = await AppCacheCleaner.scan(
          activePaths: _activeCacheProtectedPaths(),
        );
        final mappedOnly = CacheScanSummary(
          entries: [
            for (final e in summary.entries)
              if (e.category == 'Mapped Recordings Cache' ||
                  e.path.contains('${Platform.pathSeparator}ccs_mapped${Platform.pathSeparator}'))
                e,
          ],
        );
        if (mappedOnly.count > 0) {
          await AppCacheCleaner.clear(
            mappedOnly,
            activePaths: _activeCacheProtectedPaths(),
          );
        }
      }
    } catch (_) {}
    _log('Started a fresh interactive workspace. Saved files remain on disk.');
  }

  // ══════════════════════════════════════════════════════════════════════
  //  SINGLE-RECORDING MODE — stage runners
  // ══════════════════════════════════════════════════════════════════════

  PhysioEventOptions _physioOptionsFromCfg() => PhysioEventOptions(
    detectBlinks: _cfg.physioDetectBlinks,
    detectEyeMovements: _cfg.physioDetectEyeMovements,
    detectEmgSurges: _cfg.physioDetectEmgSurges,
    detectEcg: _cfg.physioDetectEcg,
    detectArtifactBursts: _cfg.physioDetectArtifactBursts,
    blinkChannel: _cfg.physioBlinkChannel,
    eogChannel: _cfg.physioEogChannel,
    emgChannel: _cfg.physioEmgChannel,
    ecgChannel: _cfg.physioEcgChannel,
    eyeMovementZ: _cfg.physioEyeMovementZ,
    emgZ: _cfg.physioEmgZ,
    emgMinDurationSec: _cfg.physioEmgMinDurationSec,
    artifactZ: _cfg.physioArtifactZ,
  );

  void _applyPhysioOptionsToCfg(PhysioEventOptions o) {
    _cfg
      ..physioDetectBlinks = o.detectBlinks
      ..physioDetectEyeMovements = o.detectEyeMovements
      ..physioDetectEmgSurges = o.detectEmgSurges
      ..physioDetectEcg = o.detectEcg
      ..physioDetectArtifactBursts = o.detectArtifactBursts
      ..physioBlinkChannel = o.blinkChannel
      ..physioEogChannel = o.eogChannel
      ..physioEmgChannel = o.emgChannel
      ..physioEcgChannel = o.ecgChannel
      ..physioEyeMovementZ = o.eyeMovementZ
      ..physioEmgZ = o.emgZ
      ..physioEmgMinDurationSec = o.emgMinDurationSec
      ..physioArtifactZ = o.artifactZ;
  }

  void _applyPhysioMarkersToActiveRecording(
    EegRecording target,
    PhysioExtractionResult res,
    PhysioEventOptions usedOpts,
  ) {
    final merged = mergePhysioMarkers(
      target.markers,
      res.markers,
      replacedTypes: usedOpts.selectedEventTypes,
    );
    final updatedProv = Map<String, dynamic>.from(target.provenance)
      ..['physio_events_summary'] = res.summary.toJson();

    EegRecording? updateRec(EegRecording? r) {
      if (r == null || r.path != target.path) return r;
      return r.copyWith(markers: merged, provenance: updatedProv);
    }

    setState(() {
      _applyPhysioOptionsToCfg(usedOpts);
      _raw = updateRec(_raw);
      _interactivePreview = updateRec(_interactivePreview);
      _finalizedPreview = updateRec(_finalizedPreview);
      _preprocessed = updateRec(_preprocessed);
      _directInput = updateRec(_directInput);
      _source = updateRec(_source);
      for (var i = 0; i < _openedRecordings.length; i++) {
        if (_openedRecordings[i].path == target.path) {
          _openedRecordings[i] = _openedRecordings[i].copyWith(
            markers: merged,
            provenance: updatedProv,
          );
        }
      }
    });
    _log(
      '✓ Added ${res.markers.length} physiological events to ${_shortName(target.path)} '
      '(blinks=${res.summary.blinkCount}, eye=${res.summary.eyeMovementCount}, '
      'EMG=${res.summary.emgSurgeCount}, ECG=${res.summary.ecgRPeakCount})',
    );
  }

  Future<void> _openPhysioEventsDialog([EegRecording? preferred]) async {
    final target = preferred ?? _activeRecording;
    if (target == null || _running) return;
    await showPhysioEventsDialog(
      context: context,
      recording: target,
      initialOptions: _physioOptionsFromCfg(),
      onExtract: (opts) =>
          _service.extractPhysioEvents(recording: target, options: opts),
      onApplyToRecording: (res, opts) =>
          _applyPhysioMarkersToActiveRecording(target, res, opts),
      onRequestEpochEvents: () {
        if (!mounted) return;
        if (_pipeline.contains(_Module.epochs)) {
          setState(() => _selectedModule = _Module.epochs);
        } else {
          _epochActiveRecording();
        }
      },
    );
  }

  Future<void> _openMarkerImportDialog([EegRecording? preferred]) async {
    final target = preferred ?? _activeRecording;
    if (target == null || _running) return;
    await showMarkerImportDialog(
      context: context,
      recording: target,
      onApplyToRecording: (combinedMarkers, provMeta) {
        final updatedProv = Map<String, dynamic>.from(target.provenance)
          ..['marker_import'] = provMeta;
        EegRecording? updateRec(EegRecording? r) {
          if (r == null || r.path != target.path) return r;
          return r.copyWith(markers: combinedMarkers, provenance: updatedProv);
        }

        setState(() {
          _raw = updateRec(_raw);
          _interactivePreview = updateRec(_interactivePreview);
          _finalizedPreview = updateRec(_finalizedPreview);
          _preprocessed = updateRec(_preprocessed);
          _directInput = updateRec(_directInput);
          _source = updateRec(_source);
          for (var i = 0; i < _openedRecordings.length; i++) {
            if (_openedRecordings[i].path == target.path) {
              _openedRecordings[i] = _openedRecordings[i].copyWith(
                markers: combinedMarkers,
                provenance: updatedProv,
              );
            }
          }
        });
        _log(
          '✓ Updated markers on ${_shortName(target.path)} '
          '(${combinedMarkers.length} total markers; mode=${provMeta['marker_import_mode']})',
        );
      },
    );
  }

  Future<void> _runPreprocessing() async {
    if (_running || _raw == null) return;
    if (_cfg.extractPhysioEvents && _raw != null) {
      final opts = _physioOptionsFromCfg();
      if (opts.anyEnabled) {
        try {
          _log('Extracting physiological events from raw recording before cleaning…');
          final physio = await _service.extractPhysioEvents(
            recording: _raw!,
            options: opts,
          );
          if (!mounted) return;
          _applyPhysioMarkersToActiveRecording(_raw!, physio, opts);
          if (_previewSession != null) {
            _resetInteractivePreview();
            await _restoreInteractivePreview(_raw!, resume: false);
          }
        } catch (e) {
          _log('⚠ Pre-cleaning physiological event extraction skipped: $e');
        }
      }
    }
    // Interactive finalisation uses exactly the visible checked steps. The
    // configured batch defaults must never be substituted for an empty set.
    final applied = await _applySelectedPreviewSteps();
    if (!applied || !mounted || _running || _appliedPreviewSteps.isEmpty)
      return;
    await _saveInteractivePreview();
  }

  Future<void> _runSourceLocalisation({bool preview = false}) async {
    if (!await _ensureFinalizedInput() || !mounted) return;
    final input = _preprocessed ?? _raw;
    if (input == null) {
      _log('Run Stage 1 or load a preprocessed file first.');
      return;
    }
    String? path;
    if (preview) {
      _previewSession ??= PreprocessingPreview(input);
      await _previewSession!.initialize();
      final key = sha256
          .convert(
            utf8.encode(
              jsonEncode({
                'schema': 'source-preview-v1',
                'input': input.path,
                'labels': input.labels,
                'rate': input.sampleRate,
                'samples': input.sampleCount,
                'options': _cfg
                    .toPreprocessingOptions(
                      nonEegChannels: _channels.nonEegChannels,
                      sourceLocalizationOnly: true,
                    )
                    .toJson(),
                'selection': {
                  'channels': _selection.selectedChannels,
                  'accepted': _selection.acceptedIntervals,
                  'rejected': _selection.rejectedIntervals,
                },
                if (_cfg.sourceModelPath.isNotEmpty)
                  'model_content':
                      (await sha256
                              .bind(File(_cfg.sourceModelPath).openRead())
                              .first)
                          .toString(),
              }),
            ),
          )
          .toString();
      path = '${_previewSession!.cachePath}/src-${key.substring(0, 16)}.ccseeg';
    } else {
      path = await saveRecordingDialog(
        context,
        dialogTitle: 'Save source localized EEG file',
        fileName: '${_stem(input.path)}_source.${RecordingStorage.extension}',
        allowedExtensions: [RecordingStorage.extension],
        type: FileType.custom,
      );
    }
    if (path == null) return;
    setState(() {
      _running = true;
      _stopRequested = false;
      _progress = 0;
      _logVisible = true;
    });
    try {
      final sourced = preview && await File(path).exists()
          ? await _loader.load(path)
          : await _service.preprocess(
              recording: input,
              outputPath: preview ? path : RecordingStorage.withExtension(path),
              selection: _selection,
              options: _cfg.toPreprocessingOptions(
                nonEegChannels: _channels.nonEegChannels,
                sourceLocalizationOnly: true,
              ),
              onProgress: (p, m) {
                _log(m);
                setState(() => _progress = p);
              },
            );
      setState(() {
        _source = sourced;
        _sourceInput = input;
        _directInput = null;

        _selection = const ViewerSelection.empty();
      });
      _log('✓ Source localisation complete: ${sourced.path}');
    } catch (e) {
      _log('✗ ERROR: $e');
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Future<void> _saveSourceProjection() async {
    if (_source == null || _running) return;
    final recording = _source!;
    final path = await saveRecordingDialog(
      context,
      dialogTitle: 'Save source EEG',
      fileName:
          '${_stem((_sourceInput ?? recording).path)}_source.${RecordingStorage.extension}',
      allowedExtensions: [RecordingStorage.extension],
      type: FileType.custom,
    );
    if (path == null || !mounted) return;
    setState(() => _running = true);
    try {
      await RecordingStorage.save(
        recording,
        RecordingStorage.withExtension(path),
      );
      _log('Saved source recording: $path');
    } catch (e) {
      _log('Could not save source recording: $e');
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Future<bool> _confirmFeatureWindows(EegRecording rec) async {
    final warnings = featureWindowWarnings(_cfg, rec);
    if (warnings.isEmpty || !mounted) return true;
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Review feature window settings'),
            content: SizedBox(width: 520, child: Text(warnings.join('\n\n'))),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Change settings'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Continue with missing / limited values'),
              ),
            ],
          ),
        ) ??
        false;
  }

  /// Stage 3 — feature extraction for the single active recording.
  ///
  /// This now has its own Run button in the Stage 3 card, matching Stages 1
  /// and 2, instead of being reachable only from a global button at the bottom
  /// of the sidebar.
  List<double> _selectedFeatureWindows() {
    final text = _featureWindows.text.trim();
    if (text.isEmpty) return const [];
    final windows = <double>{};
    for (final token in text.split(',')) {
      final value = double.tryParse(token.trim());
      if (value == null || !value.isFinite ||
          value <= _cfg.epochOverlapSeconds || value <= 0) {
        throw const FormatException(
          'Enter comma-separated window lengths in seconds, each greater than the overlap.',
        );
      }
      windows.add(value);
    }
    return windows.toList();
  }

  Future<void> _runFeatureExtraction() async {
    if (!await _ensureFinalizedInput() || !mounted) return;
    final input = _activeRecording;
    if (input == null) {
      _log('Load a file before running extraction.');
      return;
    }
    if (!_cfg.anyFeature) {
      _log('Select at least one feature family.');
      return;
    }
    List<double> windows;
    try {
      windows = _selectedFeatureWindows();
    } on FormatException catch (error) {
      _log(error.message);
      return;
    }
    if (!await _confirmFeatureWindows(input)) return;
    final path = await FilePicker.saveFile(
      dialogTitle: 'Save extracted EEG features',
      fileName: '${_stem(input.path)}.features.csv',
      allowedExtensions: ['csv'],
      type: FileType.custom,
    );
    if (path == null) return;

    setState(() {
      _running = true;
      _stopRequested = false;
      _progress = 0;
      _logVisible = true;
    });
    try {
      final isSource =
          identical(input, _source) || input.isSourceSpace;
      final options = _cfg.toExtractionOptions(
        nonEegChannels: isSource ? const [] : _channels.nonEegChannels,
        // Filename exclusions filter a batch queue; they make no sense when
        // the user has explicitly chosen this one file.
        applyExclusions: false,
        isSourceSpace: isSource,
      );
      await _service.run(
        recordings: [input],
        outputPath: path,
        options: options,
        epochSeconds: _cfg.epochSeconds,
        windowLengths: windows,
        epochOverlapSeconds: _cfg.epochOverlapSeconds,
        subepochExisting: _cfg.subepochExisting,
        selection: _selection,
        onProgress: (p, m) {
          _log(m);
          setState(() => _progress = p);
        },
      );
      setState(() => _featuresCsv = path);
      _log('✓ Extraction complete: $path');
      try {
        await MethodologyReport.writeParameterLogs(
          outputDir: File(path).parent,
          config: _cfg,
          inputFiles: [input.path],
          title: 'Single Recording Feature Extraction',
        );
        _log('✓ Parameter logs written (preprocessing_parameters.json, feature_parameters.json, analysis_parameters_log.md)');
      } catch (e) {
        _log('⚠ Parameter log skipped: $e');
      }

      if (windows.isEmpty && _cfg.generatePdfReport) {
        await _writeReport(
          path,
          input,
          options,
          raw: identical(input, _raw) ? null : _raw,
          excludedChannels: _channels.nonEegChannels,
        );
      }
      if (windows.isEmpty && _cfg.generatePlots) {
        await _runPlotting(csvPaths: [path], announce: false);
      }
      if (windows.isNotEmpty) _log('Filter the combined table by Analysis_Window_s before plotting or summarising a window length.');
    } catch (e) {
      _log('✗ ERROR: $e');
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  /// Stage 4 — plots for the active recording's feature CSV.
  Future<void> _runPlotsForActive() async {
    final csv = _featuresCsv;
    if (csv == null) {
      _log(
        'Run feature extraction first, or use Generate Plots… to pick a CSV.',
      );
      return;
    }
    setState(() {
      _running = true;
      _stopRequested = false;
      _progress = 0;
      _logVisible = true;
    });
    try {
      await _runPlotting(csvPaths: [csv], announce: true);
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Future<void> _runPlotting({
    required List<String> csvPaths,
    required bool announce,
    String? outputDir,
    void Function(double p, String msg)? onProgressUpdate,
  }) async {
    if (announce)
      _log('Generating TopoStats plots (PlotFeaturesTopoStats parity)…');
    try {
      final dir = outputDir ?? Directory(csvPaths.first).parent.path;
      final window = double.tryParse(_topoWindows.text.trim()) ?? 2.0;
      // Sessions are grouped per recording ID (the script's rec_ID); each
      // recording gets one figure per feature.
      final results = await generateTopoStatsFigures(
        csvPaths: csvPaths,
        outputDir: dir,
        base: TopoStatsSettings(
          epochSize: _cfg.epochSeconds,
          windowSize: _cfg.smoothingWindow,
          segmentDurationMin: window > 0 ? window : 2.0,
          baselineDurationMin: window > 0 ? window : 2.0,
        ),
        writePdf: _cfg.topoStatsPdf,
        writePng: _cfg.topoStatsPng || !_cfg.topoStatsPdf,
        onProgress: (p, msg) {
          if (msg.isNotEmpty) _log('  [Plots] $msg');
          if (onProgressUpdate != null) {
            onProgressUpdate(p, msg);
          } else if (mounted) {
            setState(() => _progress = p);
          }
        },
      );
      final recs = results.map((r) => r.recId).toSet();
      setState(
        () => _plotsDir = '$dir${Platform.pathSeparator}Figures_TopoStats',
      );
      _log(
        '✓ ${results.length} TopoStats figures across ${recs.length} '
        '${recs.length == 1 ? 'recording' : 'recordings'} → $_plotsDir',
      );
    } catch (e) {
      _log('⚠ Plotting failed: $e');
    }
  }

  Future<void> _writeReport(
    String csvPath,
    EegRecording rec,
    ExtractionOptions options, {
    EegRecording? raw,
    String? outputPath,
    List<String> excludedChannels = const [],
  }) async {
    try {
      var reportPrep = _cfg.toPreprocessingOptions(
        nonEegChannels: excludedChannels,
      );
      final provenance = File(
        File('${rec.path}.ccshistory').existsSync()
            ? '${rec.path}.ccshistory'
            : '${rec.path}.preprocessing.json',
      );
      if (provenance.existsSync()) {
        final saved =
            jsonDecode(await provenance.readAsString()) as Map<String, dynamic>;
        if (saved['preprocessing'] is Map<String, dynamic>) {
          reportPrep = PreprocessingOptions.fromJson(
            saved['preprocessing'] as Map<String, dynamic>,
          );
        }
      }
      if (raw == null) {
        final metadata = File(
          File('${rec.path}.ccshistory').existsSync()
              ? '${rec.path}.ccshistory'
              : '${rec.path}.preprocessing.json',
        );
        String? source;
        if (metadata.existsSync()) {
          final saved =
              jsonDecode(await metadata.readAsString()) as Map<String, dynamic>;
          if (saved['timeline_preserved'] == true)
            source = saved['source_path'] as String?;
        } else {
          for (final path in _batchPrepFiles) {
            if ('${_stem(path)}${_cfg.cleanSuffix}' == _stem(rec.path)) {
              source = path;
              break;
            }
          }
        }
        if (source != null && File(source).existsSync())
          raw = await _loader.load(source);
      }
      final reportPath =
          outputPath ??
          csvPath.replaceAll(
            RegExp(r'(\.features)?\.csv$', caseSensitive: false),
            '.analysis_report.pdf',
          );
      await writeFeatureReport(
        outputPath: reportPath,
        csvPath: csvPath,
        recording: rec,
        raw: raw,
        prep: reportPrep,
        options: options,
        epochSeconds: _cfg.epochSeconds,
        detailed: _cfg.detailedReport,
        excludedChannels: excludedChannels,
      );
      _log('✓ PDF report: $reportPath');
    } catch (e) {
      _log('⚠ PDF report skipped: $e');
    }
  }

  Future<void> _compileCsv() async {
    final pick = await pickFilteredFiles(
      context,
      allowMultiple: true,
      type: FileType.custom,
      allowedExtensions: ['csv'],
    );
    if (pick == null) return;
    final out = await FilePicker.saveFile(
      dialogTitle: 'Save compiled CSV',
      fileName: 'CCS_EEG_compiled_features.csv',
      allowedExtensions: ['csv'],
      type: FileType.custom,
    );
    if (out == null) return;
    final inputs = pick.files.map((f) => f.path).whereType<String>().toList();
    await _service.compileCsvFiles(inputs, out);
    _log('✓ Compiled CSV: $out');
  }

  /// Connectivity matrices, scalp / circular / source-level graphs and graph measures.
  void _openConnectivityView() {
    final batch = _resolveBatchPlotInputs();
    final candidates = <String>[
      if (batch.isNotEmpty)
        ...batch
      else if (_featuresCsv != null && File(_featuresCsv!).existsSync())
        _featuresCsv!,
    ];
    Navigator.of(context).push(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (ctx) => Scaffold(
          backgroundColor: CcsTheme.resolve(_bgColor, background: true),
          appBar: AppBar(
            backgroundColor: CcsTheme.resolve(_panelColor, background: true),
            foregroundColor: CcsTheme.resolve(_textColor),
            title: const Text('Connectivity', style: TextStyle(fontSize: 16)),
          ),
          body: ConnectivityView(csvPaths: candidates),
        ),
      ),
    );
  }

  void _openMlShapWorkbench() {
    final batch = _resolveBatchPlotInputs();
    final candidates = <String>[
      if (batch.isNotEmpty)
        ...batch
      else if (_featuresCsv != null && File(_featuresCsv!).existsSync())
        _featuresCsv!,
    ];
    showMlShapWorkbench(
      context,
      initialCsvPaths: candidates,
      initialMarkers: _activeRecording?.markers ?? const [],
    );
  }

  void _openPlotDialog() {
    final batch = _resolveBatchPlotInputs();
    final candidates = <String>[
      if (batch.isNotEmpty)
        ...batch
      else if (_featuresCsv != null && File(_featuresCsv!).existsSync())
        _featuresCsv!,
    ];
    Navigator.of(context).push(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (ctx) => Scaffold(
          backgroundColor: CcsTheme.resolve(_bgColor, background: true),
          appBar: AppBar(
            backgroundColor: CcsTheme.resolve(_panelColor, background: true),
            foregroundColor: CcsTheme.resolve(_textColor),
            title: const Text('Plots & Report', style: TextStyle(fontSize: 16)),
          ),
          body: TopoStatsView(
            showSidePanel: !_panelsHidden,
            featureFilePaths: candidates,
            mediaController: _mediaController,
            runLabel: 'Run Plot Generation',
            title: 'Plots & Report',
          ),
        ),
      ),
    );
  }

  // ══════════════════════════════════════════════════════════════════════
  //  Build
  // ══════════════════════════════════════════════════════════════════════

  MediaSyncController? _mediaController;
  bool _showMediaPanel = false;
  String? _clearedPlotSeeds;
  double? _mediaCursorSec;
  Rect _mediaPanelRect = const Rect.fromLTWH(24, 24, 560, 520);

  Future<void> _attachFeatureMedia(String path, double duration) async {
    if (_mediaController == null) {
      final start = (await MediaSyncService.resolveStartForPath(path)).$1;
      _mediaController?.dispose();
      _mediaController = MediaSyncController(eegPath: path, eegDurationSec: duration, eegStartTime: start,
        onTimeChanged: (sec) { if (mounted) setState(() => _mediaCursorSec = sec); });
    }
    if (!mounted) return;
    await _mediaController!.registerSessionPath(path);
    setState(() => _showMediaPanel = true);
    await _pickAndAddMediaFiles();
  }

  Future<void> _toggleMediaPanel() async {
    final rec = _activeRecording ?? _raw;
    if (rec == null && _mediaController != null) {
      setState(() => _showMediaPanel = !_showMediaPanel);
      return;
    }
    if (rec == null) {
      _log('Open a recording, or use Add video / audio in Plots & Report.');
      return;
    }
    if (_mediaController == null || _mediaController!.eegPath != rec.path) {
      _mediaController?.dispose();
      final startTime = await MediaSyncService.resolveEegStartTime(rec);
      _mediaController = MediaSyncController(
        eegPath: rec.path,
        eegDurationSec: rec.durationSeconds,
        eegStartTime: startTime,
        onTimeChanged: (sec) {
          if (mounted) setState(() => _mediaCursorSec = sec);
        },
      );
    }
    if (mounted) {
      setState(() => _showMediaPanel = !_showMediaPanel);
    }
  }

  Future<void> _pickAndAddMediaFiles() async {
    final res = await FilePicker.pickFiles(
      allowMultiple: true,
      type: FileType.custom,
      allowedExtensions: [
        ...MediaSyncService.videoExtensions,
        ...MediaSyncService.audioExtensions,
      ],
    );
    if (res == null || res.files.isEmpty) return;
    final paths = res.files.map((f) => f.path).whereType<String>().toList();
    if (paths.isEmpty || _mediaController == null) return;
    await _mediaController!.addMediaFiles(paths);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: Column(
        children: [
          if (!_chromeCollapsed) _buildTopBar()
          else Align(alignment: Alignment.centerRight, child: TextButton.icon(
            key: const ValueKey('restore-app-panels'),
            onPressed: () => setState(() => _chromeCollapsed = false),
            icon: const Icon(Icons.fullscreen_exit, size: 16),
            label: const Text('Show app panels'),
          )),
          if (_running) _progressBar(),
          if (!_panelsHidden &&
              !_batchMaximized &&
              !_workspaceMaximized &&
              !_waveformMaximized)
            _buildPipelineSidebar(),
          Expanded(
            key: const ValueKey('active-analysis-workspace'),
            child: LayoutBuilder(
              builder: (context, area) {
                return Stack(
                  children: [
                    Positioned.fill(
                      child: _batchMaximized
                          ? _buildBatchBar(fillAvailable: true)
                          : _buildModuleContent(),
                    ),
                    if (_showMediaPanel && _mediaController != null)
                      Positioned(
                        left: _mediaPanelRect.left.clamp(
                          0.0,
                          (area.maxWidth - _mediaPanelRect.width.clamp(280.0, area.maxWidth)).clamp(0.0, area.maxWidth),
                        ),
                        top: _mediaPanelRect.top.clamp(
                          0.0,
                          (area.maxHeight -
                                  _mediaPanelRect.height.clamp(
                                    220.0,
                                    area.maxHeight,
                                  ))
                              .clamp(0.0, area.maxHeight),
                        ),
                        width: _mediaPanelRect.width.clamp(
                          280.0,
                          area.maxWidth,
                        ),
                        height: _mediaPanelRect.height.clamp(
                          220.0,
                          area.maxHeight,
                        ),
                        child: SyncedMediaPanel(
                          controller: _mediaController!,
                          onAddFiles: _pickAndAddMediaFiles,
                          onPickAlignVideo: () async {
                            final res = await FilePicker.pickFiles(
                              allowMultiple: false,
                              type: FileType.custom,
                              allowedExtensions: MediaSyncService.videoExtensions.toList(),
                            );
                            if (res == null || res.files.isEmpty) return null;
                            return res.files.first.path;
                          },
                          onClose: () => setState(() => _showMediaPanel = false),
                          onMove: (d) => setState(
                            () => _mediaPanelRect = _mediaPanelRect.shift(d),
                          ),
                          onResize: (d) => setState(
                            () => _mediaPanelRect = Rect.fromLTWH(
                              _mediaPanelRect.left,
                              _mediaPanelRect.top,
                              (_mediaPanelRect.width + d.dx).clamp(280.0, area.maxWidth),
                              (_mediaPanelRect.height + d.dy).clamp(220.0, area.maxHeight),
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
          if (!_panelsHidden && !_batchMaximized && !_workspaceMaximized && !_waveformMaximized)
            _buildLogPanel(),
        ],
      ),
    );
  }

  List<String> get _featureFilesForTopoStats {
    if (_batchResultCsvs.isNotEmpty)
      return preferSessionFeatureCsvs(_batchResultCsvs);
    if (_batchFeatOutputs.isNotEmpty)
      return preferSessionFeatureCsvs(_batchFeatOutputs);
    if (_featuresCsv != null && File(_featuresCsv!).existsSync())
      return [_featuresCsv!];
    if (_activeRecording != null) {
      try {
        final parentDir = File(_activeRecording!.path).parent;
        if (parentDir.existsSync()) {
          final list = parentDir
              .listSync()
              .whereType<File>()
              .map((f) => f.path)
              .where((p) => p.endsWith('.features.csv'))
              .toList();
          list.sort();
          if (list.isNotEmpty) return list;
        }
      } catch (_) {}
    }
    return [];
  }

  // ── Top bar ─────────────────────────────────────────────────────────────

  Widget _buildTopBar() {
    return Container(
      height: 50,
      decoration:  BoxDecoration(
        color: CcsTheme.resolve(_panelColor, background: true),
        border: Border(bottom: BorderSide(color: CcsTheme.resolve(_borderColor, border: true))),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: constraints.maxWidth),
            child: IntrinsicWidth(
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: CcsTheme.resolve(_accentBlue.withValues(alpha: 0.15), background: true),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: _accentBlue.withValues(alpha: 0.4),
                      ),
                    ),
                    child:  Text(
                      'CCS EEG',
                      style: TextStyle(
                        color: CcsTheme.resolve(_accentBlue),
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                        letterSpacing: 1.2,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                   Text(
                    'Studio',
                    style: TextStyle(
                      color: CcsTheme.resolve(_textColor),
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (_appVersion.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: Text(
                        _appVersion,
                        style:  TextStyle(color: CcsTheme.resolve(_textMuted), fontSize: 11),
                      ),
                    ),
                  const SizedBox(width: 8),
                  PopupMenuButton<String>(
                    key: const ValueKey('app-file-menu'),
                    tooltip: 'File & UI settings',
                    onSelected: (v) {
                      final actions = <String, VoidCallback>{
                        'settings': () => showUiSettings(context),
                        'new': _openAppInstance,
                        'media': _toggleMediaPanel,
                        'cache': () => unawaited(_openCacheCleaner()),
                        'updates': _checkForUpdates,
                        'reset': _clearPipeline,
                      };
                      actions[v]?.call();
                    },
                    itemBuilder: (_) => [
                      const PopupMenuItem(value: 'settings', child: Text('UI settings…')),
                      const PopupMenuItem(value: 'new', child: Text('New instance')),
                      const PopupMenuItem(value: 'media', child: Text('Video / Audio')),
                      const PopupMenuItem(value: 'cache', child: Text('Check & Clear Temporary Caches…')),
                      const PopupMenuItem(value: 'updates', child: Text('Updates')),
                      PopupMenuItem(value: 'reset', enabled: !_running && !_batchMaximized, child: const Text('Start fresh')),
                    ],
                    child: const Padding(padding: EdgeInsets.all(8), child: Text('File')),
                  ),
                  IconButton(
                    key: const ValueKey('focus-app-view'),
                    tooltip: 'Focus view: hide app panels',
                    icon: const Icon(Icons.fullscreen, size: 18),
                    onPressed: () => setState(() => _chromeCollapsed = true),
                  ),
                  IconButton(
                    key: const ValueKey('toggle-ui-theme'),
                    tooltip: UiSettings.instance.isDark ? 'Switch to light theme' : 'Switch to dark theme',
                    icon: Icon(UiSettings.instance.isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined, size: 18),
                    onPressed: () => UiSettings.instance.update(themeMode:
                      UiSettings.instance.isDark ? ThemeMode.light : ThemeMode.dark),
                  ),
                  IconButton(
                    key: const ValueKey('toggle-side-panels'),
                    icon: Icon(
                      _sidebarCollapsed ? Icons.menu : Icons.menu_open,
                      size: 18,
                      color: CcsTheme.resolve(_textMuted),
                    ),
                    tooltip: _sidebarCollapsed
                        ? 'Show side panels'
                        : 'Hide side panels',
                    onPressed: () =>
                        setState(() => _sidebarCollapsed = !_sidebarCollapsed),
                  ),
                  const SizedBox(width: 8),
                  if (constraints.maxWidth > 1700) Tooltip(
                    message:
                        'Open an independent app window for another recording or analysis. '
                        'Use a separate output folder for simultaneous analyses.',
                    child: TextButton.icon(
                      icon: const Icon(Icons.open_in_new, size: 18),
                      label: const Text('New instance'),
                      onPressed: _openAppInstance,
                    ),
                  ),
                  // Pipeline preset dropdown
                  Container(
                    height: 34,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: CcsTheme.resolve(_cardColor, background: true),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: _borderColor),
                    ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        value: _presetKey,
                        dropdownColor: CcsTheme.resolve(_cardColor, background: true),
                        style:  TextStyle(
                          color: CcsTheme.resolve(_textColor),
                          fontSize: 12.5,
                        ),
                        icon:  Icon(
                          Icons.expand_more,
                          size: 16,
                          color: CcsTheme.resolve(_textMuted),
                        ),
                        items: _presets.entries
                            .map(
                              (e) => DropdownMenuItem(
                                value: e.key,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      e.value.icon,
                                      size: 13,
                                      color: CcsTheme.resolve(_accentBlue),
                                    ),
                                    const SizedBox(width: 6),
                                    Text(e.value.label),
                                  ],
                                ),
                              ),
                            )
                            .toList(),
                        onChanged: (v) {
                          if (v == null) return;
                          setState(() {
                            _presetKey = v;
                            _pipeline = List.of(_presets[v]!.modules);
                            _selectedModule = _Module.loadRaw;
                          });
                        },
                      ),
                    ),
                  ),
                  const Spacer(),
                  if (_activeRecording != null) ...[
                    IconButton(
                      tooltip: 'Processing history',
                      icon: const Icon(Icons.history, size: 18),
                      onPressed: () =>
                          showRecordingDetails(context, _activeRecording!),
                    ),
                    _statusChip(
                      '${_channels.eegCount} EEG'
                      '${_channels.nonEegCount > 0 ? ' · ${_channels.nonEegCount} aux' : ''}',
                      _accentGreen,
                    ),
                    const SizedBox(width: 6),
                  ],
                  TextButton.icon(
                    onPressed: _running || _batchMaximized
                        ? null
                        : _clearPipeline,
                    icon: const Icon(Icons.restart_alt, size: 17),
                    label: const Text('Start fresh'),
                  ),
                  const SizedBox(width: 8),
                  if (constraints.maxWidth > 1700) _topBarButton(
                    icon: Icons.ondemand_video,
                    label: 'Video / Audio',
                    active: _showMediaPanel,
                    onTap: _toggleMediaPanel,
                  ),
                  const SizedBox(width: 6),
                  _topBarButton(
                    icon: _checkingForUpdates
                        ? Icons.hourglass_top
                        : Icons.system_update_alt,
                    label: _checkingForUpdates ? 'Checking…' : 'Updates',
                    active: _checkingForUpdates,
                    onTap: _checkForUpdates,
                  ),
                  const SizedBox(width: 6),
                  // Batch is a separate workspace, not a drawer with multiple partly
                  // open states. Pressing the same clearly-labelled control closes it.
                  _topBarButton(
                    icon: _batchMaximized ? Icons.close : Icons.queue_play_next,
                    label: _batchMaximized ? 'Close Batch' : 'Batch Workspace',
                    active: _batchMaximized,
                    onTap: () => setState(() {
                      if (!_batchMaximized)
                        _batchProfile = _presetKey == 'erp'
                            ? 'ERP'
                            : _presetKey == 'microstates'
                            ? 'Microstates'
                            : 'EEG';
                      _batchMaximized = !_batchMaximized;
                      _workspaceMaximized = false;
                      _waveformMaximized = false;
                    }),
                  ),
                  const SizedBox(width: 6),
                  _topBarButton(
                    icon: Icons.terminal,
                    label: 'Log',
                    active: _logVisible,
                    onTap: () => setState(() => _logVisible = !_logVisible),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _statusChip(String label, Color color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
    decoration: BoxDecoration(
      color: CcsTheme.resolve(color.withValues(alpha: 0.1), background: true),
      borderRadius: BorderRadius.circular(6),
      border: Border.all(color: color.withValues(alpha: 0.4)),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.check_circle, color: CcsTheme.resolve(color), size: 13),
        const SizedBox(width: 5),
        Text(label, style: TextStyle(color: CcsTheme.resolve(color), fontSize: 12)),
      ],
    ),
  );

  Widget _topBarButton({
    required IconData icon,
    required String label,
    bool active = false,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: CcsTheme.resolve(active
              ? _accentBlue.withValues(alpha: 0.15)
              : Colors.transparent, background: true),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: active ? _accentBlue.withValues(alpha: 0.4) : _borderColor,
          ),
        ),
        child: Row(
          children: [
            Icon(icon, size: 14, color: CcsTheme.resolve(active ? _accentBlue : _textMuted)),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                color: CcsTheme.resolve(active ? _accentBlue : _textMuted),
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ══════════════════════════════════════════════════════════════════════
  //  Single-recording sidebar
  // ══════════════════════════════════════════════════════════════════════

  // ── Pipeline sidebar ────────────────────────────────────────────────────

  List<_Module> get _orderedPipeline {
    final modules = List<_Module>.of(_pipeline);
    if (modules.contains(_Module.erpAnalysis)) {
      modules.remove(_Module.epochs);
      if (_cfg.erpEpochFirst && modules.contains(_Module.preprocess)) {
        modules.remove(_Module.erpAnalysis);
        modules.insert(
          modules.indexOf(_Module.preprocess),
          _Module.erpAnalysis,
        );
      }
    }
    if (_cfg.erpEpochFirst &&
        modules.contains(_Module.epochs) &&
        modules.contains(_Module.preprocess)) {
      modules.remove(_Module.epochs);
      modules.insert(modules.indexOf(_Module.preprocess), _Module.epochs);
    }
    return modules;
  }

  Widget _erpOrderChoice() => Padding(
    padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
    child: DropdownButtonFormField<bool>(
      key: ValueKey('erp-order-${_cfg.erpEpochFirst}'),
      initialValue: _cfg.erpEpochFirst,
      isExpanded: true,
      decoration: const InputDecoration(
        labelText: 'ERP preparation order',
        isDense: true,
      ),
      items: const [
        DropdownMenuItem(value: false, child: Text('Clean → Epoch')),
        DropdownMenuItem(value: true, child: Text('Epoch → Clean')),
      ],
      onChanged: _running
          ? null
          : (value) => setState(() => _cfg.erpEpochFirst = value ?? false),
    ),
  );

  _Module get _afterEpochs =>
      _cfg.erpEpochFirst ? _Module.preprocess : _Module.erpAnalysis;

  BatchChannels? _batchChannels;
  Future<EegRecording> _resolveBatchChannels(EegRecording r) async =>
      _batchChannels == null || r.isSourceSpace
      ? r
      : _batchChannels!.apply(await RecordingLoader().loadFull(r));
  Widget _channelHeadmapPreview(
    List<String> labels, {
    double height = 170,
    List<({int index, String raw, String mapped})>? indexedEntries,
    int? highlightedChannelIdx,
    ValueChanged<int>? onSelectChannel,
    ValueChanged<int?>? onHoverChannel,
  }) {
    final plotted = <({int index, String raw, String mapped})>[];
    final locatedNames = <String>[];
    final unlocated = <String>[];
    final entries = indexedEntries ??
        [
          for (var i = 0; i < labels.length; i++)
            (index: i, raw: labels[i], mapped: labels[i]),
        ];
    for (final entry in entries) {
      final name = entry.mapped.trim();
      if (name.isEmpty) continue;
      if (isStandard1020Channel(name, contextLabels: labels)) {
        locatedNames.add(name);
        plotted.add((index: entry.index, raw: entry.raw, mapped: name));
      } else {
        unlocated.add(name);
      }
    }
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: CcsTheme.resolve(_cardColor, background: true),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: _borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.radar, size: 13, color: CcsTheme.resolve(_accentGreen)),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  'Headmap: ${plotted.length} plotted · ${unlocated.length} unlocated',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: CcsTheme.resolve(_textColor),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          SizedBox(
            height: height,
            child: ScientificPlotSurface(
              child: _InteractiveChannelHeadmap(
                plotted: plotted,
                locatedLabels: locatedNames,
                highlightedChannelIdx: highlightedChannelIdx,
                onSelectChannel: onSelectChannel,
                onHoverChannel: onHoverChannel,
              ),
            ),
          ),
          if (unlocated.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              'Cannot plot (${unlocated.length}): ${unlocated.take(10).join(', ')}${unlocated.length > 10 ? '…' : ''}',
              style: TextStyle(fontSize: 10, color: CcsTheme.resolve(_accentAmber)),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _editBatchChannels([String? example]) async {
    final files = {..._batchPrepFiles, ..._batchFeatFiles}.toList();
    if (files.isEmpty) {
      if (_activeRecording != null) {
        files.add(_activeRecording!.path);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Queue at least one recording to configure batch channel mapping.',
            ),
          ),
        );
        return;
      }
    }
    final audit = _batchChannelAudit;
    final defaultExample =
        example ??
        audit?.randomTemplate?.path ??
        files[math.Random().nextInt(files.length)];
    final r = await _loadRecordingWithFeedback(defaultExample);
    final resolvedAudit =
        audit ??
        (files.length > 1 ? await auditBatchChannels(files, preferredTemplatePath: r.path) : null);
    if (resolvedAudit != null && mounted && _batchChannelAudit == null) {
      setState(() => _batchChannelAudit = resolvedAudit);
    }
    final batchCountSummary = resolvedAudit != null && resolvedAudit.channelCountGroups.isNotEmpty
        ? resolvedAudit.channelCountGroups.entries
            .map((e) => '${e.key} ch (${e.value.length})')
            .join(' · ')
        : '${r.labels.length} ch (1)';
    final defaultNet = detectMontageNet(r.labels);
    final controls = {
      for (final label in r.labels)
        label: TextEditingController(
          text:
              _batchChannels?.names[label] ??
              ((_channels.labels.contains(label)
                      ? _channels.isEeg(label)
                      : classifyChannel(label).isEeg)
                  ? suggestedEegName(
                      label,
                      net: defaultNet,
                      existingLabels: r.labels,
                    )
                  : ''),
        ),
    };
    if (!mounted) return;
    var loadedNames = <String, String>{...?_batchChannels?.names};
    String? nextExample;
    final exclude = TextEditingController();
    final prefix = TextEditingController(),
        suffix = TextEditingController(),
        find = TextEditingController(),
        replacement = TextEditingController();
    final listScroll = ScrollController();
    int? selectedChannelIdx;
    int? hoveredChannelIdx;
    final controlEntries = controls.entries.toList();
    final accepted = await showDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final includedCount = controls.values
              .where((c) => c.text.trim().isNotEmpty)
              .length;
          final totalCount = controls.length;
          final activeIdx = hoveredChannelIdx ?? selectedChannelIdx;
          final allMapped = [
            for (final c in controls.values)
              if (c.text.trim().isNotEmpty) c.text.trim(),
          ];
          final indexedEntries = [
            for (var i = 0; i < controlEntries.length; i++)
              (
                index: i,
                raw: controlEntries[i].key,
                mapped: controlEntries[i].value.text.trim(),
              ),
          ];
          void scrollToChannel(int idx) {
            if (!listScroll.hasClients) return;
            final maxOff = listScroll.position.maxScrollExtent;
            final target = (idx * 46.0 - 80.0).clamp(0.0, maxOff);
            listScroll.animateTo(
              target,
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
            );
          }
          return AlertDialog(
            title: Row(
              children: [
                 Icon(Icons.tune, color: CcsTheme.resolve(_accentPurple)),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text('Batch EEG Channel Mapping & Montage'),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: CcsTheme.resolve(includedCount >= 4
                        ? _accentGreen.withOpacity(0.15)
                        : Colors.redAccent.withOpacity(0.15), background: true),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    '$includedCount / $totalCount channels included',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: CcsTheme.resolve(includedCount >= 4
                          ? _accentGreen
                          : Colors.redAccent),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  icon: const Icon(Icons.close, size: 18),
                  tooltip: 'Close without applying',
                  onPressed: () => Navigator.pop(ctx, false),
                ),
              ],
            ),
            content: SizedBox(
              width: 880,
              height: 550,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    flex: 3,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButton<String>(
                          isExpanded: true,
                          value: defaultExample,
                          items: [
                            for (final path in files)
                              DropdownMenuItem(
                                value: path,
                                child: Text(
                                  'Template recording: ${_shortName(path)}',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: (v) {
                            if (v != null && v != defaultExample) {
                              nextExample = v;
                              Navigator.pop(ctx, false);
                            }
                          },
                        ),
                      ),
                      if (files.length > 1) ...[
                        const SizedBox(width: 6),
                        OutlinedButton.icon(
                          onPressed: () {
                            final candidates = [
                              for (final f in files)
                                if (f != defaultExample) f,
                            ];
                            if (candidates.isNotEmpty) {
                              nextExample = candidates[math.Random().nextInt(candidates.length)];
                              Navigator.pop(ctx, false);
                            }
                          },
                          icon: const Icon(Icons.shuffle, size: 14),
                          label: const Text('Random', style: TextStyle(fontSize: 11)),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 6),
                   Text(
                    'STANDARDIZE BY CHANNEL NAME (ORDER PRESERVED)',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      color: CcsTheme.resolve(_textMuted),
                      letterSpacing: 0.5,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      ActionChip(
                        avatar: Icon(
                          Icons.auto_fix_high,
                          size: 13,
                          color: CcsTheme.resolve(_accentGreen),
                        ),
                        label: const Text(
                          'Clean & Standardize (10-05 / EGI / BioSemi)',
                          style: TextStyle(fontSize: 11),
                        ),
                        tooltip:
                            'Clean prefixes/suffixes, fix legacy 10-20 aliases (T3→T7, T4→T8, T5→P7, T6→P8), normalize EGI (E005→E5) & BioSemi (A05→A5), and preserve channel order',
                        onPressed: () {
                          final net = detectMontageNet(controls.keys.toList());
                          for (final e in controls.entries) {
                            final isEeg = _channels.labels.contains(e.key)
                                ? _channels.isEeg(e.key)
                                : classifyChannel(e.key).isEeg;
                            e.value.text = isEeg
                                ? suggestedEegName(
                                    e.key,
                                    net: net,
                                    existingLabels: r.labels,
                                  )
                                : '';
                          }
                          setDialogState(() {});
                        },
                      ),
                      ActionChip(
                        avatar: Icon(
                          Icons.grid_on,
                          size: 13,
                          color: CcsTheme.resolve(CcsTheme.accentCyan),
                        ),
                        label: const Text(
                          'EGI 128 Geodesic',
                          style: TextStyle(fontSize: 11),
                        ),
                        tooltip:
                            'Standardize EGI HydroCel 128 labels (E005→E5, E129/VREF→Cz) and any mixed 10-05 labels in original order',
                        onPressed: () {
                          for (final e in controls.entries) {
                            final isEeg = _channels.labels.contains(e.key)
                                ? _channels.isEeg(e.key)
                                : classifyChannel(e.key).isEeg;
                            e.value.text = isEeg
                                ? suggestedEegName(e.key, egi256: false)
                                : '';
                          }
                          setDialogState(() {});
                        },
                      ),
                      ActionChip(
                        avatar: Icon(
                          Icons.grid_on,
                          size: 13,
                          color: CcsTheme.resolve(_accentBlue),
                        ),
                        label: const Text(
                          'EGI 256 Geodesic',
                          style: TextStyle(fontSize: 11),
                        ),
                        tooltip:
                            'Standardize EGI HydroCel 256 labels (E005→E5, E257/VREF→Cz) and any mixed 10-05 labels in original order',
                        onPressed: () {
                          for (final e in controls.entries) {
                            final isEeg = _channels.labels.contains(e.key)
                                ? _channels.isEeg(e.key)
                                : classifyChannel(e.key).isEeg;
                            e.value.text = isEeg
                                ? suggestedEegName(e.key, egi256: true)
                                : '';
                          }
                          setDialogState(() {});
                        },
                      ),
                      ActionChip(
                        avatar: const Icon(Icons.restart_alt, size: 13),
                        label: const Text(
                          'Reset to original',
                          style: TextStyle(fontSize: 11),
                        ),
                        onPressed: () {
                          for (final e in controls.entries) {
                            e.value.text = e.key;
                          }
                          setDialogState(() {});
                        },
                      ),
                      if (resolvedAudit != null &&
                          resolvedAudit.uncommonChannels.isNotEmpty)
                        ActionChip(
                          avatar: Icon(
                            Icons.filter_alt,
                            size: 13,
                            color: CcsTheme.resolve(_accentAmber),
                          ),
                          label: Text(
                            'Keep common only (${resolvedAudit.commonChannels.length})',
                            style: const TextStyle(fontSize: 11),
                          ),
                          tooltip:
                              'Exclude channels not present in all ${resolvedAudit.validFileCount} batch files',
                          onPressed: () {
                            final commonLower = resolvedAudit.commonChannelSetLower;
                            final net = detectMontageNet(controls.keys.toList());
                            for (final e in controls.entries) {
                              final canon = suggestedEegName(
                                e.key,
                                net: net,
                                existingLabels: r.labels,
                              );
                              if (!commonLower.contains(canon.toLowerCase())) {
                                e.value.text = '';
                              } else if (e.value.text.trim().isEmpty &&
                                  classifyChannel(e.key).isEeg) {
                                e.value.text = canon;
                              }
                            }
                            setDialogState(() {});
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    dense: true,
                    title:  Text(
                      'Batch text replace & exclude rules',
                      style: TextStyle(fontSize: 11, color: CcsTheme.resolve(_accentBlue)),
                    ),
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: prefix,
                              decoration: const InputDecoration(
                                labelText: 'Remove prefix',
                                isDense: true,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              controller: suffix,
                              decoration: const InputDecoration(
                                labelText: 'Remove suffix',
                                isDense: true,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: find,
                              decoration: const InputDecoration(
                                labelText: 'Find text',
                                isDense: true,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              controller: replacement,
                              decoration: const InputDecoration(
                                labelText: 'Replace with',
                                isDense: true,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: exclude,
                              decoration: const InputDecoration(
                                labelText: 'Exclude matching text',
                                isDense: true,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton(
                            onPressed: () {
                              if (exclude.text.isNotEmpty) {
                                for (final e in controls.entries) {
                                  if (e.key.contains(exclude.text))
                                    e.value.text = '';
                                }
                                setDialogState(() {});
                              }
                            },
                            child: const Text('Exclude'),
                          ),
                          const SizedBox(width: 6),
                          FilledButton.tonal(
                            onPressed: () {
                              for (final c in controls.values) {
                                if (c.text.isEmpty) continue;
                                var name = c.text;
                                if (prefix.text.isNotEmpty &&
                                    name.startsWith(prefix.text)) {
                                  name = name.substring(prefix.text.length);
                                }
                                if (suffix.text.isNotEmpty &&
                                    name.endsWith(suffix.text)) {
                                  name = name.substring(
                                    0,
                                    name.length - suffix.text.length,
                                  );
                                }
                                if (find.text.isNotEmpty) {
                                  name = name.replaceAll(
                                    find.text,
                                    replacement.text,
                                  );
                                }
                                c.text = name.trim();
                              }
                              setDialogState(() {});
                            },
                            child: const Text('Apply text rules'),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                   Text(
                    'Set standard electrode name for each channel (or channel #). Blank channels are excluded.',
                    style: TextStyle(color: CcsTheme.resolve(_textMuted), fontSize: 11),
                  ),
                  if (batchCountSummary.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        'Batch channel counts: $batchCountSummary'
                        '${resolvedAudit != null ? ' · ${resolvedAudit.commonChannels.length} common, ${resolvedAudit.uncommonChannels.length} uncommon' : ''}',
                        style: TextStyle(
                          color: CcsTheme.resolve(
                            resolvedAudit != null &&
                                    (!resolvedAudit.allSameChannelCount ||
                                        !resolvedAudit.allSameLabels)
                                ? _accentAmber
                                : _accentBlue,
                          ),
                          fontSize: 10.5,
                        ),
                      ),
                    ),
                  const SizedBox(height: 6),
                  Expanded(
                    child: Container(
                      decoration: BoxDecoration(
                        color: CcsTheme.resolve(_bgColor, background: true),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: _borderColor),
                      ),
                      child: ListView.separated(
                        controller: listScroll,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        itemCount: controlEntries.length,
                        separatorBuilder: (_, __) =>
                             Divider(height: 1, color: CcsTheme.resolve(_borderColor, border: true)),
                        itemBuilder: (context, idx) {
                          final entry = controlEntries[idx];
                          final isSelected = activeIdx == idx;
                          return MouseRegion(
                            onEnter: (_) => setDialogState(() => hoveredChannelIdx = idx),
                            onExit: (_) {
                              if (hoveredChannelIdx == idx) {
                                setDialogState(() => hoveredChannelIdx = null);
                              }
                            },
                            child: InkWell(
                              onTap: () => setDialogState(() => selectedChannelIdx = idx),
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 120),
                                decoration: BoxDecoration(
                                  color: isSelected
                                      ? CcsTheme.resolve(_accentBlue).withOpacity(0.14)
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(5),
                                  border: isSelected
                                      ? Border.all(
                                          color: CcsTheme.resolve(_accentBlue).withOpacity(0.55),
                                        )
                                      : null,
                                ),
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                child: Row(
                                  children: [
                                    SizedBox(
                                      width: 28,
                                      child: Text(
                                        '${idx + 1}',
                                        style: TextStyle(
                                          color: isSelected
                                              ? CcsTheme.resolve(_accentBlue)
                                              : CcsTheme.resolve(_textMuted),
                                          fontWeight: isSelected ? FontWeight.w700 : FontWeight.w400,
                                          fontSize: 11,
                                        ),
                                      ),
                                    ),
                                    Expanded(
                                      flex: 3,
                                      child: Text(
                                        entry.key,
                                        style: TextStyle(
                                          fontWeight: FontWeight.w600,
                                          fontSize: 12,
                                          color: isSelected
                                              ? CcsTheme.resolve(_accentBlue)
                                              : null,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    Icon(
                                      Icons.arrow_forward,
                                      size: 13,
                                      color: CcsTheme.resolve(_textMuted),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      flex: 4,
                                      child: TextField(
                                        controller: entry.value,
                                        onTap: () => setDialogState(() => selectedChannelIdx = idx),
                                        decoration: InputDecoration(
                                          isDense: true,
                                          contentPadding:
                                              const EdgeInsets.symmetric(
                                                horizontal: 8,
                                                vertical: 8,
                                              ),
                                          hintText: 'Excluded (leave blank)',
                                          hintStyle: TextStyle(
                                            color: CcsTheme.resolve(_textMuted),
                                            fontSize: 11,
                                          ),
                                          suffixIcon: entry.value.text.isNotEmpty
                                              ? IconButton(
                                                  icon: const Icon(
                                                    Icons.clear,
                                                    size: 14,
                                                  ),
                                                  onPressed: () {
                                                    entry.value.clear();
                                                    setDialogState(() {});
                                                  },
                                                )
                                              : null,
                                        ),
                                        onChanged: (_) => setDialogState(() {}),
                                      ),
                                    ),
                                  ],
                                ),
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
                  const VerticalDivider(width: 20),
                  Expanded(
                    flex: 2,
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _channelHeadmapPreview(
                            allMapped,
                            height: 280,
                            indexedEntries: indexedEntries,
                            highlightedChannelIdx: activeIdx,
                            onSelectChannel: (idx) {
                              setDialogState(() => selectedChannelIdx = idx);
                              scrollToChannel(idx);
                            },
                            onHoverChannel: (idx) {
                              if (hoveredChannelIdx != idx) {
                                setDialogState(() => hoveredChannelIdx = idx);
                              }
                            },
                          ),
                          const SizedBox(height: 6),
                          Builder(
                            builder: (_) {
                              final hi = activeIdx;
                              final info = (hi != null && hi >= 0 && hi < controlEntries.length)
                                  ? 'Channel #${hi + 1}: "${controlEntries[hi].key}" → ${controlEntries[hi].value.text.trim().isEmpty ? "(excluded)" : controlEntries[hi].value.text.trim()}'
                                  : 'Hover or click any dot on the headmap (or row in list) to inspect & jump.';
                              return Text(
                                info,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: hi != null ? FontWeight.w600 : FontWeight.w400,
                                  color: CcsTheme.resolve(hi != null ? _accentBlue : _textSecondary),
                                ),
                              );
                            },
                          ),
                          const SizedBox(height: 8),
                           Text(
                            '• Green dots show channels placed on the 10-05 or EGI 128/256 geodesic scalp headmap.\n'
                            '• Legacy aliases (T3/T4/T5/T6) and EGI padding (E005→E5) are cleaned by name without changing channel order.\n'
                            '• Unlocated non-EEG channels (e.g. ECG, Resp) are skipped on headmaps unless renamed or left blank to exclude.',
                            style: TextStyle(fontSize: 10.5, color: CcsTheme.resolve(_textMuted), height: 1.35),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton.icon(
                icon: const Icon(Icons.folder_open, size: 14),
                label: const Text('Load .ccschannels'),
                onPressed: () async {
                  final picked = await FilePicker.pickFiles(
                    type: FileType.custom,
                    allowedExtensions: ['ccschannels'],
                  );
                  if (picked?.files.single.path == null) return;
                  try {
                    final data =
                        jsonDecode(
                              await File(
                                picked!.files.single.path!,
                              ).readAsString(),
                            )
                            as Map;
                    final names = data['channels'] as Map;
                    loadedNames = names.map(
                      (key, value) => MapEntry(key as String, value as String),
                    );
                    for (final e in controls.entries) {
                      e.value.text = names[e.key] as String? ?? '';
                    }
                    setDialogState(() {});
                  } catch (e) {
                    if (ctx.mounted) {
                      ScaffoldMessenger.of(ctx).showSnackBar(
                        SnackBar(content: Text('Could not load mapping: $e')),
                      );
                    }
                  }
                },
              ),
              TextButton.icon(
                icon: const Icon(Icons.save_alt, size: 14),
                label: const Text('Save .ccschannels'),
                onPressed: () async {
                  final path = await FilePicker.saveFile(
                    fileName: 'batch_channels',
                    type: FileType.custom,
                    allowedExtensions: ['ccschannels'],
                  );
                  if (path == null) return;
                  await File(
                    path.endsWith('.ccschannels') ? path : '$path.ccschannels',
                  ).writeAsString(
                    jsonEncode({
                      'format': 'ccs-batch-channels-v1',
                      'channels': {
                        ...loadedNames,
                        for (final e in controls.entries)
                          e.key: e.value.text.trim(),
                      },
                    }),
                  );
                },
              ),
              const SizedBox(width: 16),
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () {
                  final values = controls.values
                      .map((c) => c.text.trim().toLowerCase())
                      .where((v) => v.isNotEmpty)
                      .toList();
                  if (values.length < 4 ||
                      values.toSet().length != values.length) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text(
                          'Select at least four EEG channels with unique corrected names.',
                        ),
                      ),
                    );
                    return;
                  }
                  Navigator.pop(ctx, true);
                },
                child: const Text('Apply to batch'),
              ),
            ],
          );
        },
      ),
    );
    if (accepted == true) {
      final ordered = [for (final c in controls.values) c.text.trim()];
      final mapping = BatchChannels(
        {
          ...loadedNames,
          for (final e in controls.entries) e.key: e.value.text.trim(),
        },
        byIndex: BatchChannels.indexMapFromOrdered(ordered),
      );
      setState(() {
        _batchChannels = mapping;
        for (final e in controls.entries) {
          final keep = e.value.text.trim().isNotEmpty;
          final kind = keep
              ? ChannelKind.eeg
              : (classifyChannel(e.key).isEeg
                    ? ChannelKind.other
                    : classifyChannel(e.key));
          if (_channels.labels.contains(e.key)) {
            _channels = _channels.withKind(e.key, kind);
          }
          if (kind != classifyChannel(e.key)) {
            _cfg.channelKindOverrides[e.key] = kind.name;
          } else {
            _cfg.channelKindOverrides.remove(e.key);
          }
        }
        _syncChannelsToConfig();
      });
      if (!_batchMaximized && (_directInput != null || _raw != null)) {
        await _applyChannelMappingToActiveRecording(mapping);
      }
    }
    listScroll.dispose();
    for (final c in controls.values) c.dispose();
    for (final c in [prefix, suffix, find, replacement, exclude]) c.dispose();
    if (nextExample != null && mounted) await _editBatchChannels(nextExample);
  }

  bool _isSourceRecordingMeta(EegRecording r) =>
      r.isSourceSpace;

  bool _isModuleCompleted(_Module m) {
    final rec = _activeRecording;
    switch (m) {
      case _Module.loadRaw:
        return rec != null || _raw != null || _directInput != null;
      case _Module.preprocess:
        return _preprocessed != null ||
            (_interactivePreview != null && _appliedPreviewSteps.isNotEmpty) ||
            (_raw?.completedStages.contains('preprocessing') ?? false) ||
            (_directInput?.completedStages.contains('preprocessing') ?? false) ||
            (_sourceInput?.completedStages.contains('preprocessing') ?? false) ||
            (rec?.completedStages.contains('preprocessing') ?? false) ||
            (rec?.path.contains('_clean') ?? false);
      case _Module.epochs:
        return (_raw?.isEpoched ?? false) ||
            (_preprocessed?.isEpoched ?? false) ||
            (_directInput?.isEpoched ?? false) ||
            (rec?.isEpoched ?? false);
      case _Module.sourceSpace:
        return _source != null ||
            (_directInput != null && _isSourceRecordingMeta(_directInput!)) ||
            (rec != null && _isSourceRecordingMeta(rec));
      case _Module.featureExtraction:
        return _featuresCsv != null || _batchFeatOutputs.isNotEmpty;
      case _Module.plotsReport:
      case _Module.topoStats:
        return _plotsDir != null;
      case _Module.groupStatistics:
        return _groupInputCsv != null;
      default:
        return false;
    }
  }

  Widget _buildPipelineSidebar() => Material(
    color: CcsTheme.resolve(_panelColor, background: true),
    child: SizedBox(
      height: 58,
      child: Row(
        children: [
          const SizedBox(width: 12),
           Text('WORKFLOW MODULES', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: CcsTheme.resolve(_textSecondary))),
           Tooltip(
            message:
                'Return to any step to edit settings. Run the step again to apply changes to a new output.',
            child: Icon(Icons.account_tree, size: 18, color: CcsTheme.resolve(_textSecondary)),
          ),
          if (_pipeline.contains(_Module.epochs))
            SizedBox(width: 190, child: _erpOrderChoice()),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (var i = 0; i < _orderedPipeline.length; i++) ...[
                    if (i > 0)
                      Icon(
                        Icons.chevron_right,
                        size: 16,
                        color: CcsTheme.resolve(_isModuleCompleted(_orderedPipeline[i - 1])
                            ? _accentGreen
                            : _textMuted.withValues(alpha: 0.45)),
                      ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: () {
                        final mod = _orderedPipeline[i];
                        final done = _isModuleCompleted(mod);
                        return Tooltip(
                          message: 'Step ${i + 1}: ${_moduleSubtitle(mod)}',
                          child: ChoiceChip(
                            showCheckmark: false,
                            avatar: done
                                ?  Icon(
                                    Icons.check_circle_rounded,
                                    size: 16,
                                    color: CcsTheme.resolve(_accentGreen),
                                  )
                                : CircleAvatar(
                                    radius: 8,
                                    backgroundColor: CcsTheme.resolve(_selectedModule == mod
                                        ? _accentBlue
                                        : _textMuted.withValues(alpha: 0.35), background: true),
                                    child: Text(
                                      '${i + 1}',
                                      style:  TextStyle(
                                        fontSize: 10,
                                        color: CcsTheme.resolve(Colors.white),
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                            label: Text('${i + 1}. ${_moduleLabel(mod)}'),
                            selected: _selectedModule == mod,
                            onSelected: (_) {
                              setState(() => _selectedModule = mod);
                              // One click: choosing "Open Recording" with nothing
                              // loaded opens the file chooser immediately.
                              if (mod == _Module.loadRaw &&
                                  !_running &&
                                  _activeRecording == null &&
                                  _raw == null &&
                                  _directInput == null) {
                                WidgetsBinding.instance.addPostFrameCallback(
                                  (_) {
                                    if (mounted) _loadRaw();
                                  },
                                );
                              }
                            },
                          ),
                        );
                      }(),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (_activeRecording != null &&
              !_batchMaximized &&
              (_presetKey == 'erp' || _presetKey == 'microstates'))
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Tooltip(
                message:
                    'Review and transfer your active preprocessing, epoching and ERP/Microstate settings to run on the rest of your recordings.',
                child: FilledButton.tonalIcon(
                  onPressed: _running ? null : _transferInteractiveFlowToBatch,
                  icon: const Icon(Icons.dynamic_feed, size: 16),
                  label: const Text('Run on all files…'),
                ),
              ),
            ),
        ],
      ),
    ),
  );

  Widget _buildModuleContent() {
    final mod = _selectedModule;

    if (_previewNeedsFinalizing &&
        mod != _Module.preprocess &&
        mod != _Module.loadRaw) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.task_alt, size: 40),
                  const SizedBox(height: 12),
                  const Text(
                    'Finalise preprocessing to continue',
                    style: TextStyle(fontSize: 22),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'The displayed signal is a cached preview. Save an analysis copy once; this exact signal will feed epochs, ERP, source analysis and features without repeating cleaning.',
                  ),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: _running ? null : _saveInteractivePreview,
                    icon: const Icon(Icons.save_outlined),
                    label: const Text('Finalise & use this signal…'),
                  ),
                  TextButton(
                    onPressed: () =>
                        setState(() => _selectedModule = _Module.preprocess),
                    child: const Text('Back to preprocessing review'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    switch (mod) {
      case _Module.loadRaw:
      case _Module.preprocess:
      case _Module.sourceSpace:
        // These modules share the EEG viewer layout
        return _buildViewerLayout(mod);
      case _Module.featureExtraction:
        return _buildFeatureExtractionLayout();
      case _Module.plotsReport:
        return _buildPlotsLayout();
      case _Module.epochs:
      case _Module.erpAnalysis:
        return InteractiveErpWorkspace(
          showSidePanel: !_panelsHidden,
          key: ValueKey(
            'interactive-erp-${(_directInput ?? _preprocessed ?? _raw)?.path}',
          ),
          recording: _directInput ?? _preprocessed ?? _raw,
          availableRecordings: _stageRecordings
              .where((r) => !identical(r, _interactivePreview))
              .toList(),
          onSelectRecording: (rec) =>
              _selectOpenedRecording(rec, keepModule: true),
          config: _cfg,
          onOpenRecording: () => _loadRaw(destination: _Module.erpAnalysis),
          onRunOnAllFiles: _transferInteractiveFlowToBatch,
          onUseReviewed: (recording) => setState(() {
            _resetInteractivePreview();
            _raw = recording;
            _preprocessed = null;
            _directInput = null;
            _source = null;
            _sourceInput = null;
            _selectedModule = _Module.preprocess;
          }),
        );
      case _Module.topoStats:
        return TopoStatsView(
          showSidePanel: !_panelsHidden,
          key: const ValueKey('topostats'),
          featureFilePaths: _featureFilesForTopoStats,
          runLabel: 'Run TopoStats',
          title: 'TopoStats',
        );
      case _Module.groupStatistics:
        return GroupStatisticsWorkbench(
          initialCsvPath:
              _groupInputCsv ??
              _batchFeatOutputs
                  .where((p) => p.endsWith('Batch_features.csv'))
                  .firstOrNull,
        );
      case _Module.microstates:
        return MicrostateAnalysisView(
          activeRecording: _activeRecording,
          showSidePanel: !_panelsHidden,
        );
    }
  }

  Widget _buildViewerLayout(_Module activeModule) {
    return Row(
      children: [
        if (!_panelsHidden && !_waveformMaximized && activeModule != _Module.sourceSpace)
          SizedBox(
            width: 280,
            child: Material(
              color: CcsTheme.resolve(_panelColor, background: true),
              child: ListView(
                padding: const EdgeInsets.only(bottom: 4),
                children: [
                  if (activeModule == _Module.loadRaw) _buildLoadRawContent(),
                  if (activeModule == _Module.preprocess) _buildStage1Content(),
                  if (activeModule == _Module.epochs) _buildEpochsContent(),
                  // Channel types & montage merged into "1. Channel setup & montage".
                  if (activeModule == _Module.sourceSpace)
                    _buildStage2Content(),
                ],
              ),
            ),
          ),
        if (!_panelsHidden && !_waveformMaximized && activeModule != _Module.sourceSpace)
           VerticalDivider(width: 1, color: CcsTheme.resolve(_borderColor, border: true)),
        Expanded(
          child: Stack(
            children: [
              Positioned.fill(
                child: activeModule == _Module.sourceSpace
                    ? SourceReviewWorkspace(
                        channels:
                            _sourceInput ??
                            _interactivePreview ??
                            _preprocessed ??
                            _raw,
                        sources: _source,
                        controls: _buildStage2Content(),
                        showSidePanel: !_panelsHidden && !_waveformMaximized,
                        customAtlas: _cfg.sourceModelPath.isNotEmpty,
                      )
                    : EegViewer(
                        recording: _activeRecording,
                        rawRecording: _raw,
                        badChannels: _viewerBadChannels,
                        onToggleBadChannel: _toggleBadChannel,
                        allRecordings: _stageRecordings,
                        onSelectRecording: (rec) {
                          if (_running) return;
                          if (identical(rec, _interactivePreview)) {
                            setState(() => _directInput = null);
                            return;
                          }
                          if (_openedRecordings.any(
                                (item) => item.path == rec.path,
                              ) ||
                              _raw?.path == rec.path ||
                              _preprocessed?.path == rec.path) {
                            _selectOpenedRecording(rec, keepModule: true);
                          } else {
                            _resetInteractivePreview();
                            setState(() => _directInput = rec);
                          }
                        },
                        onRequestEpochs: _epochActiveRecording,
                        onExtractPhysioEvents: () => _openPhysioEventsDialog(),
                        onImportMarkers: () => _openMarkerImportDialog(),
                        onEpochsGenerated: (epoched) {
                          if (_running) return;
                          setState(() => _preprocessed = epoched);
                        },
                        selection: _selection,
                        onSelectionChanged: (v) =>
                            setState(() => _selection = v),
                        filterEnabled:
                            activeModule == _Module.preprocess ||
                                activeModule == _Module.loadRaw
                            ? false
                            : _cfg.filter,
                        lowHz: _cfg.lowHz,
                        highHz: _cfg.highHz,
                        notchHz: _cfg.notchHz,
                      ),
              ),
              Positioned(
                right: 18,
                bottom: 12,
                child: Tooltip(
                  message: _waveformMaximized
                      ? 'Restore waveform layout'
                      : 'Maximize waveform',
                  child: FloatingActionButton.small(
                    heroTag: 'waveform-maximize',
                    backgroundColor: const Color(0xDD1E293B),
                    foregroundColor: Colors.white,
                    onPressed: () => setState(() {
                      _waveformMaximized = !_waveformMaximized;
                      if (_waveformMaximized) {
                        _workspaceMaximized = false;
                        _batchMaximized = false;
                      }
                    }),
                    child: Icon(
                      _waveformMaximized
                          ? Icons.fullscreen_exit
                          : Icons.fullscreen,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildFeatureExtractionLayout() {
    return Row(
      children: [
        if (!_panelsHidden) SizedBox(
          width: 300,
          child: Material(
            color: CcsTheme.resolve(_panelColor, background: true),
            child: ListView(
              padding: const EdgeInsets.only(bottom: 4),
              children: [
                _buildStage3Content(),
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: OutlinedButton.icon(
                    onPressed: _compileCsv,
                    icon:  Icon(
                      Icons.table_chart,
                      size: 14,
                      color: CcsTheme.resolve(_accentPink),
                    ),
                    label:  Text(
                      'Compile CSVs…',
                      style: TextStyle(color: CcsTheme.resolve(_accentPink), fontSize: 12),
                    ),
                    style: OutlinedButton.styleFrom(
                      side:  BorderSide(color: CcsTheme.resolve(_accentPink, border: true)),
                      padding: const EdgeInsets.symmetric(vertical: 9),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (!_panelsHidden)  VerticalDivider(width: 1, color: CcsTheme.resolve(_borderColor, border: true)),
        Expanded(
          child: _activeRecording != null
              ? EegViewer(
                  recording: _activeRecording,
                  rawRecording: _raw,
                  badChannels: _viewerBadChannels,
                  onToggleBadChannel: _toggleBadChannel,
                  cursorSeconds: _mediaCursorSec,
                  allRecordings: _stageRecordings,
                  onSelectRecording: (rec) {
                    if (_running || identical(rec, _interactivePreview)) return;
                    if (_openedRecordings.any(
                      (item) => item.path == rec.path,
                    )) {
                      _selectOpenedRecording(rec);
                    } else {
                      _resetInteractivePreview();
                      setState(() => _directInput = rec);
                    }
                  },
                  onRequestEpochs: _epochActiveRecording,
                  onExtractPhysioEvents: () => _openPhysioEventsDialog(),
                  onEpochsGenerated: (epoched) {
                    if (_running) return;
                    setState(() => _preprocessed = epoched);
                  },
                  selection: _selection,
                  onSelectionChanged: (v) => setState(() => _selection = v),
                  filterEnabled:
                      _selectedModule == _Module.preprocess ||
                          _selectedModule == _Module.loadRaw
                      ? false
                      : _cfg.filter,
                  lowHz: _cfg.lowHz,
                  highHz: _cfg.highHz,
                  notchHz: _cfg.notchHz,
                )
              : Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.equalizer,
                        size: 48,
                        color: CcsTheme.resolve(_textMuted.withValues(alpha: 0.3)),
                      ),
                      const SizedBox(height: 12),
                       Text(
                        'Open EEG: EDF, XDF, BrainVision, SET, FIF, MAT or CCSEEG',
                        style: TextStyle(color: CcsTheme.resolve(_textMuted), fontSize: 13),
                      ),
                    ],
                  ),
                ),
        ),
      ],
    );
  }

  Future<void> _openBatchResultsFolder() async {
    final dir = _plotsDir;
    if (dir == null || !Directory(dir).existsSync()) return;
    try {
      final executable = Platform.isMacOS
          ? 'open'
          : Platform.isWindows
          ? 'explorer'
          : 'xdg-open';
      await Process.run(executable, [dir]);
    } catch (e) {
      _log('Could not open results folder: $e');
    }
  }

  void _viewBatchResults() {
    setState(() {
      _batchMaximized = false;
      _workspaceMaximized = false;
      _waveformMaximized = false;
      _sidebarCollapsed = false;
      _chromeCollapsed = false;
      _selectedModule = _Module.plotsReport;
      _logVisible = false;
    });
  }

  Widget _buildPlotsLayout() {
    // Interactive figure identical to PlotFeaturesTopoStats_20260801.py
    // (line plots + e-TFCE topomaps), with PNG/PDF/CSV export.
    return TopoStatsView(
      showSidePanel: !_panelsHidden,
      key: const ValueKey('plots-report'),
      onAttachMedia: _attachFeatureMedia,
      featureFilePaths: _clearedPlotSeeds == _featureFilesForTopoStats.join('|') ? const [] : _featureFilesForTopoStats,
      onStartFresh: () => setState(() {
        _clearedPlotSeeds = _featureFilesForTopoStats.join('|');
        _mediaController?.dispose();
        _mediaController = null;
        _showMediaPanel = false;
        _mediaCursorSec = null;
      }),
      mediaController: _mediaController,
      initialSettings: TopoStatsSettings(
        epochSize: _cfg.epochSeconds,
        windowSize: _cfg.smoothingWindow,
        segmentDurationMin: double.tryParse(_topoWindows.text.trim()) ?? 2.0,
        baselineDurationMin: double.tryParse(_topoWindows.text.trim()) ?? 2.0,
      ),
      runLabel: 'Run Plot Generation',
      title: 'Plots & Report',
    );
  }

  // ── Stage 1 ─────────────────────────────────────────────────────────────

  Widget _buildEpochsContent() {
    final recording = _activeRecording;
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Create trials for ERP averaging',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Text(
            _cfg.erpEpochFirst
                ? '1. Open continuous EEG.\n2. Define events, named groups and trial windows.\n3. Save trials, then clean them in Preprocess.\n4. Average the saved groups in ERP Analysis.'
                : '1. Open raw or preprocessed continuous EEG.\n2. Select events and name condition groups.\n3. Set the trial/baseline window and save.\n4. Average the saved condition groups in ERP Analysis.',
          ),
          const SizedBox(height: 12),
          TextButton.icon(
            onPressed: _running
                ? null
                : () => _loadRaw(destination: _Module.epochs),
            icon: const Icon(Icons.folder_open),
            label: const Text('Open recording / preprocessed EEG…'),
          ),
          if (recording != null) ...[
            _recordingChip(recording),
            const SizedBox(height: 12),
            _infoBox(
              recording.isEpoched
                  ? '${recording.epochCount} saved trials ready. ${_cfg.erpEpochFirst ? 'Clean these saved trials next, or skip cleaning if already preprocessed.' : 'Reuse them directly for averaging; no new epoching is needed.'}'
                  : 'Epoching preserves existing cleaning and annotations. Filtering, ICA, ASR and GEDAI do not run in this step.',
              _accentBlue,
            ),
            FilledButton.icon(
              onPressed: _running ? null : _epochActiveRecording,
              icon: Icon(
                recording.isEpoched ? Icons.arrow_forward : Icons.content_cut,
              ),
              label: Text(
                recording.isEpoched
                    ? (_cfg.erpEpochFirst
                          ? 'Next: Clean saved trials'
                          : 'Next: Average & analyse')
                    : 'Define events & save epochs…',
              ),
            ),
            if (recording.isEpoched && _cfg.erpEpochFirst)
              TextButton(
                onPressed: _running
                    ? null
                    : () =>
                          setState(() => _selectedModule = _Module.erpAnalysis),
                child: const Text('Already cleaned? Average & analyse'),
              ),
          ] else
            _infoBox(
              'Open a recording to begin. Settings and protocol files are not EEG recordings.',
              _accentBlue,
            ),
        ],
      ),
    );
  }

  Future<void> _epochActiveRecording() async {
    if (!await _ensureFinalizedInput() || !mounted) return;
    final input = _activeRecording;
    if (input == null || _running) return;
    if (input.isEpoched) {
      setState(() => _selectedModule = _afterEpochs);
      return;
    }
    _cfg.stimEpochs = true;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Define ERP trials'),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Name each condition and choose its event codes. Set the time window below; existing cleaning is preserved.',
                ),
                ProtocolTools(config: _cfg, onChanged: () => setState(() {})),

                StimEpochPanel(
                  config: _cfg,
                  compact: true,
                  showEnableControl: false,
                  markers: input.markers,
                  onChanged: () => setState(() {}),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Save event epochs…'),
          ),
        ],
      ),
    );
    if (accepted != true || !mounted) return;
    try {
      final spec = _cfg.stimEpochSpec;
      if (spec == null)
        throw StateError(
          'Enable event-based trials and select locking events.',
        );
      // Use the same selector as preprocessing, including regex and crop rules.
      final events = spec.selectEvents(input.markers);
      if (events.isEmpty) throw StateError('No events match this protocol.');
      final pickedPath = await saveRecordingDialog(
        context,
        dialogTitle: 'Save reusable event epochs',
        fileName: erpOutputName(
          input.path,
          extension: RecordingStorage.extension,
          epoched: true,
          cleaned:
              input.completedStages.contains('preprocessing') ||
              input.path.contains('_clean'),
        ),
      );
      if (pickedPath == null) return;
      final path = RecordingStorage.withExtension(pickedPath);
      setState(() {
        _running = true;
        _stopRequested = false;
        _progress = 0;
      });
      _log('Preparing event epochs…');
      await Future<void>.delayed(Duration.zero);
      final full = await _loader.loadFull(input);
      final selected = full.markers
          .where(
            (m) => events.any((e) => (e.$1 - m.startSeconds).abs() < .000001),
          )
          .toList();
      final epochs = await generateEpochsInWorker(
        recording: full,
        selectedMarkers: selected,
        options: EpochOptions(
          targetEvents: const [],
          markerGroups: spec.markerGroups,
          tmin: spec.tmin,
          tmax: spec.tmax,
          applyBaseline: spec.baseline,
          baselineMin: spec.baselineStart,
          baselineMax: spec.baselineEnd,
        ),
      );
      if (_stopRequested || !mounted) return;
      _log('Saving reusable event epochs…');
      await RecordingTransform.save(
        epochs,
        path,
        sourcePath: input.path,
        operations: {'epoch_protocol': spec.toJson()},
      );
      final saved = await _loadRecordingWithFeedback(path);
      if (!mounted) return;
      setState(() {
        _openedRecordings.add(saved);
        _directInput = saved;
        _selectedModule = _afterEpochs;
      });
      _log(
        '✓ Saved ${saved.epochCount} event trials: $path. ${_cfg.erpEpochFirst ? 'Clean these trials in Preprocess, then average.' : 'Choose condition groups, then average and analyse.'}',
      );
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_cfg.erpEpochFirst ? 'Epochs saved. Next: clean these trials in Preprocess.' : 'Epochs saved. Next: choose stimulus conditions and measure the ERP.'),
        duration: const Duration(seconds: 8),
      ));
    } catch (e) {
      _log('✗ Epoching: $e');
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Future<void> _prepareRecording() async {
    final recording =
        _selectedModule == _Module.loadRaw ||
            _selectedModule == _Module.preprocess
        ? _raw
        : _activeRecording;
    if (recording == null) return;
    final prepared = await showDialog<EegRecording>(
      context: context,
      builder: (_) => RecordingPreparationDialog(recording: recording),
    );
    if (prepared == null || !mounted) return;
    final manualBad = (prepared.provenance['manual_bad_segments'] as List? ?? const [])
        .whereType<List>()
        .where((e) => e.length >= 2)
        .map((e) => [(e[0] as num).toDouble(), (e[1] as num).toDouble()])
        .toList();
    setState(() {
      _openedRecordings.add(prepared);
      _preprocessed = null;
      _interactivePreview = null;
      _previewSession = null;
      _appliedPreviewSteps.clear();
      _source = null;
      _sourceInput = null;
    });
    _selectOpenedRecording(prepared);
    if (manualBad.isNotEmpty) {
      setState(() {
        _selection = ViewerSelection(
          selectedChannels: _selection.selectedChannels,
          acceptedIntervals: const [],
          rejectedIntervals: manualBad,
        );
      });
    }
  }

  Widget _buildLoadRawContent() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_raw != null)
            _loadButton(
              label: 'Crop / subepoch and save…',
              color: _accentBlue,
              onPressed: _running ? null : _prepareRecording,
            ),

          _loadButton(
            label: _openedRecordings.isEmpty
                ? 'Open Recording…'
                : 'Open Another Recording…',
            color: _accentBlue,
            onPressed: _running ? null : _loadRaw,
          ),
          _loadButton(
            label: 'Simulate EEG / ERP (UnfoldSim)…',
            color: const Color(0xFF0D9488),
            onPressed: _running
                ? null
                : () async {
                    final simPath = await Navigator.of(context).push<String>(
                      MaterialPageRoute(
                        builder: (_) => const UnfoldSimStudio(),
                      ),
                    );
                    if (simPath != null && mounted) {
                      await _openRecordingFromPath(
                        simPath,
                        destination: _Module.loadRaw,
                      );
                    }
                  },
          ),
          if (_presetKey == 'erp')
            _loadButton(
              label: 'Open ERP Workbench & Saved Results…',
              color: const Color(0xFF6C5CE7),
              onPressed: _running
                  ? null
                  : () async {
                      if (!await _ensureFinalizedInput() || !mounted) return;
                      await Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => Scaffold(
                            appBar: AppBar(
                              title: const Text(
                                'ERP workbench & saved results',
                              ),
                            ),
                            body: ErpWorkbenchView(
                              activeRecording:
                                  _directInput ?? _preprocessed ?? _raw,
                              config: _cfg,
                              batchMode: false,
                            ),
                          ),
                        ),
                      );
                    },
            ),
          if (_openedRecordings.isNotEmpty) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(child: _subLabel('OPEN RECORDINGS')),
                TextButton.icon(
                  onPressed: _running ? null : _clearPipeline,
                  icon: const Icon(Icons.clear_all, size: 13),
                  label: const Text('Clear All', style: TextStyle(fontSize: 11)),
                  style: TextButton.styleFrom(
                    foregroundColor: CcsTheme.resolve(Colors.redAccent),
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: const Size(0, 24),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            for (final recording in _openedRecordings)
              InkWell(
                onTap: _running
                    ? null
                    : () => _selectOpenedRecording(recording),
                borderRadius: BorderRadius.circular(8),
                child: _recordingChip(
                  recording,
                  active: recording.path == _raw?.path,
                  onRemove: _running
                      ? null
                      : () => _removeOpenedRecording(recording),
                ),
              ),
            const SizedBox(height: 10),
            _infoBox(
              'Open recordings remain available in the waveform header. '
              'Select a file here or there to switch the active input.',
              _accentBlue,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildStage1Content() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_raw != null)
            _loadButton(
              label: 'Crop / subepoch and save…',
              color: _accentBlue,
              onPressed: _running ? null : _prepareRecording,
            ),

          if (_raw != null)
            _recordingChip(_activeRecording!, active: true)
          else
            _infoBox(
              'Open a raw or preprocessed recording first.',
              _accentPurple,
            ),
          const SizedBox(height: 6),
          if (_preprocessed != null && !_previewNeedsFinalizing)
            _infoBox(_activeRecording?.isEpoched == true
                ? 'Cleaning complete for saved epochs. Next: average the trials in ERP Analysis; no new epoching is needed.'
                : 'Cleaned EEG is ready. Next: define the task events and create epochs before ERP averaging.', _accentGreen),
          _subAccordionHeader(
            'Preprocessing Options',
            _step1OptsExpanded,
            () => setState(() => _step1OptsExpanded = !_step1OptsExpanded),
          ),
          if (_presetKey == 'erp' ||
              _pipeline.contains(_Module.epochs) ||
              _pipeline.contains(_Module.erpAnalysis)) ...[
            _infoBox(
              _activeRecording?.isEpoched == true
                  ? '${_activeRecording!.epochCount} saved trials · boundaries retained'
                  : _cfg.erpEpochFirst
                  ? 'Epoch → Clean · create trials first'
                  : 'Clean → Epoch · cleaning is optional',
              _accentBlue,
            ),
            TextButton.icon(
              onPressed: _running
                  ? null
                  : () => setState(
                      () =>
                          _selectedModule = _activeRecording?.isEpoched == true
                          ? _Module.erpAnalysis
                          : _Module.epochs,
                    ),
              icon: const Icon(Icons.arrow_forward),
              label: Text(
                _activeRecording?.isEpoched == true
                    ? 'Next: Average saved epochs in ERP'
                    : _previewNeedsFinalizing
                    ? 'Next: Save cleaned EEG, then define epochs'
                    : 'Next: Define events & create epochs',
              ),
            ),
          ],
          if (!_batchMaximized && _interactivePreview != null)
            _infoBox(
              _previewNeedsFinalizing
                  ? 'Preview only · finalise this signal before analysis. Unapplied setting edits are not included.'
                  : _preprocessed != null
                  ? 'Analysis input: ${_preprocessed!.path} · following steps use this saved copy.'
                  : 'Original input selected · apply processing steps or continue with the original signal.',
              _previewNeedsFinalizing ? _accentAmber : _accentGreen,
            ),
          if (_step1OptsExpanded) _buildPreprocessingOptions(),
          const SizedBox(height: 6),
          _subAccordionHeader(
            'Epoching & Order (EEG / Microstates / ERP)',
            _step1EpochExpanded,
            () => setState(() => _step1EpochExpanded = !_step1EpochExpanded),
          ),
          if (_step1EpochExpanded)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SegmentedButton<bool>(
                    showSelectedIcon: false,
                    style: SegmentedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      textStyle: const TextStyle(fontSize: 11),
                    ),
                    segments: const [
                      ButtonSegment(
                        value: false,
                        label: Text('Preprocess → Epoch'),
                      ),
                      ButtonSegment(
                        value: true,
                        label: Text('Epoch → Preprocess'),
                      ),
                    ],
                    selected: {_cfg.erpEpochFirst},
                    onSelectionChanged: _running
                        ? null
                        : (s) => setState(() => _cfg.erpEpochFirst = s.first),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _cfg.erpEpochFirst
                        ? 'Epoch → Preprocess cuts trials first so artifact cleaners only see task epochs.'
                        : 'Recommended: Preprocess → Epoch cleans continuous EEG first, avoiding filter edge artifacts around short trial windows.',
                    style:  TextStyle(fontSize: 11, color: CcsTheme.resolve(_textMuted)),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _running || _activeRecording == null
                        ? null
                        : _epochActiveRecording,
                    icon: Icon(
                      _activeRecording?.isEpoched == true
                          ? Icons.edit_calendar_outlined
                          : Icons.content_cut,
                      size: 16,
                    ),
                    label: Text(
                      _activeRecording?.isEpoched == true
                          ? 'Review / re-cut epochs (${_activeRecording!.epochCount})…'
                          : 'Define & cut epochs from active recording…',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 8),
          if (_presetKey != 'erp' &&
              _cfg.stimEpochs &&
              _activeRecording != null &&
              !_activeRecording!.isEpoched) ...[
            _infoBox(
              'Already cleaned input? Save event trials without running the cleaners again. Additional artifact cleaning can change the ERP.',
              _accentBlue,
            ),
            _stageRunButton(
              label: 'Epoch only (keep existing cleaning)',
              icon: Icons.cut,
              color: _accentBlue,
              enabled: !_running,
              onPressed: _epochActiveRecording,
              tooltip:
                  'Cut and save the shared event groups and trial window. Apply the selected baseline; skip filtering, ICA, ASR and GEDAI.',
            ),
            const SizedBox(height: 8),
          ],
          _stageRunButton(
            label:
                _presetKey != 'erp' &&
                    _cfg.stimEpochs &&
                    !(_activeRecording?.isEpoched ?? false)
                ? 'Clean + epoch (additional cleaning)'
                : 'Apply selected & finalise…',
            icon: Icons.cleaning_services,
            color: _accentPurple,
            enabled:
                !_running &&
                _raw != null &&
                (_stepSelection.isNotEmpty || _appliedPreviewSteps.isNotEmpty),
            onPressed: _runPreprocessing,
          ),
        ],
      ),
    );
  }

  // ── Channels card ───────────────────────────────────────────────────────

  /// Per-channel EEG / non-EEG assignment.
  ///
  /// Channel types are auto-detected on load, but detection can only go on
  /// naming conventions and those vary by lab and amplifier.  Anything the user
  /// changes here is what actually reaches the engine, for both preprocessing
  /// (bad-channel detection, interpolation) and extraction (average reference).
  Widget _buildChannelsCard() {
    final labels = _channels.labels;
    final audit = _batchChannelAudit;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Material(
          color: CcsTheme.resolve(_panelColor, background: true),
          child: InkWell(
            onTap: () => setState(() => _channelsExpanded = !_channelsExpanded),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 9, 12, 7),
              child: Row(
                children: [
                  const SizedBox(width: 29),
                   Icon(Icons.tune, size: 13, color: CcsTheme.resolve(_accentPink)),
                  const SizedBox(width: 4),
                   Expanded(
                    child: Text(
                      'CHANNEL TYPES',
                      style: TextStyle(
                        color: CcsTheme.resolve(_accentPink),
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 0.8,
                      ),
                    ),
                  ),
                  if (labels.isNotEmpty)
                    Text(
                      '${_channels.eegCount}/${labels.length} EEG',
                      style:  TextStyle(color: CcsTheme.resolve(_textMuted), fontSize: 10),
                    ),
                  const SizedBox(width: 6),
                  Icon(
                    _channelsExpanded ? Icons.expand_less : Icons.expand_more,
                    size: 16,
                    color: CcsTheme.resolve(_textMuted),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (_channelsExpanded)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
            child: labels.isEmpty
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _activeBatchFiles.isNotEmpty
                            ? 'Scanning channels from a random batch file…'
                            : 'Load a recording to detect channel types.',
                        style: TextStyle(color: CcsTheme.resolve(_textMuted), fontSize: 11),
                      ),
                      if (_activeBatchFiles.isNotEmpty)
                        TextButton.icon(
                          onPressed: _running || _batchChannelAuditLoading
                              ? null
                              : () => _refreshBatchChannelAudit(
                                  shuffleRandom: true,
                                  force: true,
                                ),
                          icon: const Icon(Icons.shuffle, size: 14),
                          label: const Text('Load from random batch file'),
                        ),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              _channels.hasOverrides
                                  ? 'Auto-detected, with your overrides'
                                  : 'Auto-detected from channel names (M1→TP9, M2→TP10)',
                              style:  TextStyle(
                                color: CcsTheme.resolve(_textMuted),
                                fontSize: 10.5,
                              ),
                            ),
                          ),
                          if (_channels.hasOverrides ||
                              _cfg.batchChannelPolicy != 'all')
                            TextButton(
                              onPressed: _running
                                  ? null
                                  : () => setState(() {
                                      _channels = _channels.resetToAuto();
                                      _cfg.channelKindOverrides.clear();
                                      _cfg.batchChannelPolicy = 'all';
                                      _syncChannelsToConfig();
                                    }),
                              style: TextButton.styleFrom(
                                padding: EdgeInsets.zero,
                                minimumSize: const Size(46, 24),
                                foregroundColor: CcsTheme.resolve(_accentAmber),
                              ),
                              child: const Text(
                                'Reset',
                                style: TextStyle(fontSize: 10.5),
                              ),
                            ),
                        ],
                      ),
                      if (_batchMaximized && audit != null && audit.validFileCount > 0) ...[
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            ChoiceChip(
                              visualDensity: VisualDensity.compact,
                              label: Text(
                                'Include all EEG',
                                style: const TextStyle(fontSize: 10.5),
                              ),
                              selected: _cfg.batchChannelPolicy == 'all',
                              onSelected: _running
                                  ? null
                                  : (_) => _applyBatchChannelPolicy('all'),
                            ),
                            ChoiceChip(
                              visualDensity: VisualDensity.compact,
                              label: Text(
                                'Keep common only (${audit.commonChannels.length})',
                                style: const TextStyle(fontSize: 10.5),
                              ),
                              selected: _cfg.batchChannelPolicy == 'common_only',
                              onSelected: _running
                                  ? null
                                  : (_) => _applyBatchChannelPolicy('common_only'),
                            ),
                            if (audit.uncommonChannels.isNotEmpty)
                              ActionChip(
                                visualDensity: VisualDensity.compact,
                                avatar: Icon(
                                  Icons.block,
                                  size: 12,
                                  color: CcsTheme.resolve(_accentAmber),
                                ),
                                label: Text(
                                  'Reject uncommon (${audit.uncommonChannels.length})',
                                  style: const TextStyle(fontSize: 10.5),
                                ),
                                onPressed: _running
                                    ? null
                                    : () => _applyBatchChannelPolicy('common_only'),
                              ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 4),
                      Container(
                        constraints: const BoxConstraints(maxHeight: 240),
                        decoration: BoxDecoration(
                          color: CcsTheme.resolve(_bgColor, background: true),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: _borderColor),
                        ),
                        child: ListView.builder(
                          shrinkWrap: true,
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          itemCount: labels.length,
                          itemBuilder: (_, i) {
                            final label = labels[i];
                            final kind = _channels.kindOf(label);
                            final isEeg = kind.isEeg;
                            final canon = suggestedEegName(
                              label,
                              existingLabels: labels,
                            );
                            final aliasHint =
                                (isEeg && canon.isNotEmpty && canon != label)
                                    ? ' → $canon'
                                    : '';
                            final presence = (_batchMaximized && audit != null)
                                ? audit.presenceFor(label, contextLabels: labels)
                                : null;
                            return InkWell(
                              onTap: _running
                                  ? null
                                  : () => setState(() {
                                      _channels = _channels.toggleEeg(label);
                                      if (!_channels.isEeg(label) &&
                                          _cfg.batchChannelPolicy == 'common_only') {
                                        // Keep policy explicit; individual toggles stay recorded as overrides.
                                      }
                                      _syncChannelsToConfig();
                                    }),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      isEeg
                                          ? Icons.check_box
                                          : Icons.check_box_outline_blank,
                                      size: 14,
                                      color: CcsTheme.resolve(isEeg ? _accentGreen : _textMuted),
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        '$label$aliasHint',
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: CcsTheme.resolve(isEeg
                                              ? _textColor
                                              : _textMuted),
                                        ),
                                      ),
                                    ),
                                    if (presence != null) ...[
                                      _badge(
                                        '${presence.presentInCount}/${presence.totalFiles}',
                                        presence.isCommon ? _accentGreen : _accentAmber,
                                      ),
                                      const SizedBox(width: 4),
                                    ],
                                    _badge(
                                      kind.label,
                                      isEeg ? _accentGreen : _accentAmber,
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      const SizedBox(height: 4),
                       Text(
                        'Unticked channels are rejected (excluded from bad-channel '
                        'detection, interpolation and the average reference). M1/M2 map to TP9/TP10 unless already present.',
                        style: TextStyle(
                          color: CcsTheme.resolve(_textMuted),
                          fontSize: 10,
                          height: 1.4,
                        ),
                      ),
                    ],
                  ),
          ),
         Divider(color: CcsTheme.resolve(_borderColor, border: true), height: 1, thickness: 1),
      ],
    );
  }

  // ── Stage 2 ─────────────────────────────────────────────────────────────

  Widget _buildStage2Content() {
    final effectiveInput = _interactivePreview ?? _preprocessed ?? _raw;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _preparationSection(
            'Inverse model & atlas',
            '${_cfg.sourceMethod.toUpperCase()} · SNR ${_cfg.sourceSnr}',
            [
              _compactCleaner(
                'Inverse method',
                _cfg.sourceMethod,
                const [
                  ('mne', 'Minimum norm'),
                  ('dspm', 'dSPM'),
                  ('sloreta', 'sLORETA'),
                  ('eloreta', 'eLORETA'),
                  ('lcmv', 'LCMV'),
                  ('xpikan', 'XPIKAN (Physics-Informed NN)'),
                ],
                (v) => _cfg.sourceMethod = v,
                'Fixed-orientation source projection. Apply to compute or reuse the selected model.',
              ),
              TextFormField(
                key: ValueKey('source-snr-${_cfg.sourceSnr}'),
                initialValue: '${_cfg.sourceSnr}',
                decoration: const InputDecoration(labelText: 'Source SNR'),
                onChanged: (v) {
                  final snr = double.tryParse(v);
                  if (snr != null && snr > 0) _cfg.sourceSnr = snr;
                },
              ),
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '${_cfg.sourceMethod == 'xpikan' ? 'XPIKAN 3-shell PINN (σ = 0.33 / 0.0042 / 0.33 S/m, r = 0.87 / 0.92 / 1.00)' : _cfg.sourceModelPath.trim().isEmpty ? 'MNE fsaverage 3-shell BEM (σ = 0.30 / 0.006 / 0.30 S/m)' : 'Custom forward JSON'} · '
                  '${_cfg.sourceModelPath.trim().isEmpty ? 'DK68 (68 ROIs)' : 'Custom atlas'} · '
                  'fixed normals · λ² = ${(1.0 / (_cfg.sourceSnr * _cfg.sourceSnr)).toStringAsFixed(4)} · '
                  '${_cfg.sourceMethod == 'lcmv' ? '5% reg. data cov' : 'identity noise cov'}',
                  style:  TextStyle(fontSize: 10.5, color: CcsTheme.resolve(_textSecondary), height: 1.3),
                ),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: IconButton(
                  tooltip: 'Source-space parameters',
                  icon: const Icon(Icons.settings, size: 18),
                  onPressed: _running
                      ? null
                      : () async {
                          await showProcessingSettings(
                            context,
                            _cfg,
                            'Source Space',
                          );
                          if (mounted) setState(() {});
                        },
                ),
              ),
            ],
          ),

          effectiveInput != null
              ? _pipelineBadge(
                  icon: Icons.arrow_right,
                  label: _preprocessed != null
                      ? 'Input: ${recordingViewerName(effectiveInput)}'
                      : 'Input: ${recordingViewerName(effectiveInput)}',
                  color: _preprocessed != null ? _accentGreen : _accentAmber,
                )
              : _pipelineBadge(
                  icon: Icons.warning_amber,
                  label: 'No input — run Stage 1 or load a preprocessed file',
                  color: _textMuted,
                ),
          const SizedBox(height: 7),
          _loadButton(
            label: 'Load Preprocessed File…',
            color: _accentBlue,
            onPressed: _running ? null : _loadForSourceLocalisation,
          ),
          const SizedBox(height: 8),
          _infoBox(
            '${_cfg.sourceMethod.toUpperCase()} · ${_cfg.sourceModelPath.isEmpty ? 'fsaverage / DK68' : _shortName(_cfg.sourceModelPath)}\n'
            'Fixed orientations · identity noise covariance',
            _accentBlue,
          ),
          const SizedBox(height: 8),
          _stageRunButton(
            label: _source == null
                ? 'Apply source projection'
                : 'Update source projection',
            icon: Icons.psychology,
            color: _accentBlue,
            enabled: !_running && effectiveInput != null,
            onPressed: () => _runSourceLocalisation(preview: true),
          ),
          if (_source != null)
            TextButton.icon(
              onPressed: _running ? null : _saveSourceProjection,
              icon: const Icon(Icons.save_outlined),
              label: const Text('Save source recording…'),
            ),
           Text(
            'Model results are cached. Display and head-plot controls are below.',
            style: TextStyle(fontSize: 11, color: CcsTheme.resolve(_textMuted)),
          ),
        ],
      ),
    );
  }

  // ── Stage 3 ─────────────────────────────────────────────────────────────

  Widget _buildStage3Content() {
    final resolved = _activeRecording;
    final stage = _activeStage;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_activeRecording != null)
            _loadButton(
              label: 'Crop / subepoch and save…',
              color: _accentBlue,
              onPressed: _running ? null : _prepareRecording,
            ),

          resolved != null
              ? _pipelineBadge(
                  icon: Icons.play_circle,
                  label: switch (stage!) {
                    _Stage.source => 'Source: ${_shortName(resolved.path)}',
                    _Stage.preprocessed =>
                      'Preprocessed: ${_shortName(resolved.path)}',
                    _Stage.direct =>
                      'Direct load: ${_shortName(resolved.path)}',
                    _Stage.raw =>
                      'Raw (not preprocessed): '
                          '${_shortName(resolved.path)}',
                  },
                  color: switch (stage) {
                    _Stage.source => _accentBlue,
                    _Stage.preprocessed => _accentGreen,
                    _ => _accentAmber,
                  },
                )
              : _pipelineBadge(
                  icon: Icons.warning_amber,
                  label: 'No file — use Stage 1 / 2 or load one directly',
                  color: _textMuted,
                ),
          const SizedBox(height: 6),
          _loadButton(
            label: 'Load File Directly…',
            color: _textMuted,
            onPressed: _running ? null : _loadForExtraction,
          ),
          if (_directInput != null) ...[
            const SizedBox(height: 4),
            TextButton.icon(
              onPressed: _running
                  ? null
                  : () => setState(() {
                      _directInput = null;
                      final back = _source ?? _preprocessed ?? _raw;
                      if (back != null) {
                        _channels = ChannelTypeMap.autoDetect(back.labels);
                      }
                    }),
              icon: const Icon(Icons.undo, size: 13),
              label: const Text(
                'Back to pipeline output',
                style: TextStyle(fontSize: 11),
              ),
              style: TextButton.styleFrom(
                foregroundColor: CcsTheme.resolve(_accentAmber),
                padding: EdgeInsets.zero,
                minimumSize: const Size(0, 26),
              ),
            ),
          ],
          const SizedBox(height: 8),
          _buildEpochingOptions(),
          const SizedBox(height: 10),
          _subAccordionHeader(
            'Feature Families',
            _step3FeatExpanded,
            () => setState(() => _step3FeatExpanded = !_step3FeatExpanded),
          ),
          if (_step3FeatExpanded) _buildFeatureFamilies(),
          const SizedBox(height: 4),
          _subAccordionHeader(
            'Other Options',
            _step3OtherExpanded,
            () => setState(() => _step3OtherExpanded = !_step3OtherExpanded),
          ),
          if (_step3OtherExpanded) ...[
            const SizedBox(height: 4),
            _check(
              'Remove non-EEG channels (reference in settings)',
              _cfg.removeNonEeg,
              (v) => _cfg.removeNonEeg = v,
            ),
            _check(
              'Detailed PDF (all channels and feature tables)',
              _cfg.detailedReport,
              (v) => _cfg.detailedReport = v,
            ),
            _check(
              'Write PDF report',
              _cfg.generatePdfReport,
              (v) => _cfg.generatePdfReport = v,
            ),
            _check(
              'Generate plots after extraction',
              _cfg.generatePlots,
              (v) => _cfg.generatePlots = v,
            ),
          ],
          const SizedBox(height: 10),
          _stageRunButton(
            label: 'Run Feature Extraction',
            icon: Icons.analytics,
            color: _accentGreen,
            enabled: !_running && resolved != null && _cfg.anyFeature,
            onPressed: _runFeatureExtraction,
            tooltip: resolved == null
                ? 'Load a file in Stage 1, 2 or 3 first'
                : (!_cfg.anyFeature
                      ? 'Select at least one feature family'
                      : null),
          ),
        ],
      ),
    );
  }

  // ── Stage 4 ─────────────────────────────────────────────────────────────

  // ignore: unused_element
  Widget _buildStage4Content() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _featuresCsv != null
              ? _pipelineBadge(
                  icon: Icons.table_chart,
                  label: 'CSV: ${_shortName(_featuresCsv!)}',
                  color: _accentGreen,
                )
              : _pipelineBadge(
                  icon: Icons.warning_amber,
                  label: 'No feature CSV yet — run Stage 3',
                  color: _textMuted,
                ),
          const SizedBox(height: 8),
          _buildPlotOptions(),
          const SizedBox(height: 8),
          _stageRunButton(
            label: 'Run Plot Generation',
            icon: Icons.stacked_line_chart,
            color: _accentAmber,
            enabled: !_running && _featuresCsv != null,
            onPressed: _runPlotsForActive,
          ),
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _running || _featuresCsv == null && _resolveBatchPlotInputs().isEmpty
                  ? null
                  : _openConnectivityView,
              icon: const Icon(Icons.hub_outlined, size: 14),
              label: const Text(
                'Connectivity graphs…',
                style: TextStyle(fontSize: 12),
              ),
              style: OutlinedButton.styleFrom(
                foregroundColor: CcsTheme.resolve(CcsTheme.accentCyan),
                side: BorderSide(
                  color: CcsTheme.resolve(CcsTheme.accentCyan.withValues(alpha: 0.5), border: true),
                ),
                padding: const EdgeInsets.symmetric(vertical: 9),
              ),
            ),
          ),
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _running ? null : _openPlotDialog,
              icon: const Icon(Icons.image_search, size: 14),
              label: const Text(
                'Browse / Plot Other CSVs…',
                style: TextStyle(fontSize: 12),
              ),
              style: OutlinedButton.styleFrom(
                foregroundColor: CcsTheme.resolve(_accentAmber),
                side: BorderSide(color: CcsTheme.resolve(_accentAmber.withValues(alpha: 0.5), border: true)),
                padding: const EdgeInsets.symmetric(vertical: 9),
              ),
            ),
          ),
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _running ? null : _openMlShapWorkbench,
              icon: const Icon(Icons.psychology_outlined, size: 14),
              label: const Text(
                'ML & SHAP State Analysis…',
                style: TextStyle(fontSize: 12),
              ),
              style: OutlinedButton.styleFrom(
                foregroundColor: CcsTheme.resolve(_accentPurple),
                side: BorderSide(color: CcsTheme.resolve(_accentPurple.withValues(alpha: 0.5), border: true)),
                padding: const EdgeInsets.symmetric(vertical: 9),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _progressBar() => ProcessingProgress(
    progress: _progress,
    loading: _loadingRecording,
    stopping: _stopRequested,
    message: _loadingRecording
        ? _loadingMessage
        : (_logs.isEmpty ? 'Preparing…' : _logs.last),
    onCancel: _cancel,
  );

  // ══════════════════════════════════════════════════════════════════════
  //  Shared option panels — used identically by both modes
  // ══════════════════════════════════════════════════════════════════════

  Widget _preparationSection(
    String title,
    String summary,
    List<Widget> children, {
    bool open = false,
  }) => ExpansionTile(
    key: ValueKey('prep-$title'),
    initiallyExpanded: open,
    tilePadding: EdgeInsets.zero,
    childrenPadding: const EdgeInsets.only(bottom: 8),
    title: Text(
      title,
      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
    ),
    subtitle: Text(
      summary,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style:  TextStyle(fontSize: 11, color: CcsTheme.resolve(_textMuted)),
    ),
    children: children,
  );

  Widget _compactCleaner(
    String label,
    String value,
    List<(String, String)> choices,
    void Function(String) update,
    String help, {
    String? section,
  }) => Row(
    children: [
      Expanded(
        child: Tooltip(
          message: help,
          child: DropdownButtonFormField<String>(
            key: ValueKey('$label-$value'),
            initialValue: value,
            isExpanded: true,
            decoration: InputDecoration(labelText: label, isDense: true),
            items: [
              for (final choice in choices)
                DropdownMenuItem(
                  value: choice.$1,
                  child: Text(choice.$2, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: _running ? null : (v) => setState(() => update(v!)),
          ),
        ),
      ),
      IconButton(
        tooltip: help,
        icon: const Icon(Icons.help_outline, size: 16),
        onPressed: () => showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(label),
            content: Text(help),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Close'),
              ),
            ],
          ),
        ),
      ),
      if (section != null)
        IconButton(
          tooltip: '$label parameters',
          icon: const Icon(Icons.tune, size: 17),
          onPressed: _running
              ? null
              : () async {
                  await showProcessingSettings(
                    context,
                    _cfg,
                    'Preprocessing',
                    section: section,
                    availableChannels: _referenceCandidates,
                  );
                  if (mounted) setState(() {});
                },
        ),
    ],
  );

  Widget _buildPreprocessingOptions() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Step 1: Channel mapping & Montage
        _preparationSection(
          '1. Channel setup & montage',
          _batchChannels == null
              ? (_cfg.batchChannelPolicy == 'common_only' &&
                        _batchChannelAudit != null
                    ? 'Common channels only (${_batchChannelAudit!.commonChannels.length})'
                    : 'Default recording montage')
              : '${_batchChannels!.names.values.where((n) => n.isNotEmpty).length} channels mapped',
          [
             Text(
              'Clean and standardize channel names to 10-05 (T3→T7, T4→T8, T5→P7, T6→P8, M1→TP9, M2→TP10) or EGI HydroCel 128/256 geodesic locations.',
              style: TextStyle(color: CcsTheme.resolve(_textMuted), fontSize: 11),
            ),
            if (_batchMaximized && _activeBatchFiles.isNotEmpty) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: CcsTheme.resolve(_bgColor, background: true),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: _borderColor),
                ),
                child: _batchChannelAuditLoading
                    ? const Row(
                        children: [
                          SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Scanning channels across batch files…',
                              style: TextStyle(fontSize: 11),
                            ),
                          ),
                        ],
                      )
                    : _batchChannelAudit == null
                    ? Row(
                        children: [
                          const Expanded(
                            child: Text(
                              'Scan batch files to inspect channel consistency.',
                              style: TextStyle(fontSize: 11),
                            ),
                          ),
                          TextButton.icon(
                            onPressed: _running
                                ? null
                                : () => _refreshBatchChannelAudit(force: true),
                            icon: const Icon(Icons.radar, size: 14),
                            label: const Text('Scan channels', style: TextStyle(fontSize: 11)),
                          ),
                        ],
                      )
                    : Builder(
                        builder: (_) {
                          final audit = _batchChannelAudit!;
                          final ok = audit.allSameChannelCount &&
                              audit.allSameLabels &&
                              audit.allSameSampleRate;
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    ok
                                        ? Icons.verified_outlined
                                        : Icons.warning_amber_rounded,
                                    size: 15,
                                    color: CcsTheme.resolve(
                                      ok ? _accentGreen : _accentAmber,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      ok
                                          ? 'All ${audit.validFileCount} files match (${audit.commonChannels.length} ch)'
                                          : 'Channel differences across ${audit.validFileCount} files: '
                                            '${audit.commonChannels.length} common · '
                                            '${audit.uncommonChannels.length} uncommon',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: CcsTheme.resolve(
                                          ok ? _accentGreen : _accentAmber,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              if (audit.randomTemplate != null) ...[
                                const SizedBox(height: 3),
                                Text(
                                  'Loaded from random file: ${audit.randomTemplate!.fileName} '
                                  '(${audit.randomTemplate!.channelCount} ch, '
                                  '${audit.randomTemplate!.sampleRateHz.toStringAsFixed(1)} Hz)',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    color: CcsTheme.resolve(_textMuted),
                                  ),
                                ),
                              ],
                              const SizedBox(height: 6),
                              Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                children: [
                                  OutlinedButton.icon(
                                    onPressed: _running
                                        ? null
                                        : () => _refreshBatchChannelAudit(
                                            shuffleRandom: true,
                                            force: true,
                                          ),
                                    icon: const Icon(Icons.shuffle, size: 13),
                                    label: const Text(
                                      'Random file',
                                      style: TextStyle(fontSize: 10.5),
                                    ),
                                  ),
                                  OutlinedButton.icon(
                                    onPressed: _running
                                        ? null
                                        : _showBatchChannelAuditDialog,
                                    icon: const Icon(Icons.fact_check_outlined, size: 13),
                                    label: const Text(
                                      'Inspect audit…',
                                      style: TextStyle(fontSize: 10.5),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          );
                        },
                      ),
              ),
            ],
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                FilledButton.icon(
                  onPressed: _running ? null : _editBatchChannels,
                  icon: const Icon(Icons.tune, size: 15),
                  label: Text(
                    _batchChannels == null
                        ? 'Interactive Montage & Channel Mapping…'
                        : 'Edit Channel Mapping (${_batchChannels!.names.values.where((n) => n.isNotEmpty).length} mapped)…',
                  ),
                  style: FilledButton.styleFrom(
                    backgroundColor: CcsTheme.resolve(_accentPurple, background: true),
                    foregroundColor: CcsTheme.resolve(Colors.white),
                  ),
                ),
                if (_batchChannels != null)
                  OutlinedButton.icon(
                    onPressed: _running
                        ? null
                        : () => setState(() {
                            _batchChannels = null;
                            _cfg.batchChannelMapping = {};
                            _cfg.batchChannelByIndex = {};
                          }),
                    icon: const Icon(Icons.restart_alt, size: 14),
                    label: const Text('Reset mapping'),
                  ),
              ],
            ),
            if ((_directInput ?? _raw ?? _activeRecording) != null) ...[
              const SizedBox(height: 8),
              _channelHeadmapPreview(
                (_directInput ?? _raw ?? _activeRecording)!.labels
                    .where(_channels.isEeg)
                    .toList(),
                height: 140,
              ),
            ] else if (_batchMaximized && _channels.labels.isNotEmpty) ...[
              const SizedBox(height: 8),
              _channelHeadmapPreview(
                _channels.eegChannels,
                height: 140,
              ),
            ],
            const SizedBox(height: 6),
            _buildChannelsCard(),
            if (_batchChannels != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '✓ ${_batchChannels!.names.values.where((n) => n.isNotEmpty).length} EEG channels selected; mapping applies before referencing and cleaning.',
                  style:  TextStyle(color: CcsTheme.resolve(_accentGreen), fontSize: 11),
                ),
              ),
            if ((_directInput ?? _raw) != null &&
                _unlocatedChannels((_directInput ?? _raw)!).isNotEmpty) ...[
              const SizedBox(height: 8),
              Builder(
                builder: (_) {
                  final rec = (_directInput ?? _raw)!;
                  final unloc = _unlocatedChannels(rec);
                  return Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: CcsTheme.resolve(CcsTheme.accentAmber.withValues(alpha: 0.1), background: true),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: CcsTheme.accentAmber.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '⚠ ${unloc.length} non-EEG / unlocated channel(s): ${unloc.join(', ')}',
                          style:  TextStyle(
                            color: CcsTheme.resolve(CcsTheme.accentAmber),
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        OutlinedButton.icon(
                          onPressed: _running
                              ? null
                              : () async {
                                  final unlocSet = unloc.toSet();
                                  final net = detectMontageNet(rec.labels);
                                  final mapping = BatchChannels({
                                    for (final l in rec.labels)
                                      l: unlocSet.contains(l)
                                          ? ''
                                          : suggestedEegName(l, net: net),
                                  });
                                  setState(() => _batchChannels = mapping);
                                  await _applyChannelMappingToActiveRecording(
                                    mapping,
                                  );
                                },
                          icon: const Icon(Icons.cleaning_services, size: 14),
                          label: Text(
                            'Remove ${unloc.join(', ')}',
                            style: const TextStyle(fontSize: 11),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ],
          ],
          open: false,
        ),

        if (!_batchMaximized)
          Padding(
            padding: const EdgeInsets.only(top: 6, bottom: 4),
            child: Wrap(
              spacing: 6,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: CcsTheme.resolve(_accentBlue.withValues(alpha: 0.12), background: true),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: _accentBlue.withValues(alpha: 0.3)),
                  ),
                  child: Text(
                    '${_appliedPreviewSteps.length} applied · ${_stepSelection.length} selected',
                    style:  TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: CcsTheme.resolve(_accentBlue),
                    ),
                  ),
                ),
                ActionChip(
                  visualDensity: VisualDensity.compact,
                  label: const Text('Standard (5)', style: TextStyle(fontSize: 11)),
                  tooltip: 'Resample, Filter, Bad channels, Interpolate, Common average reference',
                  onPressed: _running
                      ? null
                      : () => setState(() {
                          _cfg
                            ..downsample = true
                            ..filter = true
                            ..badChannels = true
                            ..interpolate = true
                            ..referenceMode = 'average'
                            ..icaMethod = 'none'
                            ..asrMode = 'off'
                            ..muscleMethod = 'none'
                            ..gedai = false;
                          _stepSelection
                            ..clear()
                            ..addAll([
                              'resample',
                              'filter',
                              'badchannels',
                              'interpolate',
                              'reference',
                            ]);
                        }),
                ),
                ActionChip(
                  visualDensity: VisualDensity.compact,
                  label: const Text('Full (ICA+ASR)', style: TextStyle(fontSize: 11)),
                  tooltip: 'Standard 5 steps + ICA + ASR',
                  onPressed: _running
                      ? null
                      : () => setState(() {
                          _cfg
                            ..downsample = true
                            ..filter = true
                            ..badChannels = true
                            ..interpolate = true
                            ..referenceMode = 'average'
                            ..icaMethod = 'runica'
                            ..asrMode = 'correct'
                            ..muscleMethod = 'none'
                            ..gedai = false;
                          _stepSelection
                            ..clear()
                            ..addAll([
                              'resample',
                              'filter',
                              'badchannels',
                              'ica',
                              'asr',
                              'interpolate',
                              'reference',
                            ]);
                        }),
                ),
              ],
            ),
          ),
        if (!_batchMaximized)
           Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text(
              'Apply steps to review their effect. Finalise saves the exact displayed signal as your analysis copy; it reuses the cache and never repeats cleaning. Following steps use that saved copy. Changing applied steps requires finalising the new signal.',
              style: TextStyle(fontSize: 11, color: CcsTheme.resolve(_textMuted)),
            ),
          ),
        if (!_batchMaximized)
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              TextButton.icon(
                onPressed: _running || _previewSession == null
                    ? null
                    : () async {
                        final session = _previewSession!;
                        setState(() {
                          _interactivePreview = session.baseline;
                          _preprocessed = null;
                          _finalizedPreview = null;
                          _directInput = null;
                          _source = null;
                          _sourceInput = null;
                          _appliedPreviewSteps.clear();
                          _stepSelection.clear();
                        });
                        try {
                          await session.selectOriginal();
                        } catch (e) {
                          _log('Could not remember original selection: $e');
                        }
                      },
                icon: const Icon(Icons.restore),
                label: const Text('Original input'),
              ),
              TextButton.icon(
                onPressed: _running || _raw == null
                    ? null
                    : () => _restoreInteractivePreview(_raw!, resume: true),
                icon: const Icon(Icons.history),
                label: const Text('Resume cached preview'),
              ),
              FilledButton.icon(
                onPressed: _running ||
                        (_stepSelection.isEmpty && _appliedPreviewSteps.isEmpty) ||
                        (_raw ?? _activeRecording) == null
                    ? null
                    : _applySelectedPreviewSteps,
                icon: const Icon(Icons.play_arrow),
                label: Text('Apply selected (${_stepSelection.length})'),
              ),
              TextButton(
                onPressed: _running
                    ? null
                    : () => setState(() {
                        if (_stepSelection.length == _stepOrder.length) {
                          _stepSelection.clear();
                        } else {
                          _stepSelection.addAll(_stepOrder);
                        }
                      }),
                child: Text(
                  _stepSelection.length == _stepOrder.length ? 'Select none' : 'Select all',
                ),
              ),
              OutlinedButton.icon(
                onPressed: _running || _appliedPreviewSteps.isEmpty
                    ? null
                    : _saveInteractivePreview,
                icon: const Icon(Icons.save_outlined),
                label: const Text('Save displayed signal…'),
              ),
              OutlinedButton.icon(
                onPressed:
                    _running ||
                        (_activeRecording?.provenance['summary'] is! Map)
                    ? null
                    : () => showSinglePreprocessingOutcomeDialog(
                        context,
                        PreprocessingOutcomeEntry.fromRecording(
                          _activeRecording!,
                          sourceInputPath: _raw?.path,
                        ),
                      ),
                icon: const Icon(Icons.fact_check_outlined),
                label: const Text('Outcome Log…'),
              ),
            ],
          ),
        if (!_batchMaximized && _previewSession?.cachePath != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Tooltip(
              message: _previewSession!.cachePath!,
              child: TextButton.icon(
                onPressed: () => Process.run(
                  Platform.isWindows
                      ? 'explorer.exe'
                      : Platform.isMacOS
                      ? 'open'
                      : 'xdg-open',
                  [_previewSession!.cachePath!],
                ),
                icon: const Icon(Icons.folder_outlined, size: 16),
                label: const Text(
                  'Preprocessing cache · Show folder',
                  style: TextStyle(fontSize: 11),
                ),
              ),
            ),
          ),
        if (!_batchMaximized)
          CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            value: _keepPreprocessingCache,
            title: const Text(
              'Keep cache after closing',
              style: TextStyle(fontSize: 12),
            ),
            subtitle: const Text(
              'Off: remove temporary previews on close. Save a finalised analysis file to keep the result.',
              style: TextStyle(fontSize: 11),
            ),
            onChanged: _running
                ? null
                : (v) => setState(() => _keepPreprocessingCache = v ?? false),
          ),
        OutlinedButton.icon(
          onPressed: _running
              ? null
              : () async {
                  if (!await _confirmLeaveRecording() || !mounted) return;
                  final path = await FilePicker.getDirectoryPath(
                    dialogTitle:
                        'Choose preprocessing working folder (drive with free space)',
                  );
                  if (path == null) return;
                  await RecordingStorage.setWorkingDirectory(path);
                  _resetInteractivePreview();
                  if (_raw != null) await _restoreInteractivePreview(_raw!);
                  if (mounted) setState(() {});
                },
          icon: const Icon(Icons.storage),
          label: Text(
            RecordingStorage.workingDirectory == null
                ? 'Working folder: beside output (change…)'
                : 'Working folder: ${RecordingStorage.workingDirectory}',
          ),
        ),
        if (RecordingStorage.workingDirectory != null)
          TextButton(
            onPressed: _running
                ? null
                : () async {
                    if (!await _confirmLeaveRecording() || !mounted) return;
                    await RecordingStorage.setWorkingDirectory(null);
                    _resetInteractivePreview();
                    if (_raw != null) await _restoreInteractivePreview(_raw!);
                    if (mounted) setState(() {});
                  },
            child: const Text('Use output drive for temporary files'),
          ),
        _previewStep(
          'resample',
          'Resample',
          '${_cfg.downsampleFreq} Hz',
          {'downsample': true, 'downsample_freq': _cfg.downsampleFreq},
          [
            _field(_preDownsample, 'Target rate', suffix: 'Hz'),
          ],
        ),
        _previewStep(
          'filter',
          'Bandpass + notch filter',
          '${_cfg.lowHz > 0 ? _cfg.lowHz : 'off'}–${_cfg.highHz > 0 ? _cfg.highHz : 'off'} Hz · notch ${_cfg.notchHz > 0 ? _cfg.notchHz : 'off'} Hz',
          {
            for (final k in [
              'filter',
              'low_hz',
              'high_hz',
              'notch_hz',
              'fir_taps',
              'filter_type',
              'iir_order',
              'notch_width_hz',
              'notch_transition_hz',
            ])
              k: k == 'filter'
                  ? true
                  : _cfg.toPreprocessingOptions().toJson()[k],
          },
          [
            Row(
              children: [
                Expanded(child: _field(_preLow, 'High-pass')),
                const SizedBox(width: 6),
                Expanded(child: _field(_preHigh, 'Low-pass')),
                const SizedBox(width: 6),
                Expanded(child: _field(_preNotch, 'Notch')),
              ],
            ),
          ],
        ),
        _previewStep(
          'badchannels',
          'Detect bad channels',
          _cfg.manualBadChannels.isEmpty
              ? 'Flatline, correlation and line noise'
              : 'Auto + ${_cfg.manualBadChannels.length} manual (${_cfg.manualBadChannels.join(", ")})',
          {
            'badchannel': true,
            'bad_variance_ratio': _cfg
                .toPreprocessingOptions()
                .badVarianceRatio,
            'manual_bad_channels': List<String>.from(_cfg.manualBadChannels),
          },
          [
            const Text(
              'Detection identifies exclusions (auto + manual). Enable interpolation to reconstruct excluded channels.',
              style: TextStyle(fontSize: 11),
            ),
            const SizedBox(height: 6),
            Builder(
              builder: (ctx) {
                final autoBad = ((_activeRecording?.provenance['summary']
                            as Map?)?['bad_channels'] as List?)
                        ?.cast<String>() ??
                    const <String>[];
                final avail = _activeRecording?.labels ??
                    (_batchPrepFiles.isNotEmpty
                        ? _channels.labels
                        : const <String>[]);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: CcsTheme.resolve(_panelColor, background: true),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: _borderColor),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                           Text(
                            'Bad Channel Table (Auto & Manual)',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: CcsTheme.resolve(_textColor),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Auto detected: ${autoBad.isEmpty ? "None" : autoBad.join(", ")}',
                            style:  TextStyle(
                              fontSize: 11,
                              color: CcsTheme.resolve(_accentAmber),
                            ),
                          ),
                          Text(
                            'Manual rejected: ${_cfg.manualBadChannels.isEmpty ? "None" : _cfg.manualBadChannels.join(", ")}',
                            style:  TextStyle(
                              fontSize: 11,
                              color: CcsTheme.resolve(CcsTheme.accentRed),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 6),
                    if (avail.isNotEmpty)
                      Wrap(
                        spacing: 4,
                        runSpacing: 4,
                        children: [
                          for (final ch in avail)
                            FilterChip(
                              label: Text(ch, style: const TextStyle(fontSize: 10)),
                              selected: _cfg.manualBadChannels.any(
                                (b) => b.toUpperCase() == ch.toUpperCase(),
                              ),
                              selectedColor: CcsTheme.resolve(Colors.redAccent.withValues(alpha: 0.35), background: true),
                              visualDensity: VisualDensity.compact,
                              onSelected: (sel) => setState(() {
                                _cfg.manualBadChannels.removeWhere(
                                  (b) => b.toUpperCase() == ch.toUpperCase(),
                                );
                                if (sel) _cfg.manualBadChannels.add(ch);
                              }),
                            ),
                        ],
                      ),
                    const SizedBox(height: 6),
                    TextFormField(
                      key: ValueKey('manual-bad-${_cfg.manualBadChannels.join(",")}'),
                      initialValue: _cfg.manualBadChannels.join(', '),
                      decoration: const InputDecoration(
                        labelText: 'Manual reject channels (batch/comma-separated)',
                        hintText: 'e.g. T7, P8, Cz',
                        isDense: true,
                      ),
                      style: const TextStyle(fontSize: 11),
                      onFieldSubmitted: (v) => setState(() {
                        _cfg.manualBadChannels = v
                            .split(',')
                            .map((s) => s.trim())
                            .where((s) => s.isNotEmpty)
                            .toList();
                      }),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
        _previewStep(
          'ica',
          'ICA / ICLabel',
          _cfg.icaMethod == 'none'
              ? 'Choose a method to review components'
              : _cfg.icaMethod,
          _interactiveIcaSettings,
          [
            _compactCleaner(
              'ICA / ICLabel',
              _cfg.icaMethod,
              const [
                ('none', 'Off'),
                ('runica', 'Infomax'),
                ('picard', 'Picard'),
              ],
              (v) => _cfg.icaMethod = v,
              'Eye/ECG ICA followed by general artifact ICA. Component maps, traces and ICLabel scores are retained for review.',
              section: 'ICA',
            ),
            _check(
              'ASR on ICA fit copy only',
              _cfg.icaFitAsr,
              (v) => _cfg.icaFitAsr = v,
            ),
            DropdownButtonFormField<double>(
              key: ValueKey('eye-floor-${_cfg.icaBlinkThresholdFloor}'),
              initialValue: _cfg.icaBlinkThresholdFloor,
              decoration: const InputDecoration(
                labelText: 'Eye / ECG probability floor',
              ),
              items: [
                for (final v in ({
                  .4,
                  .5,
                  .6,
                  .7,
                  .8,
                  .9,
                  _cfg.icaBlinkThresholdFloor,
                }.toList()..sort()))
                  DropdownMenuItem(
                    value: v,
                    child: Text('${(100 * v).toStringAsFixed(0)}%'),
                  ),
              ],
              onChanged: _running
                  ? null
                  : (v) => setState(() => _cfg.icaBlinkThresholdFloor = v!),
            ),
            const Text(
              'Lower thresholds remove less certain components. Review the head map, trace and Brain score before keeping the result.',
              style: TextStyle(fontSize: 11),
            ),
            if (_activeRecording != null &&
                _appliedPreviewSteps.containsKey('ica')) ...[
              icaOcularDiagnostic(_activeRecording!),
              if ((icaReviewReport(_activeRecording!)['blink_stage']
                          as Map?)?['ran'] ==
                      true &&
                  (((icaReviewReport(_activeRecording!)['blink_stage']
                                  as Map)['removed']
                              as List?) ??
                          [])
                      .isEmpty &&
                  _cfg.icaBlinkThresholdFloor > .5)
                OutlinedButton(
                  onPressed: _running
                      ? null
                      : () async {
                          setState(() => _cfg.icaBlinkThresholdFloor = .5);
                          await _togglePreviewStep(
                            'ica',
                            _interactiveIcaSettings,
                          );
                        },
                  child: const Text('Compare with 50% Eye threshold'),
                ),
            ],
            if (_activeRecording != null)
              OutlinedButton.icon(
                onPressed: () => showIcaReview(context, _activeRecording!),
                icon: const Icon(Icons.grid_view),
                label: const Text('Browse components & ICLabel…'),
              ),
          ],
        ),
        _previewStep(
          'muscle',
          'Muscle / motion cleaning',
          _cfg.muscleMethod,
          {
            for (final k in [
              'muscle_method',
              'bsscca_n_remove',
              'icc_threshold',
              'wica_levels',
            ])
              k: k == 'muscle_method' && _cfg.muscleMethod == 'none'
                  ? 'bss_cca'
                  : _cfg.toPreprocessingOptions().toJson()[k],
          },
          [
            _compactCleaner(
              'Muscle method',
              _cfg.muscleMethod,
              const [
                ('none', 'Off'),
                ('bss_cca', 'BSS CCA'),
                ('icanclean', 'iCanClean'),
                ('wica', 'Wavelet ICA'),
              ],
              (v) => _cfg.muscleMethod = v,
              'Additional muscle and motion artifact cleaning.',
            ),
          ],
        ),
        _previewStep(
          'asr',
          'ASR on output',
          _cfg.asrMode,
          {
            for (final e in _cfg.toPreprocessingOptions().toJson().entries)
              if (e.key.startsWith('asr_'))
                e.key: e.key == 'asr_mode' && e.value == 'off'
                    ? 'correct'
                    : e.value,
          },
          [
            _compactCleaner(
              'ASR on output',
              _cfg.asrMode,
              const [
                ('off', 'Off'),
                ('correct', 'Reconstruct bursts'),
                ('reject', 'Remove burst samples'),
              ],
              (v) => _cfg.asrMode = v,
              'Requires continuous EEG. Reject mode changes the time axis; reconstruct preserves it.',
            ),
          ],
        ),
        _previewStep(
          'gedai',
          'GEDAI',
          'Strength ${_cfg.gedaiThreshold}',
          {
            'gedai': true,
            'gedai_threshold': _cfg.gedaiThreshold,
            'gedai_epoch_seconds': _cfg.gedaiEpochSeconds,
          },
          [
            DropdownButtonFormField<String>(
              key: ValueKey('gedai-mode-${_cfg.gedaiThreshold}'),
              initialValue: const [
                'auto-',
                'auto',
                'auto+',
                '1.0',
                '2.0',
                '3.0',
                '6.0',
                '9.0',
                '12.0',
              ].contains(_cfg.gedaiThreshold)
                  ? _cfg.gedaiThreshold
                  : 'custom',
              decoration: const InputDecoration(labelText: 'GEDAI strength'),
              items: const [
                DropdownMenuItem(value: 'auto-', child: Text('Gentle (auto- · opt noise=6, fallback 9)')),
                DropdownMenuItem(value: 'auto', child: Text('Standard (auto · opt noise=3, fallback 6)')),
                DropdownMenuItem(value: 'auto+', child: Text('Strong (auto+ · opt noise=1, fallback 3)')),
                DropdownMenuItem(value: '1.0', child: Text('GEVD threshold: 1.0 (very strong)')),
                DropdownMenuItem(value: '2.0', child: Text('GEVD threshold: 2.0 (strong)')),
                DropdownMenuItem(value: '3.0', child: Text('GEVD threshold: 3.0 (auto+ fallback)')),
                DropdownMenuItem(value: '6.0', child: Text('GEVD threshold: 6.0 (auto fallback)')),
                DropdownMenuItem(value: '9.0', child: Text('GEVD threshold: 9.0 (auto- fallback)')),
                DropdownMenuItem(value: '12.0', child: Text('GEVD threshold: 12.0 (very gentle)')),
                DropdownMenuItem(
                  value: 'custom',
                  child: Text('Custom numeric (0–12)…'),
                ),
              ],
              onChanged: _running
                  ? null
                  : (v) => _gedaiThreshold.text = v == 'custom' ? '4.5' : v!,
            ),
            if (!['auto-', 'auto', 'auto+'].contains(_cfg.gedaiThreshold))
              _field(_gedaiThreshold, 'GEVD threshold (0–12; lower = stronger)'),
            const Text(
              'Gentle broadband pass; input reference restored before the requested re-reference step.',
              style: TextStyle(fontSize: 11),
            ),
            if (_activeRecording?.provenance['summary'] is Map &&
                ((_activeRecording!.provenance['summary']
                            as Map)['gedai_quality']
                        as Map?)?['median_alpha_power_ratio_common_average']
                    is num)
              Text(
                'Median 8–13 Hz power retained: ${(((_activeRecording!.provenance['summary'] as Map)['gedai_quality']['median_alpha_power_ratio_common_average'] as num) * 100).toStringAsFixed(1)}% · matched common-average reference',
                style: const TextStyle(fontSize: 11),
              ),
          ],
        ),
        _previewStep(
          'interpolate',
          'Bad channel interpolation',
          _cfg.interpolateRequireSurround
              ? 'Spherical spline (surround-aware)'
              : 'Spherical spline (all bad ch)',
          {
            'interpolate': true,
            'interpolate_require_surround': _cfg.interpolateRequireSurround,
            'interpolate_min_neighbors': _cfg.interpolateMinNeighbors,
            'interpolate_max_angle_deg': _cfg.interpolateMaxAngleDeg,
            'interpolate_max_gap_deg': _cfg.interpolateMaxGapDeg,
          },
          [
            const Text(
              'Reconstructs detected bad channels after artifact cleaning. Apply bad channel detection first.',
              style: TextStyle(fontSize: 11),
            ),
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text(
                'Require electrode surround support',
                style: TextStyle(fontSize: 12),
              ),
              subtitle: Text(
                'Skip edge/isolated electrodes lacking ≥${_cfg.interpolateMinNeighbors} good neighbors within ${_cfg.interpolateMaxAngleDeg.round()}° (max gap ≤${_cfg.interpolateMaxGapDeg.round()}°)',
                style: const TextStyle(fontSize: 10.5),
              ),
              value: _cfg.interpolateRequireSurround,
              onChanged: _running
                  ? null
                  : (v) => setState(
                      () => _cfg.interpolateRequireSurround = v ?? true,
                    ),
              controlAffinity: ListTileControlAffinity.leading,
            ),
          ],
        ),
        _previewStep(
          'reference',
          'Re-reference',
          _cfg.referenceMode,
          {
            'reference_mode': _cfg.referenceMode == 'none'
                ? 'average'
                : _cfg.referenceMode,
            'reference_channels': _cfg.referenceChannels,
          },
          [
            _compactCleaner(
              'Output reference',
              _cfg.referenceMode,
              const [
                ('none', 'Keep existing'),
                ('average', 'Common average'),
                ('channels', 'Selected electrodes'),
              ],
              (v) => _cfg.referenceMode = v,
              'Final reference after artifact cleaning and interpolation.',
            ),
            if (_cfg.referenceMode == 'channels')
              ReferenceChannelPicker(
                channels:
                    (_previewSession?.baseline.labels ??
                            _raw?.labels ??
                            _activeRecording?.labels ??
                            [])
                        .where((s) => !_channels.nonEegChannels.contains(s))
                        .toList(),
                selected: _cfg.referenceChannels,
                onChanged: (v) => setState(() => _cfg.referenceChannels = v),
              ),
          ],
        ),

        _preparationSection(
          'Physiological event extraction (pre-cleaning)',
          _cfg.extractPhysioEvents
              ? 'Enabled before cleaning (blinks, EOG, EMG, ECG)'
              : 'Off (or run interactively from Viewer)',
          [
            _check(
              'Extract blinks, eye movements, EMG surges & ECG before cleaning',
              _cfg.extractPhysioEvents,
              (v) => _cfg.extractPhysioEvents = v,
            ),
            if (_cfg.extractPhysioEvents) ...[
              _check(
                'Eye blinks (VEOG / frontal)',
                _cfg.physioDetectBlinks,
                (v) => _cfg.physioDetectBlinks = v,
              ),
              _check(
                'Eye movements / horizontal saccades',
                _cfg.physioDetectEyeMovements,
                (v) => _cfg.physioDetectEyeMovements = v,
              ),
              _check(
                'EMG surges (muscle tension / cognitive strain)',
                _cfg.physioDetectEmgSurges,
                (v) => _cfg.physioDetectEmgSurges = v,
              ),
              _check(
                'ECG R-peaks (Heartbeat-Evoked Potential / HEP)',
                _cfg.physioDetectEcg,
                (v) => _cfg.physioDetectEcg = v,
              ),
              _check(
                'High-amplitude artifact bursts',
                _cfg.physioDetectArtifactBursts,
                (v) => _cfg.physioDetectArtifactBursts = v,
              ),
            ],
            if (!_batchMaximized && (_raw ?? _activeRecording) != null)
              OutlinedButton.icon(
                onPressed: _running
                    ? null
                    : () => _openPhysioEventsDialog(_raw ?? _activeRecording),
                icon: const Icon(Icons.bolt, size: 15),
                label: const Text('Extract / Tune Events on Raw…'),
              ),
          ],
          open: false,
        ),

        // Step 6: Saved output structure
        if (_presetKey != 'erp')
          _preparationSection(
            '6. Saved output data structure',
            _usesExistingEpochs
                ? 'Preserve existing epochs'
                : _cfg.stimEpochs
                ? 'Event trials · ${_cfg.stimMarkerGroups.length} groups'
                : _cfg.epochBeforeGedai
                ? 'Fixed windows · ${_cfg.preprocessingEpochSeconds}s'
                : 'Continuous cleaned EEG',
            [_buildSavedOutputOptions()],
            open: false,
          ),

        _preparationSection(
          'Advanced settings & protocols',
          'Source localization, export formats & additional parameters',
          [
            _check(
              'Also run source localisation',
              _cfg.sourceLocalization,
              (v) => _cfg.sourceLocalization = v,
            ),
            _buildDetailedPreprocessingOptions(),
          ],
        ),
      ],
    );
  }

  Widget _buildSavedOutputOptions() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (_batchMaximized && _batchPrepFiles.isNotEmpty)
        TextButton.icon(
          onPressed: _running ? null : () => _inspectEpochInput(),
          icon: const Icon(Icons.find_in_page, size: 16),
          label: const Text('Inspect input structure…'),
        ),
      if (_usesExistingEpochs)
        const Text(
          'Existing epochs are preserved. Open the original continuous recording to create new windows.',
        ),
      if (!_usesExistingEpochs)
        const Padding(
          padding: EdgeInsets.only(bottom: 8),
          child: Text(
            'Choose where to create epochs. Feature Extraction will reuse saved trials.',
          ),
        ),
      if (!_usesExistingEpochs && _presetKey != 'erp')
        DropdownButtonFormField<String>(
          initialValue: _cfg.stimEpochs
              ? 'events'
              : _cfg.epochBeforeGedai
              ? 'fixed'
              : 'continuous',
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Saved data structure'),
          items: const [
            DropdownMenuItem(
              value: 'continuous',
              child: Text('Continuous recording'),
            ),
            DropdownMenuItem(
              value: 'events',
              child: Text('Event-based trials (ERP)'),
            ),
            DropdownMenuItem(
              value: 'fixed',
              child: Text('Fixed-length windows'),
            ),
          ],
          onChanged: _running
              ? null
              : (v) => setState(() {
                  _cfg.stimEpochs = v == 'events';
                  _cfg.epochBeforeGedai = v == 'fixed';
                }),
        ),
      if (!_usesExistingEpochs && _presetKey != 'erp' && _cfg.stimEpochs) ...[
        Text(
          '${_cfg.stimMarkerGroups.length} condition groups · ${_cfg.stimTmin} to ${_cfg.stimTmax} s',
        ),
        OutlinedButton.icon(
          onPressed:
              _running ||
                  (_batchMaximized
                      ? _batchPrepFiles.isEmpty
                      : _activeRecording == null)
              ? null
              : () => _inspectEpochInput(),
          icon: const Icon(Icons.edit),
          label: const Text('Define events & condition groups…'),
        ),
      ],
      if (!_usesExistingEpochs &&
          _presetKey != 'erp' &&
          !_cfg.stimEpochs &&
          _cfg.epochBeforeGedai) ...[
        _field(
          _prepWindow,
          'Fixed window length',
          suffix: 's',
          helper:
              'Feature Extraction reuses these windows; optional subepochs stay within each window.',
        ),
        _field(_prepOverlap, 'Fixed window overlap', suffix: 's'),
      ],
    ],
  );

  Widget _buildDetailedPreprocessingOptions() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          TextButton.icon(
            onPressed: _running ? null : _loadPreprocessingPipeline,
            icon: const Icon(Icons.folder_open, size: 16),
            label: const Text('Load preprocessing protocol…'),
          ),
          TextButton.icon(
            onPressed: _running ? null : _savePreprocessingPipeline,
            icon: const Icon(Icons.save_outlined, size: 16),
            label: const Text('Save preprocessing protocol…'),
          ),
        ],
      ),
      ProtocolTools(
        config: _cfg,
        beforeSave: () {
          _syncConfigFromControllers();
          _syncChannelsToConfig();
        },
        onChanged: () => setState(() {
          _syncControllersFromConfig();
          _applyConfigChannelsToState();
        }),
      ),
      TextButton.icon(
        icon: const Icon(Icons.tune, size: 17),
        label: const Text('Additional processing parameters'),
        onPressed: _running
            ? null
            : () async {
                await showProcessingSettings(
                  context,
                  _cfg,
                  'Preprocessing',
                  availableChannels: _referenceCandidates,
                );
                if (mounted) setState(() {});
              },
      ),
    ],
  );

  Widget _buildEpochingOptions() {
    final isStage1Epoched =
        !_batchPreprocessedInput &&
        _batchFeatUsePrep &&
        (_cfg.stimEpochs || _cfg.epochBeforeGedai);
    final isEpochedInput = _featureInputEpoched || isStage1Epoched;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _subLabel(isEpochedInput ? 'SAVED EPOCHS' : 'ANALYSIS WINDOWS'),
        const SizedBox(height: 6),
        if (isStage1Epoched) ...[
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: CcsTheme.resolve(_accentGreen.withOpacity(0.08), background: true),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: _accentGreen.withOpacity(0.35)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                 Icon(Icons.link, size: 16, color: CcsTheme.resolve(_accentGreen)),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                       Text(
                        'Inherited Preprocessing Epochs',
                        style: TextStyle(
                          color: CcsTheme.resolve(_accentGreen),
                          fontWeight: FontWeight.bold,
                          fontSize: 11,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _cfg.stimEpochs
                            ? 'Using event-based trials defined in Stage 1 (${_cfg.stimMarkerGroups.length} groups, ${_cfg.stimTmin} to ${_cfg.stimTmax} s). Primary trial boundaries are preserved.'
                            : 'Using fixed-length windows defined in Stage 1 (${_cfg.preprocessingEpochSeconds} s windows, ${_cfg.preprocessingOverlapSeconds} s overlap). Primary boundaries are preserved.',
                        style:  TextStyle(
                          color: CcsTheme.resolve(_textColor),
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          _check(
            'Subdivide saved epochs',
            _cfg.subepochExisting,
            (v) => _cfg.subepochExisting = v,
          ),
          if (_cfg.subepochExisting) ...[
            _field(
              _epoch,
              'Subepoch length (s)',
              suffix: 's',
              helper: _cfg.epochBeforeGedai
                  ? 'Must fit inside ${_cfg.preprocessingEpochSeconds}s window'
                  : 'Must fit inside trial duration',
            ),
            _field(_epochOverlap, 'Subepoch overlap (s)', suffix: 's'),
             Text(
              'Subepochs fit inside each parent epoch; parent event tags and trial boundaries are preserved.',
              style: TextStyle(color: CcsTheme.resolve(_textMuted), fontSize: 11),
            ),
          ],
        ] else if (isEpochedInput) ...[
          const Text(
            'Using saved preprocessing epochs. Event groups and parent boundaries are retained.',
          ),
          _check(
            'Subdivide saved epochs',
            _cfg.subepochExisting,
            (v) => _cfg.subepochExisting = v,
          ),
          if (_cfg.subepochExisting) ...[
            _field(_epoch, 'Subepoch length (s)', suffix: 's'),
          TextField(
            controller: _featureWindows,
            enabled: !_running,
            decoration: const InputDecoration(
              labelText: 'Multiple window lengths (s)',
              hintText: '1, 2, 4, 8, 16',
              helperText: 'Optional. Combines results into one table with a window length column.',
              helperMaxLines: 3,
            ),
          ),
            _field(_epochOverlap, 'Subepoch overlap (s)', suffix: 's'),
            const Text(
              'Subepochs must fit inside each parent epoch; epochs are never joined.',
            ),
          ],
        ] else ...[
          _field(_epoch, 'Epoch length (s)', suffix: 's'),
          TextField(
            controller: _featureWindows,
            enabled: !_running,
            decoration: const InputDecoration(
              labelText: 'Multiple window lengths (s)',
              hintText: '1, 2, 4, 8, 16',
              helperText: 'Optional. Combines results into one table with a window length column.',
              helperMaxLines: 3,
            ),
          ),
          _field(_epochOverlap, 'Epoch overlap (s)', suffix: 's'),
          if (_batchMaximized &&
              (!_batchFeatUsePrep || _batchPreprocessedInput)) ...[
            TextButton(
              onPressed: _running
                  ? null
                  : () => _inspectEpochInput(features: true),
              child: const Text('Inspect saved epochs from a file…'),
            ),
            _check(
              'Subdivide saved epochs',
              _cfg.subepochExisting,
              (v) => _cfg.subepochExisting = v,
            ),
            const Text(
              'Continuous files use these windows. Saved epochs are reused unless subdivision is enabled.',
            ),
          ],
        ],
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text(
            'Recording range (optional)',
            style: TextStyle(fontSize: 12),
          ),
          children: [
            const SizedBox(height: 6),
            DropdownButtonFormField<DurationMode>(
              value: _cfg.mode,
              dropdownColor: CcsTheme.resolve(_cardColor, background: true),
              style:  TextStyle(color: CcsTheme.resolve(_textColor), fontSize: 12),
              decoration: const InputDecoration(labelText: 'Duration mode'),
              items: DurationMode.values
                  .map(
                    (m) => DropdownMenuItem(
                      value: m,
                      child: Text(_durationLabel(m)),
                    ),
                  )
                  .toList(),
              onChanged: _running
                  ? null
                  : (v) => setState(() => _cfg.mode = v!),
            ),
            if (_cfg.mode == DurationMode.interval) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(child: _field(_start, 'Start s')),
                  const SizedBox(width: 8),
                  Expanded(child: _field(_end, 'End s')),
                ],
              ),
            ],
            if (_cfg.mode == DurationMode.bins) ...[
              const SizedBox(height: 6),
              _field(_bin, 'Bin size (s)', suffix: 's'),
            ],
          ],
        ),
      ],
    );
  }

  /// The complete feature family list.
  ///
  /// Both modes render this same widget, which is what guarantees Batch mode
  /// can no longer silently omit the connectivity families the way it did when
  /// it kept its own inline copy of a five-checkbox subset.
  Widget _buildFeatureFamilies({EdgeInsets? padding}) {
    return Padding(
      padding: padding ?? const EdgeInsets.fromLTRB(12, 4, 12, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Align(
            alignment: Alignment.centerRight,
            child: IconButton(
              tooltip: 'Feature extraction parameters',
              icon: const Icon(Icons.settings, size: 18),
              onPressed: _running
                  ? null
                  : () async {
                      await showProcessingSettings(
                        context,
                        _cfg,
                        'Feature Extraction',
                      );
                      if (mounted) setState(() {});
                    },
            ),
          ),

          _subLabel('SPECTRAL'),
          _check('PSD band power', _cfg.psd, (v) => _cfg.psd = v),
          _check(
            'Individual Alpha (IAF, Ind. Alpha & Theta)',
            _cfg.individualAlpha,
            (v) => _cfg.individualAlpha = v,
          ),
          _check(
            'Spectral Ratios (8 band ratios)',
            _cfg.spectralRatios,
            (v) => _cfg.spectralRatios = v,
          ),
          _check('FOOOF / specparam', _cfg.fooof, (v) => _cfg.fooof = v),
          _check('IRASA', _cfg.irasa, (v) => _cfg.irasa = v),
          const SizedBox(height: 6),
          _subLabel('NONLINEAR'),
          _check(
            'Nonlinear dynamics',
            _cfg.nonlinear,
            (v) => _cfg.nonlinear = v,
          ),
          _check('Autocorrelation window (ACW)', _cfg.acw, (v) => _cfg.acw = v),
          _check(
            'DFA (multi-band) / fE:I',
            _cfg.dfaFei,
            (v) => _cfg.dfaFei = v,
          ),
          if (_cfg.dfaFei)
            _check(
              'Short-epoch verification (exploratory)',
              _cfg.dfaFeiShortEpoch,
              (v) {
                _cfg.dfaFeiShortEpoch = v;
                if (v) _dfaWindow.text = '0';
              },
            ),
          if (_cfg.dfaFeiShortEpoch)
            const Text(
              'Short-scale estimates use _short columns; they do not establish long-range correlations.',
            ),
          if (_cfg.dfaFei)
            _field(
              _dfaWindow,
              'DFA / fE:I context (s; 0 = epoch only)',
              suffix: 's',
            ),
          const SizedBox(height: 6),
          ..._connectivityFamilyWidgets(),
          if (!_cfg.anyFeature)
             Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text(
                'Select at least one family.',
                style: TextStyle(color: CcsTheme.resolve(Color(0xFFEF4444)), fontSize: 11),
              ),
            ),
        ],
      ),
    );
  }

  // ── Connectivity feature families ───────────────────────────────────────
  // Each feature owns the parameters that belong to it, placed directly beneath it.
  // Directed (source → target) and undirected (symmetric) measures are separated and tagged.

  List<String> get _connectivityLabels =>
      _activeRecording?.labels ??
      (_batchPrepFiles.isNotEmpty ? _channels.labels : const <String>[]);

  Widget _paramBox(List<Widget> children) => Container(
    width: double.infinity,
    margin: const EdgeInsets.only(left: 14, bottom: 8, top: 2),
    padding: const EdgeInsets.fromLTRB(10, 4, 4, 4),
    decoration: BoxDecoration(
      border: Border(
        left: BorderSide(color: CcsTheme.resolve(_accentGreen.withOpacity(.6), border: true), width: 2),
      ),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    ),
  );

  Widget _hint(String text, {Color color = _textMuted}) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Text(text, style: TextStyle(fontSize: 11, color: CcsTheme.resolve(color))),
  );

  Widget _directionTag(bool directed) => Padding(
    padding: const EdgeInsets.only(left: 28, bottom: 2),
    child: Text(
      directed
          ? 'DIRECTED · source → target, matrix is not symmetric'
          : 'UNDIRECTED · symmetric, no direction',
      style: TextStyle(
        fontSize: 9.5,
        letterSpacing: .4,
        fontWeight: FontWeight.w600,
        color: CcsTheme.resolve(directed ? const Color(0xFFF59E0B) : const Color(0xFF38BDF8)),
      ),
    ),
  );

  static const List<String> _roiPresetNames = [
    'Frontal',
    'Central',
    'Temporal',
    'Parietal',
    'Occipital',
    'Parieto-occipital',
    'Left hemisphere',
    'Right hemisphere',
  ];

  (String, List<String>) _roiPreset(String key, List<String> labels) {
    bool m(String l, String pattern) =>
        RegExp(pattern, caseSensitive: false).hasMatch(l.trim());
    final pattern = switch (key) {
      'Frontal' => r'^(FP|AF|F)[0-9Z]+$',
      'Central' => r'^(C|FC|CP)[0-9Z]+$',
      'Temporal' => r'^(T|FT|TP)[0-9]+$',
      'Parietal' => r'^P[0-9Z]+$',
      'Occipital' => r'^(O|PO)[0-9Z]+$',
      'Parieto-occipital' => r'^(P|PO|O)[0-9Z]+$',
      'Left hemisphere' => r'[13579]$',
      _ => r'[02468]$',
    };
    return (key, [for (final l in labels) if (m(l, pattern)) l]);
  }

  /// Mirrors the engine's built-in default ROIs (connectivity.rs `resolve_rois`).
  (List<String>, List<String>, String, String) _defaultRois(
    List<String> labels,
  ) {
    final seed = [
      for (final l in labels)
        if (l.toUpperCase().startsWith('F') || l.toUpperCase().contains('FRONTAL'))
          l,
    ];
    final target = [
      for (final l in labels)
        if (l.toUpperCase().startsWith('P') ||
            l.toUpperCase().startsWith('O') ||
            l.toUpperCase().contains('PARIETAL') ||
            l.toUpperCase().contains('OCCIPITAL'))
          l,
    ];
    if (seed.isNotEmpty && target.isNotEmpty) {
      return (seed, target, 'Frontal', 'Parieto-occipital');
    }
    final half = labels.length ~/ 2;
    return (
      labels.take(half).toList(),
      labels.skip(half).toList(),
      'First half of channels',
      'Second half of channels',
    );
  }

  Widget _roiPicker({
    required String title,
    required String name,
    required List<String> selected,
    required List<String> shown,
    required void Function(String name, List<String> labels) onChanged,
  }) {
    final labels = _connectivityLabels;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '$title · ${name.isEmpty ? (selected.isEmpty ? "default" : "custom") : name} · ${shown.length} ch',
                style:  TextStyle(fontSize: 12, color: CcsTheme.resolve(_textColor)),
              ),
            ),
            PopupMenuButton<String>(
              tooltip: 'ROI preset',
              icon: const Icon(Icons.auto_awesome, size: 16),
              enabled: !_running && labels.isNotEmpty,
              onSelected: (key) {
                final preset = _roiPreset(key, labels);
                onChanged(preset.$1, preset.$2);
              },
              itemBuilder: (_) => [
                for (final k in _roiPresetNames)
                  PopupMenuItem(value: k, child: Text(k)),
              ],
            ),
            if (selected.isNotEmpty)
              IconButton(
                tooltip: 'Reset to the built-in default ROI',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.restart_alt, size: 16),
                onPressed: _running ? null : () => onChanged('', const []),
              ),
          ],
        ),
        if (labels.isEmpty)
          _hint(
            shown.isEmpty
                ? 'Load a recording to choose channels.'
                : 'Channels: ${shown.join(", ")}',
          )
        else
          Wrap(
            spacing: 4,
            children: [
              for (final l in labels)
                FilterChip(
                  label: Text(l, style: const TextStyle(fontSize: 10)),
                  selected: shown.contains(l),
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  onSelected: _running
                      ? null
                      : (v) {
                          final base = List<String>.from(shown);
                          if (v) {
                            if (!base.contains(l)) base.add(l);
                          } else {
                            base.remove(l);
                          }
                          onChanged('', base);
                        },
                ),
            ],
          ),
      ],
    );
  }

  List<Widget> _connectivityFamilyWidgets() {
    final anySpectral = _cfg.coh || _cfg.plv || _cfg.ciplv || _cfg.pli || _cfg.wpli;
    final anyMultivariate =
        _cfg.mic || _cfg.mim || _cfg.gc || _cfg.gcTr || _cfg.gcContrast;
    final graphSources = _cfg.gcmi ||
        _cfg.transferEntropy ||
        (_cfg.spectralGraph && anySpectral);
    final wantsPairs = _cfg.connectivityOutput != 'graph';
    final wantsGraph = _cfg.connectivityOutput != 'edges';
    void setOutputs({required bool pairs, required bool graph}) {
      if (!pairs && !graph) return; // at least one output is always written
      setState(
        () => _cfg.connectivityOutput = pairs && graph
            ? 'both'
            : (pairs ? 'edges' : 'graph'),
      );
    }

    return [
      _subLabel('SPECTRAL CONNECTIVITY'),
      _hint(
        'Band-limited (theta–gamma), complex Morlet. All five are undirected.',
      ),
      _check('Coherence (COH)', _cfg.coh, (v) => _cfg.coh = v),
      _check('PLV', _cfg.plv, (v) => _cfg.plv = v),
      _check('ciPLV', _cfg.ciplv, (v) => _cfg.ciplv = v),
      _check('PLI', _cfg.pli, (v) => _cfg.pli = v),
      _check('wPLI', _cfg.wpli, (v) => _cfg.wpli = v),
      if (anySpectral) ...[
        _directionTag(false),
        _paramBox([
          _check(
            'Save channel × channel matrices (needed for graph theory)',
            _cfg.spectralGraph,
            (v) => _cfg.spectralGraph = v,
          ),
          _hint(
            _cfg.spectralGraph
                ? 'One matrix per measure and band. The per-channel mean columns are replaced by the pair matrix.'
                : 'Off: only one mean value per channel and band is saved.',
          ),
        ]),
      ],
      const SizedBox(height: 6),
      _subLabel('INFORMATION THEORY · broadband'),
      _check(
        'Gaussian-copula MI (GCMI)',
        _cfg.gcmi,
        (v) => _cfg.gcmi = v,
      ),
      if (_cfg.gcmi) _directionTag(false),
      _check(
        'Transfer entropy (lagged time samples)',
        _cfg.transferEntropy,
        (v) => _cfg.transferEntropy = v,
      ),
      if (_cfg.transferEntropy) ...[
        _directionTag(true),
        _paramBox([
          _hint(
            'Information that the past of the source adds about the present of the target, given the target past. Computed inside each epoch; epochs are never pooled.',
          ),
          DropdownButtonFormField<int>(
            initialValue: _cfg.teMaxDelay,
            decoration: const InputDecoration(
              labelText: 'Source → target delay (samples)',
            ),
            items: [1, 2, 3, 5, 10, 20, 30, 50, 100]
                .map(
                  (v) => DropdownMenuItem(value: v, child: Text('$v samples')),
                )
                .toList(),
            onChanged: (v) => setState(() {
              _cfg.teMaxDelay = v!;
              _cfg.teMinDelay = v - 1;
            }),
          ),
          for (final source in [true, false])
            DropdownButtonFormField<int>(
              initialValue: source ? _cfg.teSourceHistory : _cfg.teTargetHistory,
              decoration: InputDecoration(
                labelText: source
                    ? 'Source history (samples)'
                    : 'Target history (samples)',
              ),
              items: [1, 2, 3, 5, 10]
                  .map((v) => DropdownMenuItem(value: v, child: Text('$v')))
                  .toList(),
              onChanged: (v) => setState(() {
                if (source) {
                  _cfg.teSourceHistory = v!;
                } else {
                  _cfg.teTargetHistory = v!;
                }
              }),
            ),
          DropdownButtonFormField<int>(
            initialValue: _cfg.teHistoryStep,
            decoration: const InputDecoration(
              labelText: 'History spacing (samples)',
            ),
            items: [1, 2, 5, 10]
                .map((v) => DropdownMenuItem(value: v, child: Text('$v')))
                .toList(),
            onChanged: (v) => setState(() => _cfg.teHistoryStep = v!),
          ),
        ]),
      ],
      const SizedBox(height: 6),
      _subLabel('MULTIVARIATE CONNECTIVITY · ROI → ROI'),
      _hint('MIC = maximised imaginary coherency, MIM = multivariate interaction measure (undirected). GC = Granger causality seed → target, GC-TR = time-reversed control (directed).'),
      _check('MIC', _cfg.mic, (v) => _cfg.mic = v),
      _check('MIM', _cfg.mim, (v) => _cfg.mim = v),
      if (_cfg.mic || _cfg.mim) _directionTag(false),
      _check('Granger Causality', _cfg.gc, (v) => _cfg.gc = v),
      _check('GC-TR', _cfg.gcTr, (v) => _cfg.gcTr = v),
      _check(
        'GC − GC-TR contrast',
        _cfg.gcContrast,
        (v) => _cfg.gcContrast = v,
      ),
      if (_cfg.gc || _cfg.gcTr || _cfg.gcContrast) _directionTag(true),
      if (anyMultivariate)
        Builder(
          builder: (context) {
            final labels = _connectivityLabels;
            final defaults = _defaultRois(labels);
            final seedShown =
                _cfg.roiSeed.isEmpty ? defaults.$1 : _cfg.roiSeed;
            final targetShown =
                _cfg.roiTarget.isEmpty ? defaults.$2 : _cfg.roiTarget;
            final seedName = _cfg.roiSeed.isEmpty
                ? defaults.$3
                : (_cfg.roiSeedName.isEmpty ? 'Seed ROI' : _cfg.roiSeedName);
            final targetName = _cfg.roiTarget.isEmpty
                ? defaults.$4
                : (_cfg.roiTargetName.isEmpty
                      ? 'Target ROI'
                      : _cfg.roiTargetName);
            final shared = [
              for (final l in seedShown)
                if (targetShown.contains(l)) l,
            ];
            return _paramBox([
              _hint(
                'These measures are computed between ONE pair of regions, not between every channel pair:',
              ),
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: CcsTheme.resolve(const Color(0x1A38BDF8), background: true),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  '$seedName (${seedShown.length} ch)  →  $targetName (${targetShown.length} ch)',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(height: 6),
              _roiPicker(
                title: 'Seed ROI',
                name: _cfg.roiSeedName,
                selected: _cfg.roiSeed,
                shown: seedShown,
                onChanged: (name, ch) => setState(() {
                  _cfg.roiSeedName = name;
                  _cfg.roiSeed = ch;
                  if (ch.isNotEmpty && _cfg.roiTarget.isEmpty) {
                    // A custom seed needs an explicit target as well.
                    _cfg.roiTarget = List<String>.from(defaults.$2);
                    _cfg.roiTargetName = defaults.$4;
                  }
                }),
              ),
              _roiPicker(
                title: 'Target ROI',
                name: _cfg.roiTargetName,
                selected: _cfg.roiTarget,
                shown: targetShown,
                onChanged: (name, ch) => setState(() {
                  _cfg.roiTargetName = name;
                  _cfg.roiTarget = ch;
                  if (ch.isNotEmpty && _cfg.roiSeed.isEmpty) {
                    _cfg.roiSeed = List<String>.from(defaults.$1);
                    _cfg.roiSeedName = defaults.$3;
                  }
                }),
              ),
              if (shared.isNotEmpty)
                _hint(
                  'Seed and target share ${shared.join(", ")}; shared channels are removed from the target.',
                  color: const Color(0xFFEF4444),
                ),
              _hint(
                'The ROI channel lists are saved in every output row (connectivity_settings) and shown in the plots. Source-space analyses use the ROI labels as channels.',
              ),
            ]);
          },
        ),
      const SizedBox(height: 6),
      _subLabel('GRAPH THEORY · per channel + overall'),
      if (!graphSources)
        _hint(
          'Turn on GCMI, transfer entropy, or spectral channel × channel matrices to build graphs from them.',
        )
      else ...[
        _hint(
          'Graphs are built from: ${[if (_cfg.gcmi) 'GCMI (undirected)', if (_cfg.transferEntropy) 'transfer entropy (directed)', if (_cfg.spectralGraph && anySpectral) 'spectral matrices (undirected)'].join(', ')}.',
        ),
        _check(
          'Graph measures + Louvain communities',
          wantsGraph,
          (v) => setOutputs(pairs: wantsPairs, graph: v),
        ),
        _check(
          'Raw pair columns (channel × channel)',
          wantsPairs,
          (v) => setOutputs(pairs: v, graph: wantsGraph),
        ),
        if (wantsGraph)
          _paramBox([
            _hint(
              'Per channel: strength (in/out for directed), clustering, local efficiency, betweenness, eigenvector centrality, participation, within-module z, community, net flow (directed). Overall: path length, global efficiency, clustering, transitivity, modularity Q, number of communities, assortativity, reciprocity (directed).',
            ),
            DropdownButtonFormField<double>(
              initialValue: _cfg.graphDensity,
              decoration: const InputDecoration(
                labelText: 'Edge density kept (strongest positive edges)',
              ),
              items: [0.1, 0.2, 0.3, 0.5, 1.0]
                  .map(
                    (v) => DropdownMenuItem(
                      value: v,
                      child: Text('${(v * 100).round()}%'),
                    ),
                  )
                  .toList(),
              onChanged: (v) => setState(() => _cfg.graphDensity = v!),
            ),
            DropdownButtonFormField<double>(
              initialValue: _cfg.louvainGamma,
              decoration: const InputDecoration(
                labelText: 'Louvain resolution γ (higher = more, smaller communities)',
              ),
              items: [0.5, 0.8, 1.0, 1.2, 1.5, 2.0]
                  .map((v) => DropdownMenuItem(value: v, child: Text('$v')))
                  .toList(),
              onChanged: (v) => setState(() => _cfg.louvainGamma = v!),
            ),
            DropdownButtonFormField<int>(
              initialValue: _cfg.louvainRestarts,
              decoration: const InputDecoration(
                labelText: 'Louvain restarts (best modularity is kept)',
              ),
              items: [1, 5, 10, 25, 50]
                  .map((v) => DropdownMenuItem(value: v, child: Text('$v')))
                  .toList(),
              onChanged: (v) => setState(() => _cfg.louvainRestarts = v!),
            ),
          ]),
      ],
      const SizedBox(height: 6),
    ];
  }

  Widget _buildPlotOptions({EdgeInsets? padding}) {
    return Padding(
      padding: padding ?? EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: _field(_topoWindows, 'Window (min)')),
              const SizedBox(width: 8),
              Expanded(child: _field(_smoothing, 'Smoothing (epochs)')),
            ],
          ),
          const SizedBox(height: 4),
          _check(
            'One plots PDF per recording',
            _cfg.topoStatsPdf,
            (v) => _cfg.topoStatsPdf = v,
          ),
          _check(
            'Also export individual plot PNGs',
            _cfg.topoStatsPng,
            (v) => _cfg.topoStatsPng = v,
          ),
        ],
      ),
    );
  }

  // ══════════════════════════════════════════════════════════════════════
  //  BATCH MODE
  // ══════════════════════════════════════════════════════════════════════

  Future<void> _addBatchPrepFiles() async {
    final pick = await pickFilteredFiles(
      context,
      allowMultiple: true,
      type: FileType.custom,
      allowedExtensions: _rawExtensions,
      recordingsOnly: true,
    );
    if (pick == null) return;
    setState(() {
      for (final f in pick.files) {
        if (f.path != null && !_batchPrepFiles.contains(f.path!)) {
          _batchPrepFiles.add(f.path!);
        }
      }
    });
    unawaited(_refreshBatchChannelAudit());
  }

  final Map<String, String> _batchSubjects = {};

  String _batchSubject(String path) => _batchSubjects[path] ?? extractRecordingSubject(path);

  Future<void> _addBatchFolder(
    List<String> destination,
    List<String> extensions,
    String title,
  ) async {
    final path = await FilePicker.getDirectoryPath(dialogTitle: title);
    if (path == null || !mounted) return;
    final allowed = extensions.map((value) => '.$value').toSet();
    final discovered = await Directory(path)
        .list(recursive: true, followLinks: false)
        .where((entity) => entity is File)
        .map((entity) => entity.path)
        .where((file) => allowed.any((ext) => file.toLowerCase().endsWith(ext)))
        .where(
          (file) => !extensions.contains('json') || isEegRecordingFile(file),
        )
        .toList();
    discovered.sort();
    if (discovered.isEmpty) {
      _log('No supported files found in $path.');
      return;
    }
    if (!mounted) return;
    final maxSubjects = int.tryParse(_batchSubjectLimit.text) ?? 0;
    final selection = await BatchFileSelectionDialog.show(
      context,
      initialFiles: discovered,
      rootDirectory: path,
      existingPaths: destination,
      initialSubjectLimit: maxSubjects,
      allowedExtensions: extensions,
      title: title,
    );
    if (selection == null || !mounted) return;
    _batchSubjects.addAll(selection.subjects);
    setState(() {
      if (selection.replaceExisting) {
        destination
          ..clear()
          ..addAll(selection.selectedFiles);
      } else {
        for (final file in selection.selectedFiles) {
          if (!destination.contains(file)) destination.add(file);
        }
      }
    });
    _log('Added ${selection.selectedFiles.length} supported file(s) from $path.');
    unawaited(_refreshBatchChannelAudit());
  }

  Future<void> _openBatchGroupStatistics() async {
    final csvs = preferSessionFeatureCsvs(_batchFeatOutputs);
    if (csvs.isNotEmpty) {
      final dir = Directory(
        '${File(csvs.first).parent.path}${Platform.pathSeparator}Group_Statistics',
      );
      await dir.create(recursive: true);
      final path =
          '${dir.path}${Platform.pathSeparator}group_input.features.csv';
      await _service.compileCsvFiles(csvs, path);
      _groupInputCsv = path;
    }
    if (!mounted) return;
    setState(() {
      _batchMaximized = false;
      _selectedModule = _Module.groupStatistics;
    });
  }

  Future<void> _transferInteractiveFlowToBatch() async {
    final pilot = _activeRecording ?? _preprocessed ?? _raw;
    if (pilot == null || _running) return;
    var folderPath = File(pilot.path).parent.path;
    final targetProfile = _presetKey == 'erp'
        ? 'ERP'
        : _presetKey == 'microstates'
        ? 'Microstates'
        : 'EEG';

    List<String> scanFolder(String dir) {
      if (!Directory(dir).existsSync()) return const [];
      if (targetProfile == 'ERP') {
        return discoverErpRecordings(dir, firstSubjects: 0);
      }
      final exts = _rawExtensions.map((e) => '.$e').toSet();
      final out = Directory(dir)
          .listSync(recursive: true, followLinks: false)
          .whereType<File>()
          .map((f) => f.path)
          .where((p) => exts.any((e) => p.toLowerCase().endsWith(e)))
          .where((p) => !p.toLowerCase().endsWith('.json') || isEegRecordingFile(p))
          .toList()
        ..sort();
      return out;
    }

    var discovered = scanFolder(folderPath);
    var excludePilot = false;
    final proto = _cfg.erpAnalysisProtocol;
    final taskLabel = '${proto['task'] ?? 'Auto'}';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          final queued = excludePilot
              ? discovered.where((p) => p != pilot.path).toList()
              : discovered;
          return AlertDialog(
            title: const Text('Run Interactive Flow on Rest of Files'),
            content: SizedBox(
              width: 540,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'This transfers your tested preprocessing pipeline (${_cfg.erpEpochFirst ? 'Epoch → Preprocess' : 'Preprocess → Epoch'})'
                    '${targetProfile == 'ERP' ? ' and ERP protocol ($taskLabel)' : ' and $targetProfile configuration'}'
                    ' directly into the Batch Workspace.',
                    style: const TextStyle(fontSize: 12.5),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Recording folder: $folderPath',
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        onPressed: () async {
                          final picked = await FilePicker.getDirectoryPath(
                            dialogTitle: 'Select recording folder for batch',
                            initialDirectory: folderPath,
                          );
                          if (picked != null) {
                            setDlg(() {
                              folderPath = picked;
                              discovered = scanFolder(folderPath);
                            });
                          }
                        },
                        child: const Text('Change folder…'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Found ${queued.length} recording(s) to queue in $targetProfile Batch.',
                    style:  TextStyle(fontSize: 12, color: CcsTheme.resolve(_accentGreen), fontWeight: FontWeight.w600),
                  ),
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: excludePilot,
                    onChanged: (v) => setDlg(() => excludePilot = v ?? false),
                    title: Text(
                      'Exclude already-tested pilot file (${File(pilot.path).uri.pathSegments.last})',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              FilledButton.icon(
                onPressed: () => Navigator.pop(ctx, true),
                icon: const Icon(Icons.dynamic_feed, size: 16),
                label: Text('Transfer ${queued.length} file(s) to Batch'),
              ),
            ],
          );
        },
      ),
    );
    if (confirmed != true || !mounted) return;
    final selected = excludePilot
        ? discovered.where((p) => p != pilot.path).toList()
        : discovered;
    _syncConfigFromControllers();
    _syncChannelsToConfig();
    setState(() {
      _batchProfile = targetProfile;
      if (targetProfile == 'ERP') {
        _erpBatchTransferredFiles = selected;
        _erpBatchTransferRevision++;
      }
      _batchPrepFiles
        ..clear()
        ..addAll(selected);
      _batchMaximized = true;
      _workspaceMaximized = false;
      _waveformMaximized = false;
    });
    unawaited(_refreshBatchChannelAudit());
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Transferred ${selected.length} file(s) and interactive settings to $targetProfile Batch.',
        ),
      ),
    );
  }

  Widget _buildBatchBar({bool fillAvailable = false}) => SizedBox(
    height: fillAvailable ? null : 320,
    child: BatchProfilesView(
      hideHeader: _chromeCollapsed,
      profile: _batchProfile,
      onChanged: (v) => setState(() => _batchProfile = v),
      eeg: _buildEegBatchBar(fillAvailable: true),
      erp: ErpBatchHome(
        // Files sent over from the interactive screen belong to the full workbench.
        startGuided: _erpBatchTransferRevision == 0,
        key: ValueKey('erp-batch-home-$_erpBatchTransferRevision'),
        workbench: ErpWorkbenchView(
        compactLayout: _panelsHidden,
        key: ValueKey('erp-batch-profile-$_erpBatchTransferRevision'),
        config: _cfg,
        extraFiles: _erpBatchTransferredFiles,
        applyTransferredProtocol: _erpBatchTransferRevision > 0,
        stage1Builder: ({VoidCallback? onNext, Future<void> Function()? onRun}) => _buildBatchStage1Card(
          onNext: onNext,
          onRunOverride: onRun,
          folderButtonLabel: 'Add Folder',
        ),
        onRunPreprocessing: _runBatchPreprocessing,
        onCloseBatch: () => setState(() => _batchMaximized = false),
      ),
      ),
      microstates: MicrostateAnalysisView(
        key: const ValueKey('microstate-batch-profile'),
        batchMode: true,
        stage1Builder: ({VoidCallback? onNext}) => _buildBatchStage1Card(
          onNext: onNext,
          folderButtonLabel: 'Add Folder',
        ),
        onRunPreprocessing: _runBatchPreprocessing,
        onCloseBatch: () => setState(() => _batchMaximized = false),
      ),
    ),
  );

  Widget _buildEegBatchBar({bool fillAvailable = false}) {
    return Container(
      height: fillAvailable ? null : 320,
      decoration:  BoxDecoration(
        color: CcsTheme.resolve(_panelColor, background: true),
        border: Border(top: BorderSide(color: CcsTheme.resolve(_borderColor, border: true))),
      ),
      child: Column(
        children: [
          // Header bar
          SizedBox(
            height: 36,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                   Icon(
                    Icons.queue_play_next,
                    size: 13,
                    color: CcsTheme.resolve(_accentBlue),
                  ),
                  const SizedBox(width: 6),
                   Text(
                    'BATCH QUEUE',
                    style: TextStyle(
                      color: CcsTheme.resolve(_accentBlue),
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 0.8,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    '${(_batchPreprocessedInput ? _batchFeatFiles : _batchPrepFiles).length} files queued',
                    style:  TextStyle(color: CcsTheme.resolve(_textMuted), fontSize: 11),
                  ),
                  const Spacer(),
                  if (!_running &&
                      (_batchPrepFiles.isNotEmpty ||
                          _batchFeatFiles.isNotEmpty ||
                          _batchPlotFiles.isNotEmpty))
                    TextButton.icon(
                      onPressed: _clearAllBatchQueues,
                      icon: const Icon(Icons.clear_all, size: 15),
                      label: const Text('Clear Queue', style: TextStyle(fontSize: 11)),
                      style: TextButton.styleFrom(
                        foregroundColor: CcsTheme.resolve(Colors.redAccent),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                    ),
                  TextButton.icon(
                    onPressed: _running ? null : _openBatchGroupStatistics,
                    icon: const Icon(Icons.groups, size: 16),
                    label: const Text('Group Statistics'),
                  ),

                  if (!_running && _batchResultCsvs.isNotEmpty) ...[
                    OutlinedButton.icon(
                      onPressed: _viewBatchResults,
                      icon: const Icon(Icons.analytics_outlined, size: 16),
                      label: const Text('View Results'),
                    ),
                    if (_plotsDir != null)
                      TextButton.icon(
                        onPressed: _openBatchResultsFolder,
                        icon: const Icon(Icons.folder_open, size: 16),
                        label: const Text('Open Reports Folder'),
                      ),
                    const SizedBox(width: 8),
                  ],
                  if (_running)
                    TextButton.icon(
                      onPressed: _cancel,
                      icon: const Icon(Icons.stop_circle, size: 14),
                      label: const Text(
                        'Cancel',
                        style: TextStyle(fontSize: 11),
                      ),
                      style: TextButton.styleFrom(
                        foregroundColor: CcsTheme.resolve(Colors.redAccent),
                      ),
                    )
                  else ...[
                    const SizedBox(width: 4),
                    () {
                      final activeQueue =
                          (_batchStage1Enabled && !_batchPreprocessedInput)
                          ? _batchPrepFiles
                          : (_batchStage2Enabled
                                ? _batchFeatFiles
                                : _batchPlotFiles);
                      final stages = [
                        if (_batchStage1Enabled && !_batchPreprocessedInput)
                          '1',
                        if (_batchStage2Enabled) '2',
                        if (_batchStage3Enabled) '3',
                      ];
                      final bool canRun =
                          activeQueue.isNotEmpty && stages.isNotEmpty;
                      final String runPipelineLabel = (stages.length == 3)
                          ? 'Run Full Pipeline'
                          : (stages.isEmpty
                                ? 'No stages enabled'
                                : 'Run Stages ${stages.join(" & ")}');

                      return FilledButton.icon(
                        onPressed: canRun ? _runFullBatch : null,
                        icon: const Icon(Icons.play_circle_filled, size: 14),
                        label: Text(
                          runPipelineLabel,
                          style: const TextStyle(fontSize: 11),
                        ),
                        style: FilledButton.styleFrom(
                          backgroundColor: CcsTheme.resolve(_accentGreen, background: true),
                          foregroundColor: CcsTheme.resolve(Colors.white),
                          disabledBackgroundColor: _cardColor,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                        ),
                      );
                    }(),
                  ],
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: 'Close batch workspace',
                    icon:  Icon(Icons.close, size: 17, color: CcsTheme.resolve(_textMuted)),
                    onPressed: () => setState(() {
                      _batchMaximized = false;
                    }),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 28,
                      minHeight: 28,
                    ),
                  ),
                ],
              ),
            ),
          ),
           Divider(color: CcsTheme.resolve(_borderColor, border: true), height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: _infoBox(
              'Batch parameters are configured inside each stage below. '
              'They are synchronized with the corresponding single-recording '
              'controls, so changing either view updates the same analysis configuration.',
              _accentBlue,
            ),
          ),

          // ── Global Batch Output Directory (Item 1: Outside stage cards, applicable to all steps) ──
          Container(
            margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: CcsTheme.resolve(_cardColor, background: true),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: _borderColor),
            ),
            child: Row(
              children: [
                 Icon(
                  Icons.folder_shared_outlined,
                  size: 18,
                  color: CcsTheme.resolve(_accentBlue),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                       Text(
                        'BATCH OUTPUT DIRECTORY (ALL STAGES)',
                        style: TextStyle(
                          color: CcsTheme.resolve(_accentBlue),
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 0.6,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _batchGlobalOutputDir ??
                            'Next to source files (default for each recording)',
                        style: TextStyle(
                          color: CcsTheme.resolve(_batchGlobalOutputDir == null
                              ? _textMuted
                              : _textColor),
                          fontSize: 12,
                          fontWeight: _batchGlobalOutputDir == null
                              ? FontWeight.normal
                              : FontWeight.w600,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                OutlinedButton.icon(
                  onPressed: _running
                      ? null
                      : () async {
                          final path = await pickDirectorySafe(
                            dialogTitle:
                                'Select batch output directory for all stages',
                            currentDirectory: _batchGlobalOutputDir,
                            fallbackFilePath:
                                _batchPrepFiles.firstOrNull ??
                                _batchFeatFiles.firstOrNull ??
                                _batchPlotFiles.firstOrNull,
                          );
                          if (path != null) {
                            setState(() {
                              _batchGlobalOutputDir = path;
                              _batchPrepOutputDir = null;
                              _batchFeatOutputDir = null;
                              _batchPlotOutputDir = null;
                            });
                          }
                        },
                  icon: const Icon(Icons.folder_open, size: 14),
                  label: const Text('Browse…'),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                  ),
                ),
                if (_batchGlobalOutputDir != null) ...[
                  const SizedBox(width: 6),
                  IconButton(
                    tooltip: 'Reset to next to source files',
                    icon:  Icon(Icons.clear, size: 16, color: CcsTheme.resolve(_textMuted)),
                    onPressed: _running
                        ? null
                        : () => setState(() {
                            _batchGlobalOutputDir = null;
                          }),
                  ),
                ],
              ],
            ),
          ),

          // ── Batch workspace toolbar (skip prep toggle, resume batch, subject limit, tabs/columns view switch) ──
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
            child: Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Expanded(
                        child: SwitchListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: const Text(
                            'Already preprocessed: start with features',
                            style: TextStyle(fontSize: 12),
                          ),
                          value: _batchPreprocessedInput,
                          onChanged: _running
                              ? null
                              : (v) => setState(() {
                                  _batchPreprocessedInput = v;
                                  _batchFeatUsePrep = !v;
                                  _batchPlotUseFeat = true;
                                  if (v && _batchActiveStage == 0) {
                                    _batchActiveStage = 1;
                                  }
                                }),
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Tooltip(
                          message:
                              'Skip already processed files across Preprocessing, Feature Extraction, and Plotting to resume or re-run without re-computing existing outputs.',
                          child: SwitchListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: const Text(
                              'Skip already processed files (resume batch)',
                              style: TextStyle(fontSize: 12),
                            ),
                            value: _batchSkipExisting,
                            onChanged: _running
                                ? null
                                : (v) => setState(() => _batchSkipExisting = v),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 16),
                SizedBox(
                  width: 260,
                  child: _field(
                    _batchSubjectLimit,
                    'Folder import limit (0 = all subjects)',
                  ),
                ),
                const SizedBox(width: 16),
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(
                      value: true,
                      icon: Icon(Icons.tab, size: 14),
                      label: Text('Tabs', style: TextStyle(fontSize: 11)),
                    ),
                    ButtonSegment(
                      value: false,
                      icon: Icon(Icons.view_column, size: 14),
                      label: Text('Columns', style: TextStyle(fontSize: 11)),
                    ),
                  ],
                  selected: {_batchTabbedView},
                  onSelectionChanged: (set) =>
                      setState(() => _batchTabbedView = set.first),
                ),
              ],
            ),
          ),

          // ── Pipeline Stage Step Tabs (Item 4: visible across top, details expanded for selected) ──
          _buildBatchStageTabs(),

          // ── Batch Content: Tabbed or Multi-column ──
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
              child: _batchTabbedView
                  ? switch (_batchActiveStage) {
                      0 => _buildBatchStage1Card(
                        onNext: () => setState(() => _batchActiveStage = 1),
                      ),
                      1 => _buildBatchStage2Card(
                        onPrevious: _batchPreprocessedInput
                            ? null
                            : () => setState(() => _batchActiveStage = 0),
                        onNext: () => setState(() => _batchActiveStage = 2),
                      ),
                      2 => _buildBatchStage3Card(
                        onPrevious: () => setState(() => _batchActiveStage = 1),
                        onNext: () => setState(() => _batchActiveStage = 3),
                      ),
                      _ => _buildBatchStage4Card(
                        onPrevious: () => setState(() => _batchActiveStage = 2),
                      ),
                    }
                  : Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (!_batchPreprocessedInput)
                          Expanded(child: _buildBatchStage1Card()),
                        const SizedBox(width: 10),
                        Expanded(child: _buildBatchStage2Card()),
                        const SizedBox(width: 10),
                        Expanded(child: _buildBatchStage3Card()),
                        const SizedBox(width: 10),
                        Expanded(child: _buildBatchStage4Card()),
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBatchStageTabs() {
    final stages = [
      (
        index: 0,
        title: 'Stage 1: Preprocessing',
        shortTitle: '1. Preprocessing',
        color: _accentPurple,
        icon: Icons.cleaning_services,
        badge: !_batchStage1Enabled
            ? 'Skipped'
            : '${_batchPrepFiles.length} files',
        enabled: !_batchPreprocessedInput,
        stageActive: _batchStage1Enabled && !_batchPreprocessedInput,
      ),
      (
        index: 1,
        title: 'Stage 2: Feature Extraction',
        shortTitle: '2. Features',
        color: _accentGreen,
        icon: Icons.analytics,
        badge: !_batchStage2Enabled
            ? 'Skipped'
            : (_batchFeatUsePrep
                  ? 'Stage 1 output'
                  : '${_batchFeatFiles.length} files'),
        enabled: true,
        stageActive: _batchStage2Enabled,
      ),
      (
        index: 2,
        title: 'Stage 3: Plots',
        shortTitle: '3. Plots',
        color: _accentAmber,
        icon: Icons.stacked_line_chart,
        badge: !_batchStage3Enabled
            ? 'Skipped'
            : (_batchPlotUseFeat
                  ? 'Stage 2 CSVs'
                  : '${_batchPlotFiles.length} files'),
        enabled: true,
        stageActive: _batchStage3Enabled,
      ),
      (
        index: 3,
        title: 'Stage 4: Group Statistics',
        shortTitle: '4. Group Stats',
        color: _accentBlue,
        icon: Icons.groups,
        badge: 'LMM / GLM',
        enabled: true,
        stageActive: true,
      ),
    ];

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 6),
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: CcsTheme.resolve(_panelColor, background: true),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: _borderColor),
      ),
      child: Row(
        children: [
          for (var i = 0; i < stages.length; i++) ...[
            if (i > 0)
               Padding(
                padding: EdgeInsets.symmetric(horizontal: 2),
                child: Icon(Icons.chevron_right, size: 16, color: CcsTheme.resolve(_borderColor)),
              ),
            Expanded(
              child: InkWell(
                onTap: !stages[i].enabled
                    ? null
                    : () => setState(() => _batchActiveStage = stages[i].index),
                borderRadius: BorderRadius.circular(8),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: CcsTheme.resolve(_batchActiveStage == stages[i].index
                        ? stages[i].color.withOpacity(0.14)
                        : Colors.transparent, background: true),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: _batchActiveStage == stages[i].index
                          ? stages[i].color
                          : Colors.transparent,
                      width: 1.5,
                    ),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        stages[i].icon,
                        size: 14,
                        color: CcsTheme.resolve(stages[i].enabled
                            ? (_batchActiveStage == stages[i].index
                                  ? stages[i].color
                                  : _textMuted)
                            : _borderColor),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          stages[i].title,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: CcsTheme.resolve(stages[i].enabled
                                ? (_batchActiveStage == stages[i].index
                                      ? _textColor
                                      : _textMuted)
                                : _borderColor),
                            fontWeight: _batchActiveStage == stages[i].index
                                ? FontWeight.bold
                                : FontWeight.normal,
                            fontSize: 11.5,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: CcsTheme.resolve(!stages[i].stageActive
                              ? _accentAmber.withOpacity(0.14)
                              : stages[i].color.withOpacity(0.14), background: true),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          stages[i].badge,
                          style: TextStyle(
                            color: CcsTheme.resolve(!stages[i].stageActive
                                ? _accentAmber
                                : stages[i].color),
                            fontSize: 9.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBatchStage1Card({
    VoidCallback? onNext,
    Future<void> Function()? onRunOverride,
    String folderButtonLabel = 'Folder',
  }) => _batchStageCard(
    title: 'Stage 1: Preprocessing',
    icon: Icons.cleaning_services,
    color: _accentPurple,
    stageEnabled: onRunOverride != null || _batchStage1Enabled,
    onStageEnabledChanged: onRunOverride != null ? null : (v) => setState(() => _batchStage1Enabled = v),
    folderButtonLabel: folderButtonLabel,
    headerActions: [
      Tooltip(
        message: 'Load pipeline configuration (.ccspipeline / .json)',
        child: InkWell(
          onTap: _running ? null : _loadPreprocessingPipeline,
          borderRadius: BorderRadius.circular(4),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            decoration: BoxDecoration(
              color: CcsTheme.resolve(_cardColor, background: true),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: _accentPurple.withValues(alpha: 0.4)),
            ),
            child:  Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.folder_open, size: 12, color: CcsTheme.resolve(_accentPurple)),
                SizedBox(width: 4),
                Text(
                  'Load',
                  style: TextStyle(fontSize: 10, color: CcsTheme.resolve(_textSecondary)),
                ),
              ],
            ),
          ),
        ),
      ),
      const SizedBox(width: 4),
      Tooltip(
        message: 'Save current pipeline configuration (.ccspipeline)',
        child: InkWell(
          onTap: _running ? null : _savePreprocessingPipeline,
          borderRadius: BorderRadius.circular(4),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            decoration: BoxDecoration(
              color: CcsTheme.resolve(_cardColor, background: true),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: _accentPurple.withValues(alpha: 0.4)),
            ),
            child:  Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.save_outlined, size: 12, color: CcsTheme.resolve(_accentPurple)),
                SizedBox(width: 4),
                Text(
                  'Save',
                  style: TextStyle(fontSize: 10, color: CcsTheme.resolve(_textSecondary)),
                ),
              ],
            ),
          ),
        ),
      ),
      if (_lastBatchPreprocessOutcomes.isNotEmpty) ...[
        const SizedBox(width: 4),
        Tooltip(
          message: 'Inspect collated batch preprocessing outcome log',
          child: InkWell(
            onTap: () => showBatchPreprocessingOutcomeDialog(
              context,
              _lastBatchPreprocessOutcomes,
              savedCsvPath: _lastBatchPreprocessCsvPath,
            ),
            borderRadius: BorderRadius.circular(4),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              decoration: BoxDecoration(
                color: CcsTheme.resolve(_cardColor, background: true),
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: _accentBlue.withValues(alpha: 0.45)),
              ),
              child:  Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.fact_check_outlined, size: 12, color: CcsTheme.resolve(_accentBlue)),
                  SizedBox(width: 4),
                  Text(
                    'Outcomes',
                    style: TextStyle(fontSize: 10, color: CcsTheme.resolve(_textSecondary)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
      const SizedBox(width: 6),
    ],
    files: _batchPrepFiles,
    outputDir: _effectiveBatchPrepOutputDir,
    outputLabel: 'Output Directory',
    onSelectOutput: () async {
      final path = await pickDirectorySafe(
        dialogTitle: 'Output directory for preprocessed files',
        currentDirectory: _effectiveBatchPrepOutputDir,
        fallbackFilePath: _batchPrepFiles.firstOrNull,
      );
      if (path != null) setState(() => _batchPrepOutputDir = path);
    },
    onAdd: _addBatchPrepFiles,
    onAddFolder: () => _addBatchFolder(
      _batchPrepFiles,
      _rawExtensions,
      'Add recording folder to preprocessing queue',
    ),
    onClear: () {
      setState(() {
        _batchPrepFiles.clear();
        _batchPrepOutputs.clear();
      });
      unawaited(_refreshBatchChannelAudit());
    },
    onRemove: (i) {
      setState(() => _batchPrepFiles.removeAt(i));
      unawaited(_refreshBatchChannelAudit());
    },
    options: _buildPreprocessingOptions(),
    runLabel: 'Run Preprocessing Only',
    onRun: onRunOverride ?? _runBatchPreprocessing,
    runEnabled: _batchPrepFiles.isNotEmpty,
    onNext: onNext,
  );

  Widget _buildBatchStage2Card({
    VoidCallback? onPrevious,
    VoidCallback? onNext,
  }) => _batchStageCard(
    title: 'Stage 2: Feature Extraction',
    icon: Icons.analytics,
    color: _accentGreen,
    stageEnabled: _batchStage2Enabled,
    onStageEnabledChanged: (v) => setState(() => _batchStage2Enabled = v),
    files: _batchFeatFiles,
    outputDir: _effectiveBatchFeatOutputDir,
    outputLabel: 'Output Directory',
    onSelectOutput: () async {
      final path = await pickDirectorySafe(
        dialogTitle: 'Output directory for feature CSVs',
        currentDirectory: _effectiveBatchFeatOutputDir,
        fallbackFilePath: _batchFeatFiles.firstOrNull ?? _batchPrepFiles.firstOrNull,
      );
      if (path != null) setState(() => _batchFeatOutputDir = path);
    },
    usePrevious: _batchFeatUsePrep,
    usePreviousLabel: 'Use Stage 1 outputs (or choose recordings directly)',
    onUsePreviousChanged: (v) => setState(() => _batchFeatUsePrep = v ?? true),
    onAdd: () async {
      final pick = await pickFilteredFiles(
        context,
        allowMultiple: true,
        type: FileType.custom,
        allowedExtensions: _anyInputExtensions,
        recordingsOnly: true,
      );
      if (pick == null) return;
      setState(() {
        _batchFeatUsePrep = false;
        for (final f in pick.files) {
          if (f.path != null && !_batchFeatFiles.contains(f.path!)) {
            _batchFeatFiles.add(f.path!);
          }
        }
      });
      unawaited(_refreshBatchChannelAudit());
    },
    onAddFolder: () async {
      await _addBatchFolder(
        _batchFeatFiles,
        _anyInputExtensions,
        'Add recording folder to feature extraction queue',
      );
      if (mounted) setState(() => _batchFeatUsePrep = false);
    },
    onClear: () {
      setState(() {
        _batchFeatFiles.clear();
        _batchFeatOutputs.clear();
      });
      unawaited(_refreshBatchChannelAudit());
    },
    onRemove: (i) {
      setState(() => _batchFeatFiles.removeAt(i));
      unawaited(_refreshBatchChannelAudit());
    },
    options: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildEpochingOptions(),
        const SizedBox(height: 10),
        _buildFeatureFamilies(padding: EdgeInsets.zero),
        const SizedBox(height: 8),
        _subLabel('OUTPUTS'),
        _check(
          'Detailed PDF (all channels and feature tables)',
          _cfg.detailedReport,
          (v) => _cfg.detailedReport = v,
        ),
        _check('One CSV per file', _cfg.perFileCsv, (v) => _cfg.perFileCsv = v),
        _check(
          'Combined CSV across files',
          _cfg.combinedCsv,
          (v) => _cfg.combinedCsv = v,
        ),
        _check(
          'Remove non-EEG channels (reference in settings)',
          _cfg.removeNonEeg,
          (v) => _cfg.removeNonEeg = v,
        ),
        _check(
          'PDF report per file',
          _cfg.generatePdfReport,
          (v) => _cfg.generatePdfReport = v,
        ),
        const SizedBox(height: 4),
        _field(_exclude, 'Filename exclusions', helper: 'Comma-separated'),
      ],
    ),
    runLabel: 'Run Feature Extraction Only',
    onRun: _runBatchExtraction,
    runEnabled:
        (_batchFeatUsePrep
            ? (_batchPrepOutputs.isNotEmpty || _batchPrepFiles.isNotEmpty)
            : _batchFeatFiles.isNotEmpty) &&
        _cfg.anyFeature &&
        (_cfg.perFileCsv || _cfg.combinedCsv),
    onPrevious: onPrevious,
    onNext: onNext,
  );

  Widget _buildBatchStage3Card({
    VoidCallback? onPrevious,
    VoidCallback? onNext,
  }) => _batchStageCard(
    title: 'Stage 3: Plots',
    icon: Icons.stacked_line_chart,
    color: _accentAmber,
    stageEnabled: _batchStage3Enabled,
    onStageEnabledChanged: (v) => setState(() => _batchStage3Enabled = v),
    files: _batchPlotFiles,
    outputDir: _effectiveBatchPlotOutputDir,
    outputLabel: 'Output Directory',
    onSelectOutput: () async {
      final path = await pickDirectorySafe(
        dialogTitle: 'Output directory for plots',
        currentDirectory: _effectiveBatchPlotOutputDir,
        fallbackFilePath: _batchPlotFiles.firstOrNull ?? _batchFeatFiles.firstOrNull,
      );
      if (path != null) setState(() => _batchPlotOutputDir = path);
    },
    usePrevious: _batchPlotUseFeat,
    usePreviousLabel: 'Use Stage 2 CSVs (or choose feature CSVs directly)',
    onUsePreviousChanged: (v) => setState(() => _batchPlotUseFeat = v ?? true),
    onAdd: () async {
      final pick = await pickFilteredFiles(
        context,
        allowMultiple: true,
        type: FileType.custom,
        allowedExtensions: ['csv'],
      );
      if (pick == null) return;
      setState(() {
        _batchPlotUseFeat = false;
        for (final f in pick.files) {
          if (f.path != null && !_batchPlotFiles.contains(f.path!)) {
            _batchPlotFiles.add(f.path!);
          }
        }
      });
    },
    onAddFolder: () async {
      await _addBatchFolder(_batchPlotFiles, const [
        'csv',
      ], 'Add feature CSV folder to plotting queue');
      if (mounted) setState(() => _batchPlotUseFeat = false);
    },
    onClear: () => setState(() => _batchPlotFiles.clear()),
    onRemove: (i) => setState(() => _batchPlotFiles.removeAt(i)),
    options: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildPlotOptions(),
        const SizedBox(height: 8),
        _infoBox(
          'Each recording gets its own plot folder. The group overlay draws '
          'one colour-coded trace per recording on a shared axis, so sessions '
          'and subjects stay distinguishable instead of being averaged '
          'together.',
          _accentAmber,
        ),
      ],
    ),
    runLabel: 'Run Plotting Only',
    onRun: _runBatchPlotting,
    runEnabled: _batchPlotUseFeat
        ? (_batchFeatOutputs.isNotEmpty ||
              _batchPrepFiles.isNotEmpty ||
              _batchFeatFiles.isNotEmpty)
        : _batchPlotFiles.isNotEmpty,
    onPrevious: onPrevious,
    onNext: onNext,
  );

  Widget _buildBatchStage4Card({VoidCallback? onPrevious}) => Material(
    color: CcsTheme.resolve(_cardColor, background: true),
    borderRadius: BorderRadius.circular(8),
    clipBehavior: Clip.antiAlias,
    child: Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: CcsTheme.resolve(_cardColor, background: true),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: _borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: CcsTheme.resolve(_accentBlue.withOpacity(0.08), background: true),
              borderRadius: BorderRadius.circular(6),
              border:  Border(bottom: BorderSide(color: CcsTheme.resolve(_borderColor, border: true))),
            ),
            child:  Row(
              children: [
                Icon(Icons.groups, size: 16, color: CcsTheme.resolve(_accentBlue)),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Stage 4: Group Statistics (LMM & GLM)',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: CcsTheme.resolve(_accentBlue),
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          _infoBox(
            'Batch feature CSVs → metadata join → subject/state factors → Linear Mixed Models (LMM) / GLM with enhanced TFCE (eTFCE). Review model formulas and fixed/random factors before running.',
            _accentBlue,
          ),
          const SizedBox(height: 12),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text(
              'Open group analysis automatically after batch finishes',
              style: TextStyle(fontSize: 12),
            ),
            value: _batchOpenGroupAfter,
            onChanged: _running
                ? null
                : (v) => setState(() => _batchOpenGroupAfter = v),
          ),
          if (_batchResultCsvs.isNotEmpty) ...[
            const SizedBox(height: 12),
             Text(
              'BATCH FEATURE RESULTS AVAILABLE:',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.bold,
                color: CcsTheme.resolve(_textMuted),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '${_batchResultCsvs.length} feature result CSVs ready for statistical modeling.',
              style:  TextStyle(fontSize: 11, color: CcsTheme.resolve(_textColor)),
            ),
          ],
          const Spacer(),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.only(top: 12),
            decoration:  BoxDecoration(
              border: Border(top: BorderSide(color: CcsTheme.resolve(_borderColor, border: true))),
            ),
            child: Row(
              children: [
                if (onPrevious != null) ...[
                  OutlinedButton.icon(
                    onPressed: onPrevious,
                    icon: const Icon(Icons.arrow_back, size: 14),
                    label: const Text('Previous: Plots'),
                  ),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _running ? null : _openBatchGroupStatistics,
                    icon: const Icon(Icons.groups, size: 16),
                    label: const Text('Open Group Analysis Workbench'),
                    style: FilledButton.styleFrom(
                      backgroundColor: CcsTheme.resolve(_accentBlue, background: true),
                      foregroundColor: CcsTheme.resolve(Colors.white),
                      padding: const EdgeInsets.symmetric(vertical: 11),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );

  Widget _batchStageCard({
    required String title,
    required IconData icon,
    required Color color,
    required List<String> files,
    String? outputDir,
    String outputLabel = 'Output Directory',
    required VoidCallback onSelectOutput,
    required VoidCallback onAdd,
    VoidCallback? onAddFolder,
    required VoidCallback onClear,
    required void Function(int) onRemove,
    Widget? options,
    bool? usePrevious,
    String? usePreviousLabel,
    void Function(bool?)? onUsePreviousChanged,
    required String runLabel,
    required VoidCallback onRun,
    bool runEnabled = true,
    VoidCallback? onPrevious,
    VoidCallback? onNext,
    bool stageEnabled = true,
    ValueChanged<bool>? onStageEnabledChanged,
    List<Widget> headerActions = const [],
    String folderButtonLabel = 'Folder',
  }) {
    final linked = usePrevious == true;
    return Material(
      color: CcsTheme.resolve(_cardColor, background: true),
      borderRadius: BorderRadius.circular(8),
      clipBehavior: Clip.antiAlias,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: _borderColor),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: CcsTheme.resolve(color.withValues(alpha: 0.08), background: true),
                border:  Border(bottom: BorderSide(color: CcsTheme.resolve(_borderColor, border: true))),
              ),
              child: Row(
                children: [
                  Icon(
                    icon,
                    size: 16,
                    color: CcsTheme.resolve(stageEnabled ? color : _textMuted),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: CcsTheme.resolve(stageEnabled ? color : _textMuted),
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  ...headerActions,
                  if (onStageEnabledChanged != null) ...[
                    Tooltip(
                      message: stageEnabled
                          ? 'Disable/skip this stage when running pipeline'
                          : 'Enable this stage when running pipeline',
                      child: InkWell(
                        onTap: _running
                            ? null
                            : () => onStageEnabledChanged(!stageEnabled),
                        borderRadius: BorderRadius.circular(12),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: CcsTheme.resolve(stageEnabled
                                ? color.withOpacity(0.14)
                                : _panelColor, background: true),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: stageEnabled
                                  ? color.withOpacity(0.7)
                                  : _borderColor,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                stageEnabled
                                    ? Icons.check_circle
                                    : Icons.do_not_disturb_on,
                                size: 13,
                                color: CcsTheme.resolve(stageEnabled ? color : _textMuted),
                              ),
                              const SizedBox(width: 4),
                              Text(
                                stageEnabled ? 'Enabled' : 'Skip Stage',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                  color: CcsTheme.resolve(stageEnabled ? color : _textMuted),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(12),
                children: [
                  if (!stageEnabled)
                    Container(
                      margin: const EdgeInsets.only(bottom: 12),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: CcsTheme.resolve(Colors.amber.withOpacity(0.1), background: true),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: Colors.amber.withOpacity(0.4),
                        ),
                      ),
                      child: Row(
                        children: [
                           Icon(
                            Icons.info_outline,
                            size: 16,
                            color: CcsTheme.resolve(Color(0xFFB45309)),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Stage Skipped: This stage will be bypassed when running the pipeline. You can still run it standalone below.',
                              style:  TextStyle(
                                fontSize: 11,
                                color: CcsTheme.resolve(_accentAmber),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (usePrevious != null && onUsePreviousChanged != null) ...[
                    CheckboxListTile(
                      title: Text(
                        usePreviousLabel ?? '',
                        style:  TextStyle(
                          color: CcsTheme.resolve(_textColor),
                          fontSize: 11,
                        ),
                      ),
                      value: usePrevious,
                      onChanged: _running ? null : onUsePreviousChanged,
                      controlAffinity: ListTileControlAffinity.leading,
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                    ),
                    const SizedBox(height: 6),
                  ],
                  // Compact output dir indicator
                  Row(
                    children: [
                      Icon(
                        _batchGlobalOutputDir != null
                            ? Icons.folder_shared_outlined
                            : Icons.folder_outlined,
                        size: 14,
                        color: CcsTheme.resolve(_textMuted),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          _batchGlobalOutputDir != null
                              ? 'Output: ${outputDir ?? _batchGlobalOutputDir} (Shared batch folder)'
                              : 'Output: ${outputDir ?? 'Next to source files'}',
                          style: TextStyle(
                            color:
                                CcsTheme.resolve(outputDir == null &&
                                    _batchGlobalOutputDir == null
                                ? _textMuted
                                : _textSecondary),
                            fontSize: 11,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                        tooltip: 'Choose specific output directory',
                        icon:  Icon(
                          Icons.folder_open,
                          size: 15,
                          color: CcsTheme.resolve(_accentBlue),
                        ),
                        onPressed: _running ? null : onSelectOutput,
                        constraints: const BoxConstraints(
                          minWidth: 26,
                          minHeight: 26,
                        ),
                        padding: EdgeInsets.zero,
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  if (!linked) ...[
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Files (${files.length})',
                          style:  TextStyle(
                            color: CcsTheme.resolve(_textMuted),
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Row(
                          children: [
                            if (onAddFolder != null)
                              TextButton(
                                onPressed: _running ? null : onAddFolder,
                                style: TextButton.styleFrom(
                                  padding: EdgeInsets.zero,
                                  minimumSize: const Size(52, 24),
                                ),
                                child: Text(
                                  folderButtonLabel,
                                  style: const TextStyle(fontSize: 11),
                                ),
                              ),
                            TextButton(
                              onPressed: _running ? null : onAdd,
                              style: TextButton.styleFrom(
                                padding: EdgeInsets.zero,
                                minimumSize: const Size(40, 24),
                              ),
                              child: const Text(
                                'Add',
                                style: TextStyle(fontSize: 11),
                              ),
                            ),
                            TextButton(
                              onPressed: _running || files.isEmpty
                                  ? null
                                  : onClear,
                              style: TextButton.styleFrom(
                                padding: EdgeInsets.zero,
                                minimumSize: const Size(40, 24),
                              ),
                              child:  Text(
                                'Clear',
                                style: TextStyle(
                                  color: CcsTheme.resolve(Colors.red),
                                  fontSize: 11,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Container(
                      height: 150,
                      decoration: BoxDecoration(
                        color: CcsTheme.resolve(_bgColor, background: true),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: _borderColor),
                      ),
                      child: files.isEmpty
                          ?  Center(
                              child: Text(
                                'No files selected',
                                style: TextStyle(
                                  color: CcsTheme.resolve(_textMuted),
                                  fontSize: 11,
                                ),
                              ),
                            )
                          : ListView.separated(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              itemCount: files.length,
                              separatorBuilder: (_, __) =>
                                   Divider(color: CcsTheme.resolve(_borderColor, border: true), height: 1),
                              itemBuilder: (ctx, idx) => Row(
                                children: [
                                  Text(
                                    '${idx + 1}.',
                                    style:  TextStyle(
                                      color: CcsTheme.resolve(_textMuted),
                                      fontSize: 10,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Tooltip(
                                      message: files[idx],
                                      child: Text(
                                        _shortName(files[idx]),
                                        style:  TextStyle(
                                          color: CcsTheme.resolve(_textColor),
                                          fontSize: 11,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ),
                                  IconButton(
                                    icon:  Icon(
                                      Icons.close,
                                      size: 13,
                                      color: CcsTheme.resolve(_textMuted),
                                    ),
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                      minWidth: 20,
                                      minHeight: 20,
                                    ),
                                    onPressed: _running
                                        ? null
                                        : () => onRemove(idx),
                                  ),
                                ],
                              ),
                            ),
                    ),
                  ] else
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: CcsTheme.resolve(_bgColor, background: true),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: _borderColor),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.link, size: 14, color: CcsTheme.resolve(color)),
                          const SizedBox(width: 8),
                           Expanded(
                            child: Text(
                              'Using the previous stage’s outputs. Turn this off to choose files or a folder directly.',
                              style: TextStyle(
                                color: CcsTheme.resolve(_textMuted),
                                fontSize: 11,
                                fontStyle: FontStyle.italic,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 12),
                  if (options != null) ...[
                     Text(
                      'BATCH PARAMETERS · SHARED WITH SINGLE RECORDING',
                      style: TextStyle(
                        color: CcsTheme.resolve(_textMuted),
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Opacity(opacity: stageEnabled ? 1.0 : 0.65, child: options),
                  ],
                ],
              ),
            ),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration:  BoxDecoration(
                border: Border(top: BorderSide(color: CcsTheme.resolve(_borderColor, border: true))),
              ),
              child: Row(
                children: [
                  if (onPrevious != null) ...[
                    OutlinedButton.icon(
                      onPressed: onPrevious,
                      icon: const Icon(Icons.arrow_back, size: 14),
                      label: const Text('Previous'),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: (_running || !runEnabled) ? null : onRun,
                      icon: const Icon(Icons.play_arrow, size: 14),
                      label: Text(
                        runLabel,
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                        ),
                      ),
                      style: FilledButton.styleFrom(
                        backgroundColor: CcsTheme.resolve(color, background: true),
                        foregroundColor: CcsTheme.resolve(Colors.white),
                        disabledBackgroundColor: CcsTheme.panelAlt,
                        padding: const EdgeInsets.symmetric(vertical: 10),
                      ),
                    ),
                  ),
                  if (onNext != null) ...[
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: onNext,
                      icon: const Icon(Icons.arrow_forward, size: 14),
                      label: const Text('Next'),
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

  // ── Batch runners ───────────────────────────────────────────────────────

  void _syncProgressBarFromTracker() {
    final tracker = _batchTracker;
    if (tracker == null || !mounted) return;
    setState(() => _progress = tracker.overallProgress);
  }

  void _startBatchProgress(
    String title,
    List<String> files, {
    List<BatchStageSpec>? stages,
  }) {
    _batchTicker?.cancel();
    _batchVhdrIssues.clear();
    final effectiveStages = stages ??
        [
          BatchStageSpec(
            id: 'stage',
            label: title,
            fileCount: files.length,
          ),
        ];
    _batchTracker = BatchProgressTracker(stages: effectiveStages)
      ..startStage(0, actualFileCount: files.length);
    _batchRunTitle = title;
    _batchCurrent = 'Preparing…';
    _batchDone = 0;
    _batchTotal = files.length;
    _batchFailed = 0;
    _batchFileProgress = 0;
    _batchProgressFinished = false;
    _batchProgressActive = true;
    _batchCancelRequested = false;
    _batchProgressLog.clear();
    _batchFileStatus
      ..clear()
      ..addEntries(files.map((path) => MapEntry(path, 'Waiting')));
    _batchProgressPulse.value++;
    _batchTicker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_batchProgressActive && !_batchProgressFinished) {
        _batchProgressPulse.value++;
      }
    });
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => AnimatedBuilder(
          animation: _batchProgressPulse,
          builder: (_, __) => _buildBatchProgressDialog(dialogContext),
        ),
      ).whenComplete(() {
        _batchProgressActive = false;
        _batchTicker?.cancel();
        _batchTicker = null;
      }),
    );
  }

  void _beginBatchFile(String path, [String status = 'Loading']) {
    _batchTracker?.beginFile(path);
    _updateBatchFile(path, status, progress: 0);
  }

  void _recordBatchVhdrIssues(EegRecording rec) {
    final issues = _extractVhdrIssues(rec);
    if (issues.isEmpty) return;
    var added = false;
    for (final issue in issues) {
      final exists = _batchVhdrIssues.any(
        (e) =>
            e.vhdrPath == issue.vhdrPath &&
            e.kind == issue.kind &&
            e.declaredName == issue.declaredName,
      );
      if (!exists) {
        _batchVhdrIssues.add(issue);
        added = true;
      }
      if (issue.isResolved) {
        _log(
          '  ⚠ BrainVision ${issue.kind} mismatch in ${issue.vhdrFileName}: '
          'declared "${issue.declaredName}", auto-resolved "${issue.resolvedFileName}". '
          'File processed in memory; use "Fix BrainVision Mapping(s)…" after completion to repair the header.',
        );
      } else {
        _log('  ⚠ BrainVision ${issue.kind}: ${issue.summary}');
      }
    }
    if (added) _batchProgressPulse.value++;
  }

  void _updateBatchFile(
    String path,
    String status, {
    double? progress,
    bool completed = false,
    bool skipped = false,
    bool failed = false,
  }) {
    _batchCurrent = '${_shortName(path)} — $status';
    _batchFileStatus[path] = status;
    if (progress != null) {
      _batchFileProgress = progress.clamp(0, 1);
      if (!completed) {
        _batchTracker?.updateFileProgress(_batchFileProgress);
      }
    }
    if (completed) {
      _batchDone++;
      _batchTracker?.completeFile(skipped: skipped, failed: failed);
    }
    if (failed) _batchFailed++;
    _syncProgressBarFromTracker();
    _batchProgressPulse.value++;
  }

  void _finishBatchProgress(String message) {
    _batchTicker?.cancel();
    _batchTicker = null;
    _batchTracker?.finish();
    _batchCurrent = message;
    _batchFileProgress = 1;
    _batchProgressFinished = true;
    _syncProgressBarFromTracker();
    _batchProgressPulse.value++;
  }

  void _transitionBatchStage(
    String stageId,
    String title,
    List<String> files,
  ) {
    _batchRunTitle = title;
    _batchCurrent = 'Preparing…';
    _batchDone = 0;
    _batchTotal = files.length;
    _batchFailed = 0;
    _batchFileProgress = 0;
    _batchFileStatus
      ..clear()
      ..addEntries(files.map((path) => MapEntry(path, 'Waiting')));
    _batchTracker?.startStageById(stageId, actualFileCount: files.length);
    _syncProgressBarFromTracker();
    _batchProgressPulse.value++;
  }

  Widget _buildBatchProgressDialog(BuildContext dialogContext) {
    final tracker = _batchTracker;
    final overall = _batchProgressFinished
        ? 1.0
        : (tracker?.overallProgress ??
                  (_batchTotal == 0
                      ? 1.0
                      : ((_batchDone + _batchFileProgress) / _batchTotal)))
              .clamp(0.0, 1.0);
    final stageSnapshots = tracker?.stageSnapshots ?? const <BatchStageSnapshot>[];
    final repairableIssues = _batchVhdrIssues.where((i) => i.isResolved).toList();
    Color statusColor(String status) {
      if (status.startsWith('Done')) return _accentGreen;
      if (status.startsWith('Failed')) return CcsTheme.accentRed;
      if (status.startsWith('Running') || status.startsWith('Loading')) {
        return _accentBlue;
      }
      return _textMuted;
    }

    return AlertDialog(
      backgroundColor: Theme.of(dialogContext).colorScheme.surface,
      title: Row(
        children: [
           Icon(Icons.account_tree_outlined, color: CcsTheme.resolve(_accentBlue)),
          const SizedBox(width: 10),
          Expanded(child: Text(_batchRunTitle)),
          Text(
            'Stage: $_batchDone / $_batchTotal',
            style:  TextStyle(color: CcsTheme.resolve(_textMuted), fontSize: 13),
          ),
        ],
      ),
      content: SizedBox(
        width: 920,
        height: 600,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (stageSnapshots.length > 1) ...[
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final st in stageSnapshots)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: CcsTheme.resolve(st.isActive
                            ? _accentBlue.withValues(alpha: 0.14)
                            : (st.isCompleted
                                  ? _accentGreen.withValues(alpha: 0.14)
                                  : _bgColor), background: true),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: st.isActive
                              ? _accentBlue
                              : (st.isCompleted ? _accentGreen : _borderColor),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            st.isCompleted
                                ? Icons.check_circle
                                : (st.isActive
                                      ? Icons.timelapse
                                      : Icons.radio_button_unchecked),
                            size: 13,
                            color: CcsTheme.resolve(st.isCompleted
                                ? _accentGreen
                                : (st.isActive ? _accentBlue : _textMuted)),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            '${st.label} (${st.completedCount}/${st.fileCount})',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: st.isActive
                                  ? FontWeight.w600
                                  : FontWeight.normal,
                              color: CcsTheme.resolve(st.isActive || st.isCompleted
                                  ? _textColor
                                  : _textMuted),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
            ],
            Text(
              _batchCurrent,
              style:  TextStyle(
                color: CcsTheme.resolve(_textColor),
                fontWeight: FontWeight.w600,
              ),
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 7),
            LinearProgressIndicator(
              value: overall,
              minHeight: 7,
              borderRadius: BorderRadius.circular(4),
              backgroundColor: CcsTheme.resolve(_panelColor, background: true),
              color: CcsTheme.resolve(_batchFailed > 0 ? _accentAmber : _accentBlue),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Text(
                  '${(overall * 100).toStringAsFixed(1)}% overall'
                  '${_batchFailed > 0 ? ' · $_batchFailed failed' : ''}',
                  style:  TextStyle(color: CcsTheme.resolve(_textMuted), fontSize: 11),
                ),
                const Spacer(),
                Text(
                  [
                    'Elapsed: ${formatBatchDuration(tracker?.elapsed ?? Duration.zero)}',
                    if (!_batchProgressFinished && tracker != null)
                      tracker.estimatedRemainingInfo,
                  ].join(' · '),
                  style:  TextStyle(color: CcsTheme.resolve(_textMuted), fontSize: 11),
                ),
              ],
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: 220,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: CcsTheme.resolve(_bgColor, background: true),
                  border: Border.all(color: _borderColor),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: ListView.builder(
                  itemCount: _batchFileStatus.length,
                  itemBuilder: (_, index) {
                    final entry = _batchFileStatus.entries.elementAt(index);
                    final color = statusColor(entry.value);
                    return ListTile(
                      dense: true,
                      visualDensity: VisualDensity.compact,
                      leading: Icon(
                        entry.value.startsWith('Done')
                            ? Icons.check_circle
                            : entry.value.startsWith('Failed')
                            ? Icons.error
                            : entry.value.startsWith('Running') ||
                                  entry.value.startsWith('Loading')
                            ? Icons.autorenew
                            : Icons.radio_button_unchecked,
                        color: CcsTheme.resolve(color),
                        size: 16,
                      ),
                      title: Text(
                        _shortName(entry.key),
                        style:  TextStyle(
                          color: CcsTheme.resolve(_textColor),
                          fontSize: 11,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: Text(
                        entry.value,
                        style: TextStyle(color: CcsTheme.resolve(color), fontSize: 10),
                      ),
                    );
                  },
                ),
              ),
            ),
            const SizedBox(height: 10),
            Expanded(
              child: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: CcsTheme.resolve(_panelColor, background: true),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: _borderColor),
                ),
                child: ListView.builder(
                  reverse: true,
                  itemCount: _batchProgressLog.length,
                  itemBuilder: (_, index) {
                    final line =
                        _batchProgressLog[_batchProgressLog.length - index - 1];
                    return Text(
                      line,
                      style: TextStyle(
                        color: CcsTheme.resolve(line.contains('ERROR') || line.contains('Failed')
                            ? CcsTheme.accentRed
                            : line.contains('⚠') || line.contains('mismatch')
                            ? _accentAmber
                            : _textSecondary),
                        fontFamily: 'monospace',
                        fontSize: 10.5,
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        OutlinedButton.icon(
          onPressed: _openAppInstance,
          icon: const Icon(Icons.open_in_new, size: 15),
          label: const Text('New Instance'),
        ),
        if (repairableIssues.isNotEmpty)
          OutlinedButton.icon(
            onPressed: () =>
                _showVhdrRepairDialog(List<VhdrMappingIssue>.of(_batchVhdrIssues)),
            icon: const Icon(Icons.build_circle_outlined, size: 15),
            label: Text(
              'Fix ${repairableIssues.length} BrainVision Mapping(s)…',
            ),
            style: OutlinedButton.styleFrom(foregroundColor: CcsTheme.resolve(_accentAmber)),
          ),
        if (_batchProgressFinished && _plotsDir != null)
          TextButton.icon(
            onPressed: _openBatchResultsFolder,
            icon: const Icon(Icons.folder_open),
            label: const Text('Open Reports Folder'),
          ),
        if (_batchProgressFinished && _batchResultCsvs.isNotEmpty)
          FilledButton.icon(
            onPressed: () {
              Navigator.of(dialogContext).pop();
              _viewBatchResults();
            },
            icon: const Icon(Icons.analytics_outlined),
            label: const Text('View Results'),
          ),
        if (!_batchProgressFinished)
          TextButton.icon(
            onPressed: _cancel,
            icon: const Icon(Icons.stop_circle),
            label: const Text('Cancel'),
            style: TextButton.styleFrom(foregroundColor: CcsTheme.resolve(Colors.redAccent)),
          ),
        FilledButton(
          onPressed: _batchProgressFinished
              ? () => Navigator.of(dialogContext).pop()
              : null,
          child: const Text('Close'),
        ),
      ],
    );
  }

  /// Stage 1 across the queue.  Returns the files actually written.
  Future<List<String>> _runBatchPreprocessing({bool standalone = true}) async {
    if (_batchPrepFiles.isEmpty) return const [];
    if (_gedaiEpochError case final error?) {
      _log(error);
      return const [];
    }
    if (standalone) {
      _startBatchProgress(
        'Batch preprocessing',
        _batchPrepFiles,
        stages: [
          BatchStageSpec(
            id: 'prep',
            label: 'Preprocessing',
            fileCount: _batchPrepFiles.length,
            priorWeightPerFile: 12.0,
          ),
        ],
      );
    }
    if (standalone) {
      setState(() {
        _running = true;
        _stopRequested = false;
        _progress = 0;
        _logVisible = true;
      });
    }
    _log('── BATCH PREPROCESSING (${_batchPrepFiles.length} files) ──');
    _syncConfigFromControllers();
    _syncChannelsToConfig();
    final batchDestDir =
        _effectiveBatchPrepOutputDir ?? File(_batchPrepFiles.first).parent.path;
    final batchAudit = await _refreshBatchChannelAudit(
      force: true,
      logToActivity: true,
    );
    if (batchAudit != null) {
      try {
        await File(
          '$batchDestDir${Platform.pathSeparator}Batch_Channel_Audit.json',
        ).writeAsString(
          const JsonEncoder.withIndent('  ').convert(batchAudit.toJson()),
        );
        await File(
          '$batchDestDir${Platform.pathSeparator}Batch_Channel_Audit.csv',
        ).writeAsString(batchAudit.toCsv());
        _log('✓ Batch channel consistency audit saved (Batch_Channel_Audit.csv / .json)');
      } catch (e) {
        _log('⚠ Could not save batch channel audit: $e');
      }
    }
    try {
      final pipelineFile = File(
        '$batchDestDir${Platform.pathSeparator}Preprocessing_Pipeline.json',
      );
      pipelineFile.writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert(_cfg.toPreprocessingJson()),
      );
    } catch (_) {}
    _cfg.saveDefaultPipeline();
    final written = <String>[];
    final batchOutcomes = <PreprocessingOutcomeEntry>[];
    for (var i = 0; i < _batchPrepFiles.length; i++) {
      if (_batchCancelRequested) break;
      final path = _batchPrepFiles[i];
      _beginBatchFile(path, 'Loading');
      _log('[${i + 1}/${_batchPrepFiles.length}] ${_shortName(path)}');
      try {
        final dir = _effectiveBatchPrepOutputDir ?? File(path).parent.path;

        if (_batchSkipExisting) {
          final candClean =
              '$dir${Platform.pathSeparator}${erpOutputName(path, extension: RecordingStorage.extension, epoched: false, cleaned: true)}';
          final candEpo =
              '$dir${Platform.pathSeparator}${erpOutputName(path, extension: RecordingStorage.extension, epoched: true, cleaned: true)}';
          final candSrc =
              '$dir${Platform.pathSeparator}${_stem(path)}_source.${RecordingStorage.extension}';
          String? existing;
          if (_cfg.sourceLocalization &&
              File(candSrc).existsSync() &&
              File(candSrc).lengthSync() > 0) {
            existing = candSrc;
          } else if (File(candEpo).existsSync() &&
              File(candEpo).lengthSync() > 0) {
            existing = candEpo;
          } else if (File(candClean).existsSync() &&
              File(candClean).lengthSync() > 0) {
            existing = candClean;
          }
          if (existing != null) {
            _log(
              '  ↳ Skipping (already preprocessed): ${_shortName(existing)}',
            );
            saveRecordingSubject(existing, _batchSubject(path), path);
            written.add(existing);
            try {
              final existingRec = await _loader.load(existing);
              final entry = PreprocessingOutcomeEntry.fromRecording(
                existingRec,
                status: 'Skipped',
                sourceInputPath: path,
              );
              batchOutcomes.add(entry);
              for (final line in entry.toLogLines()) {
                _log(line);
              }
            } catch (_) {
              batchOutcomes.add(
                PreprocessingOutcomeEntry.fromError(
                  path,
                  'Skipped existing file (${_shortName(existing)})',
                  status: 'Skipped',
                ),
              );
            }
            _updateBatchFile(
              path,
              'Done (Skipped)',
              progress: 1,
              completed: true,
              skipped: true,
            );
            continue;
          }
        }

        var rec = await _resolveBatchChannels(
          await _loadRecordingWithFeedback(path),
        );
        _recordBatchVhdrIssues(rec);
        if (_batchCancelRequested) break;
        final outPath =
            '$dir${Platform.pathSeparator}${erpOutputName(path, extension: RecordingStorage.extension, epoched: rec.isEpoched || _cfg.stimEpochs || _cfg.epochBeforeGedai, cleaned: true)}';
        final nonEegChannels = _resolveNonEegForRecording(
          rec,
          audit: batchAudit,
          mappedByBatchChannels: _batchChannels != null && !rec.isSourceSpace,
        );
        if (nonEegChannels.isNotEmpty) {
          _log('  Excluded / Non-EEG channels: ${nonEegChannels.join(', ')}');
        }

        Map<String, dynamic>? physioSummaryMap;
        if (_cfg.extractPhysioEvents) {
          final physioOpts = _physioOptionsFromCfg();
          if (physioOpts.anyEnabled) {
            try {
              final physio = await _service.extractPhysioEvents(
                recording: rec,
                options: physioOpts,
              );
              final mergedMarkers = mergePhysioMarkers(
                rec.markers,
                physio.markers,
                replacedTypes: physioOpts.selectedEventTypes,
              );
              physioSummaryMap = physio.summary.toJson();
              rec = rec.copyWith(
                markers: mergedMarkers,
                provenance: {
                  ...rec.provenance,
                  'physio_events_summary': physioSummaryMap,
                },
              );
              final stem = _stem(path);
              await writeEeglabEvtSidecar(
                physio.markers,
                '$dir${Platform.pathSeparator}${stem}_physio.evt',
              );
              await writeBidsEventsTsv(
                physio.rawEvents,
                '$dir${Platform.pathSeparator}${stem}_physio_events.tsv',
              );
              _log(
                '  Physio events: blinks=${physio.summary.blinkCount}, eye=${physio.summary.eyeMovementCount}, '
                'EMG=${physio.summary.emgSurgeCount}, ECG=${physio.summary.ecgRPeakCount}',
              );
            } catch (e) {
              _log('  ⚠ Physio event extraction skipped: $e');
            }
          }
        }

        var current = await _service.preprocess(
          recording: rec,
          outputPath: outPath,
          selection: const ViewerSelection.empty(),
          options: _cfg.toPreprocessingOptions(
            nonEegChannels: nonEegChannels,
          ),
          outputOverlapSeconds: (_cfg.stimEpochs || !_cfg.epochBeforeGedai)
              ? 0
              : _cfg.preprocessingOverlapSeconds,
          outputWindowSeconds: _cfg.preprocessingEpochSeconds,
          onProgress: (p, msg) {
            _updateBatchFile(
              path,
              'Running',
              progress: _cfg.sourceLocalization ? p * 0.65 : p,
            );
            if (msg.isNotEmpty) _log('  $msg');
          },
        );
        final sensorOutcomeSource = current;

        var finalPath = outPath;
        if (_cfg.sourceLocalization) {
          final srcPath =
              '$dir${Platform.pathSeparator}'
              '${_stem(path)}_source.${RecordingStorage.extension}';
          current = await _service.preprocess(
            recording: current,
            outputPath: srcPath,
            selection: const ViewerSelection.empty(),
            options: _cfg.toPreprocessingOptions(
              nonEegChannels: const [],
              sourceLocalizationOnly: true,
            ),
            onProgress: (p, msg) {
              _updateBatchFile(
                path,
                'Source Localization',
                progress: 0.65 + p * 0.35,
              );
              if (msg.isNotEmpty) _log('  $msg');
            },
          );
          finalPath = srcPath;
          _log('  ✓ Source: ${_shortName(srcPath)}');
        }

        final outcomeEntry = PreprocessingOutcomeEntry.fromRecording(
          sensorOutcomeSource,
          sourceInputPath: path,
          physioSummary: physioSummaryMap,
        );
        batchOutcomes.add(outcomeEntry);
        for (final line in outcomeEntry.toLogLines()) {
          _log(line);
        }

        saveRecordingSubject(finalPath, _batchSubject(path), path);
        _batchSubjects[finalPath] = _batchSubject(path);
        written.add(finalPath);
        _updateBatchFile(path, 'Done', progress: 1, completed: true);
        _log('✓ Saved: $finalPath');
      } catch (e) {
        final failStatus = _batchCancelRequested ? 'Cancelled' : 'Failed';
        batchOutcomes.add(
          PreprocessingOutcomeEntry.fromError(
            path,
            '$e',
            status: failStatus,
          ),
        );
        _updateBatchFile(
          path,
          failStatus,
          progress: 1,
          completed: true,
          failed: !_batchCancelRequested,
        );
        _log('✗ ERROR on ${_shortName(path)}: $e');
      }
    }
    String? outcomesCsvPath;
    if (batchOutcomes.isNotEmpty) {
      try {
        final csvFile = File(
          '$batchDestDir${Platform.pathSeparator}Batch_Preprocessing_Outcomes.csv',
        );
        final jsonFile = File(
          '$batchDestDir${Platform.pathSeparator}Batch_Preprocessing_Outcomes.json',
        );
        await csvFile.writeAsString(
          PreprocessingOutcomeEntry.buildBatchCollatedCsv(batchOutcomes),
        );
        await jsonFile.writeAsString(
          PreprocessingOutcomeEntry.buildBatchCollatedJson(batchOutcomes),
        );
        outcomesCsvPath = csvFile.path;
        _log('✓ Collated preprocessing outcomes saved: ${csvFile.path}');
      } catch (e) {
        _log('⚠ Could not save collated preprocessing outcome log: $e');
      }
    }
    setState(() {
      _lastBatchPreprocessOutcomes = batchOutcomes;
      _lastBatchPreprocessCsvPath = outcomesCsvPath;
      _batchPrepOutputs
        ..clear()
        ..addAll(written);
      if (standalone) {
        _running = false;
        _progress = 1.0;
      }
    });
    _log(
      '── PREPROCESSING DONE — ${written.length}/'
      '${_batchPrepFiles.length} succeeded ──',
    );
    if (standalone) {
      _finishBatchProgress(
        _batchCancelRequested
            ? 'Batch preprocessing cancelled.'
            : 'Batch preprocessing complete: ${written.length}/${_batchPrepFiles.length} succeeded.',
      );
    }
    return written;
  }

  /// Resolves the file list Stage 2 should consume.
  List<String> _resolveBatchExtractionInputs() {
    if (!_batchFeatUsePrep) return List.of(_batchFeatFiles);
    if (_batchPrepOutputs.isNotEmpty) return List.of(_batchPrepOutputs);
    // Stage 1 has not run in this session — fall back to the expected paths.
    return _batchPrepFiles.map((path) {
      final dir = _effectiveBatchPrepOutputDir ?? File(path).parent.path;
      final suffix = _cfg.sourceLocalization ? '_source' : '_clean';
      final native =
          '$dir${Platform.pathSeparator}${_stem(path)}$suffix.${RecordingStorage.extension}';
      final legacy = '$native.json';
      return !File(native).existsSync() && File(legacy).existsSync()
          ? legacy
          : native;
    }).toList();
  }

  Future<List<String>> _runBatchExtraction({bool standalone = true}) async {
    List<double> windows;
    try {
      windows = _selectedFeatureWindows();
    } on FormatException catch (error) {
      _log(error.message);
      return const [];
    }
    final inputs = _resolveBatchExtractionInputs();
    if (inputs.isEmpty) {
      _log('No files to extract from.');
      return const [];
    }
    if (!_cfg.anyFeature) {
      _log('Select at least one feature family.');
      return const [];
    }
    if (standalone) {
      setState(() {
        _running = true;
        _stopRequested = false;
        _progress = 0;
        _logVisible = true;
      });
    }
    _log('── BATCH FEATURE EXTRACTION (${inputs.length} files) ──');

    // Filename exclusions apply to batch queues.
    final kept = inputs
        .where((p) => !_cfg.exclusions.any((x) => p.contains(x)))
        .toList();
    if (kept.length != inputs.length) {
      _log(
        '  Skipped ${inputs.length - kept.length} file(s) by exclusion '
        'pattern (${_cfg.exclusions.join(', ')}).',
      );
    }
    if (kept.isEmpty) {
      _log('✗ Every file was excluded.');
      if (standalone) setState(() => _running = false);
      return const [];
    }

    if (standalone) {
      _startBatchProgress(
        'Batch feature extraction',
        kept,
        stages: [
          BatchStageSpec(
            id: 'feat',
            label: 'Features',
            fileCount: kept.length,
            priorWeightPerFile: 5.0,
          ),
        ],
      );
    }

    final outDir = _effectiveBatchFeatOutputDir ?? File(kept.first).parent.path;
    Directory(outDir).createSync(recursive: true);
    final combinedPath = '$outDir${Platform.pathSeparator}Batch_features.csv';
    final scratch = await Directory.systemTemp.createTemp(
      'ccs_batch_features_',
    );
    final combinedParts = <String>[];
    final written = <String>[];
    var succeeded = 0;
    final acknowledgedWarnings = <String>{};
    try {
      for (var i = 0; i < kept.length; i++) {
        if (_batchCancelRequested) break;
        final path = kept[i];
        final perFilePath =
            '$outDir${Platform.pathSeparator}${_stem(path)}.features.csv';
        final jobCsv = _cfg.perFileCsv
            ? perFilePath
            : '${scratch.path}${Platform.pathSeparator}part_$i.csv';

        if (_batchSkipExisting &&
            File(perFilePath).existsSync() &&
            File(perFilePath).lengthSync() > 0) {
          _log(
            '[${i + 1}/${kept.length}] ${_shortName(path)} ↳ Skipping (already extracted: ${_shortName(perFilePath)})',
          );
          if (_cfg.combinedCsv) combinedParts.add(perFilePath);
          if (_cfg.perFileCsv) { saveRecordingSubject(perFilePath, _batchSubject(path), path); written.add(perFilePath); }
          succeeded++;
          _updateBatchFile(
            path,
            'Done (Skipped)',
            progress: 1,
            completed: true,
            skipped: true,
          );
          continue;
        }

        _beginBatchFile(path, 'Loading');
        _log('[${i + 1}/${kept.length}] Loading ${_shortName(path)}');
        try {
          // Deliberately retain only one recording at a time. The psiconnect
          // corpus is ~20 GB; loading its 482 previews together exhausted RAM.
          final rec = await _resolveBatchChannels(
            await _loadRecordingWithFeedback(path),
          );
          _recordBatchVhdrIssues(rec);
          if (_batchCancelRequested) break;
          final windowAdvice = featureWindowWarnings(_cfg, rec).join('\n');
          if (windowAdvice.isNotEmpty &&
              acknowledgedWarnings.add(windowAdvice)) {
            if (!await _confirmFeatureWindows(rec)) {
              _batchCancelRequested = true;
              _updateBatchFile(
                path,
                'Cancelled',
                progress: 1,
                completed: true,
                failed: true,
              );
              break;
            }
          }
          final isSource = rec.isSourceSpace;
          final nonEeg = isSource
              ? const <String>[]
              : _resolveNonEegForRecording(
                  rec,
                  audit: _batchChannelAudit,
                  mappedByBatchChannels: _batchChannels != null,
                );
          final options = _cfg.toExtractionOptions(
            nonEegChannels: nonEeg,
            applyExclusions: false,
            isSourceSpace: isSource,
          );
          _updateBatchFile(path, 'Running', progress: 0);
          await _service.run(
            recordings: [rec],
            outputPath: jobCsv,
            epochSeconds: _cfg.epochSeconds,
            windowLengths: windows,
            epochOverlapSeconds: _cfg.epochOverlapSeconds,
            subepochExisting: _cfg.subepochExisting,
            selection: const ViewerSelection.empty(),
            writeCombined: true,
            options: options,
            onProgress: (p, msg) {
              _updateBatchFile(
                path,
                'Running',
                progress: _cfg.generatePdfReport ? p * 0.85 : p,
              );
              if (msg.isNotEmpty) _log('  $msg');
            },
          );

          if (_cfg.combinedCsv) combinedParts.add(jobCsv);

          if (_cfg.perFileCsv) { saveRecordingSubject(perFilePath, _batchSubject(path), path); written.add(perFilePath); }
          if (windows.isEmpty && _cfg.generatePdfReport) {
            _updateBatchFile(path, 'PDF Report', progress: 0.90);
            await _writeReport(
              jobCsv,
              rec,
              options,
              excludedChannels: nonEeg,
              outputPath:
                  '$outDir${Platform.pathSeparator}${_stem(path)}.analysis_report.pdf',
            );
          }
          succeeded++;
          _updateBatchFile(path, 'Done', progress: 1, completed: true);
          _log('✓ ${_shortName(path)}');
        } catch (e) {
          try {
            final partial = File(jobCsv);
            if (partial.existsSync()) partial.deleteSync();
          } catch (_) {}
          _updateBatchFile(
            path,
            _batchCancelRequested ? 'Cancelled' : 'Failed',
            progress: 1,
            completed: true,
            failed: !_batchCancelRequested,
          );
          _log('✗ Failed ${_shortName(path)}: $e');
        }
      }
      var wroteCombined = false;
      if (_cfg.combinedCsv && combinedParts.isNotEmpty) {
        final unifiedHeader = <String>[];
        final seenCols = <String>{};
        for (final partPath in combinedParts) {
          final f = File(partPath);
          if (!f.existsSync()) continue;
          final lines = await f.readAsLines();
          if (lines.isEmpty) continue;
          for (final col in splitFeatureCsvLine(lines.first).map((s) => s.trim())) {
            if (seenCols.add(col)) unifiedHeader.add(col);
          }
        }
        if (unifiedHeader.isNotEmpty) {
          final sink = File(combinedPath).openWrite();
          String csvCell(String v) =>
              v.contains(RegExp(r'[,"\n]')) ? '"${v.replaceAll('"', '""')}"' : v;
          sink.writeln(unifiedHeader.map(csvCell).join(','));
          for (final partPath in combinedParts) {
            final f = File(partPath);
            if (!f.existsSync()) continue;
            final lines = await f.readAsLines();
            if (lines.length < 2) continue;
            final cols = splitFeatureCsvLine(lines.first).map((s) => s.trim()).toList();
            final colIndex = {for (var c = 0; c < cols.length; c++) cols[c]: c};
            for (var r = 1; r < lines.length; r++) {
              if (lines[r].trim().isEmpty) continue;
              final vals = splitFeatureCsvLine(lines[r]);
              sink.writeln([
                for (final h in unifiedHeader)
                  csvCell(
                    colIndex.containsKey(h) && colIndex[h]! < vals.length
                        ? vals[colIndex[h]!]
                        : '',
                  ),
              ].join(','));
            }
          }
          await sink.flush();
          await sink.close();
          wroteCombined = true;
        }
      }
      if (wroteCombined) {
        written.add(combinedPath);
        _log('✓ Combined: $combinedPath');
      } else if (_cfg.combinedCsv) {
        try {
          final emptyCombined = File(combinedPath);
          if (emptyCombined.existsSync()) emptyCombined.deleteSync();
        } catch (_) {}
      }
      setState(() {
        _groupInputCsv = null;
        _batchFeatOutputs
          ..clear()
          ..addAll(written);
        _batchResultCsvs = preferSessionFeatureCsvs(written);
        _plotsDir = null;
      });
      _log(
        '── EXTRACTION DONE — $succeeded/${kept.length} files, '
        '${written.length} CSV output(s) ──',
      );
      if (written.isNotEmpty) {
        final reportDir = Directory(File(written.first).parent.path);
        final reportFile =
            await MethodologyReport.writeBatchMethodologyAndResultsReport(
          outputDir: reportDir,
          config: _cfg,
          inputFiles: kept,
          outputFiles: written,
          fileStatuses: Map<String, String>.from(_batchFileStatus),
        );
        _log('✓ Methodology & Results report: ${reportFile.path}');
      }
      return written;
    } finally {
      try {
        await scratch.delete(recursive: true);
      } catch (_) {}
      if (standalone && mounted) {
        setState(() {
          _running = false;
          _progress = _batchCancelRequested ? _progress : 1.0;
        });
        _finishBatchProgress(
          _batchCancelRequested
              ? 'Batch feature extraction cancelled after $succeeded/${kept.length} files.'
              : 'Batch feature extraction complete: $succeeded/${kept.length} succeeded.',
        );
      }
    }
  }

  /// Plot inputs: prefer per-file CSVs so each recording is plotted on its own,
  /// falling back to the combined CSV (which the plotter now splits by its
  /// `filename` column anyway).
  List<String> _resolveBatchPlotInputs() {
    if (!_batchPlotUseFeat) return List.of(_batchPlotFiles);
    if (_batchFeatOutputs.isNotEmpty) {
      final perFile = _batchFeatOutputs.where(
        (p) => !p.endsWith('Batch_features.csv'),
      );
      return perFile.isNotEmpty ? perFile.toList() : List.of(_batchFeatOutputs);
    }
    final source = _batchFeatUsePrep ? _batchPrepFiles : _batchFeatFiles;
    if (source.isEmpty) return const [];
    final dir = _effectiveBatchFeatOutputDir ?? File(source.first).parent.path;
    return source
        .map((p) => '$dir${Platform.pathSeparator}${_stem(p)}.features.csv')
        .where((p) => File(p).existsSync())
        .toList();
  }

  Future<void> _runBatchPlotting({bool standalone = true}) async {
    final inputs = _resolveBatchPlotInputs();
    if (inputs.isEmpty) {
      _log('No feature CSVs found to plot.');
      return;
    }
    if (standalone) {
      _startBatchProgress(
        'Batch plotting',
        inputs,
        stages: [
          BatchStageSpec(
            id: 'plot',
            label: 'Plotting',
            fileCount: inputs.length,
            priorWeightPerFile: 1.5,
          ),
        ],
      );
      setState(() {
        _running = true;
        _stopRequested = false;
        _progress = 0;
        _logVisible = true;
      });
    }
    _log('── BATCH PLOTTING (${inputs.length} CSV(s)) ──');
    try {
      final outDir =
          _effectiveBatchPlotOutputDir ?? File(inputs.first).parent.path;
      final plotsDir = Directory(
        '$outDir${Platform.pathSeparator}Figures_TopoStats',
      );
      var toPlot = inputs;
      if (_batchSkipExisting && plotsDir.existsSync()) {
        toPlot = inputs.where((path) {
          final recId = _stem(path).replaceFirst(RegExp(r'\.features$'), '');
          final recDir = Directory(
            '${plotsDir.path}${Platform.pathSeparator}$recId',
          );
          final alreadyDone =
              recDir.existsSync() && (recDir.listSync().isNotEmpty);
          if (alreadyDone) {
            _log(
              '  ↳ Skipping plots for ${_shortName(path)} (already plotted in Figures_TopoStats/$recId)',
            );
            _updateBatchFile(
              path,
              'Done (Skipped)',
              progress: 1,
              completed: true,
              skipped: true,
            );
            return false;
          }
          return true;
        }).toList();
      }
      if (toPlot.isNotEmpty) {
        var completedIdx = 0;
        var maxP = 0.0;
        _beginBatchFile(toPlot.first, 'Running');
        await _runPlotting(
          csvPaths: toPlot,
          announce: false,
          outputDir: outDir,
          onProgressUpdate: (p, msg) {
            final clamped = p.clamp(0.0, 1.0);
            if (clamped > maxP) maxP = clamped;
            final scaled = maxP * toPlot.length;
            final targetDone = scaled.floor().clamp(0, toPlot.length);
            while (completedIdx < targetDone) {
              _updateBatchFile(
                toPlot[completedIdx],
                'Done',
                progress: 1,
                completed: true,
              );
              completedIdx++;
              if (completedIdx < toPlot.length) {
                _beginBatchFile(toPlot[completedIdx], 'Running');
              }
            }
            if (completedIdx < toPlot.length) {
              _updateBatchFile(
                toPlot[completedIdx],
                'Running',
                progress: (scaled - completedIdx).clamp(0.0, 0.99),
              );
            }
          },
        );
        while (completedIdx < toPlot.length) {
          _updateBatchFile(
            toPlot[completedIdx],
            'Done',
            progress: 1,
            completed: true,
          );
          completedIdx++;
        }
      } else {
        _log(
          '✓ All requested plots already exist in Figures_TopoStats — skipping re-plotting.',
        );
      }
      if (mounted) {
        setState(() => _batchResultCsvs = preferSessionFeatureCsvs(inputs));
      }
    } finally {
      if (standalone && mounted) {
        setState(() {
          _running = false;
          _progress = 1.0;
        });
      }
      _log('── PLOTTING DONE ──');
      if (standalone) _finishBatchProgress('Batch plotting complete.');
    }
  }

  /// Runs all enabled pipeline stages back to back.
  Future<void> _runFullBatch() async {
    final bool runPrep = _batchStage1Enabled && !_batchPreprocessedInput;
    final bool runFeat = _batchStage2Enabled;
    final bool runPlot = _batchStage3Enabled;

    if (!runPrep && !runFeat && !runPlot) {
      _log('No pipeline stages are enabled.');
      return;
    }

    final initialFeatQueue = runPrep
        ? _batchPrepFiles
        : (_batchFeatUsePrep
              ? _resolveBatchExtractionInputs()
              : _batchFeatFiles);
    final initialPlotQueue = runFeat
        ? initialFeatQueue
        : _resolveBatchPlotInputs();
    final queue = runPrep
        ? _batchPrepFiles
        : (runFeat ? initialFeatQueue : initialPlotQueue);

    if (queue.isEmpty) {
      _log('Queue is empty — add recordings in the active input stage.');
      return;
    }
    setState(() {
      _running = true;
      _stopRequested = false;
      _progress = 0;
      _logVisible = true;
    });
    final stages = <BatchStageSpec>[
      if (runPrep)
        BatchStageSpec(
          id: 'prep',
          label: '1. Preprocess',
          fileCount: _batchPrepFiles.length,
          priorWeightPerFile: 12.0,
        ),
      if (runFeat)
        BatchStageSpec(
          id: 'feat',
          label: '2. Features',
          fileCount: initialFeatQueue.length,
          priorWeightPerFile: 5.0,
        ),
      if (runPlot)
        BatchStageSpec(
          id: 'plot',
          label: '3. Plots',
          fileCount: initialPlotQueue.length,
          priorWeightPerFile: 1.5,
        ),
    ];
    _startBatchProgress('Batch workflow', queue, stages: stages);
    final activeStagesDesc = [
      if (runPrep) 'Stage 1 (Prep)',
      if (runFeat) 'Stage 2 (Features)',
      if (runPlot) 'Stage 3 (Plots)',
    ].join(' → ');
    _log('══ BATCH WORKFLOW ($activeStagesDesc) — ${queue.length} files ══');
    try {
      List<String> preprocessed = const [];
      if (runPrep) {
        preprocessed = await _runBatchPreprocessing(standalone: false);
        if (preprocessed.isEmpty && !_batchSkipExisting) {
          _log('✗ Stage 1 produced nothing — aborting.');
          return;
        }
      } else {
        preprocessed = _resolveBatchExtractionInputs();
      }

      List<String> csvs = const [];
      if (runFeat) {
        _batchFeatUsePrep = runPrep;
        final featInputs = preprocessed.isNotEmpty
            ? preprocessed
            : _resolveBatchExtractionInputs();
        _transitionBatchStage(
          'feat',
          'Full batch pipeline · feature extraction',
          featInputs,
        );
        csvs = await _runBatchExtraction(standalone: false);
        if ((csvs.isEmpty && !_batchSkipExisting) || _batchCancelRequested) {
          _log('Feature stage stopped or produced no output.');
          return;
        }
      } else {
        csvs = _resolveBatchPlotInputs();
      }

      if (runPlot) {
        _batchPlotUseFeat = runFeat;
        final plotInputs = csvs.isNotEmpty ? csvs : _resolveBatchPlotInputs();
        _transitionBatchStage(
          'plot',
          'Full batch pipeline · plotting',
          plotInputs,
        );
        await _runBatchPlotting(standalone: false);
      }

      _log('══ FULL BATCH PIPELINE COMPLETE ══');
      if (_batchOpenGroupAfter && !_batchCancelRequested) {
        await _openBatchGroupStatistics();
      }
    } catch (e) {
      _log('✗ Pipeline error: $e');
    } finally {
      if (mounted) {
        setState(() {
          _running = false;
          _progress = 1.0;
        });
      }
      _finishBatchProgress(
        _batchCancelRequested
            ? 'Full batch pipeline cancelled.'
            : 'Full batch pipeline finished.',
      );
    }
  }

  // ══════════════════════════════════════════════════════════════════════
  //  Shared widgets
  // ══════════════════════════════════════════════════════════════════════

  Widget _loadButton({
    required String label,
    required Color color,
    required VoidCallback? onPressed,
  }) => SizedBox(
    width: double.infinity,
    child: OutlinedButton.icon(
      onPressed: onPressed,
      icon: const Icon(Icons.folder_open, size: 14),
      label: Text(label, style: const TextStyle(fontSize: 12)),
      style: OutlinedButton.styleFrom(
        foregroundColor: CcsTheme.resolve(color),
        side: BorderSide(color: CcsTheme.resolve(color.withValues(alpha: 0.55), border: true)),
        padding: const EdgeInsets.symmetric(vertical: 9),
      ),
    ),
  );

  Widget _stageRunButton({
    required String label,
    required IconData icon,
    required Color color,
    required bool enabled,
    required VoidCallback onPressed,
    String? tooltip,
  }) {
    final button = SizedBox(
      width: double.infinity,
      child: FilledButton.icon(
        onPressed: enabled ? onPressed : null,
        icon: Icon(icon, size: 15),
        label: Text(
          label,
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5),
        ),
        style: FilledButton.styleFrom(
          backgroundColor: CcsTheme.resolve(color, background: true),
          foregroundColor: CcsTheme.resolve(Colors.white),
          disabledBackgroundColor: CcsTheme.panelAlt,
          disabledForegroundColor: _textMuted,
          padding: const EdgeInsets.symmetric(vertical: 11),
        ),
      ),
    );
    return Tooltip(
      message:
          tooltip ??
          '$label using the selected recording and the settings above. Choose an output path before processing starts; the input file is retained.',
      child: button,
    );
  }

  Widget _recordingChip(
    EegRecording rec, {
    bool active = false,
    VoidCallback? onRemove,
  }) => Container(
    margin: const EdgeInsets.only(top: 4),
    padding: const EdgeInsets.all(10),
    decoration: BoxDecoration(
      color: CcsTheme.resolve(active ? _accentBlue.withValues(alpha: 0.15) : _cardColor, background: true),
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: active ? _accentBlue : _borderColor),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              Icons.graphic_eq,
              color: CcsTheme.resolve(active ? _accentBlue : _textMuted),
              size: 14,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                _shortName(rec.path),
                style: TextStyle(
                  fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                  fontSize: 12,
                  color: CcsTheme.resolve(_textColor),
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (onRemove != null)
              IconButton(
                tooltip: 'Remove recording from workspace',
                onPressed: onRemove,
                icon:  Icon(Icons.close, size: 14, color: CcsTheme.resolve(_textMuted)),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 22, minHeight: 22),
              ),
          ],
        ),
        InkWell(
          onTap: () => showRecordingDetails(context, rec),
          child: Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(
              children: [
                Icon(
                  recordingWarnings(rec).isEmpty
                      ? Icons.history
                      : Icons.warning_amber,
                  size: 14,
                  color: CcsTheme.resolve(recordingWarnings(rec).isEmpty
                      ? _textMuted
                      : _accentAmber),
                ),
                const SizedBox(width: 4),
                Text(
                  recordingWarnings(rec).isEmpty
                      ? 'Processing history'
                      : 'History · warnings',
                  style:  TextStyle(fontSize: 11, color: CcsTheme.resolve(_textMuted)),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            _badge('${rec.labels.length} ch', _accentBlue),
            const SizedBox(width: 4),
            _badge('${rec.sampleRate.toStringAsFixed(0)} Hz', _accentAmber),
            const SizedBox(width: 4),
            _badge(
              '${(rec.durationSeconds / 60).toStringAsFixed(1)} min',
              _accentGreen,
            ),
          ],
        ),
      ],
    ),
  );

  Widget _infoBox(String text, Color color) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(8),
    decoration: BoxDecoration(
      color: CcsTheme.resolve(color.withValues(alpha: 0.07), background: true),
      borderRadius: BorderRadius.circular(6),
      border: Border.all(color: color.withValues(alpha: 0.25)),
    ),
    child: Text(
      text,
      style:  TextStyle(color: CcsTheme.resolve(_textMuted), fontSize: 10.5, height: 1.45),
    ),
  );

  Widget _field(
    TextEditingController controller,
    String label, {
    String? suffix,
    String? helper,
    String? error,
  }) => TextField(
    controller: controller,
    enabled: !_running,
    style:  TextStyle(color: CcsTheme.resolve(_textColor), fontSize: 12),
    decoration: InputDecoration(
      labelText: label,
      suffixText: suffix,
      helperText: helper,
      errorText: error,
      helperStyle:  TextStyle(color: CcsTheme.resolve(_textMuted), fontSize: 10),
    ),
  );

  Widget _pipelineBadge({
    required IconData icon,
    required String label,
    required Color color,
  }) => Container(
    width: double.infinity,
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
    decoration: BoxDecoration(
      color: CcsTheme.resolve(color.withValues(alpha: 0.08), background: true),
      borderRadius: BorderRadius.circular(6),
      border: Border.all(color: color.withValues(alpha: 0.35)),
    ),
    child: Row(
      children: [
        Icon(icon, size: 13, color: CcsTheme.resolve(color)),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: CcsTheme.resolve(color), fontSize: 10.5),
          ),
        ),
      ],
    ),
  );

  Widget _subAccordionHeader(String label, bool expanded, VoidCallback onTap) =>
      InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(4),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(
            children: [
              Icon(
                expanded ? Icons.expand_less : Icons.chevron_right,
                size: 15,
                color: CcsTheme.resolve(_textMuted),
              ),
              const SizedBox(width: 4),
              Expanded(child: Text(
                label,
                style:  TextStyle(
                  color: CcsTheme.resolve(_textMuted),
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              )),
            ],
          ),
        ),
      );

  Widget _subLabel(String text) => Padding(
    padding: const EdgeInsets.only(top: 2, bottom: 2),
    child: Text(
      text,
      style:  TextStyle(
        color: CcsTheme.resolve(_textMuted),
        fontSize: 10,
        letterSpacing: 0.6,
        fontWeight: FontWeight.bold,
      ),
    ),
  );

  bool _hasParameterSettings(String label) => [
    'Bandpass + notch filter',
    'Bad channel detection',
    'GEDAI denoising',
    'Interpolate bad channels',
    'PSD band power',
    'Individual Alpha (IAF, Ind. Alpha & Theta)',
    'FOOOF / specparam',
    'IRASA',
    'Nonlinear dynamics',
    'Autocorrelation window (ACW)',
    'MIC',
    'MIM',
    'Granger Causality',
    'GC-TR',
    'GC − GC-TR contrast',
    'Coherence (COH)',
    'PLV',
    'ciPLV',
    'PLI',
    'wPLI',
  ].contains(label);

  Widget _check(String text, bool value, void Function(bool) set) =>
      CheckboxListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        value: value,
        onChanged: _running ? null : (v) => setState(() => set(v!)),
        title: Row(
          children: [
            Expanded(
              child: Text(
                text,
                style:  TextStyle(fontSize: 12, color: CcsTheme.resolve(_textColor)),
              ),
            ),
            if (_hasParameterSettings(text))
              IconButton(
                tooltip: '$text parameters',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.settings, size: 15),
                onPressed: _running
                    ? null
                    : () async {
                        final stage =
                            [
                              'Bandpass + notch filter',
                              'Bad channel detection',
                              'GEDAI denoising',
                              'Interpolate bad channels',
                            ].contains(text)
                            ? 'Preprocessing'
                            : 'Feature Extraction';
                        await showProcessingSettings(
                          context,
                          _cfg,
                          stage,
                          section: switch (text) {
                            'Bandpass + notch filter' => 'Filter',
                            'GEDAI denoising' => 'GEDAI',
                            'PSD band power' => 'PSD',
                            'Individual Alpha (IAF, Ind. Alpha & Theta)' => 'IAF',
                            'FOOOF / specparam' => 'FOOOF',
                            'IRASA' => 'IRASA',
                            'Nonlinear dynamics' => 'Nonlinear',
                            'Autocorrelation window (ACW)' => 'ACW',
                            'Granger Causality' ||
                            'GC-TR' ||
                            'GC − GC-TR contrast' => text,
                            'MIC' ||
                            'MIM' => text,

                            'Coherence (COH)' ||
                            'PLV' ||
                            'ciPLV' ||
                            'PLI' ||
                            'wPLI' => text,
                            _ => 'Bad channels',
                          },
                          availableChannels: _connectivityLabels,
                        );
                        if (mounted) setState(() {});
                      },
              ),
          ],
        ),
      );

  Widget _badge(String label, Color color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: CcsTheme.resolve(color.withValues(alpha: 0.1), background: true),
      borderRadius: BorderRadius.circular(3),
      border: Border.all(color: color.withValues(alpha: 0.3)),
    ),
    child: Text(
      label,
      style: TextStyle(color: CcsTheme.resolve(color), fontSize: 10, fontWeight: FontWeight.w600),
    ),
  );

  // ── Coming-soon tab helpers ──────────────────────────────────────────────

  // Retained for future pipeline modules.
  // ignore: unused_element
  Widget _buildComingSoonTab({
    required IconData icon,
    required String title,
    required Color color,
    required String description,
    required List<String> capabilities,
  }) {
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 480),
        padding: const EdgeInsets.all(40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                color: CcsTheme.resolve(color.withValues(alpha: 0.1), background: true),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: color.withValues(alpha: 0.25)),
              ),
              child: Icon(icon, size: 36, color: CcsTheme.resolve(color.withValues(alpha: 0.7))),
            ),
            const SizedBox(height: 20),
            Text(
              title,
              style:  TextStyle(
                color: CcsTheme.resolve(_textColor),
                fontSize: 22,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
              decoration: BoxDecoration(
                color: CcsTheme.resolve(color.withValues(alpha: 0.12), background: true),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: color.withValues(alpha: 0.3)),
              ),
              child: Text(
                'Coming Soon',
                style: TextStyle(
                  color: CcsTheme.resolve(color),
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 0.5,
                ),
              ),
            ),
            const SizedBox(height: 18),
            Text(
              description,
              textAlign: TextAlign.center,
              style:  TextStyle(
                color: CcsTheme.resolve(_textMuted),
                fontSize: 13,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 24),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: CcsTheme.resolve(_cardColor.withValues(alpha: 0.5), background: true),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: _borderColor),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                   Text(
                    'Planned capabilities',
                    style: TextStyle(
                      color: CcsTheme.resolve(_textSecondary),
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 0.5,
                    ),
                  ),
                  const SizedBox(height: 10),
                  for (final item in capabilities)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.circle,
                            size: 5,
                            color: CcsTheme.resolve(color.withValues(alpha: 0.6)),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              item,
                              style:  TextStyle(
                                color: CcsTheme.resolve(_textMuted),
                                fontSize: 12,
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
      ),
    );
  }

  // ── Log panel ───────────────────────────────────────────────────────────

  Widget _buildLogPanel() {
    if (!_logVisible) return const SizedBox.shrink();
    return Container(
      height: 170,
      decoration:  BoxDecoration(
        color: CcsTheme.resolve(_panelColor, background: true),
        border: Border(top: BorderSide(color: CcsTheme.resolve(_borderColor, border: true))),
      ),
      child: Column(
        children: [
          SizedBox(
            height: 32,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                   Icon(Icons.terminal, size: 13, color: CcsTheme.resolve(_accentBlue)),
                  const SizedBox(width: 6),
                   Text(
                    'ACTIVITY LOG',
                    style: TextStyle(
                      color: CcsTheme.resolve(_accentBlue),
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 0.8,
                    ),
                  ),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: () => setState(() => _logs.clear()),
                    icon: const Icon(Icons.clear_all, size: 12),
                    label: const Text('Clear', style: TextStyle(fontSize: 11)),
                    style: TextButton.styleFrom(
                      foregroundColor: CcsTheme.resolve(_textMuted),
                      minimumSize: Size.zero,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                  ),
                  IconButton(
                    icon:  Icon(Icons.close, size: 14, color: CcsTheme.resolve(_textMuted)),
                    onPressed: () => setState(() => _logVisible = false),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 28,
                      minHeight: 28,
                    ),
                  ),
                ],
              ),
            ),
          ),
           Divider(color: CcsTheme.resolve(_borderColor, border: true), height: 1),
          Expanded(
            child: _logs.isEmpty
                ?  Center(
                    child: Text(
                      'No activity yet.',
                      style: TextStyle(color: CcsTheme.resolve(_textMuted), fontSize: 12),
                    ),
                  )
                : ListView.builder(
                    reverse: true,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 4,
                    ),
                    itemCount: _logs.length,
                    itemBuilder: (context, i) {
                      final line = _logs[_logs.length - 1 - i];
                      var color = _textMuted;
                      if (line.startsWith('✗') || line.contains('ERROR')) {
                        color = const Color(0xFFEF4444);
                      } else if (line.startsWith('✓')) {
                        color = _accentGreen;
                      } else if (line.startsWith('⚠')) {
                        color = _accentAmber;
                      } else if (line.startsWith('──') ||
                          line.startsWith('══')) {
                        color = _accentBlue;
                      }
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 1),
                        child: Text(
                          line,
                          style: TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 11,
                            color: CcsTheme.resolve(color),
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

  // ── Path helpers ────────────────────────────────────────────────────────

  String _shortName(String path) => path.split(Platform.pathSeparator).last;

  /// Filename without any known recording extension.
  String _stem(String path) => _shortName(path).replaceAll(
    RegExp(
      r'(?:\.(?:ccseeg|edf|set|fif|mat|vhdr|json|orb|signal|csv))+$',
      caseSensitive: false,
    ),
    '',
  );

  String _durationLabel(DurationMode mode) => switch (mode) {
    DurationMode.full => 'Full recording',
    DurationMode.interval => 'Custom interval',
    DurationMode.bins => 'Fixed-size bins',
    DurationMode.middleTwoMinutes => 'Middle 2 minutes',
  };
}

class _HeadmapLayout {
  const _HeadmapLayout({
    required this.cx,
    required this.cy,
    required this.r,
    required this.centers,
  });

  final double cx;
  final double cy;
  final double r;
  final List<Offset> centers;
}

class _InteractiveChannelHeadmap extends StatefulWidget {
  const _InteractiveChannelHeadmap({
    required this.plotted,
    required this.locatedLabels,
    this.highlightedChannelIdx,
    this.onSelectChannel,
    this.onHoverChannel,
  });

  final List<({int index, String raw, String mapped})> plotted;
  final List<String> locatedLabels;
  final int? highlightedChannelIdx;
  final ValueChanged<int>? onSelectChannel;
  final ValueChanged<int?>? onHoverChannel;

  @override
  State<_InteractiveChannelHeadmap> createState() =>
      _InteractiveChannelHeadmapState();
}

class _InteractiveChannelHeadmapState extends State<_InteractiveChannelHeadmap> {
  int? _localHoverPos;

  int? _hitTestPos(Offset localPos, _HeadmapLayout layout, double maxDist) {
    var bestPos = -1;
    var bestD2 = maxDist * maxDist;
    for (var i = 0; i < layout.centers.length; i++) {
      final d = layout.centers[i] - localPos;
      final d2 = d.dx * d.dx + d.dy * d.dy;
      if (d2 <= bestD2) {
        bestD2 = d2;
        bestPos = i;
      }
    }
    return bestPos >= 0 ? bestPos : null;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        final layout = _ChannelHeadmapPainter.computeLayout(
          size,
          widget.locatedLabels,
        );
        int? extHighlightPos;
        final hiChan = widget.highlightedChannelIdx;
        if (hiChan != null) {
          for (var i = 0; i < widget.plotted.length; i++) {
            if (widget.plotted[i].index == hiChan) {
              extHighlightPos = i;
              break;
            }
          }
        }
        final activePos = _localHoverPos ?? extHighlightPos;
        final activeEntry =
            (activePos != null && activePos >= 0 && activePos < widget.plotted.length)
            ? widget.plotted[activePos]
            : null;
        return MouseRegion(
          cursor: activePos != null
              ? SystemMouseCursors.click
              : SystemMouseCursors.basic,
          onHover: (ev) {
            final hit = _hitTestPos(ev.localPosition, layout, 14.0);
            if (hit != _localHoverPos) {
              setState(() => _localHoverPos = hit);
              widget.onHoverChannel?.call(
                hit != null ? widget.plotted[hit].index : null,
              );
            }
          },
          onExit: (_) {
            if (_localHoverPos != null) {
              setState(() => _localHoverPos = null);
              widget.onHoverChannel?.call(null);
            }
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (details) {
              final hit = _hitTestPos(details.localPosition, layout, 18.0);
              if (hit != null && hit < widget.plotted.length) {
                widget.onSelectChannel?.call(widget.plotted[hit].index);
              }
            },
            child: CustomPaint(
              painter: _ChannelHeadmapPainter(
                widget.locatedLabels,
                layout: layout,
                highlightedPos: activePos,
                highlightCallout: activeEntry != null
                    ? '#${activeEntry.index + 1} ${activeEntry.mapped}'
                    : null,
              ),
              child: const SizedBox.expand(),
            ),
          ),
        );
      },
    );
  }
}

class _ChannelHeadmapPainter extends CustomPainter {
  const _ChannelHeadmapPainter(
    this.locatedLabels, {
    this.layout,
    this.highlightedPos,
    this.highlightCallout,
  });

  final List<String> locatedLabels;
  final _HeadmapLayout? layout;
  final int? highlightedPos;
  final String? highlightCallout;

  static _HeadmapLayout computeLayout(Size size, List<String> locatedLabels) {
    final side = size.width < size.height ? size.width : size.height;
    const headRadiusM = 0.095;
    final pts = locatedLabels.isEmpty ? null : topoPositions(locatedLabels);
    var yCenter = 0.0;
    if (pts != null) {
      for (var i = 0; i < locatedLabels.length; i++) {
        if (locatedLabels[i].trim().toUpperCase() == 'CZ') {
          yCenter = pts[i].y;
          break;
        }
      }
    }
    var maxXM = headRadiusM * 1.12;
    var maxYM = headRadiusM * 1.16;
    if (pts != null) {
      for (final p in pts) {
        final ax = p.x.abs() * 1.06;
        final ay = (p.y - yCenter).abs() * 1.06;
        if (ax > maxXM) maxXM = ax;
        if (ay > maxYM) maxYM = ay;
      }
    }
    final pxPerMetre = math.min(
      (size.width * 0.46) / maxXM,
      (size.height * 0.45) / maxYM,
    );
    final r = (headRadiusM * pxPerMetre).clamp(22.0, side * 0.42);
    final cx = size.width / 2;
    final cy = size.height / 2 + 4;
    final centers = pts == null
        ? const <Offset>[]
        : [
            for (final p in pts)
              Offset(cx + p.x * pxPerMetre, cy - (p.y - yCenter) * pxPerMetre),
          ];
    return _HeadmapLayout(cx: cx, cy: cy, r: r, centers: centers);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final l = layout ?? computeLayout(size, locatedLabels);
    final cx = l.cx;
    final cy = l.cy;
    final r = l.r;

    final headPaint = Paint()
      ..style = PaintingStyle.stroke
      ..color = _textMuted
      ..strokeWidth = 1.4;
    final guidePaint = Paint()
      ..style = PaintingStyle.stroke
      ..color = _textMuted.withOpacity(0.28)
      ..strokeWidth = 0.9;

    // Literature-style 10-05 inner 10-20 reference circle and Nz-Iz / T9-T10 axes.
    canvas.drawCircle(Offset(cx, cy), r * 0.78, guidePaint);
    canvas.drawLine(Offset(cx, cy - r), Offset(cx, cy + r), guidePaint);
    canvas.drawLine(Offset(cx - r, cy), Offset(cx + r, cy), guidePaint);

    // Outer head perimeter, nose, and ears.
    canvas.drawCircle(Offset(cx, cy), r, headPaint);
    final nose = Path()
      ..moveTo(cx - r * 0.12, cy - r * 0.99)
      ..lineTo(cx, cy - r * 1.13)
      ..lineTo(cx + r * 0.12, cy - r * 0.99);
    canvas.drawPath(nose, headPaint);
    canvas.drawOval(
      Rect.fromCenter(center: Offset(cx - r * 1.03, cy), width: r * 0.1, height: r * 0.34),
      headPaint,
    );
    canvas.drawOval(
      Rect.fromCenter(center: Offset(cx + r * 1.03, cy), width: r * 0.1, height: r * 0.34),
      headPaint,
    );

    if (l.centers.isEmpty) return;
    final dotPaint = Paint()..color = const Color(0xFF22C55E);
    final dotRadius = l.centers.length > 100 ? 2.4 : 3.2;
    for (var i = 0; i < l.centers.length; i++) {
      if (i == highlightedPos) continue;
      final pt = l.centers[i];
      canvas.drawCircle(pt, dotRadius, dotPaint);
      if (l.centers.length <= 64) {
        final tp = TextPainter(
          text: TextSpan(
            text: locatedLabels[i],
            style: TextStyle(fontSize: 8.5, color: CcsTheme.resolve(_textSecondary)),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, Offset(pt.dx - tp.width / 2, pt.dy + 3.5));
      }
    }

    // Highlighted / hovered dot + floating pill callout.
    final hi = highlightedPos;
    if (hi != null && hi >= 0 && hi < l.centers.length) {
      final pt = l.centers[hi];
      canvas.drawCircle(
        pt,
        dotRadius + 4.0,
        Paint()..color = const Color(0xFFF59E0B).withOpacity(0.28),
      );
      canvas.drawCircle(
        pt,
        dotRadius + 1.8,
        Paint()
          ..color = const Color(0xFFF59E0B)
          ..style = PaintingStyle.fill,
      );
      canvas.drawCircle(
        pt,
        dotRadius + 1.8,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2,
      );
      final labelText = highlightCallout ?? locatedLabels[hi];
      final tp = TextPainter(
        text: TextSpan(
          text: labelText,
          style: const TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w700,
            color: Colors.white,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final boxW = tp.width + 10;
      final boxH = tp.height + 6;
      final bx = (pt.dx - boxW / 2)
          .clamp(4.0, math.max(4.0, size.width - boxW - 4.0))
          .toDouble();
      final aboveY = pt.dy - dotRadius - boxH - 5.0;
      final by = (aboveY >= 4.0
              ? aboveY
              : (pt.dy + dotRadius + 5.0)
                  .clamp(4.0, math.max(4.0, size.height - boxH - 4.0)))
          .toDouble();
      final rrect = RRect.fromRectAndRadius(
        Rect.fromLTWH(bx, by, boxW, boxH),
        const Radius.circular(5),
      );
      canvas.drawRRect(rrect, Paint()..color = const Color(0xFF0F172A).withOpacity(0.92));
      canvas.drawRRect(
        rrect,
        Paint()
          ..color = const Color(0xFFF59E0B)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.0,
      );
      tp.paint(canvas, Offset(bx + 5, by + 3));
    }
  }

  @override
  bool shouldRepaint(covariant _ChannelHeadmapPainter old) =>
      old.highlightedPos != highlightedPos ||
      old.highlightCallout != highlightCallout ||
      old.locatedLabels.length != locatedLabels.length ||
      !_listEquals(old.locatedLabels, locatedLabels);

  static bool _listEquals(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

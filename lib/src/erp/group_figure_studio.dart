import '../ui_settings.dart';
import 'plot_style.dart';
import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle, Clipboard, ClipboardData;
import '../extraction_service.dart';
import '../group_statistics_plots.dart';
import '../theme.dart';
import 'analysis_output.dart';

class ErpGroupFigureStudioSettings {
  const ErpGroupFigureStudioSettings({
    required this.folder,
    required this.output,
    required this.mode,
    required this.plotDifferences,
    this.includeConditionErps = false,
    required this.series,
    required this.facet,
    required this.row,
    required this.channels,
    required this.start,
    required this.end,
    required this.showWindow,
    required this.autoSize,
    required this.width,
    required this.height,
    required this.dpi,
    required this.font,
    required this.line,
    required this.xmin,
    required this.xmax,
    required this.ymin,
    required this.ymax,
    required this.error,
    required this.negativeUp,
    required this.colorLimit,
    required this.colormap,
    required this.selectedConditions,
    required this.selectedFacetsByFactor,
    required this.differencePairs,
    required this.colors,
    this.conditionA,
    this.conditionB,
    required this.fmin,
    required this.fmax,
    required this.nfreq,
    required this.baseline0,
    required this.baseline1,
    required this.predictor,
    this.autoUpdateOnWindowChange = true,
    this.polarity = 1.0,
    this.lastImagePath,
    this.lastImageBytes,
    this.lastStatus = '',
  });

  final String folder;
  final String output;
  final String mode;
  final bool plotDifferences;
  final bool includeConditionErps;
  final String? series;
  final String? facet;
  final String? row;
  final String channels;
  final String start;
  final String end;
  final bool showWindow;
  final bool autoSize;
  final String width;
  final String height;
  final String dpi;
  final String font;
  final String line;
  final String xmin;
  final String xmax;
  final String ymin;
  final String ymax;
  final String error;
  final bool negativeUp;
  final String colorLimit;
  final String colormap;
  final Set<String> selectedConditions;
  final Map<String, Set<String>> selectedFacetsByFactor;
  final List<List<String>> differencePairs;
  final Map<String, int> colors;
  final String? conditionA;
  final String? conditionB;
  final String fmin;
  final String fmax;
  final String nfreq;
  final String baseline0;
  final String baseline1;
  final String predictor;
  final bool autoUpdateOnWindowChange;
  final double polarity;
  final String? lastImagePath;
  final Uint8List? lastImageBytes;
  final String lastStatus;
}

class ErpGroupFigureStudioResult {
  const ErpGroupFigureStudioResult({
    this.csvPath,
    this.isRemeasured = false,
    this.windowStartMs,
    this.windowEndMs,
    this.roi,
    this.settings,
  });

  final String? csvPath;
  final bool isRemeasured;
  final double? windowStartMs;
  final double? windowEndMs;
  final String? roi;
  final ErpGroupFigureStudioSettings? settings;
}

class ErpGroupFigureStudio extends StatefulWidget {
  const ErpGroupFigureStudio({
    super.key,
    required this.inspection,
    required this.csvPath,
    required this.config,
    required this.levelOrder,
    required this.excludedLevels,
    required this.findPython,
    this.differenceOnly = false,
    this.initialPlotDifferences = false,
    this.initialIncludeConditions = false,
    this.initialDifferencePairs = const [],
    this.initialSettings,
    this.onSettingsChanged,
  });

  static final Map<String, ErpGroupFigureStudioSettings> savedSettingsByFolder =
      {};

  final Map<String, dynamic> inspection;
  final String csvPath;
  final StatsPlotLayoutConfig config;
  final Map<String, List<String>> levelOrder;
  final Map<String, Set<String>> excludedLevels;
  final Future<String?> Function() findPython;
  final bool differenceOnly;
  final bool initialPlotDifferences;
  final bool initialIncludeConditions;
  final List<List<String>> initialDifferencePairs;
  final ErpGroupFigureStudioSettings? initialSettings;
  final ValueChanged<ErpGroupFigureStudioSettings>? onSettingsChanged;

  @override
  State<ErpGroupFigureStudio> createState() => _ErpGroupFigureStudioState();
}

class _ErpGroupFigureStudioState extends State<ErpGroupFigureStudio> {
  final folder = TextEditingController(),
      output = TextEditingController(),
      channels = TextEditingController(text: 'Cz');
  final width = TextEditingController(text: '12'),
      height = TextEditingController(text: '7'),
      dpi = TextEditingController(text: '300'),
      font = TextEditingController(text: '10'),
      line = TextEditingController(text: '1.6');
  final start = TextEditingController(text: '300'),
      end = TextEditingController(text: '600'),
      predictor = TextEditingController(text: 'Class_B_minus_A');
  final xmin = TextEditingController(),
      xmax = TextEditingController(),
      ymin = TextEditingController(),
      ymax = TextEditingController(),
      colorLimit = TextEditingController();
  final fmin = TextEditingController(text: '2'),
      fmax = TextEditingController(text: '40'),
      nfreq = TextEditingController(text: '24'),
      baseline0 = TextEditingController(text: '-200'),
      baseline1 = TextEditingController(text: '0');

  String mode = 'erp', error = 'SEM', colormap = 'RdBu_r', status = '';
  String? series, facet, row, conditionA, conditionB;
  bool busy = false, negativeUp = false, autoSize = true, showWindow = true;
  bool plotDifferences = false;
  bool includeConditionErps = false;
  bool autoUpdateOnWindowChange = true;
  bool includeUnassigned = false;
  double smoothingMs = 0;
  double polarity = 1.0;
  double epochMinMs = -200.0;
  double epochMaxMs = 800.0;
  bool cancelled = false;
  String? image;
  Uint8List? imageBytes;
  int imageRevision = 0;
  List<String> availableChannels = [];
  List<String> warnings = [];
  String? plotErrorDetails;
  Process? process;
  late final Map<String, int> colors;
  final Set<String> selectedConditions = {};
  final Map<String, Set<String>> selectedFacetsByFactor = {};
  final List<List<String>> differencePairs = [];

  Set<String> get selectedFacets => facet == null
      ? const <String>{}
      : selectedFacetsByFactor.putIfAbsent(
          facet!,
          () => Set<String>.from(_orderedLevels(facet)),
        );

  static const _defaultPalette = [
    0xFF0072B2,
    0xFFD55E00,
    0xFF009E73,
    0xFFCC79A7,
    0xFFB45309,
    0xFF6D28D9,
    0xFF0284C7,
    0xFF334155,
  ];

  Map<String, dynamic> get levels => Map<String, dynamic>.from(
    widget.inspection['factor_levels'] as Map? ?? {},
  );

  List<String> _orderedLevels(String? factor) {
    if (factor == null) return const [];
    final raw = (levels[factor] as List? ?? const []).map((v) => '$v').toList();
    final excl = widget.excludedLevels[factor] ?? const <String>{};
    final allowed = raw.where((v) => !excl.contains(v)).toList();
    final custom = widget.levelOrder[factor];
    if (custom == null || custom.isEmpty) return allowed;
    return [
      for (final l in custom)
        if (allowed.contains(l)) l,
      for (final l in allowed)
        if (!custom.contains(l)) l,
    ];
  }

  String get _folderKey {
    final p = folder.text.trim();
    return p.isNotEmpty ? p : widget.csvPath;
  }

  ErpGroupFigureStudioSettings _snapshotSettings() => ErpGroupFigureStudioSettings(
    folder: folder.text,
    output: output.text,
    mode: mode,
    plotDifferences: plotDifferences,
    includeConditionErps: includeConditionErps,
    series: series,
    facet: facet,
    row: row,
    channels: channels.text,
    start: start.text,
    end: end.text,
    showWindow: showWindow,
    autoSize: autoSize,
    width: width.text,
    height: height.text,
    dpi: dpi.text,
    font: font.text,
    line: line.text,
    xmin: xmin.text,
    xmax: xmax.text,
    ymin: ymin.text,
    ymax: ymax.text,
    error: error,
    negativeUp: negativeUp,
    colorLimit: colorLimit.text,
    colormap: colormap,
    selectedConditions: Set<String>.from(selectedConditions),
    selectedFacetsByFactor: {
      for (final e in selectedFacetsByFactor.entries)
        e.key: Set<String>.from(e.value),
    },
    differencePairs: [
      for (final p in differencePairs) [p[0], p[1]],
    ],
    colors: Map<String, int>.from(colors),
    conditionA: conditionA,
    conditionB: conditionB,
    fmin: fmin.text,
    fmax: fmax.text,
    nfreq: nfreq.text,
    baseline0: baseline0.text,
    baseline1: baseline1.text,
    predictor: predictor.text,
    autoUpdateOnWindowChange: autoUpdateOnWindowChange,
    polarity: polarity,
    lastImagePath: image,
    lastImageBytes: imageBytes,
    lastStatus: status,
  );

  void _persistSettings() {
    final snap = _snapshotSettings();
    ErpGroupFigureStudio.savedSettingsByFolder[_folderKey] = snap;
    widget.onSettingsChanged?.call(snap);
  }

  void _setStudioState(VoidCallback fn) {
    setState(fn);
    _persistSettings();
  }

  @override
  void initState() {
    super.initState();
    final defaultFolder = erpAnalysisFolderForTable(widget.csvPath);
    final saved =
        widget.initialSettings ??
        ErpGroupFigureStudio.savedSettingsByFolder[defaultFolder];

    final conditions = _orderedLevels('Condition')
        .where((c) => c != 'B_minus_A' && c != 'B - A')
        .toList();

    if (saved != null && !widget.differenceOnly) {
      folder.text = saved.folder.isNotEmpty ? saved.folder : defaultFolder;
      output.text = saved.output.isNotEmpty
          ? saved.output
          : '${folder.text}${Platform.pathSeparator}Publication_Figures_Groups';
      mode = saved.mode;
      plotDifferences = saved.plotDifferences;
      includeConditionErps = saved.includeConditionErps;
      series = saved.series;
      facet = saved.facet;
      row = saved.row;
      channels.text = saved.channels;
      start.text = saved.start;
      end.text = saved.end;
      showWindow = saved.showWindow;
      autoSize = saved.autoSize;
      width.text = saved.width;
      height.text = saved.height;
      dpi.text = saved.dpi;
      font.text = saved.font;
      line.text = saved.line;
      xmin.text = saved.xmin;
      xmax.text = saved.xmax;
      ymin.text = saved.ymin;
      ymax.text = saved.ymax;
      error = saved.error;
      negativeUp = saved.negativeUp;
      colorLimit.text = saved.colorLimit;
      colormap = saved.colormap;
      colors = Map<String, int>.from(saved.colors);
      for (final e in widget.config.seriesColors.entries) {
        colors.putIfAbsent(e.key, () => e.value);
      }
      final validConds = saved.selectedConditions
          .where((c) => conditions.contains(c))
          .toSet();
      selectedConditions.addAll(validConds.isNotEmpty ? validConds : conditions);
      for (final e in saved.selectedFacetsByFactor.entries) {
        final allowed = _orderedLevels(e.key);
        final kept = e.value.where((v) => allowed.contains(v)).toSet();
        selectedFacetsByFactor[e.key] = kept.isNotEmpty
            ? kept
            : Set<String>.from(allowed);
      }
      if (saved.differencePairs.isNotEmpty) {
        differencePairs.addAll(
          saved.differencePairs.map((p) => [p[0], p[1]]),
        );
      } else if (widget.initialDifferencePairs.isNotEmpty) {
        differencePairs.addAll(
          widget.initialDifferencePairs.map((p) => [p[0], p[1]]),
        );
      }
      conditionA = conditions.contains(saved.conditionA)
          ? saved.conditionA
          : (conditions.contains('Freq') ? 'Freq' : conditions.firstOrNull);
      conditionB = conditions.contains(saved.conditionB)
          ? saved.conditionB
          : (conditions.contains('Rare')
                ? 'Rare'
                : (conditions.length > 1
                      ? conditions[1]
                      : conditions.firstOrNull));
      fmin.text = saved.fmin;
      fmax.text = saved.fmax;
      nfreq.text = saved.nfreq;
      baseline0.text = saved.baseline0;
      baseline1.text = saved.baseline1;
      predictor.text = saved.predictor;
      autoUpdateOnWindowChange = saved.autoUpdateOnWindowChange;
      polarity = saved.polarity;
      image = saved.lastImagePath;
      imageBytes = saved.lastImageBytes;
      status = saved.lastStatus;
    } else {
      folder.text = defaultFolder;
      output.text =
          '${folder.text}${Platform.pathSeparator}Publication_Figures_Groups';
      series = widget.config.seriesFactor;
      facet = widget.config.facetColFactor;
      row = widget.config.facetRowFactor;
      // Condition is an intrinsic axis in ERP/Topo figures — never duplicate it as a facet!
      if (facet?.toLowerCase() == 'condition') {
        facet = levels.keys.firstWhere(
          (f) =>
              f != 'participant_id' &&
              f != 'subjid' &&
              f != series &&
              f != row &&
              f.toLowerCase() != 'condition' &&
              f.toLowerCase() != 'filename' &&
              f.toLowerCase() != 'chan',
          orElse: () => '',
        );
        if (facet!.isEmpty) facet = null;
      }
      if (row?.toLowerCase() == 'condition') row = null;
      colors = Map.from(widget.config.seriesColors);

      // Default ROI channels from inspection's Chan column (e.g. Pz+CP2+CP1 -> Pz, CP2, CP1)
      final chanLevels = (levels['Chan'] as List? ?? const [])
          .map((e) => '$e'.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      if (chanLevels.isNotEmpty) {
        channels.text = chanLevels.first
            .split(RegExp(r'[+,;\s]+'))
            .where((s) => s.isNotEmpty)
            .join(', ');
      }

      selectedConditions.addAll(conditions);
      if (facet != null) {
        selectedFacetsByFactor[facet!] = Set<String>.from(_orderedLevels(facet));
      }

      conditionA = conditions.contains('Freq') ? 'Freq' : conditions.firstOrNull;
      conditionB = conditions.contains('Rare')
          ? 'Rare'
          : conditions.length > 1
          ? conditions[1]
          : conditions.firstOrNull;

      plotDifferences = widget.initialPlotDifferences;
      if (widget.initialDifferencePairs.isNotEmpty) {
        differencePairs.addAll(
          widget.initialDifferencePairs.map((p) => [p[0], p[1]]),
        );
      } else if (conditions.length >= 2) {
        final base = conditions.contains('Freq') ? 'Freq' : conditions.first;
        for (final c in conditions) {
          if (c != base) differencePairs.add([c, base]);
        }
      }

      if (widget.differenceOnly) mode = 'difference_table';
    }

    for (final ctrl in [
      folder,
      output,
      channels,
      width,
      height,
      dpi,
      font,
      line,
      start,
      end,
      predictor,
      xmin,
      xmax,
      ymin,
      ymax,
      colorLimit,
      fmin,
      fmax,
      nfreq,
      baseline0,
      baseline1,
    ]) {
      ctrl.addListener(_onTextControllerChanged);
    }
    if (widget.initialIncludeConditions) {
      plotDifferences = true;
      includeConditionErps = true;
    }
    _discoverAvailableChannels();
  }

  void _onTextControllerChanged() {
    if (!mounted) return;
    _persistSettings();
  }

  @override
  void dispose() {
    if (!widget.differenceOnly) {
      final snap = _snapshotSettings();
      ErpGroupFigureStudio.savedSettingsByFolder[_folderKey] = snap;
      widget.onSettingsChanged?.call(snap);
    }
    cancelled = true;
    stopProcess();
    for (final c in [
      folder,
      output,
      channels,
      width,
      height,
      dpi,
      font,
      line,
      start,
      end,
      predictor,
      xmin,
      xmax,
      ymin,
      ymax,
      colorLimit,
      fmin,
      fmax,
      nfreq,
      baseline0,
      baseline1,
    ]) {
      c.removeListener(_onTextControllerChanged);
      c.dispose();
    }
    super.dispose();
  }

  Future<void> stopProcess() async {
    cancelled = true;
    final active = process;
    if (active == null) return;
    if (Platform.isWindows) {
      try {
        await Process.run('taskkill', ['/PID', '${active.pid}', '/T', '/F']);
      } catch (_) {
        active.kill();
      }
    } else {
      active.kill();
    }
  }

  void _assignStudioRole(String role, String? next) {
    final oldVal = switch (role) {
      'series' => series,
      'facet' => facet,
      'row' => row,
      _ => null,
    };
    _setStudioState(() {
      if (next != null) {
        if (role != 'series' && series == next) series = oldVal;
        if (role != 'facet' && facet == next) facet = oldVal;
        if (role != 'row' && row == next) row = oldVal;
      }
      switch (role) {
        case 'series':
          series = next;
        case 'facet':
          facet = next;
          if (facet != null && !selectedFacetsByFactor.containsKey(facet)) {
            selectedFacetsByFactor[facet!] = Set<String>.from(
              _orderedLevels(facet),
            );
          }
        case 'row':
          row = next;
      }
    });
  }

  Widget _field(
    TextEditingController c,
    String label, {
    double w = 135,
    bool enabled = true,
    ValueChanged<String>? onChanged,
  }) => SizedBox(
    width: w,
    child: TextField(
      controller: c,
      enabled: enabled && !busy,
      onChanged: onChanged,
      decoration: InputDecoration(labelText: label, isDense: true),
    ),
  );

  Future<void> _discoverAvailableChannels() async {
    try {
      final dir = Directory(folder.text.trim());
      if (!await dir.exists()) return;
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File && entity.path.endsWith('.ccserp')) {
          final parsed = jsonDecode(await entity.readAsString());
          final files = (parsed['files'] as List? ?? const []);
          if (files.isNotEmpty) {
            final first = files.first as Map;
            final labels = (first['labels'] as List? ?? const [])
                .map((e) => '$e'.trim())
                .where((e) => e.isNotEmpty)
                .toList();
            final rawTimes = (first['times'] as List? ?? const [])
                .whereType<num>()
                .map((e) => e.toDouble())
                .toList();
            double? tMin;
            double? tMax;
            if (rawTimes.length >= 2) {
              var lo = rawTimes.reduce(math.min);
              var hi = rawTimes.reduce(math.max);
              final maxAbs = math.max(lo.abs(), hi.abs());
              if (maxAbs <= 10.0) {
                lo *= 1000.0;
                hi *= 1000.0;
              }
              if (hi > lo) {
                tMin = lo.floorToDouble();
                tMax = hi.ceilToDouble();
              }
            }
            if (mounted && (labels.isNotEmpty || (tMin != null && tMax != null))) {
              setState(() {
                if (labels.isNotEmpty) availableChannels = labels;
                if (tMin != null && tMax != null) {
                  epochMinMs = tMin;
                  epochMaxMs = tMax;
                }
              });
            }
          }
          break;
        }
      }
    } catch (_) {}
  }

  Future<void> _openChannelPickerDialog() async {
    if (availableChannels.isEmpty) {
      await _discoverAvailableChannels();
    }
    if (!mounted) return;
    if (availableChannels.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'No .ccserp montage channels found in the selected folder yet.',
          ),
        ),
      );
      return;
    }
    final currentSet = channels.text
        .split(',')
        .map((e) => e.trim().toUpperCase())
        .where((e) => e.isNotEmpty)
        .toSet();
    final chosen = <String>{
      for (final ch in availableChannels)
        if (currentSet.contains(ch.toUpperCase())) ch,
    };
    final applied = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: const Text('Select ROI channel(s)'),
          content: SizedBox(
            width: 540,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Available montage channels (${availableChannels.length}):',
                    style:  TextStyle(
                      fontSize: 12,
                      color: CcsTheme.resolve(CcsTheme.textSecondary),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final ch in availableChannels)
                        FilterChip(
                          visualDensity: VisualDensity.compact,
                          label: Text(ch, style: const TextStyle(fontSize: 11.5)),
                          selected: chosen.contains(ch),
                          onSelected: (sel) => setDlgState(() {
                            if (sel) {
                              chosen.add(ch);
                            } else if (chosen.length > 1) {
                              chosen.remove(ch);
                            }
                          }),
                        ),
                    ],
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
              onPressed: chosen.isEmpty ? null : () => Navigator.pop(ctx, true),
              child: Text('Use ${chosen.length} channel(s)'),
            ),
          ],
        ),
      ),
    );
    if (applied == true && mounted) {
      _setStudioState(() => channels.text = chosen.join(', '));
    }
  }

  Widget _factorDropdown(String label, String? value, String role) {
    final excludeCond = mode == 'erp' || mode == 'topo';
    final candidates = levels.keys
        .where(
          (f) =>
              f != 'participant_id' &&
              f != 'subjid' &&
              f.toLowerCase() != 'filename' &&
              (!excludeCond || f.toLowerCase() != 'condition'),
        )
        .toList();
    final safeVal = (value != null && candidates.contains(value)) ? value : '';
    return SizedBox(
      width: 210,
      child: DropdownButtonFormField<String>(
        key: ValueKey('studio-role-$role-$safeVal'),
        isExpanded: true,
        initialValue: safeVal,
        decoration: InputDecoration(labelText: label, isDense: true),
        items: [
          const DropdownMenuItem(value: '', child: Text('None')),
          for (final f in candidates)
            DropdownMenuItem(
              value: f,
              child: Text(widget.config.factorLabel(f)),
            ),
        ],
        onChanged: busy
            ? null
            : (v) => _assignStudioRole(role, (v == null || v.isEmpty) ? null : v),
      ),
    );
  }

  Future<void> run({String? overrideMode, bool preview = false}) async {
    if (busy) return;
    final activeMode = overrideMode ?? mode;
    final isRemeasure = activeMode == 'remeasure_table';
    cancelled = false;
    setState(() {
      busy = true;
      plotErrorDetails = null;
      warnings = [];
      status = isRemeasure
          ? 'Re-measuring ROI waveforms (${start.text}–${end.text} ms, ROI: ${channels.text})…'
          : 'Preparing grouped ${widget.differenceOnly ? 'difference measurements' : 'publication figures'}…';
    });
    Directory? runtime;
    try {
      final python = await widget.findPython();
      if (python == null) {
        throw StateError(
          'No compatible scientific Python environment was found.\n'
          'On Windows, install Python, then run:\n'
          'py -3 -m pip install --upgrade numpy pandas scipy statsmodels matplotlib pillow\n'
          'Restart the app afterwards. For a custom environment, set CCS_EEG_PYTHON to its python.exe path.',
        );
      }
      runtime = await Directory.systemTemp.createTemp('ccs-group-figures-');
      for (final name in ['erp_group_figures.py', 'group_stats.py']) {
        await File(
          '${runtime.path}${Platform.pathSeparator}$name',
        ).writeAsString(await rootBundle.loadString('assets/$name'));
      }
      final headers = (widget.inspection['headers'] as List).cast<String>();
      final metadata = [
        for (final r in widget.inspection['rows'] as List)
          {
            for (final (i, key) in headers.indexed)
              key: i < (r as List).length ? '${r[i]}' : '',
          },
      ];
      final effectiveOutDir = preview ? runtime.path : isRemeasure
          ? '${folder.text.trim()}${Platform.pathSeparator}Details${Platform.pathSeparator}Group_Statistics'
          : output.text;
      final options = <String, dynamic>{
        'folder': folder.text,
        'output_dir': effectiveOutDir,
        'metadata': metadata,
        'mode': activeMode,
        'subject_col': widget.inspection['detected_subject_col'],
        'series_factor': series,
        'facet_factor': facet,
        'row_factor': row,
        'factor_labels': widget.config.factorLabels,
        'level_labels': widget.config.levelLabels,
        'colors': colors,
        'level_order': widget.levelOrder,
        'excluded_levels': {
          for (final e in widget.excludedLevels.entries) e.key: e.value.toList(),
        },
        'channels': channels.text,
        'window_start': double.tryParse(start.text) ?? 300,
        'window_end': double.tryParse(end.text) ?? 600,
        'polarity': polarity,
        'show_window': showWindow,
        'fmin': double.tryParse(fmin.text) ?? 2,
        'fmax': double.tryParse(fmax.text) ?? 40,
        'n_freqs': int.tryParse(nfreq.text) ?? 24,
        'baseline_start': double.tryParse(baseline0.text) ?? -200,
        'baseline_end': double.tryParse(baseline1.text) ?? 0,
        'predictor': predictor.text,
        'negative_up': negativeUp,
        'plot_style': ErpPlotStyle.json,
        'smooth_scalp_maps': UiSettings.instance.smoothScalpMaps,
        'preview_only': preview,
        'include_unassigned': includeUnassigned,
        'smoothing_ms': smoothingMs,
        'error': error,
        'colormap': colormap,
        'condition_a': conditionA,
        'condition_b': conditionB,
        'auto_size': autoSize,
        'width': double.tryParse(width.text) ?? 12,
        'height': double.tryParse(height.text) ?? 7,
        'dpi': int.tryParse(dpi.text) ?? 300,
        'font_size': double.tryParse(font.text) ?? 10,
        'line_width': double.tryParse(line.text) ?? 1.6,
        'x_min': double.tryParse(xmin.text),
        'x_max': double.tryParse(xmax.text),
        'y_min': double.tryParse(ymin.text),
        'y_max': double.tryParse(ymax.text),
        'color_limit': double.tryParse(colorLimit.text),
        'plot_differences_only': plotDifferences,
        'include_condition_erps': includeConditionErps,
        'difference_pairs': differencePairs,
        if (selectedConditions.isNotEmpty)
          'selected_conditions': selectedConditions.toList(),
        if (selectedFacets.isNotEmpty)
          'selected_facets': selectedFacets.toList(),
        if (activeMode == 'ersp' || activeMode == 'itc')
          'engine': ExtractionService.findEngine(),
      };
      final input = File('${runtime.path}${Platform.pathSeparator}input.json'),
          result = File('${runtime.path}${Platform.pathSeparator}result.json');
      await input.writeAsString(jsonEncode(options));
      if (!mounted || cancelled) return;
      process = await Process.start(
        python,
        [
          '${runtime.path}${Platform.pathSeparator}erp_group_figures.py',
          input.path,
          result.path,
        ],
        environment: {
          'PYTHONUTF8': '1',
          'PYTHONIOENCODING': 'utf-8',
          'MPLCONFIGDIR': '${runtime.path}${Platform.pathSeparator}mpl',
          'OPENBLAS_NUM_THREADS': '1',
        },
      );
      final errors = process!.stderr.transform(const Utf8Decoder(allowMalformed: true)).join();
      final stdout = process!.stdout.drain<void>();
      final exit = await process!.exitCode;
      await stdout;
      final message = await errors;
      process = null;
      if (exit != 0) {
        throw StateError(
          message.length > 4000
              ? message.substring(message.length - 4000)
              : message,
        );
      }
      final data = Map<String, dynamic>.from(
        jsonDecode(await result.readAsString()) as Map,
      );
      if (!mounted) return;
      if (widget.differenceOnly || isRemeasure) {
        final snap = _snapshotSettings();
        ErpGroupFigureStudio.savedSettingsByFolder[_folderKey] = snap;
        widget.onSettingsChanged?.call(snap);
        Navigator.pop(
          context,
          ErpGroupFigureStudioResult(
            csvPath: data['csv'] as String?,
            isRemeasured: isRemeasure,
            windowStartMs: (data['window_start'] as num?)?.toDouble(),
            windowEndMs: (data['window_end'] as num?)?.toDouble(),
            roi: data['roi'] as String?,
            settings: snap,
          ),
        );
        return;
      }
      final path =
          (data['paths'] as List).firstWhere((p) => '$p'.endsWith('.png'))
              as String;
      final bytes = await File(path).readAsBytes();
      _setStudioState(() {
        if (!preview) image = path;
        imageBytes = bytes;
        imageRevision++;
        warnings = (data['warnings'] as List? ?? []).map((w) => '$w').toList();
        status = preview ? 'Preview updated' :
            'Saved PNG, SVG, PDF, data and manifest to ${output.text} (${data['n_matched_files']} recordings).';
      });
    } catch (e) {
      final detail = 'ERP plot generation failed on ${Platform.operatingSystem}.\n$e';
      if (mounted) _setStudioState(() {
        plotErrorDetails = detail;
        status = 'Plot generation failed. Open error details for the cause and setup steps.';
      });
      final logPath = '${output.text}/plot_error.log';
      unawaited(() async {
        try {
          final log = File(logPath);
          await log.parent.create(recursive: true);
          await log.writeAsString(detail);
        } catch (_) {}
      }());
    } finally {
      process = null;
      if (runtime != null) await runtime.delete(recursive: true);
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _openOutputFolder() async {
    try {
      final path = output.text.trim();
      if (path.isEmpty) return;
      if (Platform.isMacOS) {
        await Process.run('open', [path]);
      } else if (Platform.isWindows) {
        await Process.run('explorer.exe', [path]);
      } else {
        await Process.run('xdg-open', [path]);
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final conditions = _orderedLevels('Condition')
        .where((c) => c != 'B_minus_A' && c != 'B - A')
        .toList();
    final facetLevels = facet == null ? const <String>[] : _orderedLevels(facet);
    final seriesLevels = series == null ? const <String>[] : _orderedLevels(series);
    final isWaveformMode = mode == 'erp' || mode == 'rerp' || mode == 'ml';
    final isTfMode = mode == 'ersp' || mode == 'itc';
    final isTopoMode = mode == 'topo';

    return Theme(
      data: buildCcsLightTheme(),
      child: Scaffold(
        backgroundColor: CcsTheme.resolve(CcsTheme.panel, background: true),
        appBar: AppBar(
          title: Text(
            widget.differenceOnly
                ? 'ERP difference → group models'
                : 'Grouped ERP publication studio',
          ),
        ),
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Card 1: Source & Output Folders (compact collapsible)
              Card(
                child: ExpansionTile(
                  initiallyExpanded: false,
                  title: const Text(
                    'Source .ccserp & output folders',
                    style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    'Source: ${folder.text}  →  Output: ${output.text.split(Platform.pathSeparator).last}',
                    style:  TextStyle(
                      fontSize: 11.5,
                      color: CcsTheme.resolve(CcsTheme.textSecondary),
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                           Text(
                            'Uses reviewed participant IDs, factors, exclusions and level order. Equal participant weight within every cell.',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: CcsTheme.resolve(CcsTheme.textSecondary),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: folder,
                                  decoration: const InputDecoration(
                                    labelText: 'Folder containing saved .ccserp files',
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              OutlinedButton(
                                onPressed: busy
                                    ? null
                                    : () async {
                                        final p = await FilePicker.getDirectoryPath();
                                        if (p != null) {
                                          _setStudioState(() => folder.text = p);
                                          _discoverAvailableChannels();
                                        }
                                      },
                                child: const Text('Choose folder…'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: output,
                                  decoration: const InputDecoration(
                                    labelText: 'Output folder',
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              OutlinedButton(
                                onPressed: busy
                                    ? null
                                    : () async {
                                        final p = await FilePicker.getDirectoryPath();
                                        if (p != null) _setStudioState(() => output.text = p);
                                      },
                                child: const Text('Change output…'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              if (!widget.differenceOnly) ...[
                // Card 2: Figure & Grouping Layout
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                         Text(
                          '1. Figure & Grouping Layout',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                            color: CcsTheme.resolve(CcsTheme.text),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 12,
                          runSpacing: 10,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            SizedBox(
                              width: 230,
                              child: DropdownButtonFormField<String>(
                                isExpanded: true,
                                initialValue: mode,
                                decoration: const InputDecoration(
                                  labelText: 'Figure',
                                  isDense: true,
                                ),
                                items: [
                                  for (final e in const {
                                    'erp': 'ERP grand averages',
                                    'topo': 'Voltage topographies',
                                    'ersp': 'ERSP (recompute epochs)',
                                    'itc': 'ITC (recompute epochs)',
                                    'rerp': 'rERP coefficients',
                                    'ml': 'ML decoding AUC',
                                  }.entries)
                                    DropdownMenuItem(
                                      value: e.key,
                                      child: Text(e.value),
                                    ),
                                ],
                                onChanged: busy
                                    ? null
                                    : (v) => _setStudioState(() => mode = v!),
                              ),
                            ),
                            if ((mode == 'erp' || isTopoMode) &&
                                conditions.length >= 2)
                              SegmentedButton<String>(
                                showSelectedIcon: false,
                                style: SegmentedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  textStyle: const TextStyle(fontSize: 11.5),
                                ),
                                segments: const [
                                  ButtonSegment(
                                    value: 'conditions',
                                    label: Text('Condition ERPs'),
                                  ),
                                  ButtonSegment(
                                    value: 'differences',
                                    label: Text('ERP Differences (B − A)'),
                                  ),
                                  ButtonSegment(
                                    value: 'both',
                                    label: Text('Conditions + differences'),
                                  ),
                                ],
                                selected: {plotDifferences ? (includeConditionErps ? 'both' : 'differences') : 'conditions'},
                                onSelectionChanged: busy
                                    ? null
                                    : (s) => _setStudioState(
                                        () {
                                          plotDifferences = s.first != 'conditions';
                                          includeConditionErps = s.first == 'both';
                                        },
                                      ),
                              ),
                            _factorDropdown('Lines / cohorts', series, 'series'),
                            _factorDropdown('Column facets', facet, 'facet'),
                            _factorDropdown('Row facets', row, 'row'),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 12,
                          runSpacing: 10,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (!isTopoMode && mode != 'ml') ...[
                              _field(
                                channels,
                                'ROI channels (comma separated)',
                                w: 230,
                              ),
                              OutlinedButton.icon(
                                onPressed: busy ? null : _openChannelPickerDialog,
                                icon: const Icon(Icons.checklist, size: 15),
                                label: Text(
                                  availableChannels.isNotEmpty
                                      ? 'Pick channels (${availableChannels.length})…'
                                      : 'Pick channels…',
                                  style: const TextStyle(fontSize: 11.5),
                                ),
                              ),
                            ],
                            if (isTopoMode || mode == 'erp') ...[
                              _field(
                                start,
                                'Window / Topo start (ms)',
                                w: 165,
                                onChanged: (_) => setState(() {}),
                              ),
                              _field(
                                end,
                                'Window / Topo end (ms)',
                                w: 165,
                                onChanged: (_) => setState(() {}),
                              ),
                            ],
                            if (mode == 'erp')
                              FilterChip(
                                label: const Text(
                                  'Shade window on waveform',
                                  style: TextStyle(fontSize: 11.5),
                                ),
                                selected: showWindow,
                                onSelected: busy
                                    ? null
                                    : (v) =>
                                          _setStudioState(() => showWindow = v),
                              ),
                            if (mode == 'rerp')
                              _field(predictor, 'Saved predictor', w: 200),
                            if (isTfMode) ...[
                              _field(fmin, 'Minimum Hz', w: 120),
                              _field(fmax, 'Maximum Hz', w: 120),
                              _field(nfreq, 'Frequencies', w: 115),
                              _field(baseline0, 'Baseline start ms', w: 135),
                              _field(baseline1, 'Baseline end ms', w: 135),
                              for (final isA in [true, false])
                                SizedBox(
                                  width: 170,
                                  child: DropdownButtonFormField<String>(
                                    isExpanded: true,
                                    initialValue: isA ? conditionA : conditionB,
                                    decoration: InputDecoration(
                                      labelText: isA
                                          ? 'Condition A'
                                          : 'Condition B',
                                      isDense: true,
                                    ),
                                    items: [
                                      for (final v in conditions)
                                        DropdownMenuItem(
                                          value: v,
                                          child: Text(
                                            widget.config.levelLabel(
                                              'Condition',
                                              v,
                                            ),
                                          ),
                                        ),
                                    ],
                                    onChanged: busy
                                        ? null
                                        : (v) => _setStudioState(() {
                                            if (isA) {
                                              conditionA = v;
                                            } else {
                                              conditionB = v;
                                            }
                                          }),
                                  ),
                                ),
                            ],
                          ],
                        ),
                        if (isTopoMode || mode == 'erp') ...[
                          const SizedBox(height: 8),
                          Builder(
                            builder: (_) {
                              final minBound = math.min(epochMinMs, epochMaxMs - 20);
                              final maxBound = math.max(epochMaxMs, minBound + 20);
                              final parsed0 = double.tryParse(start.text) ?? 300.0;
                              final parsed1 = double.tryParse(end.text) ?? 600.0;
                              final s0 = math.min(parsed0, parsed1).clamp(minBound, maxBound - 5);
                              final s1 = math.max(parsed0, parsed1).clamp(s0 + 5, maxBound);
                              final divisions = math.max(10, ((maxBound - minBound) / 5).round());
                              return Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                decoration: BoxDecoration(
                                  color: CcsTheme.resolve(const Color(0xFFF8FAFC), background: true),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(color: CcsTheme.border),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            'Interactive window: ${s0.round()} – ${s1.round()} ms (${(s1 - s0).round()} ms width)',
                                            style:  TextStyle(
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w600,
                                              color: CcsTheme.resolve(CcsTheme.text),
                                            ),
                                          ),
                                        ),
                                        if (mode == 'erp') DropdownButton<double>(
                                          value: smoothingMs,
                                          items: [
                                            for (final ms in [0.0, 10.0, 20.0, 40.0])
                                              DropdownMenuItem(value: ms,
                                                child: Text(ms == 0 ? 'Smoothing off' : '${ms.round()} ms smoothing')),
                                          ],
                                          onChanged: busy ? null : (value) =>
                                            _setStudioState(() => smoothingMs = value!),
                                        ),
                                        FilterChip(
                                          label: const Text('Include unassigned'),
                                          selected: includeUnassigned,
                                          onSelected: busy ? null : (value) =>
                                            _setStudioState(() => includeUnassigned = value),
                                        ),
                                        FilterChip(
                                          visualDensity: VisualDensity.compact,
                                          label: const Text(
                                            'Live update plot',
                                            style: TextStyle(fontSize: 11),
                                          ),
                                          selected: autoUpdateOnWindowChange,
                                          onSelected: busy
                                              ? null
                                              : (v) => _setStudioState(
                                                    () => autoUpdateOnWindowChange = v,
                                                  ),
                                        ),
                                      ],
                                    ),
                                    RangeSlider(
                                      min: minBound,
                                      max: maxBound,
                                      divisions: divisions,
                                      values: RangeValues(s0, s1),
                                      labels: RangeLabels(
                                        '${s0.round()} ms',
                                        '${s1.round()} ms',
                                      ),
                                      onChanged: busy
                                          ? null
                                          : (vals) {
                                              _setStudioState(() {
                                                start.text = vals.start.round().toString();
                                                end.text = vals.end.round().toString();
                                              });
                                            },
                                      onChangeEnd: busy
                                          ? null
                                          : (_) {
                                              if (autoUpdateOnWindowChange && imageBytes != null) {
                                                run(preview: true);
                                              }
                                            },
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                        ],
                        if ((mode == 'erp' || isTopoMode) &&
                            (!plotDifferences || includeConditionErps) &&
                            conditions.length > 1) ...[
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                               Text(
                                'Conditions to plot:',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: CcsTheme.resolve(CcsTheme.textSecondary),
                                ),
                              ),
                              for (final c in conditions)
                                FilterChip(
                                  visualDensity: VisualDensity.compact,
                                  label: Text(
                                    widget.config.levelLabel('Condition', c),
                                    style: const TextStyle(fontSize: 11),
                                  ),
                                  selected: selectedConditions.contains(c),
                                  onSelected: busy
                                      ? null
                                      : (sel) => _setStudioState(() {
                                          if (sel) {
                                            selectedConditions.add(c);
                                          } else if (selectedConditions.length >
                                              1) {
                                            selectedConditions.remove(c);
                                          }
                                        }),
                                ),
                            ],
                          ),
                        ],
                        if ((mode == 'erp' || isTopoMode) &&
                            conditions.length >= 2) ...[
                          const SizedBox(height: 8),
                          Builder(
                            builder: (context) {
                              final bVal = conditions.contains(conditionB)
                                  ? conditionB!
                                  : (differencePairs.isNotEmpty
                                        ? differencePairs.first[0]
                                        : conditions[1]);
                              final aVal = conditions.contains(conditionA) &&
                                      conditionA != bVal
                                  ? conditionA!
                                  : (differencePairs.isNotEmpty &&
                                          differencePairs.first[1] != bVal
                                        ? differencePairs.first[1]
                                        : conditions.firstWhere(
                                            (c) => c != bVal,
                                          ));
                              return Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(
                                    'Difference waveforms:',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: CcsTheme.resolve(
                                        CcsTheme.textSecondary,
                                      ),
                                    ),
                                  ),
                                  SizedBox(
                                    width: 145,
                                    child: DropdownButtonFormField<String>(
                                      initialValue: bVal,
                                      isExpanded: true,
                                      isDense: true,
                                      decoration: const InputDecoration(
                                        labelText: 'Cond B',
                                        isDense: true,
                                        contentPadding: EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 6,
                                        ),
                                        border: OutlineInputBorder(),
                                      ),
                                      items: [
                                        for (final c in conditions)
                                          DropdownMenuItem(
                                            value: c,
                                            child: Text(
                                              widget.config.levelLabel(
                                                'Condition',
                                                c,
                                              ),
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                fontSize: 11,
                                              ),
                                            ),
                                          ),
                                      ],
                                      onChanged: busy
                                          ? null
                                          : (v) {
                                              if (v == null) return;
                                              _setStudioState(() {
                                                if (v == aVal) {
                                                  conditionA = bVal;
                                                }
                                                conditionB = v;
                                              });
                                            },
                                    ),
                                  ),
                                  const Text(
                                    '−',
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  SizedBox(
                                    width: 145,
                                    child: DropdownButtonFormField<String>(
                                      initialValue: aVal,
                                      isExpanded: true,
                                      isDense: true,
                                      decoration: const InputDecoration(
                                        labelText: 'Cond A',
                                        isDense: true,
                                        contentPadding: EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 6,
                                        ),
                                        border: OutlineInputBorder(),
                                      ),
                                      items: [
                                        for (final c in conditions)
                                          DropdownMenuItem(
                                            value: c,
                                            child: Text(
                                              widget.config.levelLabel(
                                                'Condition',
                                                c,
                                              ),
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                fontSize: 11,
                                              ),
                                            ),
                                          ),
                                      ],
                                      onChanged: busy
                                          ? null
                                          : (v) {
                                              if (v == null) return;
                                              _setStudioState(() {
                                                if (v == bVal) {
                                                  conditionB = aVal;
                                                }
                                                conditionA = v;
                                              });
                                            },
                                    ),
                                  ),
                                  OutlinedButton.icon(
                                    onPressed: busy || bVal == aVal
                                        ? null
                                        : () => _setStudioState(() {
                                            final exists = differencePairs.any(
                                              (p) =>
                                                  p.length >= 2 &&
                                                  p[0] == bVal &&
                                                  p[1] == aVal,
                                            );
                                            if (!exists) {
                                              differencePairs.add([bVal, aVal]);
                                            }
                                            if (!plotDifferences) {
                                              plotDifferences = true;
                                              includeConditionErps = true;
                                            }
                                          }),
                                    icon: const Icon(Icons.add, size: 14),
                                    label: const Text(
                                      'Add difference to plot',
                                      style: TextStyle(fontSize: 11),
                                    ),
                                  ),
                                  if (plotDifferences)
                                    for (final p in differencePairs)
                                      InputChip(
                                        visualDensity: VisualDensity.compact,
                                        label: Text(
                                          '${widget.config.levelLabel('Condition', p[0])} − ${widget.config.levelLabel('Condition', p[1])}',
                                          style: const TextStyle(fontSize: 11),
                                        ),
                                        selected: true,
                                        onDeleted: differencePairs.length > 1
                                            ? () => _setStudioState(
                                                () => differencePairs.remove(p),
                                              )
                                            : null,
                                      ),
                                ],
                              );
                            },
                          ),
                        ],
                        if (facet != null &&
                            facet!.toLowerCase() != 'condition' &&
                            facetLevels.length > 1) ...[
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                '${widget.config.factorLabel(facet)}s to plot:',
                                style:  TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: CcsTheme.resolve(CcsTheme.textSecondary),
                                ),
                              ),
                              for (final fv in facetLevels)
                                FilterChip(
                                  visualDensity: VisualDensity.compact,
                                  label: Text(
                                    widget.config.levelLabel(facet, fv),
                                    style: const TextStyle(fontSize: 11),
                                  ),
                                  selected: selectedFacets.contains(fv),
                                  onSelected: busy
                                      ? null
                                      : (sel) => _setStudioState(() {
                                          if (sel) {
                                            selectedFacets.add(fv);
                                          } else if (selectedFacets.length > 1) {
                                            selectedFacets.remove(fv);
                                          }
                                        }),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                // Card 3: Style, Sizing & Colours (collapsible)
                Card(
                  child: ExpansionTile(
                    initiallyExpanded: false,
                    title: const Text(
                      '2. Figure size, axes, error bands & cohort colours',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    subtitle: Text(
                      autoSize
                          ? 'Auto-sized grid · ${dpi.text} DPI · ${isTopoMode || isTfMode ? colormap : "$error band"}'
                          : '${width.text}×${height.text} in · ${dpi.text} DPI',
                      style:  TextStyle(
                        fontSize: 11.5,
                        color: CcsTheme.resolve(CcsTheme.textSecondary),
                      ),
                    ),
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 12,
                              runSpacing: 10,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                FilterChip(
                                  label: const Text(
                                    'Auto size (recommended)',
                                    style: TextStyle(fontSize: 11.5),
                                  ),
                                  selected: autoSize,
                                  onSelected: busy
                                      ? null
                                      : (v) =>
                                            _setStudioState(() => autoSize = v),
                                ),
                                _field(
                                  width,
                                  'Width (in)',
                                  w: 110,
                                  enabled: !autoSize,
                                ),
                                _field(
                                  height,
                                  'Height (in)',
                                  w: 110,
                                  enabled: !autoSize,
                                ),
                                _field(dpi, 'DPI', w: 95),
                                _field(font, 'Font size', w: 105),
                                if (isWaveformMode) ...[
                                  _field(line, 'Line width', w: 105),
                                  _field(xmin, 'X min (ms)', w: 115),
                                  _field(xmax, 'X max (ms)', w: 115),
                                  _field(ymin, 'Y min (µV)', w: 115),
                                  _field(ymax, 'Y max (µV)', w: 115),
                                  SizedBox(
                                    width: 120,
                                    child: DropdownButtonFormField<String>(
                                      initialValue: error,
                                      decoration: const InputDecoration(
                                        labelText: 'Error band',
                                        isDense: true,
                                      ),
                                      items: [
                                        for (final v in [
                                          'None',
                                          'SEM',
                                          '95% CI',
                                        ])
                                          DropdownMenuItem(
                                            value: v,
                                            child: Text(v),
                                          ),
                                      ],
                                      onChanged: busy
                                          ? null
                                          : (v) => _setStudioState(
                                              () => error = v!,
                                            ),
                                    ),
                                  ),
                                  if (mode != 'ml')
                                    FilterChip(
                                      label: const Text('Negative up'),
                                      selected: negativeUp,
                                      onSelected: busy
                                          ? null
                                          : (v) => _setStudioState(
                                              () => negativeUp = v,
                                            ),
                                    ),
                                ] else ...[
                                  _field(colorLimit, 'Colour ± limit', w: 135),
                                  SizedBox(
                                    width: 130,
                                    child: DropdownButtonFormField<String>(
                                      initialValue: colormap,
                                      decoration: const InputDecoration(
                                        labelText: 'Colormap',
                                        isDense: true,
                                      ),
                                      items: [
                                        for (final v in [
                                          'RdBu_r',
                                          'viridis',
                                          'magma',
                                          'cividis',
                                        ])
                                          DropdownMenuItem(
                                            value: v,
                                            child: Text(v),
                                          ),
                                      ],
                                      onChanged: busy
                                          ? null
                                          : (v) => _setStudioState(
                                              () => colormap = v!,
                                            ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            if (seriesLevels.isNotEmpty) ...[
                              const SizedBox(height: 12),
                               Text(
                                'Cohort / series colours (hex RRGGBB):',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: CcsTheme.resolve(CcsTheme.textSecondary),
                                ),
                              ),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 12,
                                runSpacing: 8,
                                children: [
                                  for (final (idx, value)
                                      in seriesLevels.indexed)
                                    SizedBox(
                                      width: 155,
                                      child: TextFormField(
                                        initialValue:
                                            ((colors[value] ??
                                                        _defaultPalette[idx %
                                                            _defaultPalette
                                                                .length]) &
                                                    0xffffff)
                                                .toRadixString(16)
                                                .padLeft(6, '0'),
                                        decoration: InputDecoration(
                                          isDense: true,
                                          labelText: widget.config.levelLabel(
                                            series,
                                            value,
                                          ),
                                          prefixIcon: Padding(
                                            padding: const EdgeInsets.all(10),
                                            child: CircleAvatar(
                                              radius: 6,
                                              backgroundColor: CcsTheme.resolve(Color(
                                                colors[value] ??
                                                    _defaultPalette[idx %
                                                        _defaultPalette.length],
                                              ), background: true),
                                            ),
                                          ),
                                        ),
                                        onChanged: (v) {
                                          final clean = v
                                              .replaceFirst('#', '')
                                              .trim();
                                          final c = int.tryParse(
                                            clean,
                                            radix: 16,
                                          );
                                          if (c != null && clean.length == 6) {
                                            _setStudioState(
                                              () => colors[value] =
                                                  0xff000000 | c,
                                            );
                                          }
                                        },
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                 Text(
                  'Note: Figures use reviewed groupings and equal participant weighting. No statistical significance is inferred from visual separation; use the Statistical Plot export in Results for significance brackets.',
                  style: TextStyle(fontSize: 11.5, color: CcsTheme.resolve(CcsTheme.textSecondary)),
                ),
              ] else
                 Card(
                  child: Padding(
                    padding: EdgeInsets.all(14),
                    child: Text(
                      'Reads saved B-minus-A waveform measurements at their saved ROI and window, including peaks and latencies. Constant Condition is removed from the next model.',
                      style: TextStyle(color: CcsTheme.resolve(CcsTheme.text)),
                    ),
                  ),
                ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: busy ? null : () => run(),
                    icon: const Icon(Icons.auto_graph),
                    label: Text(
                      busy
                          ? 'Working…'
                          : widget.differenceOnly
                          ? 'Load difference measurements'
                          : 'Generate publication figures',
                    ),
                  ),
                  if (!widget.differenceOnly && (mode == 'erp' || isTopoMode))
                    OutlinedButton.icon(
                      onPressed: busy
                          ? null
                          : () => run(overrideMode: 'remeasure_table'),
                      icon: const Icon(Icons.analytics_outlined, size: 17),
                      label: const Text('Re-measure ERPs & update stats'),
                    ),
                  if (busy)
                    OutlinedButton.icon(
                      onPressed: stopProcess,
                      icon: const Icon(Icons.stop, size: 16),
                      label: const Text('Stop'),
                    ),
                  if (image != null)
                    OutlinedButton.icon(
                      onPressed: _openOutputFolder,
                      icon: const Icon(Icons.folder_open, size: 16),
                      label: const Text('Open output folder'),
                    ),
                ],
              ),
              if (busy) ...[
                const SizedBox(height: 8),
                const LinearProgressIndicator(),
              ],
              if (status.isNotEmpty) ...[
                const SizedBox(height: 8),
                SelectableText(
                  status,
                  style:  TextStyle(
                    fontSize: 12,
                    color: CcsTheme.resolve(CcsTheme.text),
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
              if (plotErrorDetails != null)
                TextButton.icon(
                  icon: const Icon(Icons.error_outline),
                  label: const Text('Open / copy error details'),
                  onPressed: () => showDialog<void>(context: context, builder: (context) => AlertDialog(
                    title: const Text('ERP plotting error'),
                    content: SizedBox(width: 700, child: SingleChildScrollView(child: SelectableText(plotErrorDetails!))),
                    actions: [
                      TextButton(onPressed: () => Clipboard.setData(ClipboardData(text: plotErrorDetails!)), child: const Text('Copy details')),
                      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
                    ],
                  )),
                ),
              if (warnings.isNotEmpty) ...[
                const SizedBox(height: 6),
                Card(
                  child: ExpansionTile(
                    initiallyExpanded: false,
                    title: Text(
                      '${warnings.length} recording notice(s)',
                      style:  TextStyle(
                        fontSize: 12,
                        color: CcsTheme.resolve(Color(0xFFB45309)),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                        child: SelectableText(
                          warnings.join('\n'),
                          style:  TextStyle(
                            fontSize: 11.5,
                            color: CcsTheme.resolve(CcsTheme.textSecondary),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (imageBytes != null) ...[
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    icon: const Icon(Icons.open_in_full),
                    label: const Text('Expand plot'),
                    onPressed: () {
                      final bytes = imageBytes!;
                      showDialog<void>(context: context, builder: (context) =>
                        Dialog.fullscreen(child: Scaffold(
                          appBar: AppBar(title: const Text('Grouped ERP plot')),
                          body: Center(child: InteractiveViewer(
                            minScale: .2, maxScale: 5,
                            child: Image.memory(bytes, fit: BoxFit.contain),
                          )),
                        )),
                      );
                    },
                  ),
                ),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: SizedBox(
                      height: 620,
                      child: InteractiveViewer(
                        key: ValueKey('pub-viewer-$imageRevision'),
                        minScale: 0.2,
                        maxScale: 5,
                        child: Image.memory(
                          imageBytes!,
                          key: ValueKey('pub-img-$imageRevision'),
                          fit: BoxFit.contain,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

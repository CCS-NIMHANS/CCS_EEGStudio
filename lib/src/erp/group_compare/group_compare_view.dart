import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../theme.dart';
import 'group_maps.dart';
import 'group_plots.dart';
import 'group_protocol.dart';
import 'group_study.dart';

part 'group_draft.dart';
part 'group_names.dart';
part 'group_steps.dart';
part 'group_review.dart';
part 'group_results.dart';
part 'group_window.dart';

/// Guided patient-versus-control ERP comparison:
/// recordings → conditions → participant review → window and channels → results.
class ErpGroupCompareView extends StatefulWidget {
  const ErpGroupCompareView({super.key, this.engine, this.study, this.templates, this.onClose});
  final StudyTemplates? templates;
  final GroupErpEngine? engine;

  /// Pre-loaded study, used by tests and when a saved study is opened elsewhere.
  final GroupStudy? study;
  final VoidCallback? onClose;
  @override
  State<ErpGroupCompareView> createState() => _ErpGroupCompareViewState();
}

class _ErpGroupCompareViewState extends State<ErpGroupCompareView> {
  late final GroupErpEngine engine = widget.engine ?? GroupErpEngine();
  late final StudyTemplates templates = widget.templates ?? StudyTemplates();
  late GroupStudy study = widget.study ?? GroupStudy();
  int step = 0;
  bool busy = false;
  double? progress;
  String status = '';
  String? error;

  /// Settings used for the current averages; a change means they must be rebuilt.
  String builtWith = '';
  Map<String, dynamic>? results;
  String resultsFor = '';

  /// The same statistics with the other version of the averages.
  Map<String, dynamic>? otherResults;
  String otherResultsFor = '';
  bool sideBySide = false;

  /// Design read from E-Prime logs, while it is being checked.
  ProtocolDraft? draft;
  String draftSession = '';

  late String session = study.sessionNames.firstOrNull ?? '';
  final openCodes = <StudyCondition>{};
  final openFolders = <String>{}, perRecording = <String>{};

  /// Latest messages of the running task, newest last.
  final log = <String>[];
  DateTime started = DateTime.now();
  Timer? clock;
  String note = '';
  bool acrossLevels = false;
  int comparison = 0, component = 0;

  // Review
  final averages = <String, ErpAverage>{};
  final reviewFocus = FocusNode();
  bool blind = true, sameScale = true;
  String show = 'All';
  String? selected;
  late final int shuffle = math.Random().nextInt(1 << 30);

  // Single trials of the selected recording
  bool showTrials = true, showRejected = true;
  int smoothTrials = 5;
  final trials = <String, ErpTrials>{};
  final trialErrors = <String, String>{};
  String? trialsFor;
  String trialRowsKey = '';
  List<List<(ErpTrial, Float32List)>> trialRows = const [];
  List<List<double>> trialHalves = const [];
  double trialLimit = 10;
  Timer? trialTimer;
  GroupErpEngine? trialEngine;

  // Window and channels
  bool help = false;
  String stripKey = '';
  List<((double, double), List<double>)> strip = const [];

  static const titles = ['Recordings', 'Conditions', 'Review participants', 'Window and channels', 'Results'];
  static const guides = [
    'Add the folders with your recordings. The app reads names, groups and event markers, and points out problems.',
    'Say which event codes make up each condition and what to compare. Start from a template, or from the E-Prime logs.',
    'Look at each participant\'s ERP and leave out the ones that are not usable. The average updates as you go.',
    'Choose when and where to measure, looking at everyone together. Groups stay hidden until the results.',
    'See the comparisons, then save one report and the tables behind them.',
  ];

  /// Longer explanation of each step: what to do, what to look for, what the app does.
  static const helps = [
    [
      'Click "Add folder" once for each folder with recordings. Adding a folder only reads names and event markers, not the EEG.',
      'Check the table: it should show the number of people you expect in every group and session.',
      'Wrong names? Use "Names from file names" on the folder. Groups in a list? Use "Groups from a spreadsheet".',
      'Orange lines are problems, such as a missing marker file. Fix them or untick that recording.',
      'Your recordings are never changed. Everything is saved in the study folder shown at the top.',
    ],
    [
      'Start with "Use a template" if your task has one. It fills in this whole page. A template fits one E-Prime program only.',
      'E-Prime task without a template? "Create from E-Prime logs" reads the conditions, codes and timing from the .txt logs and shows them for checking.',
      'Otherwise add a condition, name it, and click the event codes that belong to it. The number after × is how often a code occurs per recording.',
      'Add a comparison with two conditions. The difference wave is the second minus the first.',
      'The measurement window here is only a starting point. You set it properly in step 4.',
      'Do people press keys, or do sounds and pictures follow each other within a second? Turn on "Overlapping responses": you then get plain and corrected averages and can switch between them.',
      'Check "Cleaning": raw recordings are filtered and cleaned, already cleaned ones are used as they are.',
      '"Average recordings" reads the EEG. This is the slow step, and only the first time.',
    ],
    [
      '"Plain" and "Overlap-corrected" show the same trials. Corrected averages have the estimated responses to neighbouring events, such as the key press, taken out. Flags and single trials always come from the plain data.',
      'Go through the recordings with the arrow keys. X leaves one out, K keeps it. The least reliable come first.',
      'A flag is a hint, not a decision. Look at the single trials below the waveform: a real response is a vertical band that runs through most trials.',
      'Leave out recordings with too few trials, drifts, or noise larger than any response. Do not leave one out because its effect is small or reversed.',
      'Names and groups are hidden so that they cannot influence you.',
      'One person of thirty moves the average by about a thirtieth. The grey lines show the average with everyone, so you can see what your decisions changed.',
    ],
    [
      'Drag the edges of the amber band to set the window, drag its middle to move it, or drag elsewhere to draw a new one.',
      'Click electrodes on the head to choose the channels that are averaged.',
      '"Plain and corrected together" draws both versions, so you can see how much of a wave came from neighbouring events.',
      'The small maps show how the difference moves over the scalp. Click one to use its time.',
      'Everyone is pooled here, so your choice cannot favour one group. Finish this step before you open the results.',
      'Base the choice on the known timing and place of the component as well. If you pick the window where the condition effect is largest, the test of that same condition effect comes out too optimistic. Tests between groups are hardly affected.',
    ],
    [
      '"Within" rows test the conditions inside one group. "Difference wave" rows test whether the effect differs between groups, which is usually the main question.',
      'With overlap correction on, switch between plain and corrected results at the top. Decide before you look which one is your main analysis, and report both.',
      'Read the q column: it corrects for the number of tests in the table.',
      'Scalp maps show the same window at every electrode. White electrodes are significant after correction.',
      'The cluster test looks at all electrodes and times at once and does not depend on your window.',
      '"Save report and tables" writes one report and the numbers behind it. If you left people out, the analysis with everyone is saved too.',
    ],
  ];

  void update(VoidCallback f) {
    if (mounted) setState(f);
  }

  /// A setting changed: keep the study file current.
  void edited([VoidCallback? f]) {
    update(() {
      f?.call();
      error = null;
    });
    unawaited(study.save().catchError((e) {
      update(() => error = 'The study file could not be saved: $e');
    }));
  }

  @override
  void dispose() {
    clock?.cancel();
    engine.cancel();
    trialTimer?.cancel();
    trialEngine?.cancel();
    reviewFocus.dispose();
    super.dispose();
  }

  Future<bool> work(String label, Future<void> Function() task) async {
    if (busy) return false;
    update(() {
      busy = true;
      progress = null;
      status = label;
      error = null;
      note = '';
      log.clear();
      started = DateTime.now();
    });
    clock = Timer.periodic(const Duration(seconds: 1), (_) => update(() {}));
    try {
      await task();
      return true;
    } on GroupErpCancelled {
      update(() => error = 'Stopped. Finished recordings are kept, so continuing is quick.');
    } catch (e) {
      update(() => error = '$e'.replaceFirst(RegExp(r'^(Bad state|FormatException|Exception): '), ''));
    } finally {
      clock?.cancel();
      update(() => busy = false);
    }
    return false;
  }

  // ── What each step still needs ─────────────────────────────────────────

  String? blocker(int to) {
    if (to >= 1) {
      if (study.used.isEmpty) return 'Add recordings first.';
      final loose = study.used.where((r) => r.group.trim().isEmpty).length;
      if (loose > 0 && loose < study.used.length) return 'Some recordings have a group name and $loose do not. Name them all.';
      if (study.used.any((r) => r.subject.trim().isEmpty)) return 'Every recording needs a participant name.';
      if (study.folder.isEmpty) return 'Choose where to keep the study.';
    }
    if (to >= 2) {
      if (draft != null) return 'Use or cancel the design from the E-Prime logs first.';
      for (final s in study.activeSessions) {
        if (s.problem != null) return s.problem;
      }
    }
    if (to >= 3) {
      if (!study.rows.any((r) => r.ready)) return 'Average the recordings first.';
      if (to >= 4 && study.groups.isEmpty) return 'Choose the groups to compare.';
    }
    return null;
  }

  String get buildSettings => jsonEncode([
        [for (final r in study.rows) r.toInput()],
        [
          for (final s in study.buildSessions()) (s..remove('comparisons')),
        ],
        study.cleaning.toJson(),
      ]);

  String get compareSettings => _compareKey(study.corrected);
  String _compareKey(bool corrected) => jsonEncode([
        buildSettings,
        corrected,
        [for (final r in study.rows) r.excluded],
        [for (final s in study.activeSessions) s.toJson()],
        study.groups,
        study.minTrials,
      ]);

  Future<void> go(int to) async {
    // Going back is always possible.
    if (busy || to > step && blocker(to) != null) return;
    if (to >= 1) study.nameOnlyGroup();
    if (to >= 2 && builtWith != buildSettings) {
      if (!await build_()) return;
    }
    trialTimer?.cancel();
    trialEngine?.cancel();
    trialsFor = null;
    if (to == 4 && resultsFor != compareSettings) {
      if (!await compare()) return;
    }
    update(() => step = to);
    if (to == 2) reviewFocus.requestFocus();
  }

  void showProgress(double p, String s) => update(() {
        progress = p == 0 ? null : p;
        status = s;
        if (p > 0) log.add(s);
      });

  Future<bool> build_() => work('Averaging ${study.rows.length} recordings', () async {
        final key = buildSettings;
        final out = await engine.build(study, progress: showProgress);
        final by = {for (final r in study.rows) '${r.path}|${r.session}': r};
        for (final b in out['recordings'] as List) {
          by['${b['path']}|${b['session']}']?.built = Map<String, dynamic>.from(b as Map);
        }
        averages.clear();
        trials.clear();
        trialErrors.clear();
        await Future.wait([
          for (final r in study.rows)
            if (r.ready)
              File('${r.built!['file']}')
                  .readAsBytes()
                  .then((b) => averages[r.id] = ErpAverage.decode(b)),
        ]);
        if (!bothVersions) study.corrected = false;
        if (averages.isEmpty) {
          final first = study.rows.map((r) => r.built?['error']).whereType<String>().firstOrNull;
          throw StateError('No recording could be averaged. ${first ?? ''}');
        }
        builtWith = key;
        if (!study.analysisNames.contains(session)) session = study.analysisNames.first;
        await study.save();
      });

  /// Statistics with the averages in use. The other version is kept, so switching back is instant.
  Future<bool> compare() async {
    if (otherResultsFor == compareSettings) {
      update(() {
        final r = results, key = resultsFor;
        results = otherResults;
        resultsFor = otherResultsFor;
        otherResults = r;
        otherResultsFor = key;
      });
      return true;
    }
    return work('Running statistics', () async {
      final key = compareSettings;
      final out = await engine.compare(study);
      if (results != null && resultsFor == _compareKey(!study.corrected)) {
        otherResults = results;
        otherResultsFor = resultsFor;
      }
      results = out;
      resultsFor = key;
    });
  }

  /// The averages in use: plain, or corrected for overlap. Null when a recording has none.
  ErpAverage? average(StudyRecording r) => study.corrected ? averages[r.id]?.corrected : averages[r.id];

  bool get bothVersions => study.overlap && averages.values.any((a) => a.corrected != null);

  /// Switches every step between the two versions.
  Widget versionPicker() => !bothVersions
      ? const SizedBox.shrink()
      : Tooltip(
          message: 'Overlap-corrected: what key presses and other events add to each trial is estimated and removed.',
          child: SegmentedButton<bool>(
            key: const ValueKey('group-version'),
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: false, label: Text('Plain')),
              ButtonSegment(value: true, label: Text('Overlap-corrected')),
            ],
            selected: {study.corrected},
            onSelectionChanged: (v) async {
              edited(() => study.corrected = v.first);
              if (step == 4 && !await compare()) edited(() => study.corrected = !v.first);
            },
          ),
        );

  Future<void> addFolder(String path) => work('Looking through the folder', () async {
        final before = study.recordings.length;
        final scan = await engine.scan(folders: [path], progress: showProgress);
        if ((scan['files'] as List).isEmpty) {
          throw StateError('No EEG recordings were found in that folder.');
        }
        study.addScan(scan);
        if (study.recordings.length == before) note = 'These recordings were already here. Their markers were read again.';
        if (study.folder.isEmpty) {
          study.folder = GroupStudy.freeFolder(path);
        }
        if (!study.analysisNames.contains(session)) session = study.sessionNames.firstOrNull ?? '';
      });

  void _load(GroupStudy s) {
    study = s;
    draft = null;
    averages.clear();
    trials.clear();
    trialErrors.clear();
    openFolders.clear();
    openCodes.clear();
    selected = null;
    comparison = component = 0;
    builtWith = '';
    results = otherResults = null;
    resultsFor = otherResultsFor = '';
  }

  Future<void> openStudy(String path) => work('Opening the study', () async {
        _load(await GroupStudy.open(path));
        session = study.sessionNames.firstOrNull ?? '';
        step = 0;
        final n = study.used.length;
        note = 'Study opened: $n of ${study.recordings.length} recordings in use. '
            'EEG files are read when you average, not now.';
      });

  Future<void> loadProtocol(Map<String, dynamic> j) async {
    try {
      if (!const ['ccs-erp-group-protocol-v1', 'ccs-erp-group-study-v1'].contains(j['schema'])) {
        throw const FormatException('This file is not a group ERP template.');
      }
      final parts = [
        for (final s in (j['sessions'] as List).cast<Map>())
          if ('${s['from'] ?? ''}'.isEmpty) '${s['name']}',
      ];
      var match = study.matchTemplate(j);
      // Same names on both sides need no question.
      if (match.entries.any((e) => e.key != e.value)) {
        final chosen = await showDialog<Map<String, String?>>(
          context: context,
          builder: (_) => _TemplateMatch(match, parts),
        );
        if (chosen == null) return;
        match = chosen;
      }
      if (match.values.every((v) => v == null)) return;
      edited(() {
        study.applyTemplate(j, match);
        openCodes.clear();
        comparison = component = 0;
      });
    } catch (e) {
      update(() => error = '$e'.replaceFirst('FormatException: ', ''));
    }
  }

  StudySession get current =>
      study.sessions.firstWhere((s) => s.name == session, orElse: () => study.activeSessions.first);

  // ── Frame ──────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final next = step < 4 ? blocker(step + 1) : null;
    return Material(
      color: scheme.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: [
                for (var i = 0; i < 5; i++) _stepButton(i, scheme),
              ]),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 10),
            child: Row(children: [
              Expanded(child: Text(guides[step], style: TextStyle(color: scheme.onSurfaceVariant))),
              TextButton.icon(
                key: const ValueKey('group-help'),
                icon: Icon(help ? Icons.expand_less : Icons.help_outline, size: 18),
                label: Text(help ? 'Hide help' : 'Help with this step'),
                onPressed: () => update(() => help = !help),
              ),
            ]),
          ),
          if (help)
            Container(
              margin: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              padding: const EdgeInsets.all(14),
              constraints: const BoxConstraints(maxHeight: 230),
              decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(8)),
              child: SingleChildScrollView(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  for (final (i, t) in helps[step].indexed)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        SizedBox(width: 22, child: Text('${i + 1}.')),
                        Expanded(child: Text(t)),
                      ]),
                    ),
                ]),
              ),
            ),
          if (error != null)
            Container(
              margin: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
              decoration: BoxDecoration(
                color: scheme.errorContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(children: [
                Expanded(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 96),
                    child: SingleChildScrollView(
                      child: SelectableText(error!, style: TextStyle(color: scheme.onErrorContainer)),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Dismiss',
                  icon: Icon(Icons.close, size: 18, color: scheme.onErrorContainer),
                  onPressed: () => update(() => error = null),
                ),
              ]),
            ),
          if (note.isNotEmpty && !busy)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              child: Row(children: [
                Icon(Icons.check_circle_outline, size: 18, color: scheme.primary),
                const SizedBox(width: 8),
                Expanded(child: Text(note)),
              ]),
            ),
          const Divider(height: 1),
          Expanded(
            child: busy
                ? _working(scheme)
                : switch (step) {
                    0 => _recordingsStep(scheme),
                    1 => _conditionsStep(scheme),
                    2 => _reviewStep(scheme),
                    3 => _windowStep(scheme),
                    _ => _resultsStep(scheme),
                  },
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
            child: Row(children: [
              if (step > 0)
                TextButton(onPressed: busy ? null : () => go(step - 1), child: const Text('Back')),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  busy ? '' : next ?? '',
                  textAlign: TextAlign.right,
                  style: TextStyle(color: scheme.onSurfaceVariant),
                ),
              ),
              const SizedBox(width: 12),
              if (step < 4)
                FilledButton(
                  key: const ValueKey('group-next'),
                  onPressed: busy || next != null ? null : () => go(step + 1),
                  child: Text(const ['Next: conditions', 'Average recordings', 'Next: window and channels', 'Show results'][step]),
                ),
            ]),
          ),
        ],
      ),
    );
  }

  Widget _stepButton(int i, ColorScheme scheme) {
    final here = i == step;
    final open = !busy && (i <= step || blocker(i) == null);
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: TextButton(
        key: ValueKey('group-step-$i'),
        style: TextButton.styleFrom(
          backgroundColor: here ? scheme.primaryContainer : null,
          foregroundColor: here ? scheme.onPrimaryContainer : scheme.onSurface,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        ),
        onPressed: open ? () => go(i) : null,
        child: Text('${i + 1}. ${titles[i]}',
            style: TextStyle(fontWeight: here ? FontWeight.w600 : FontWeight.w400)),
      ),
    );
  }

  Widget _working(ColorScheme scheme) {
    final t = DateTime.now().difference(started).inSeconds;
    return Center(
      child: SizedBox(
        width: 560,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          LinearProgressIndicator(value: progress),
          const SizedBox(height: 12),
          Text(status, textAlign: TextAlign.center),
          const SizedBox(height: 4),
          Text('${t ~/ 60}:${'${t % 60}'.padLeft(2, '0')} elapsed', style: TextStyle(color: scheme.onSurfaceVariant)),
          const SizedBox(height: 12),
          OutlinedButton(key: const ValueKey('group-stop'), onPressed: engine.cancel, child: const Text('Stop')),
          if (log.isNotEmpty) ...[
            const SizedBox(height: 16),
            Container(
              height: 160,
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                border: Border.all(color: scheme.outlineVariant),
                borderRadius: BorderRadius.circular(8),
              ),
              child: ListView(reverse: true, children: [
                for (final l in log.reversed.take(200))
                  Text(l, style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
              ]),
            ),
          ],
        ]),
      ),
    );
  }

  Widget sessionPicker() => study.analysisNames.length < 2
      ? const SizedBox.shrink()
      : SegmentedButton<String>(
          showSelectedIcon: false,
          segments: [for (final n in study.analysisNames) ButtonSegment(value: n, label: Text(n))],
          selected: {session},
          onSelectionChanged: (v) => update(() {
            session = v.first;
            comparison = component = 0;
            selected = null;
          }),
        );
}

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../extraction_service.dart';
import '../../group_statistics_engine.dart';
import '../factor_grouping_designer.dart' show TabularSheetReader;

/// One recording in a group study, with the reviewer's decision.
class StudyRecording {
  StudyRecording({
    required this.path,
    this.subject = '',
    this.group = '',
    this.session = 'All',
    this.markerPath = '',
    this.use = true,
    this.minutes,
    this.epoched = false,
    this.issue,
    this.note,
    Map<String, int>? markers,
    this.excluded = false,
    this.reason = '',
    this.parts = const [],
    this.superseded = false,
    this.averaged = false,
    this.logPath = '',
    this.experiment = '',
  }) : markers = markers ?? {};

  final String path;
  String subject, group, session, markerPath;

  /// E-Prime log chosen for this recording, and the E-Prime program that wrote it.
  String logPath, experiment;

  /// Pieces of the file and folder name that names can be taken from.
  List<String> parts;

  /// Another version of this recording (cleaned, or a better format) is used instead.
  bool superseded;

  /// Condition averages saved by an earlier analysis rather than a recording.
  bool averaged;

  /// The file itself says that artefacts were already dealt with.
  bool get looksCleaned =>
      averaged || epoched || RegExp('clean|preprocessed', caseSensitive: false).hasMatch(name);

  /// Unticked in step 1: never read.
  bool use;
  double? minutes;
  bool epoched;
  String? issue, note;
  Map<String, int> markers;

  static const notInSheet = 'Left out: not in the group spreadsheet';
  bool get excludedBySheet => note == notInSheet;

  /// Decision in step 3: averages exist but stay out of the comparison.
  bool excluded;
  String reason;

  /// Result of the averaging step.
  Map<String, dynamic>? built;

  /// Same file used again by an analysis with its own timing.
  bool linked = false;

  /// One recording can be averaged in several ways, so the path alone does not identify a result.
  String get id => linked ? '$path|$session' : path;

  String get name => path.split(RegExp(r'[\\/]')).last;
  String get folder => File(path).parent.path;
  bool get ready => built != null && built!['error'] == null;
  List<String> get flags => [for (final f in built?['flags'] as List? ?? const []) '$f'];

  factory StudyRecording.fromScan(Map<String, dynamic> f) => StudyRecording(
        path: '${f['path']}',
        subject: '${f['subject'] ?? ''}',
        group: '${f['group'] ?? ''}',
        session: '${f['session'] ?? 'All'}',
        markerPath: '${f['marker_path'] ?? ''}',
        minutes: (f['minutes'] as num?)?.toDouble(),
        epoched: f['epoched'] == true,
        issue: f['issue'] as String?,
        note: f['note'] as String?,
        use: f['issue'] == null && f['superseded'] != true,
        parts: [for (final p in f['parts'] as List? ?? const []) '$p'],
        superseded: f['superseded'] == true,
        averaged: f['averaged'] == true,
        logPath: '${f['log_path'] ?? ''}',
        experiment: '${f['experiment'] ?? ''}',
        markers: {
          for (final e in (f['markers'] as Map? ?? const {}).entries)
            '${e.key}': (e.value as num).toInt(),
        },
      );

  Map<String, dynamic> toInput() => {
        'path': path,
        'subject': subject,
        'group': group,
        'session': session,
        'marker_path': markerPath,
        if (logPath.isNotEmpty) 'log_path': logPath,
      };
  Map<String, dynamic> toJson() => {
        ...toInput(),
        'use': use,
        'minutes': minutes,
        'epoched': epoched,
        'issue': issue,
        'note': note,
        'markers': markers,
        'excluded': excluded,
        'reason': reason,
        if (parts.isNotEmpty) 'parts': parts,
        if (superseded) 'superseded': true,
        if (averaged) 'averaged': true,
        if (experiment.isNotEmpty) 'experiment': experiment,
      };
  factory StudyRecording.fromJson(Map<String, dynamic> j) =>
      StudyRecording.fromScan(j)
        ..use = j['use'] != false
        ..excluded = j['excluded'] == true
        ..reason = '${j['reason'] ?? ''}';
}

class StudyCondition {
  StudyCondition(this.name, this.codes, {this.delayMs = 0, List<String>? mirrorCodes, this.rule, this.logOnset = '', Map<String, double>? codeDelays})
      : mirrorCodes = mirrorCodes ?? [],
        codeDelays = codeDelays ?? {};
  String name;
  List<String> codes;
  double delayMs;

  /// Events averaged with left and right electrodes exchanged (N2pc, LRP).
  List<String> mirrorCodes;

  /// Which response or stimulus must sit next to the event, as the engine expects it.
  Map<String, dynamic>? rule;

  /// E-Prime object whose logged onset times the event, when the EEG marker is not sent with it.
  String logOnset;

  /// Delay of single codes on top of [delayMs], for sounds that start later in their file.
  Map<String, double> codeDelays;

  String? get ruleText {
    final r = rule;
    if (r == null) return null;
    String codes(String k) => (r[k] as List? ?? const []).join(', ');
    final ms = r['within_ms'] as List? ?? const [0, 0];
    final time = 'within ${ms[0]} to ${ms[1]} ms';
    return [
      if (codes('next').isNotEmpty)
        'Only when the next response is ${codes('next')}${codes('not_next').isEmpty ? '' : ' and not ${codes('not_next')}'}, $time',
      if (codes('previous').isNotEmpty) 'Only when ${codes('previous')} came before, $time',
    ].join('. ');
  }

  factory StudyCondition.fromJson(Map j) => StudyCondition(
        '${j['name']}',
        [for (final c in j['codes'] as List) '$c'],
        delayMs: (j['delay_ms'] as num? ?? 0).toDouble(),
        mirrorCodes: [for (final c in j['mirror_codes'] as List? ?? const []) '$c'],
        rule: j['rule'] == null ? null : Map<String, dynamic>.from(j['rule'] as Map),
        logOnset: '${j['log_onset'] ?? ''}',
        codeDelays: {
          for (final e in (j['code_delays'] as Map? ?? const {}).entries) '${e.key}': (e.value as num).toDouble(),
        },
      );
  Map<String, dynamic> toJson() => {
        'name': name,
        'codes': codes,
        'delay_ms': delayMs,
        if (mirrorCodes.isNotEmpty) 'mirror_codes': mirrorCodes,
        if (rule != null) 'rule': rule,
        if (logOnset.isNotEmpty) 'log_onset': logOnset,
        if (codeDelays.isNotEmpty) 'code_delays': codeDelays,
      };
}

class StudyComponent {
  StudyComponent(this.name, this.startMs, this.endMs, this.polarity, this.channels);
  String name;
  double startMs, endMs, polarity;
  List<String> channels;
  factory StudyComponent.fromJson(Map j) => StudyComponent(
        '${j['name']}',
        (j['window'][0] as num) * 1000.0,
        (j['window'][1] as num) * 1000.0,
        (j['polarity'] as num? ?? 0).toDouble(),
        [for (final c in j['roi'] as List? ?? const []) '$c'],
      );
  Map<String, dynamic> toJson() => {
        'name': name,
        'window': [startMs / 1000, endMs / 1000],
        'polarity': polarity,
        'roi': channels,
      };
  StudyComponent copy() => StudyComponent(name, startMs, endMs, polarity, [...channels]);

  /// Conventional starting points. They are editable and must suit the task.
  static List<StudyComponent> get presets => [
        StudyComponent('N170', 130, 200, -1, ['P7', 'PO7', 'P8', 'PO8']),
        StudyComponent('MMN', 100, 200, -1, ['Fz', 'F1', 'F2', 'FCz', 'FC1', 'FC2']),
        StudyComponent('EPN', 200, 300, -1, ['PO7', 'O1', 'O2', 'PO8']),
        StudyComponent('P3a', 250, 350, 1, ['FCz', 'Cz', 'FC1', 'FC2']),
        StudyComponent('P3b', 300, 500, 1, ['CPz', 'Pz', 'P1', 'P2', 'POz']),
        StudyComponent('N400', 300, 500, -1, ['FCz', 'Cz', 'C1', 'C2', 'CPz']),
        StudyComponent('LPP', 400, 800, 1, ['CPz', 'Pz', 'P1', 'P2', 'POz']),
      ];
}

class StudyComparison {
  StudyComparison(this.name, this.a, this.b, this.components);
  String name, a, b;
  List<StudyComponent> components;
  factory StudyComparison.fromJson(Map j) => StudyComparison(
        '${j['name']}',
        '${j['a']}',
        '${j['b']}',
        [for (final c in j['components'] as List? ?? const []) StudyComponent.fromJson(c as Map)],
      );
  Map<String, dynamic> toJson() => {
        'name': name,
        'a': a,
        'b': b,
        'components': [for (final c in components) c.toJson()],
      };
}

class StudySession {
  StudySession(
    this.name, {
    List<StudyCondition>? conditions,
    List<StudyComparison>? comparisons,
    this.epochStart = -200,
    this.epochEnd = 800,
    this.baseStart = -200,
    this.baseEnd = 0,
    this.practiceGap = 0,
    this.from = '',
    List<String>? otherEvents,
    this.eprime = '',
    this.practiceFromLog = false,
  })  : conditions = conditions ?? [],
        comparisons = comparisons ?? [],
        otherEvents = otherEvents ?? [];
  String name;

  /// Session whose recordings are used again here with other timing, for example locked to the
  /// key press. Empty for an ordinary session.
  String from;
  List<StudyCondition> conditions;
  List<StudyComparison> comparisons;
  double epochStart, epochEnd, baseStart, baseEnd, practiceGap;

  /// E-Prime program these codes and delays belong to; empty when not known.
  String eprime;

  /// Leave out the trials that the E-Prime log calls practice.
  bool practiceFromLog;

  /// Codes outside the conditions whose responses overlap correction must take into account.
  List<String> otherEvents;

  factory StudySession.fromJson(Map j) => StudySession(
        '${j['name']}',
        conditions: [
          for (final c in j['conditions'] as List? ?? const []) StudyCondition.fromJson(c as Map),
        ],
        comparisons: [
          for (final c in j['comparisons'] as List? ?? const []) StudyComparison.fromJson(c as Map),
        ],
        epochStart: (j['epoch'][0] as num) * 1000.0,
        epochEnd: (j['epoch'][1] as num) * 1000.0,
        baseStart: (j['baseline'][0] as num) * 1000.0,
        baseEnd: (j['baseline'][1] as num) * 1000.0,
        practiceGap: (j['practice_gap'] as num? ?? 0).toDouble(),
        from: '${j['from'] ?? ''}',
        eprime: '${j['eprime'] ?? ''}',
        practiceFromLog: j['practice_from_log'] == true,
        otherEvents: [for (final c in j['other_events'] as List? ?? const []) '$c'],
      );
  Map<String, dynamic> toJson() => {
        'name': name,
        if (from.isNotEmpty) 'from': from,
        'epoch': [epochStart / 1000, epochEnd / 1000],
        'baseline': [baseStart / 1000, baseEnd / 1000],
        'practice_gap': practiceGap,
        if (otherEvents.isNotEmpty) 'other_events': otherEvents,
        if (eprime.isNotEmpty) 'eprime': eprime,
        if (practiceFromLog) 'practice_from_log': true,
        'conditions': [for (final c in conditions) c.toJson()],
        'comparisons': [for (final c in comparisons) c.toJson()],
      };

  /// First reason this session cannot run, in plain words.
  String? get problem {
    if (conditions.length < 2) return '$name: add at least two conditions.';
    if (conditions.any((c) => c.name.trim().isEmpty)) return '$name: every condition needs a name.';
    if (conditions.map((c) => c.name).toSet().length != conditions.length) {
      return '$name: two conditions share a name.';
    }
    for (final c in conditions) {
      if (c.codes.isEmpty) return '$name: choose event codes for ${c.name}.';
    }
    if (comparisons.isEmpty) return '$name: add a comparison.';
    for (final c in comparisons) {
      if (c.a == c.b) return '$name: ${c.name} compares a condition with itself.';
      if (!conditions.any((x) => x.name == c.a) || !conditions.any((x) => x.name == c.b)) {
        return '$name: ${c.name} uses a condition that no longer exists.';
      }
      if (c.components.isEmpty) return '$name: add a measurement to ${c.name}.';
      for (final k in c.components) {
        if (k.channels.isEmpty) return '$name: ${k.name} needs channels.';
        if (k.startMs >= k.endMs || k.startMs < epochStart || k.endMs > epochEnd) {
          return '$name: the ${k.name} window must lie inside the epoch.';
        }
      }
    }
    if (epochStart >= epochEnd || baseStart >= baseEnd || baseStart < epochStart || baseEnd > epochEnd) {
      return '$name: the baseline must lie inside the epoch.';
    }
    return null;
  }
}

class StudyCleaning {
  bool rawInput = true;
  double highPass = 0.1, lowPass = 30, rejectUv = 100;
  String reference = 'average', onlineReference = '';
  bool interpolateBad = true, removeBlinks = true;

  Map<String, dynamic> toJson() => {
        'raw_input': rawInput,
        'high_pass': rawInput ? highPass : 0,
        'low_pass': rawInput ? lowPass : 0,
        'target_rate': 250,
        'reference': rawInput ? reference : 'none',
        'online_reference': rawInput ? onlineReference : '',
        'interpolate_bad': rawInput && interpolateBad,
        'remove_blinks': rawInput && removeBlinks,
        'reject_uv': rejectUv,
      };
  void load(Map j) {
    rawInput = j['raw_input'] != false;
    rejectUv = (j['reject_uv'] as num? ?? 100).toDouble();
    if (!rawInput) return;
    highPass = (j['high_pass'] as num? ?? 0.1).toDouble();
    lowPass = (j['low_pass'] as num? ?? 30).toDouble();
    reference = '${j['reference'] ?? 'average'}';
    onlineReference = '${j['online_reference'] ?? ''}';
    interpolateBad = j['interpolate_bad'] != false;
    removeBlinks = j['remove_blinks'] != false;
  }
}

/// Condition averages of one recording, read from a compact binary file.
class ErpAverage {
  ErpAverage(this.labels, this.conditions, this.accepted, this.timesMs, this.mean, this.sem, {this.corrected});
  final List<String> labels, conditions;
  final List<int> accepted;
  final List<double> timesMs;
  final Float32List mean, sem;

  /// The same trials after overlap correction, when the recording allowed it.
  final ErpAverage? corrected;

  static ErpAverage decode(Uint8List bytes) {
    if (bytes.length < 12 || ascii.decode(bytes.sublist(0, 8), allowInvalid: true) != 'ERPAVG01') {
      throw const FormatException('Not an ERP averages file');
    }
    final h = ByteData.sublistView(bytes, 8, 12).getUint32(0, Endian.little);
    final head = jsonDecode(utf8.decode(Uint8List.sublistView(bytes, 12, 12 + h))) as Map;
    final labels = [for (final l in head['labels'] as List) '$l'];
    final conditions = [for (final c in head['conditions'] as List) '$c'];
    final points = head['points'] as int, rate = (head['rate'] as num).toDouble();
    final n = labels.length * conditions.length * points;
    final both = head['corrected'] == true;
    if (bytes.length != 12 + h + n * (both ? 16 : 8)) throw const FormatException('Truncated ERP averages file');
    final body = Float32List.fromList(bytes.buffer.asFloat32List(bytes.offsetInBytes + 12 + h, (both ? 4 : 2) * n));
    final accepted = [for (final a in head['accepted'] as List) (a as num).toInt()];
    final times = [for (var i = 0; i < points; i++) ((head['start_sample'] as int) + i) / rate * 1000];
    Float32List part(int i) => Float32List.sublistView(body, i * n, (i + 1) * n);
    return ErpAverage(labels, conditions, accepted, times, part(0), part(1),
        corrected: both ? ErpAverage(labels, conditions, accepted, times, part(2), part(3)) : null);
  }

  int trialsOf(String condition) {
    final k = conditions.indexOf(condition);
    return k < 0 ? 0 : accepted[k];
  }

  /// Mean over [channels]; null when the condition has no trials or no channel matches.
  List<double>? wave(String condition, List<String> channels) {
    final k = conditions.indexOf(condition);
    if (k < 0 || accepted[k] == 0) return null;
    final wanted = channels.map((c) => c.toLowerCase()).toSet();
    final rows = [
      for (var i = 0; i < labels.length; i++)
        if (wanted.contains(labels[i].toLowerCase())) i,
    ];
    if (rows.isEmpty) return null;
    final n = timesMs.length;
    final out = List<double>.filled(n, 0);
    for (final c in rows) {
      final at = (k * labels.length + c) * n;
      for (var t = 0; t < n; t++) {
        out[t] += mean[at + t] / rows.length;
      }
    }
    return out;
  }
}

/// Every trial of one recording, rejected ones included.
class ErpTrials {
  ErpTrials(this.labels, this.conditions, this.timesMs, this.rows, this._data);
  final List<String> labels, conditions;
  final List<double> timesMs;
  final List<ErpTrial> rows;

  /// trial × channel × time in steps of 0.1 µV.
  final Int16List _data;

  static ErpTrials decode(Uint8List bytes) {
    if (bytes.length < 12 || ascii.decode(bytes.sublist(0, 8), allowInvalid: true) != 'ERPTRL01') {
      throw const FormatException('Not a single-trial file');
    }
    final h = ByteData.sublistView(bytes, 8, 12).getUint32(0, Endian.little);
    final head = jsonDecode(utf8.decode(Uint8List.sublistView(bytes, 12, 12 + h))) as Map;
    final labels = [for (final l in head['labels'] as List) '$l'];
    final points = head['points'] as int, rate = (head['rate'] as num).toDouble();
    final rows = [for (final t in head['trials'] as List) ErpTrial.fromJson(t as Map)];
    final n = rows.length * labels.length * points;
    if (bytes.length != 12 + h + n * 2) throw const FormatException('Truncated single-trial file');
    return ErpTrials(
      labels,
      [for (final c in head['conditions'] as List) '$c'],
      [for (var i = 0; i < points; i++) ((head['start_sample'] as int) + i) / rate * 1000],
      rows,
      bytes.buffer.asInt16List(bytes.offsetInBytes + 12 + h, n),
    );
  }

  /// Trials of [condition] averaged over [channels], in recorded order.
  List<(ErpTrial, Float32List)> of(String condition, List<String> channels) {
    final k = conditions.indexOf(condition), n = timesMs.length;
    final wanted = channels.map((c) => c.toLowerCase()).toSet();
    final at = [
      for (var i = 0; i < labels.length; i++)
        if (wanted.contains(labels[i].toLowerCase())) i,
    ];
    if (at.isEmpty) return const [];
    return [
      for (var t = 0; t < rows.length; t++)
        if (rows[t].conditions.contains(k))
          (
            rows[t],
            () {
              final out = Float32List(n);
              for (final c in at) {
                final from = (t * labels.length + c) * n;
                for (var i = 0; i < n; i++) {
                  out[i] += _data[from + i] / 10 / at.length;
                }
              }
              return out;
            }(),
          ),
    ];
  }
}

class ErpTrial {
  ErpTrial(this.conditions, this.kept, this.half, this.peakUv, this.worst);
  final Set<int> conditions;
  final bool kept;

  /// 0 or 1 for the odd and even halves behind the quality flag; null when rejected.
  final int? half;
  final double? peakUv;

  /// Electrode with the largest voltage.
  final String worst;
  factory ErpTrial.fromJson(Map j) => ErpTrial(
        {for (final c in j['conditions'] as List) c as int},
        j['kept'] == true,
        j['half'] as int?,
        (j['peak_uv'] as num?)?.toDouble(),
        '${j['worst']}',
      );
}

/// Window means over all included participants together, without looking at groups.
class PooledScalp {
  PooledScalp(this.labels, this.a, this.b, this.difference, this.q, this.n);
  final List<String> labels;
  final List<double> a, b, difference;

  /// Paired t test of the difference per electrode, FDR corrected across electrodes.
  final List<double> q;
  final int n;

  /// [people] holds the recordings of each participant.
  static PooledScalp? compute(
      List<List<ErpAverage>> people, String a, String b, double fromMs, double toMs) {
    if (people.isEmpty) return null;
    final all = people.expand((p) => p);
    final labels = [
      for (final l in all.first.labels)
        if (all.every((r) => r.labels.any((m) => m.toLowerCase() == l.toLowerCase()))) l,
    ];
    if (labels.isEmpty) return null;
    // condition → participant → electrode
    final values = [
      for (final name in [a, b])
        [
          for (final p in people)
            () {
              final sum = List<double>.filled(labels.length, 0);
              final use = [for (final r in p) if (r.trialsOf(name) > 0) r];
              for (final r in use) {
                final k = r.conditions.indexOf(name), n = r.timesMs.length;
                var i0 = r.timesMs.indexWhere((t) => t >= fromMs - 1e-6);
                var i1 = r.timesMs.lastIndexWhere((t) => t <= toMs + 1e-6);
                if (i0 < 0) i0 = n - 1;
                if (i1 < i0) i1 = i0;
                final lower = [for (final l in r.labels) l.toLowerCase()];
                for (var c = 0; c < labels.length; c++) {
                  final at = (k * r.labels.length + lower.indexOf(labels[c].toLowerCase())) * n;
                  var s = 0.0;
                  for (var i = i0; i <= i1; i++) {
                    s += r.mean[at + i];
                  }
                  sum[c] += s / (i1 - i0 + 1) / use.length;
                }
              }
              return sum;
            }(),
        ],
    ];
    final n = people.length;
    List<double> mean(List<List<double>> v) =>
        [for (var c = 0; c < labels.length; c++) v.fold(0.0, (s, p) => s + p[c]) / n];
    final ma = mean(values[0]), mb = mean(values[1]);
    final d = [for (var c = 0; c < labels.length; c++) mb[c] - ma[c]];
    final p = [
      for (var c = 0; c < labels.length; c++)
        () {
          if (n < 3) return 1.0;
          var ss = 0.0;
          for (var i = 0; i < n; i++) {
            final e = values[1][i][c] - values[0][i][c] - d[c];
            ss += e * e;
          }
          final se = math.sqrt(ss / (n - 1) / n);
          return se < 1e-12 ? 1.0 : StatMath.studentTPValue(d[c] / se, n - 1.0);
        }(),
    ];
    return PooledScalp(labels, ma, mb, d, StatMath.adjustFDR(p), n);
  }
}

/// Pointwise mean and standard error across participants.
({List<double> mean, List<double> sem})? meanAndSem(List<List<double>> rows) {
  if (rows.isEmpty) return null;
  final n = rows.map((r) => r.length).reduce(math.min);
  final mean = List<double>.filled(n, 0), sem = List<double>.filled(n, 0);
  for (final r in rows) {
    for (var t = 0; t < n; t++) {
      mean[t] += r[t] / rows.length;
    }
  }
  if (rows.length > 1) {
    for (var t = 0; t < n; t++) {
      var s = 0.0;
      for (final r in rows) {
        s += (r[t] - mean[t]) * (r[t] - mean[t]);
      }
      sem[t] = math.sqrt(s / (rows.length - 1) / rows.length);
    }
  }
  return (mean: mean, sem: sem);
}

/// Everything saved in `study.ccsgroup`.
class GroupStudy {
  String folder = '';
  final List<StudyRecording> recordings = [];
  final List<StudySession> sessions = [];
  final StudyCleaning cleaning = StudyCleaning();
  List<String> groups = [];
  Set<String> _knownGroups = {};
  int minTrials = 8;

  /// Also average with overlapping responses removed, and whether those averages are in use.
  bool overlap = false, corrected = false;

  static const fileName = 'study.ccsgroup';
  String get averagesFolder => '$folder${Platform.pathSeparator}Averages (safe to delete)';
  String get resultsFolder => resultsFolderOf(corrected);
  String resultsFolderOf(bool corrected, {bool everyone = false}) =>
      '$folder${Platform.pathSeparator}Results${corrected ? ' overlap-corrected' : ''}${everyone ? ' with everyone' : ''}';

  /// Overlap can only be corrected in continuous recordings.
  bool get canCorrect => used.any((r) => !r.epoched && !r.averaged);

  /// Codes of [s]'s recordings that no condition of its analyses uses.
  List<String> unusedCodes(StudySession s) {
    final base = s.from.isEmpty ? s.name : s.from;
    final taken = {
      for (final x in sessions.where((x) => x.name == base || x.from == base))
        for (final c in x.conditions)
          for (final k in [...c.codes, ...c.mirrorCodes]) c.logOnset.isEmpty ? k : '${c.logOnset} $k'.toUpperCase(),
    };
    // CORRECT and WRONG are the key presses again, under another name.
    return [for (final k in eventCodes(base).keys) if (!taken.contains(k) && k != 'CORRECT' && k != 'WRONG') k];
  }

  /// Recordings of [s] whose log comes from another E-Prime program than the settings.
  Map<String, int> otherPrograms(StudySession s) {
    final out = <String, int>{};
    final base = s.from.isEmpty ? s.name : s.from;
    if (s.eprime.isEmpty) return out;
    for (final r in used.where((r) => r.session == base && r.experiment.isNotEmpty && r.experiment != s.eprime)) {
      out[r.experiment] = (out[r.experiment] ?? 0) + 1;
    }
    return out;
  }

  static final _press = RegExp(r'^PRESS ');

  /// Sessions as the engine needs them for averaging: overlap correction must know every event
  /// of the recording, also those of its other analyses.
  List<Map<String, dynamic>> buildSessions() => [
        for (final s in activeSessions)
          {
            ...s.toJson(),
            if (overlap && canCorrect)
              'overlap': {
                'also': [
                  for (final x in sessions)
                    if (x != s && (x.from.isEmpty ? x.name : x.from) == (s.from.isEmpty ? s.name : s.from))
                      for (final c in x.conditions) c.toJson(),
                  for (final k in unusedCodes(s))
                    if (_press.hasMatch(k) || _baseOf(s).otherEvents.contains(k)) StudyCondition(k, [k]).toJson(),
                ],
              },
          },
      ];
  StudySession _baseOf(StudySession s) =>
      s.from.isEmpty ? s : sessions.firstWhere((x) => x.name == s.from, orElse: () => s);

  Iterable<StudyRecording> get used => recordings.where((r) => r.use);
  List<String> get sessionNames => {for (final r in used) r.session}.toList()..sort();

  /// Sessions, each followed by the analyses that use its recordings again.
  List<String> get analysisNames => [
        for (final n in sessionNames) ...[
          n,
          for (final s in sessions)
            if (s.from == n) s.name,
        ],
      ];

  final Map<String, StudyRecording> _linked = {};

  /// Everything that is averaged, reviewed and compared: each recording once per analysis.
  /// Uses of one file follow each other, so the second one is read from memory.
  List<StudyRecording> get rows {
    final extra = sessions.where((s) => s.from.isNotEmpty).toList();
    return [
      for (final r in used) ...[
        r,
        for (final s in extra)
          if (s.from == r.session) _link(r, s.name),
      ],
    ];
  }

  StudyRecording _link(StudyRecording r, String session) => _linked.putIfAbsent(
      '${r.path}|$session',
      () => StudyRecording(path: r.path, session: session)
        ..linked = true
        ..excluded = r.excluded
        ..reason = r.reason)
    ..subject = r.subject
    ..group = r.group
    ..markerPath = r.markerPath
    ..logPath = r.logPath
    ..minutes = r.minutes
    ..epoched = r.epoched
    ..averaged = r.averaged;

  /// Leaving a recording out also leaves it out of the analyses that use it again. Those can
  /// still be decided on their own.
  void decide(StudyRecording r, bool excluded, String reason) {
    for (final x in [r, if (!r.linked) ...rows.where((x) => x.linked && x.path == r.path)]) {
      x
        ..excluded = excluded
        ..reason = reason;
    }
  }

  /// A second analysis of [name]'s recordings, by default around a key press.
  StudySession addAnalysis(String name) {
    var title = '$name responses';
    for (var i = 2; sessions.any((s) => s.name == title); i++) {
      title = '$name responses $i';
    }
    final s = StudySession(title, from: name, epochStart: -800, epochEnd: 400, baseStart: -800, baseEnd: -600);
    sessions.add(s);
    return s;
  }
  List<String> get groupNames =>
      {for (final r in used) if (r.group.isNotEmpty) r.group}.toList()..sort();
  Iterable<StudySession> get activeSessions =>
      sessions.where((s) => analysisNames.contains(s.name));

  /// Average number of events per recording for every code in a session.
  Map<String, double> eventCodes(String session) {
    final from = sessions.where((s) => s.name == session).map((s) => s.from).firstOrNull ?? '';
    final rows = used.where((r) => r.session == (from.isEmpty ? session : from) && r.markers.isNotEmpty).toList();
    final sum = <String, int>{};
    for (final r in rows) {
      r.markers.forEach((k, v) => sum[k] = (sum[k] ?? 0) + v);
    }
    final keys = sum.keys.toList()
      ..sort((a, b) {
        final x = int.tryParse(a), y = int.tryParse(b);
        return x != null && y != null ? x.compareTo(y) : a.compareTo(b);
      });
    return {for (final k in keys) k: sum[k]! / rows.length};
  }

  /// Folder shown for a recording. One folder per participant or visit (BIDS and similar) would
  /// give one card per person, so those collapse into the study folder above them.
  Map<StudyRecording, String> cards() {
    String up(String p) => File(p).parent.path;
    final single = RegExp(r'^(sub-.*|ses-.*|eeg|ses(sion)?[ _-]?\d+|visit[ _-]?\d+)$', caseSensitive: false);
    String base(String p) => p.split(RegExp(r'[\\/]')).last;
    final out = {for (final r in recordings) r: r.folder};
    for (final r in recordings) {
      var f = out[r]!;
      while (single.hasMatch(base(f)) && up(f) != f) {
        f = up(f);
      }
      out[r] = f;
    }
    final count = <String, int>{};
    for (final f in out.values) {
      count[f] = (count[f] ?? 0) + 1;
    }
    // Siblings that hold one recording each are participants, not groups.
    final lonely = <String, int>{};
    count.forEach((f, n) {
      if (n == 1) lonely[up(f)] = (lonely[up(f)] ?? 0) + 1;
    });
    return {
      for (final e in out.entries)
        e.key: count[e.value] == 1 && lonely[up(e.value)]! > 2 ? up(e.value) : e.value,
    };
  }

  /// No group names at all simply means one group.
  void nameOnlyGroup() {
    if (used.isNotEmpty && used.every((r) => r.group.trim().isEmpty)) {
      for (final r in recordings) {
        r.group = 'Everyone';
      }
      syncSessions();
    }
  }

  void syncSessions() {
    for (final n in sessionNames) {
      if (!sessions.any((s) => s.name == n)) sessions.add(StudySession(n));
    }
    final names = groupNames;
    // Every group takes part unless the user leaves one out in the results.
    if (names.toSet().containsAll(_knownGroups) && _knownGroups.containsAll(names) && groups.isNotEmpty) return;
    _knownGroups = names.toSet();
    {
      // Controls first, so estimates read "patients minus controls".
      final control = RegExp(r'^(nc|hc|con|ctl|ctrl|control.*|healthy.*|normal.*)$', caseSensitive: false);
      final sorted = [...names.where(control.hasMatch), ...names.where((n) => !control.hasMatch(n))];
      groups = sorted.take(6).toList();
    }
  }

  /// Takes names from the parts of the file names. [roles] says what each part is:
  /// 'participant', 'group', 'session' or 'ignore'. A field in [cleared] had a part and lost it.
  void nameFromParts(Iterable<StudyRecording> rows, List<String> roles, {Set<String> cleared = const {}}) {
    for (final r in rows.where((r) => r.parts.length == roles.length)) {
      String of(String role) => [
            for (var i = 0; i < roles.length; i++)
              if (roles[i] == role) r.parts[i],
          ].join(' ');
      if (roles.contains('participant')) r.subject = of('participant');
      if (roles.contains('group') || cleared.contains('group')) r.group = of('group');
      if (roles.contains('session') || cleared.contains('session')) {
        r.session = of('session').isEmpty ? 'All' : of('session');
      }
    }
    noteRepeats();
    syncSessions();
  }

  static const _another = 'Left out. Another recording of this participant is used.';

  /// Same wording as the engine's scan, brought up to date after names or ticks change.
  void noteRepeats() {
    final per = <String, List<StudyRecording>>{};
    for (final r in recordings.where((r) => r.issue == null && !r.superseded)) {
      if (r.note == _another || (r.note?.contains('recordings of this participant in this session') ?? false)) r.note = null;
      per.putIfAbsent('${r.group}\u0000${r.subject}\u0000${r.session}', () => []).add(r);
    }
    for (final l in per.values.where((l) => l.length > 1)) {
      final n = l.where((r) => r.use).length;
      for (final r in l) {
        if (n > 1 && r.use) {
          r.note ??= '$n recordings of this participant in this session: '
              'untick any incomplete run, otherwise they are averaged';
        } else if (n > 0 && !r.use) {
          r.note ??= _another;
        }
      }
    }
  }

  /// What each name part is used for at present.
  static List<String> rolesOf(List<StudyRecording> rows) {
    if (rows.isEmpty) return [];
    return [
      for (var i = 0; i < rows.first.parts.length; i++)
        rows.every((r) => r.parts[i] == r.subject)
            ? 'participant'
            : rows.every((r) => r.parts[i] == r.session)
                ? 'session'
                : rows.every((r) => r.parts[i] == r.group)
                    ? 'group'
                    : 'ignore',
    ];
  }

  /// Copies groups from a sheet. People it does not list are left out when [leaveOut] is set.
  void groupFromSheet(SheetGroups g, {required bool leaveOut}) {
    for (final r in recordings) {
      final name = g.groupOf[r.subject];
      if (name != null) {
        r.group = name;
        if (r.excludedBySheet) {
          r
            ..use = r.issue == null && !r.superseded
            ..note = null;
        }
      } else if (r.use) {
        r.group = '';
        if (leaveOut) {
          r
            ..use = false
            ..note = StudyRecording.notInSheet;
        }
      }
    }
    syncSessions();
  }

  bool get allCleaned => used.isNotEmpty && used.every((r) => r.looksCleaned);

  void addScan(Map<String, dynamic> scan) {
    final first = recordings.isEmpty;
    for (final f in scan['files'] as List) {
      final r = StudyRecording.fromScan(Map<String, dynamic>.from(f as Map));
      final at = recordings.indexWhere((x) => x.path == r.path);
      if (at < 0) {
        recordings.add(r);
      } else {
        final old = recordings[at];
        // A marker file chosen by hand is not forgotten when the folder is read again.
        if (old.markerPath.isNotEmpty && r.markerPath.isEmpty) continue;
        // Nor is a log that was found in another folder.
        if (old.logPath.isNotEmpty && r.logPath.isEmpty) continue;
        old
          // A repaired recording comes back; one that was unticked stays out.
          ..use = r.issue == null && (old.use || old.issue != null && !old.superseded)
          ..issue = r.issue
          ..markers = r.markers;
      }
    }
    if (first && allCleaned) cleaning.rawInput = false;
    syncSessions();
  }

  Map<String, dynamic> protocolJson() => {
        'schema': 'ccs-erp-group-protocol-v1',
        'sessions': [
          for (final s in sessions)
            if (sessionNames.isEmpty || analysisNames.contains(s.name)) s.toJson(),
        ],
        'cleaning': cleaning.toJson(),
        if (overlap) 'overlap': true,
      };

  /// Which part of a template suits each of this study's sessions. Names win; otherwise the part
  /// whose event codes are best represented in the recordings. Null when nothing fits.
  Map<String, String?> matchTemplate(Map<String, dynamic> j) {
    final parts = [
      for (final s in j['sessions'] as List) StudySession.fromJson(s as Map),
    ].where((s) => s.from.isEmpty).toList();
    return {
      for (final name in sessionNames)
        name: () {
          for (final p in parts) {
            if (p.name.toLowerCase() == name.toLowerCase()) return p.name;
          }
          final found = eventCodes(name).keys.toSet();
          (double, String)? best;
          for (final p in parts) {
            // Every condition needs events; the score is how much of the recording is explained.
            final all = {for (final c in p.conditions) ...c.codes, for (final c in p.conditions) ...c.mirrorCodes};
            final complete = p.conditions.every((c) => c.codes.any(found.contains));
            if (!complete || all.isEmpty) continue;
            final hit = all.where(found.contains).length;
            final score = hit / all.length + hit / found.length;
            if (best == null || score > best.$1) best = (score, p.name);
          }
          return best?.$2;
        }(),
    };
  }

  /// Copies template parts onto sessions: session name → part name.
  void applyTemplate(Map<String, dynamic> j, Map<String, String?> chosen) {
    chosen.forEach((name, part) {
      if (part == null) return;
      final raw = (j['sessions'] as List).cast<Map>().firstWhere((s) => s['name'] == part);
      sessions
        ..removeWhere((x) => x.name == name)
        ..add(StudySession.fromJson(raw)..name = name)
        ..removeWhere((x) => x.from == name);
      for (final more in (j['sessions'] as List).cast<Map>().where((s) => s['from'] == part)) {
        sessions.add(StudySession.fromJson(more)
          ..name = '${more['name']}'.replaceFirst(part, name)
          ..from = name);
      }
    });
    overlap = j['overlap'] == true;
    if (!overlap) corrected = false;
    cleaning.load(j['cleaning'] as Map? ?? const {});
    // A template made for raw data must not clean cleaned files a second time.
    if (allCleaned) cleaning.rawInput = false;
  }

  /// Applies a protocol; sessions keep their own settings when the protocol does not name them.
  /// Returns the session names that were matched.
  List<String> applyProtocol(Map<String, dynamic> j) {
    if (j['schema'] != 'ccs-erp-group-protocol-v1' && j['schema'] != 'ccs-erp-group-study-v1') {
      throw const FormatException('This file is not a group ERP protocol');
    }
    final matched = <String>[];
    for (final raw in j['sessions'] as List) {
      final s = StudySession.fromJson(raw as Map);
      sessions.removeWhere((x) => x.name == s.name);
      sessions.add(s);
      if (sessionNames.contains(s.name)) matched.add(s.name);
    }
    cleaning.load(j['cleaning'] as Map? ?? const {});
    overlap = j['overlap'] == true;
    return matched;
  }

  Map<String, dynamic> toJson() => {
        ...protocolJson(),
        'schema': 'ccs-erp-group-study-v1',
        'groups': groups,
        'min_trials': minTrials,
        if (corrected) 'show_corrected': true,
        'recordings': [for (final r in recordings) r.toJson()],
        'analysis_decisions': [
          for (final r in rows)
            if (r.linked) {'path': r.path, 'session': r.session, 'excluded': r.excluded, 'reason': r.reason},
        ],
      };

  Future<void> save() async {
    if (folder.isEmpty) return;
    await Directory(folder).create(recursive: true);
    final file = File('$folder${Platform.pathSeparator}$fileName');
    final part = File('${file.path}.part');
    await part.writeAsString(const JsonEncoder.withIndent(' ').convert(toJson()), flush: true);
    await part.rename(file.path);
  }

  /// A results folder beside [recordings] that holds no other study.
  static String freeFolder(String recordings) {
    final base = '${File(recordings).parent.path}${Platform.pathSeparator}ERP_GroupComparison';
    var out = base;
    for (var i = 2; File('$out${Platform.pathSeparator}$fileName').existsSync(); i++) {
      out = '$base $i';
    }
    return out;
  }

  static Future<GroupStudy> open(String path) async {
    final j = Map<String, dynamic>.from(jsonDecode(await File(path).readAsString()) as Map);
    if (j['schema'] != 'ccs-erp-group-study-v1') {
      throw const FormatException('This file is not a saved group study');
    }
    final s = GroupStudy()..folder = File(path).parent.path;
    for (final r in j['recordings'] as List) {
      s.recordings.add(StudyRecording.fromJson(Map<String, dynamic>.from(r as Map)));
    }
    s.applyProtocol(j);
    for (final d in (j['analysis_decisions'] as List? ?? const []).cast<Map>()) {
      final r = s.rows.where((r) => r.linked && r.path == d['path'] && r.session == d['session']).firstOrNull;
      r
        ?..excluded = d['excluded'] == true
        ..reason = '${d['reason'] ?? ''}';
    }
    s
      ..groups = [for (final g in j['groups'] as List? ?? const []) '$g']
      ..minTrials = (j['min_trials'] as num? ?? 8).toInt()
      ..corrected = s.overlap && j['show_corrected'] == true;
    s.groups.removeWhere((g) => !s.groupNames.contains(g));
    s
      .._knownGroups = s.groups.isEmpty ? {} : s.groupNames.toSet()
      ..syncSessions();
    return s;
  }
}

/// Top level, so the worker closure captures the bytes and nothing from the widget tree.
Future<Map<String, dynamic>> _decodeInWorker(Uint8List bytes) => Isolate.run(
      () => Map<String, dynamic>.from(jsonDecode(utf8.decode(bytes)) as Map),
    );

/// Runs group jobs in the native engine. JSON is decoded away from the UI thread.
class GroupErpEngine {
  GroupErpEngine({this.executable});
  final String? executable;

  /// A second engine, so that reading trials can be stopped without touching other work.
  GroupErpEngine another() => GroupErpEngine(executable: executable);
  Process? _process;
  bool _cancelled = false;

  void cancel() {
    _cancelled = true;
    _process?.kill();
  }

  Future<Map<String, dynamic>> _run(
    Map<String, dynamic> job, {
    void Function(double, String)? progress,
  }) async {
    _cancelled = false;
    final temp = await Directory.systemTemp.createTemp('ccs_erp_group_');
    try {
      final file = File('${temp.path}/job.json');
      await file.writeAsString(jsonEncode(job));
      final p = await Process.start(executable ?? ExtractionService.findEngine(), [file.path]);
      _process = p;
      final out = BytesBuilder(copy: false);
      final reading = p.stdout.forEach(out.add);
      final errors = <String>[];
      final notes = p.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .forEach((line) {
        final m = RegExp(r'^PROGRESS (\d+) (.*)$').firstMatch(line);
        if (m == null) {
          if (line.trim().isNotEmpty) errors.add(line);
        } else {
          progress?.call(int.parse(m[1]!) / 100, m[2]!);
        }
      });
      final code = await p.exitCode;
      await reading;
      await notes;
      _process = null;
      if (_cancelled) throw const GroupErpCancelled();
      if (code != 0) {
        // Rust prints `Error: "message"`.
        final text = errors.join('\n').replaceFirst(RegExp(r'^Error: '), '');
        throw StateError(text.isEmpty ? 'The analysis engine stopped (exit code $code).' : text);
      }
      return await _decodeInWorker(out.takeBytes());
    } finally {
      await temp.delete(recursive: true).catchError((_) => temp);
    }
  }

  Future<Map<String, dynamic>> scan({
    List<String> folders = const [],
    List<StudyRecording> recordings = const [],
    List<String> files = const [],
    void Function(double, String)? progress,
  }) =>
      _run({
        'job_type': 'erp_group_scan',
        'folders': folders,
        'inputs': [
          for (final r in recordings) r.toInput(),
          for (final f in files) {'path': f},
        ],
      }, progress: progress);

  /// Reads the design from E-Prime logs. [logs] empty: the logs beside the recordings.
  Future<Map<String, dynamic>> protocol(
    GroupStudy s, {
    List<String> logs = const [],
    void Function(double, String)? progress,
  }) =>
      _run({
        'job_type': 'erp_group_protocol',
        'inputs': [
          for (final r in s.used)
            if (!r.epoched && !r.averaged) r.toInput()..remove(logs.isEmpty ? '' : 'log_path'),
        ],
        'logs': logs,
      }, progress: progress);

  Future<Map<String, dynamic>> build(
    GroupStudy s, {
    void Function(double, String)? progress,
  }) =>
      _run({
        'job_type': 'erp_group_build',
        'inputs': [for (final r in s.rows) r.toInput()],
        'sessions': s.buildSessions(),
        'cleaning': s.cleaning.toJson(),
        'cache': s.averagesFolder,
      }, progress: progress);

  /// Writes all trials of [r] next to its average and returns that file.
  Future<String> trials(GroupStudy s, StudyRecording r) async {
    final out = await _run({
      'job_type': 'erp_group_trials',
      'input': r.toInput(),
      'session': s.sessions.firstWhere((x) => x.name == r.session).toJson(),
      'cleaning': s.cleaning.toJson(),
      'cache': s.averagesFolder,
    });
    return '${out['file']}';
  }

  /// [output] empty: compute only. [everyone]: ignore exclusions (sensitivity analysis).
  Future<Map<String, dynamic>> compare(
    GroupStudy s, {
    String output = '',
    bool everyone = false,
    bool? corrected,
    int permutations = 2000,
  }) =>
      _run({
        'job_type': 'erp_group_compare',
        'recordings': [
          for (final r in s.rows)
            if (r.ready)
              {
                'file': r.built!['file'],
                'subject': r.subject,
                'group': r.group,
                'session': r.session,
                'include': everyone || !r.excluded,
                'reason': r.reason,
                'flags': r.flags,
              },
        ],
        'sessions': [for (final x in s.activeSessions) x.toJson()],
        'groups': s.groups,
        'cleaning': s.cleaning.toJson(),
        'permutations': permutations,
        'min_trials': s.minTrials,
        'output': output,
        'corrected': corrected ?? s.corrected,
        'title': '${s.groups.join(', ')}: ERP comparison'
            '${corrected ?? s.corrected ? ', overlap-corrected' : ''}'
            '${everyone ? ' (everyone included)' : ''}',
      });
}

/// Groups read from a participant list, matched to the study's participants.
class SheetGroups {
  SheetGroups._(this.groupOf, this.missing, this.unclear, this.byNumber);

  /// Participant name in the study → group.
  final Map<String, String> groupOf;

  /// Participants the sheet does not list, or lists with two different groups.
  final List<String> missing, unclear;

  /// IDs matched on their number alone (13 in the sheet, SAMPLE013 in the file names).
  final bool byNumber;

  /// Case, punctuation, a leading "sub" and leading zeros do not matter.
  static String key(String id) {
    final v = [
      for (final m in RegExp(r'[0-9]+|[^\W\d_]+', unicode: true)
          .allMatches(id.trim().toLowerCase().replaceFirst(RegExp(r'\.0$'), '')))
        m[0]!.replaceFirst(RegExp(r'^0+(?=\d)'), ''),
    ];
    if (v.length > 1 && v.first == 'sub') v.removeAt(0);
    return v.join('-');
  }

  static String? _number(String id) {
    final m = RegExp(r'\d+').allMatches(id.trim().replaceFirst(RegExp(r'\.0$'), '')).toList();
    return m.length == 1 ? m.first[0]!.replaceFirst(RegExp(r'^0+(?=\d)'), '') : null;
  }

  static SheetGroups match(Iterable<String> people, List<List<String>> rows, int id, int group) {
    String cell(List<String> r, int c) => c < r.length ? r[c].trim() : '';
    SheetGroups by(String? Function(String) k, bool number) {
      final found = <String, Set<String>>{};
      for (final r in rows) {
        final i = k(cell(r, id)), g = cell(r, group);
        if (i != null && i.isNotEmpty && g.isNotEmpty) found.putIfAbsent(i, () => {}).add(g);
      }
      final out = <String, String>{}, missing = <String>[], unclear = <String>[];
      final names = people.toSet().toList()..sort();
      final count = <String?, int>{};
      for (final p in names) {
        count[k(p)] = (count[k(p)] ?? 0) + 1;
      }
      for (final p in names) {
        final g = found[k(p)];
        if (g == null) {
          missing.add(p);
        } else if (g.length > 1 || number && count[k(p)]! > 1) {
          unclear.add(p);
        } else {
          out[p] = g.first;
        }
      }
      return SheetGroups._(out, missing, unclear, number);
    }

    final exact = by(key, false);
    if (exact.groupOf.isNotEmpty || exact.unclear.isNotEmpty) return exact;
    final number = by(_number, true);
    return number.groupOf.isEmpty ? exact : number;
  }

  /// The columns most likely to hold the participant and the group.
  static (int, int) columns(Iterable<String> people, List<String> headers, List<List<String>> rows) {
    final keys = people.map(key).toSet();
    Set<String> values(int c) => {
          for (final r in rows)
            if (c < r.length && r[c].trim().isNotEmpty) r[c].trim(),
        };
    var id = 0, most = -1;
    for (var c = 0; c < headers.length; c++) {
      var n = values(c).where((v) => keys.contains(key(v))).length * 2;
      if (RegExp(r'subj|part|^id$|_id$|code', caseSensitive: false).hasMatch(headers[c].trim())) n++;
      if (n > most) (id, most) = (c, n);
    }
    (int, int)? best;
    for (var c = 0; c < headers.length; c++) {
      if (c == id) continue;
      final n = values(c).length;
      var score = n >= 2 && n <= 6 ? 10 - n : 0;
      if (RegExp('group|arm|cohort|diagnos|status', caseSensitive: false).hasMatch(headers[c])) score += 20;
      if (best == null || score > best.$2) best = (c, score);
    }
    return (id, best?.$1 ?? id);
  }

  static Future<({List<String> headers, List<List<String>> rows})> read(String path) async {
    final t = await TabularSheetReader.read(path);
    if (t.headers.length < 2 || t.rows.isEmpty) {
      throw const FormatException('The sheet needs a heading row, a participant column and a group column.');
    }
    return t;
  }
}

/// Study designs kept for reuse: built in, and saved by the user.
class StudyTemplates {
  StudyTemplates({String? folder})
      : folder = folder ??
            '${Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? Directory.systemTemp.path}'
                '/.config/ccs-eeg-studio/erp_group_templates';
  final String folder;

  static const builtIn = {
    'EMOANGEL v2, E-Prime CCS_EEG_EMOANGELv2 Level 1 to 3': 'assets/erp_group_protocols/emoangel.json',
    'ERP CORE (seven tasks)': 'assets/erp_group_protocols/erp_core.json',
  };

  Map<String, File> saved() {
    final dir = Directory(folder);
    if (!dir.existsSync()) return {};
    final out = <String, File>{};
    for (final f in dir.listSync().whereType<File>().where((f) => f.path.endsWith('.ccsprotocol'))) {
      try {
        out['${(jsonDecode(f.readAsStringSync()) as Map)['name']}'] = f;
      } catch (_) {
        // A damaged file must not hide the others.
      }
    }
    return Map.fromEntries(out.entries.toList()..sort((a, b) => a.key.compareTo(b.key)));
  }

  /// Saving under an existing name replaces that template.
  Future<void> save(String name, GroupStudy study) async {
    await Directory(folder).create(recursive: true);
    final stem = name.replaceAll(RegExp(r'[^A-Za-z0-9._ -]+'), '_').trim();
    final file = saved()[name] ?? File('$folder/${stem.isEmpty ? 'template' : stem}.ccsprotocol');
    await file.writeAsString(
      const JsonEncoder.withIndent(' ').convert({...study.protocolJson(), 'name': name}),
    );
  }
}

class GroupErpCancelled implements Exception {
  const GroupErpCancelled();
}

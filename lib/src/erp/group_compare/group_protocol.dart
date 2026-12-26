import 'group_study.dart';

/// What a marker stands for; decides which measurements are suggested.
enum StimulusKind { picture, sound, other }

/// One way in which the codes of a marker fall into conditions.
class DraftFactor {
  DraftFactor(this.name, this.column, this.levels);
  final String name;
  final String? column;
  final List<({String name, List<String> codes, double count})> levels;
  bool use = false;

  String get title => column == null || column == name ? name : '$name ($column)';
}

/// A marker column of the E-Prime log that reaches the EEG.
class DraftMarker {
  DraftMarker(this.name, this.labels, this.counts, this.times, this.factors, this.mixed, this.tells);
  final String name;
  final Map<String, String> labels;

  /// Code → events per recording in the EEG.
  final Map<String, double> counts;

  /// Display → lag behind it, with the scatter within a recording, in ms.
  final Map<String, ({double lag, double scatter})> times;
  final List<DraftFactor> factors;

  /// Codes that the experiment used for two things.
  final Map<String, List<String>> mixed;
  final double tells;
  StimulusKind kind = StimulusKind.other;

  /// Display whose start is time zero.
  String object = '';

  /// Extra delay per code, for sounds that start later in their file.
  final Map<String, double> late = {};

  bool get used => factors.any((f) => f.use);
  double get steadiest => times.values.fold(double.infinity, (m, t) => t.scatter < m ? t.scatter : m);

  /// The marker keeps a constant distance to the start of [o].
  bool steady(String o) => times.containsKey(o) && times[o]!.scatter <= 15 && times[o]!.scatter <= steadiest + 5;
}

/// Study settings for one session, proposed from E-Prime logs and corrected by the user.
class SessionDraft {
  SessionDraft(this.session, this.recordings, this.experiment, this.markers, this.clocks, this.sure, this.answered,
      this.keys, this.correct, this.wrong, this.practice, this.otherExperiments, this.keyLag);

  final String session, experiment;
  final int recordings;
  final List<DraftMarker> markers;

  /// Possible positions of the log's clock on the common scale, best first.
  final List<({double at, String why})> clocks;
  final bool sure;
  final List<String> answered;
  final Map<String, double> keys;
  final double correct, wrong;

  /// The log names practice trials, and they are in the EEG.
  final bool practice;

  /// Other E-Prime programs found among this session's recordings.
  final List<String> otherExperiments;

  /// Where key presses that are in the EEG and in the log put the clock; null when they are not in both.
  final double? keyLag;

  int clock = 0;
  bool responses = false;
  String? leftKey, rightKey;

  bool get empty => markers.isEmpty;

  static SessionDraft fromJson(Map j) {
    double n(dynamic v) => (v as num? ?? 0).toDouble();
    final markers = <DraftMarker>[
      for (final c in (j['columns'] as List? ?? const []).cast<Map>())
        DraftMarker(
          '${c['name']}',
          {for (final x in (c['codes'] as List).cast<Map>()) '${x['code']}': '${x['label'] ?? ''}'},
          {for (final x in (c['codes'] as List).cast<Map>()) '${x['code']}': n(x['eeg'])},
          {
            for (final e in (c['times'] as Map).entries)
              '${e.key}': (lag: n((e.value as Map)['lag']), scatter: n((e.value as Map)['scatter'])),
          },
          [
            for (final f in (c['factors'] as List).cast<Map>())
              DraftFactor('${f['name']}', f['column'] as String?, [
                for (final l in (f['levels'] as List).cast<Map>())
                  (name: '${l['name']}', codes: [for (final k in l['codes'] as List) '$k'], count: n(l['count'])),
              ]),
          ],
          {
            for (final m in (c['mixed'] as List? ?? const []).cast<Map>())
              '${m['code']}': [for (final x in m['names'] as List) '$x'],
          },
          n(c['tells_answer']),
        ),
    ];
    final kinds = [for (final k in (j['experiments'] as Map? ?? const {}).keys) '$k']..remove('${j['experiment']}');
    final d = SessionDraft(
      '${j['name']}',
      (j['recordings'] as num? ?? 0).toInt(),
      '${j['experiment'] ?? ''}',
      markers,
      [for (final c in (j['clocks'] as List? ?? const []).cast<Map>()) (at: n(c['at']), why: '${c['why']}')],
      j['sure'] == true,
      [for (final a in j['answered'] as List? ?? const []) '$a'],
      {for (final k in (j['keys'] as List? ?? const []).cast<Map>()) '${k['key']}': n(k['count'])},
      n(j['correct']),
      n(j['wrong']),
      j['practice'] == true,
      kinds,
      ((j['key_lag'] as List?)?.first as num?)?.toDouble(),
    );
    d._suggest();
    return d;
  }

  static final _sound = RegExp('sound|snd|tone|aud|beep|click|noise|wav', caseSensitive: false);
  static final _picture = RegExp('pic|image|img|stim|vis|face|word|photo|active|target|probe', caseSensitive: false);

  void _suggest() {
    for (final m in markers) {
      final text = '${m.name} ${m.labels.values.take(4).join(' ')}';
      m.kind = _sound.hasMatch(m.name)
          ? StimulusKind.sound
          : _picture.hasMatch(m.name)
              ? StimulusKind.picture
              : _sound.hasMatch(text)
                  ? StimulusKind.sound
                  : StimulusKind.other;
    }
    placeObjects();
    // The marker that says most about the task: its conditions are proposed.
    final by = [...markers]..sort((a, b) {
        final t = b.tells.compareTo(a.tells);
        return t != 0 ? t : b.factors.length.compareTo(a.factors.length);
      });
    if (by.isNotEmpty) {
      // Two-way splits taken from the names; whole-name lists stay an offer.
      for (final f in by.first.factors) {
        f.use = f.levels.length == 2;
      }
      // They may leave out many trials, such as the standards of an oddball: then a split into
      // more conditions is proposed as well.
      double covers(DraftFactor f) => f.levels.fold(0.0, (s, l) => s + l.count);
      final most = by.first.factors.fold(0.0, (m, f) => covers(f) > m ? covers(f) : m);
      if (!by.first.factors.any((f) => f.use && covers(f) > most * .7)) {
        by.first.factors.where((f) => covers(f) > most * .9).firstOrNull?.use = true;
      }
    }
    for (final m in markers.where((m) => m.kind == StimulusKind.sound)) {
      for (final f in m.factors.where(_oddball)) {
        f.use = true;
      }
    }
    responses = correct + wrong >= 10;
  }

  static final _rare = RegExp('rare|dev|odd|target|infreq', caseSensitive: false);
  static bool _oddball(DraftFactor f) => f.levels.length == 2 && f.levels.any((l) => _rare.hasMatch(l.name));

  /// Suggests for every marker the display that starts nearest to it at the chosen clock.
  void placeObjects() {
    if (clocks.isEmpty) return;
    final at = clocks[clock].at;
    for (final m in markers) {
      final near = m.times.keys.where(m.steady).toList()
        ..sort((a, b) => (m.times[a]!.lag - at).abs().compareTo((m.times[b]!.lag - at).abs()));
      if (near.isNotEmpty) m.object = near.first;
    }
  }

  /// Time from the marker to the start of [o]; null when it varies from trial to trial.
  double? delay(DraftMarker m, String o) =>
      clocks.isEmpty || !m.steady(o) ? null : (clocks[clock].at - m.times[o]!.lag).roundToDouble();

  /// Shift of times read from the log. The engine puts them on the clock of the marker that tells
  /// the correct answer, so what separates that marker from its display has to be added.
  double get logDelay {
    if (clocks.isEmpty || answered.isEmpty) return 0;
    final o = answered.first;
    final own = markers.where((m) => m.times.containsKey(o)).toList();
    if (own.isEmpty) return 0;
    final most = own.map((m) => m.tells).reduce((a, b) => a > b ? a : b);
    final tell = own.where((m) => m.tells >= most - .05).toList();
    final finest = tell.map((m) => m.times[o]!.scatter).reduce((a, b) => a < b ? a : b);
    final last = tell
        .where((m) => m.times[o]!.scatter <= finest + 2)
        .map((m) => m.times[o]!.lag)
        .reduce((a, b) => a > b ? a : b);
    return (clocks[clock].at - last).roundToDouble();
  }

  static final _first = RegExp(
      '^(absent|off|neutral|neu|standard|std|freq|frequent|cong|congruent|passive|shape|control|baseline|no|correct)|off\$',
      caseSensitive: false);

  /// The later condition is the one of interest: rare, present, emotional.
  static List<({String name, List<String> codes, double count})> ordered(DraftFactor f) {
    int rank(({String name, List<String> codes, double count}) l) =>
        _rare.hasMatch(l.name) ? 2 : _first.hasMatch(l.name) ? 0 : 1;
    return [...f.levels]..sort((a, b) {
        final r = rank(a).compareTo(rank(b));
        // Clearly more frequent first; otherwise as the names come.
        return r != 0 || a.count < b.count * 1.3 && b.count < a.count * 1.3 ? r : b.count.compareTo(a.count);
      });
  }

  static List<StudyComponent> components(DraftFactor f, StimulusKind kind) {
    final all = f.levels.map((l) => l.name.toLowerCase()).join(' ');
    bool has(String p) => RegExp(p).hasMatch(all);
    StudyComponent p(String n) => StudyComponent.presets.firstWhere((c) => c.name == n);
    if (kind == StimulusKind.sound) {
      return [
        if (_oddball(f)) p('MMN') else StudyComponent('N1', 80, 130, -1, ['FCz', 'Cz', 'FC1', 'FC2']),
        if (_oddball(f)) p('P3a') else StudyComponent('P2', 150, 250, 1, ['FCz', 'Cz', 'FC1', 'FC2']),
      ];
    }
    return [
      if (has('face')) p('N170'),
      if (has('neg|pos|neu|emo|fear|happy|angry')) ...[p('EPN'), p('LPP')],
      if (has('congr')) p('N400'),
      if (!has('face|congr|neg|pos|neu|emo|fear|happy|angry')) p('P3b'),
    ];
  }

  /// First thing the user still has to settle.
  String? get problem {
    if (empty) return '$session: no marker of the logs was found in the recordings.';
    if (!markers.any((m) => m.used)) return '$session: tick at least one way to split the trials.';
    for (final m in markers.where((m) => m.used)) {
      if (m.object.isEmpty) return '$session: choose what starts at time zero for ${m.name}.';
    }
    return null;
  }

  /// The study sessions this draft describes: stimuli, and key presses if wanted.
  List<StudySession> build() {
    final s = StudySession(session, practiceFromLog: practice, eprime: experiment);
    for (final m in markers.where((m) => m.used)) {
      final d = delay(m, m.object);
      for (final f in m.factors.where((f) => f.use)) {
        final names = <String, String>{};
        for (final l in f.levels) {
          var name = l.name;
          if (s.conditions.any((c) => c.name == name)) name = '${f.column ?? m.name} ${l.name}';
          for (var i = 2; s.conditions.any((c) => c.name == name); i++) {
            name = '${f.column ?? m.name} ${l.name} $i';
          }
          names[l.name] = name;
          s.conditions.add(StudyCondition(name, [...l.codes],
              delayMs: d ?? logDelay,
              logOnset: d == null ? m.object : '',
              codeDelays: {for (final c in l.codes) if ((m.late[c] ?? 0) != 0) c: m.late[c]!}));
        }
        final order = ordered(f);
        for (final l in order.skip(1)) {
          s.comparisons.add(StudyComparison(
              order.length == 2 ? f.title : '${l.name} against ${order.first.name}',
              names[order.first.name]!,
              names[l.name]!,
              components(f, m.kind)));
        }
      }
    }
    if (!responses) return [s];
    final r = StudySession('$session responses',
        from: session, epochStart: -800, epochEnd: 400, baseStart: -800, baseEnd: -600, practiceFromLog: practice, eprime: experiment);
    if (leftKey != null && rightKey != null && leftKey != rightKey) {
      r.conditions.addAll([
        StudyCondition('Ipsilateral to hand', ['PRESS $rightKey'], delayMs: logDelay, mirrorCodes: ['PRESS $leftKey']),
        StudyCondition('Contralateral to hand', ['PRESS $leftKey'], delayMs: logDelay, mirrorCodes: ['PRESS $rightKey']),
      ]);
      r.comparisons.add(StudyComparison('Readiness (LRP)', 'Ipsilateral to hand', 'Contralateral to hand',
          [StudyComponent('LRP', -100, 0, -1, ['C4'])]));
    }
    r.conditions.addAll([
      StudyCondition('Correct response', ['CORRECT'], delayMs: logDelay),
      StudyCondition('Wrong response', ['WRONG'], delayMs: logDelay),
    ]);
    r.comparisons.add(StudyComparison('Response accuracy', 'Correct response', 'Wrong response', [
      StudyComponent('ERN', 0, 100, -1, ['FCz', 'Cz', 'FC1', 'FC2']),
      StudyComponent('Pe', 200, 400, 1, ['CPz', 'Pz', 'Cz']),
    ]));
    return [s, r];
  }
}

/// Everything the engine found out about the logs.
class ProtocolDraft {
  ProtocolDraft(this.sessions, this.matches, this.logs);
  final List<SessionDraft> sessions;

  /// Recording path → log and what the match was based on.
  final Map<String, ({String log, String experiment, int matched, int trials, String? note, Map<String, int> responses})> matches;
  final int logs;
  final List<({String path, String note})> unmatched = [];

  static ProtocolDraft fromJson(Map<String, dynamic> j) {
    final d = ProtocolDraft(
      [for (final s in (j['sessions'] as List).cast<Map>()) SessionDraft.fromJson(s)],
      {},
      (j['logs'] as num? ?? 0).toInt(),
    );
    for (final r in (j['recordings'] as List).cast<Map>()) {
      if (r['log'] == null) {
        d.unmatched.add((path: '${r['path']}', note: '${r['note']}'));
      } else {
        d.matches['${r['path']}'] = (
          log: '${r['log']}',
          experiment: '${r['experiment'] ?? ''}',
          matched: (r['matched'] as num).toInt(),
          trials: (r['trials'] as num).toInt(),
          note: r['note'] as String?,
          responses: {for (final e in (r['responses'] as Map).entries) '${e.key}': (e.value as num).toInt()},
        );
      }
    }
    return d;
  }

  List<SessionDraft> get usable => [for (final s in sessions) if (!s.empty) s];
  String? get problem => usable.isEmpty
      ? 'None of the recordings matches a log.'
      : usable.where((s) => s.markers.any((m) => m.used)).isEmpty
          ? 'Tick at least one way to split the trials.'
          : usable.where((s) => s.markers.any((m) => m.used)).map((s) => s.problem).whereType<String>().firstOrNull;

  /// Replaces the settings of the sessions described here and links each recording to its log.
  void apply(GroupStudy study) {
    for (final r in study.recordings) {
      final m = matches[r.path];
      if (m == null) continue;
      r
        ..logPath = m.log
        ..experiment = m.experiment
        ..markers.addAll(m.responses);
    }
    var press = false;
    for (final d in usable.where((s) => s.markers.any((m) => m.used))) {
      study.sessions.removeWhere((x) => x.name == d.session || x.from == d.session);
      study.sessions.addAll(d.build());
      press |= d.responses;
    }
    if (press) study.overlap = true;
    study.syncSessions();
  }
}

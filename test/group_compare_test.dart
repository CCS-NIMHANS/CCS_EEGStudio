import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ccs_eeg_app/src/erp/group_compare/erp_batch_home.dart';
import 'package:ccs_eeg_app/src/erp/group_compare/group_compare_view.dart';
import 'package:ccs_eeg_app/src/erp/group_compare/group_maps.dart';
import 'package:ccs_eeg_app/src/erp/group_compare/group_plots.dart';
import 'package:ccs_eeg_app/src/erp/group_compare/group_protocol.dart';
import 'package:ccs_eeg_app/src/erp/group_compare/group_study.dart';
import 'package:file_picker/file_picker.dart';
// ignore: implementation_imports
import 'package:file_picker/src/platform/file_picker_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Writes a small BrainVision study: Pz responds to code 2 more strongly in NC than in CP.
void writeStudy(Directory root) {
  const labels = ['Fp1', 'Fp2', 'Fz', 'Cz', 'Pz', 'P3', 'P4', 'O1', 'O2', 'C3', 'C4', 'F3'];
  final random = math.Random(4);
  for (final (group, gain) in [('NC', 6.0), ('CP', 2.0)]) {
    final dir = Directory('${root.path}/${group}_TaskL1')..createSync(recursive: true);
    for (var s = 0; s < 4; s++) {
      const n = 24000, rate = 500;
      final data = Float32List(n * labels.length);
      // Volume conduction: neighbouring electrodes share background activity.
      var shared = 0.0;
      for (var i = 0; i < data.length; i++) {
        if (i % labels.length == 0) shared = shared * .97 + (random.nextDouble() - .5) * 3;
        data[i] = shared + (random.nextDouble() - .5) * 4;
      }
      final marks = StringBuffer('Mk1=New Segment,,1,1,0\n');
      for (var k = 0; k < 40; k++) {
        final at = 1000 + k * 560, target = k.isOdd;
        marks.writeln('Mk${k + 2}=Stimulus,S  ${target ? 2 : 1},${at + 1},1,0');
        for (var t = 0; t < 100; t++) {
          final w = math.pow(math.sin(math.pi * t / 100), 2) * (2 + (target ? gain : 0));
          for (final c in [4, 5, 6]) {
            data[(at + 150 + t) * labels.length + c] += w;
          }
        }
      }
      final stem = '${group}person$s';
      File('${dir.path}/$stem.eeg').writeAsBytesSync(data.buffer.asUint8List());
      File('${dir.path}/$stem.vmrk').writeAsStringSync('$marks');
      File('${dir.path}/$stem.vhdr').writeAsStringSync(
        '[Common Infos]\nDataFile=$stem.eeg\nMarkerFile=$stem.vmrk\nDataOrientation=MULTIPLEXED\n'
        'NumberOfChannels=${labels.length}\nSamplingInterval=${1000000 ~/ rate}\n'
        '[Binary Infos]\nBinaryFormat=IEEE_FLOAT_32\n[Channel Infos]\n'
        '${[for (var i = 0; i < labels.length; i++) 'Ch${i + 1}=${labels[i]},,1,µV'].join('\n')}\n',
      );
    }
  }
}

const protocol = {
  'schema': 'ccs-erp-group-protocol-v1',
  'sessions': [
    {
      'name': 'L1',
      'epoch': [-.2, .8],
      'baseline': [-.2, 0.0],
      'conditions': [
        {'name': 'Standard', 'codes': ['1']},
        {'name': 'Target', 'codes': ['2']},
      ],
      'comparisons': [
        {
          'name': 'Oddball',
          'a': 'Standard',
          'b': 'Target',
          'components': [
            {'name': 'P3b', 'window': [.3, .5], 'polarity': 1, 'roi': ['Pz', 'P3', 'P4']},
          ],
        },
      ],
    },
  ],
  'cleaning': {'raw_input': true, 'reference': 'none'},
};

String? findEngine() {
  final f = File('bridge/target/release/ccs-eeg-engine${Platform.isWindows ? '.exe' : ''}');
  return f.existsSync() ? f.absolute.path : null;
}

/// Answers every "choose a file" with one path.
class _Pick extends FilePickerPlatform {
  _Pick(this.path);
  final String path;
  @override
  Future<String?> getDirectoryPath({
    String? dialogTitle,
    bool lockParentWindow = false,
    String? initialDirectory,
    bool cancelUploadOnWindowBlur = true,
  }) async =>
      path;
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
    bool cancelUploadOnWindowBlur = true,
  }) async =>
      FilePickerResult([PlatformFile(name: path.split('/').last, path: path, size: 1)]);
}

void main() {
  test('larger voltages are drawn higher on the screen', () {
    final p = ErpWavePainter(const [0, 1], const [], null, (-5, 5), false);
    const box = Rect.fromLTWH(0, 0, 100, 100);
    expect(p.yOf(4, box), lessThan(p.yOf(-4, box)));
    expect(p.yOf(0, box), 50);
  });

  test('bundled EMOANGEL protocol is complete and survives a round trip', () {
    final j = jsonDecode(File('assets/erp_group_protocols/emoangel.json').readAsStringSync()) as Map<String, dynamic>;
    final s = GroupStudy()..applyProtocol(j);
    expect([for (final x in s.sessions) x.name],
        ['L1', 'L1 responses', 'L2', 'L2 responses', 'L3', 'L3 responses']);
    Set<String> parts(String l) => {
          for (final x in s.sessions.where((x) => x.name.startsWith(l)))
            for (final c in x.comparisons) ...c.components.map((k) => k.name),
        };
    // Every component of the original MATLAB analysis.
    expect(parts('L1'), containsAll(['C1', 'P3b', 'N2pc', 'N170', 'P50', 'MMN', 'N1', 'P2', 'LRP', 'ERN']));
    expect(parts('L2'), containsAll(['LPP', 'P3b', 'P50', 'MMN', 'LRP', 'ERN']));
    expect(parts('L3'), containsAll(['LPP', 'N400', 'P50', 'MMN', 'LRP', 'ERN']));
    for (final x in s.sessions) {
      expect(x.problem, isNull);
    }
    expect(s.sessions[2].conditions.firstWhere((c) => c.name == 'Negative picture').delayMs, 164);
    expect(s.sessions[0].practiceGap, 10);
    // The template says which E-Prime program it was made for.
    expect(s.sessions.map((x) => x.eprime).toSet(), hasLength(3));
    expect(s.sessions[1].eprime, '1_CCS_EEG_EMOANGELv2_Level1');
    expect(s.overlap, isTrue);
    final l3 = s.sessions.firstWhere((x) => x.name == 'L3').conditions;
    expect(l3.firstWhere((c) => c.name == 'Congruent').delayMs, 528);
    expect(l3.firstWhere((c) => c.name == 'Deviant tone').logOnset, 'CheeseVariableTwo');
    final again = GroupStudy()..applyProtocol(jsonDecode(jsonEncode(s.protocolJson())) as Map<String, dynamic>);
    expect(jsonEncode(again.protocolJson()), jsonEncode(s.protocolJson()));
  });

  test('a session explains what is missing in plain words', () {
    final s = StudySession('L1');
    expect(s.problem, contains('at least two conditions'));
    s.conditions.addAll([StudyCondition('A', ['1']), StudyCondition('B', [])]);
    expect(s.problem, contains('event codes for B'));
    s.conditions[1].codes.add('2');
    expect(s.problem, contains('add a comparison'));
    s.comparisons.add(StudyComparison('x', 'A', 'B', [StudyComponent('Late', 700, 900, 1, ['Pz'])]));
    expect(s.problem, contains('inside the epoch'));
    s.epochEnd = 1000;
    expect(s.problem, isNull);
  });

  test('controls come first, so estimates read patients minus controls', () {
    final s = GroupStudy()
      ..recordings.addAll([
        StudyRecording(path: '/a', subject: 'a', group: 'CP'),
        StudyRecording(path: '/b', subject: 'b', group: 'NC'),
      ])
      ..syncSessions();
    expect(s.groups, ['NC', 'CP']);
  });

  test('average and standard error are across participants', () {
    final m = meanAndSem([[1, 2], [3, 2], [5, 2]])!;
    expect(m.mean, [3, 2]);
    expect(m.sem[0], closeTo(2 / math.sqrt(3), 1e-12));
    expect(m.sem[1], 0);
  });

  testWidgets('batch ERP opens on the guided flow and keeps the workbench', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1300, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: ErpBatchHome(workbench: Text('WORKBENCH')))));
    expect(find.text('1. Recordings'), findsOneWidget);
    expect(find.text('WORKBENCH'), findsNothing);
    expect(find.text('Add recordings first.'), findsOneWidget);
    await tester.tap(find.text('Older workbench'));
    await tester.pump();
    expect(find.text('WORKBENCH'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  Map<String, dynamic> template(String f) =>
      jsonDecode(File('assets/erp_group_protocols/$f.json').readAsStringSync()) as Map<String, dynamic>;

  test('templates find their sessions by event codes, whatever the sessions are called', () {
    GroupStudy study(Map<String, List<String>> codes) => GroupStudy()
      ..recordings.addAll([
        for (final e in codes.entries)
          StudyRecording(path: '/${e.key}', subject: 'a', group: 'g', session: e.key, markers: {for (final c in e.value) c: 20}),
      ])
      ..syncSessions();
    final s = study({
      'Visit A': ['80', '70', '180'],
      'Visit B': ['11', '12', '22', '13', '201', '202'],
      'Rest': ['1000'],
    });
    expect(s.matchTemplate(template('erp_core')), {'Rest': null, 'Visit A': 'MMN', 'Visit B': 'P3'});
    s.applyTemplate(template('erp_core'), {'Visit A': 'MMN', 'Visit B': 'P3', 'Rest': null});
    expect(s.sessions.firstWhere((x) => x.name == 'Visit A').problem, isNull);
    expect(s.sessions.firstWhere((x) => x.name == 'Visit B').conditions.first.ruleText, contains('201 and not 202'));
    expect(study({'Hard': ['20', '30', '120', '130', '140', '220', '230', '240', '8', '9']}).matchTemplate(template('emoangel')),
        {'Hard': 'L2'});
  });

  test('ERP CORE template is complete and keeps rules and mirroring', () {
    final s = GroupStudy()..applyProtocol(template('erp_core'));
    expect(s.sessions.length, 7);
    for (final x in s.sessions) {
      expect(x.problem, isNull);
    }
    final again = GroupStudy()..applyProtocol(jsonDecode(jsonEncode(s.protocolJson())) as Map<String, dynamic>);
    final n2pc = again.sessions.firstWhere((x) => x.name == 'N2pc').conditions.first;
    expect(n2pc.mirrorCodes, isNotEmpty);
    expect(n2pc.rule!['next'], ['201']);
  });

  test('saved templates are listed, replaced by name, and hold no participants', () async {
    final dir = Directory.systemTemp.createTempSync('templates');
    addTearDown(() => dir.deleteSync(recursive: true));
    final t = StudyTemplates(folder: '${dir.path}/t');
    expect(t.saved(), isEmpty);
    final s = GroupStudy()
      ..applyProtocol(template('emoangel'))
      ..recordings.add(StudyRecording(path: '/x/Secret.edf', subject: 'Secret', group: 'g', session: 'L1'));
    await t.save('My task: v1', s);
    await t.save('My task: v1', s);
    expect(t.saved().keys, ['My task: v1']);
    expect(t.saved().values.single.readAsStringSync(), isNot(contains('Secret')));
  });

  final engine = findEngine();
  testWidgets('guided study: scan, average, exclude, compare, save, reopen', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1500, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final root = Directory.systemTemp.createTempSync('group-study');
    addTearDown(() => root.deleteSync(recursive: true));
    writeStudy(root);
    final e = GroupErpEngine(executable: engine);
    final study = GroupStudy();
    await tester.runAsync(() async => study.addScan(await e.scan(folders: [root.path])));
    study
      ..folder = '${root.path}/study'
      ..applyProtocol(jsonDecode(jsonEncode(protocol)) as Map<String, dynamic>);
    expect(study.recordings.length, 8);
    expect(study.groups, ['NC', 'CP']);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ErpGroupCompareView(engine: e, study: study))));

    Future<void> settle(Finder until) async {
      for (var i = 0; i < 200 && until.evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(until, findsWidgets, reason: [for (final t in tester.widgetList<Text>(find.byType(Text))) t.data, for (final t in tester.widgetList<SelectableText>(find.byType(SelectableText))) t.data].join(' / '));
    }

    await tester.tap(find.byKey(const ValueKey('group-next')));
    await settle(find.text('Comparisons'));
    await tester.tap(find.byKey(const ValueKey('group-next')));
    await settle(find.text('Average of 8 included participants'));

    // Blinded: no names, no groups anywhere on the review screen.
    expect(find.textContaining('person'), findsNothing);
    expect(find.textContaining('(NC)'), findsNothing);
    expect(find.textContaining('Participant '), findsWidgets);

    // Mouse, then keyboard; both change the average at once and reach the study file.
    final victim = study.recordings.firstWhere((r) => r.subject.startsWith('CPperson0'));
    // The last full-size plot on this page is the live average.
    List<double> live() => tester.widgetList<ErpWavePlot>(find.byType(ErpWavePlot)).lastWhere((p) => !p.compact).traces.last.values;
    final before = [...live()];
    await tester.tap(find.byKey(ValueKey('group-include-${victim.path}')));
    await tester.pump();
    expect(find.text('Average of 7 included participants'), findsOneWidget);
    final after = live();
    var moved = 0.0;
    for (var i = 0; i < before.length; i++) {
      moved = math.max(moved, (after[i] - before[i]).abs());
    }
    expect(moved, greaterThan(.1));
    // The size of the change is written out, because it can be too small to see.
    final said = tester.widget<Text>(find.byKey(const ValueKey('group-live-change'))).data!;
    expect(said, startsWith('Leaving out 1 changed this average by up to'));

    // Single trials behind the flags, for the selected recording.
    await settle(find.byType(ErpTrialImage));
    expect(find.textContaining('One line per trial'), findsOneWidget);
    expect(find.textContaining('Standard: no trial rejected.'), findsOneWidget);
    expect(find.text('Odd and even kept trials, all conditions. They should agree.'), findsOneWidget);
    expect(victim.excluded, isTrue);
    expect(victim.reason, isNotEmpty);
    await tester.tap(find.byKey(ValueKey('group-thumb-${victim.path}')));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.pump();
    expect(victim.excluded, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
    await tester.pump();
    expect(victim.excluded, isTrue);
    await tester.tap(find.byKey(const ValueKey('group-blind')));
    await tester.pump();
    expect(find.textContaining('(NC)'), findsWidgets);

    await tester.tap(find.byKey(const ValueKey('group-next')));
    await settle(find.byKey(const ValueKey('group-window-plot')));
    // Everyone pooled: no group and no name, although names were shown in the review.
    expect(find.textContaining('NC'), findsNothing);
    expect(find.textContaining('CPperson'), findsNothing);
    final part = study.sessions.single.comparisons.single.components.single;
    expect((part.startMs, part.endMs), (300, 500));
    final plot = tester.getRect(find.byKey(const ValueKey('group-window-plot')));
    double x(double ms) => plot.left + 38 + (ms + 200) / 1000 * (plot.width - 46);
    Future<void> drag(double from, double to) async {
      final g = await tester.startGesture(Offset(x(from), plot.center.dy), kind: PointerDeviceKind.mouse);
      for (var i = 1; i <= 10; i++) {
        await g.moveTo(Offset(x(from + (to - from) * i / 10), plot.center.dy));
      }
      await g.up();
      await tester.pump();
    }

    await drag(500, 600); // right edge
    expect(part.startMs, 300);
    expect(part.endMs, closeTo(600, 12));
    await drag(450, 400); // the whole window
    expect(part.startMs, closeTo(250, 12));
    expect(part.endMs, closeTo(550, 12));
    await drag(-100, 100); // a new one
    expect(part.startMs, closeTo(-100, 12));
    expect(part.endMs, closeTo(100, 12));
    await tester.ensureVisible(find.byKey(const ValueKey('strip-300')));
    await tester.tap(find.byKey(const ValueKey('strip-300')));
    await tester.pump();
    expect((part.startMs, part.endMs), (300, 350));
    part.endMs = 500;
    await tester.ensureVisible(find.byKey(const ValueKey('electrode-P4')));
    await tester.tap(find.byKey(const ValueKey('electrode-P4')));
    await tester.pump();
    expect(part.channels, ['Pz', 'P3']);
    await tester.tap(find.byKey(const ValueKey('electrode-P4')));
    await tester.pump();
    expect(part.channels, ['Pz', 'P3', 'P4']);
    final map = tester.widget<ScalpMap>(find.byKey(const ValueKey('group-window-difference')));
    expect(map.significant![map.labels.indexOf('Pz')], isTrue);
    expect(map.significant![map.labels.indexOf('Fp1')], isFalse);

    await tester.tap(find.byKey(const ValueKey('group-next')));
    await settle(find.text('Mean amplitude in the window'));
    expect(find.text('NC (n = 4)'), findsWidgets);
    expect(find.text('CP (n = 3)'), findsWidgets);
    expect(tester.widgetList<ScalpMap>(find.byType(ScalpMap)).map((m) => m.title), ['NC', 'CP', 'CP minus NC']);

    await tester.tap(find.byKey(const ValueKey('group-save-results')));
    await settle(find.textContaining('Saved in'));
    for (final f in ['Report.html', 'Statistics.csv', 'Measurements.csv', 'Participants.csv', 'Group waveforms.csv']) {
      expect(File('${study.resultsFolder}/$f').existsSync(), isTrue, reason: f);
    }
    // Exclusions always come with the analysis that ignores them.
    expect(File('${study.resultsFolderOf(false, everyone: true)}/Report.html').existsSync(), isTrue);
    final again = (await tester.runAsync(() => GroupStudy.open('${study.folder}/${GroupStudy.fileName}')))!;
    expect(again.recordings.where((r) => r.excluded).single.subject, victim.subject);
    expect(again.sessions.single.problem, isNull);
    expect(tester.takeException(), isNull);
  }, skip: engine == null);

  // The first click used to fail on a stored value of the wrong type and showed nothing.
  testWidgets('a collapsed folder opens when clicked', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final s = GroupStudy()
      ..folder = '/tmp/x'
      ..recordings.addAll([
        for (var i = 0; i < 5; i++)
          StudyRecording(path: '/d/CP_L3/p$i.vhdr', subject: 'p$i', group: 'CP', session: 'L3', markers: {'1': 3}),
      ])
      ..syncSessions();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ErpGroupCompareView(study: s))));
    expect(find.text('p0.vhdr'), findsNothing);
    await tester.tap(find.text('Show all 5 recordings'));
    await tester.pump();
    expect(find.text('p0.vhdr'), findsOneWidget);
    await tester.tap(find.text('Set group per recording'));
    await tester.pump();
    expect(find.text('Session'), findsNWidgets(5));
    expect(tester.takeException(), isNull);
  });

  test('one card per group folder, not one per participant', () {
    GroupStudy study(List<String> paths) =>
        GroupStudy()..recordings.addAll([for (final p in paths) StudyRecording(path: p)]);
    final bids = study([
      for (var i = 1; i < 6; i++)
        for (final v in [1, 2]) '/bids/sub-0$i/ses-$v/eeg/sub-0${i}_ses-${v}_eeg.edf',
    ]);
    expect(bids.cards().values.toSet(), {'/bids'});
    final perPerson = study([for (var i = 1; i < 6; i++) '/data/person$i/rest.edf']);
    expect(perPerson.cards().values.toSet(), {'/data'});
    final groups = study(['/d/NC_L1/a.edf', '/d/NC_L1/b.edf', '/d/CP_L1/c.edf', '/d/CP_L1/d.edf']);
    expect(groups.cards().values.toSet(), {'/d/NC_L1', '/d/CP_L1'});
  });

  test('a new study never takes the folder of an existing one', () {
    final dir = Directory.systemTemp.createTempSync('free');
    addTearDown(() => dir.deleteSync(recursive: true));
    expect(GroupStudy.freeFolder('${dir.path}${Platform.pathSeparator}data'), '${dir.path}${Platform.pathSeparator}ERP_GroupComparison');
    File('${dir.path}${Platform.pathSeparator}ERP_GroupComparison${Platform.pathSeparator}${GroupStudy.fileName}').createSync(recursive: true);
    expect(GroupStudy.freeFolder('${dir.path}${Platform.pathSeparator}data'), '${dir.path}${Platform.pathSeparator}ERP_GroupComparison 2');
  });

  test('a template brings its response analyses along under the session it was matched to', () {
    final s = GroupStudy()
      ..recordings.add(StudyRecording(path: '/a', subject: 'a', group: 'g', session: 'Visit', markers: {'11': 9, '24': 9}))
      ..syncSessions()
      ..applyTemplate(template('emoangel'), {'Visit': 'L3'});
    expect(s.sessionNames, ['Visit']);
    expect(s.analysisNames, ['Visit', 'Visit responses']);
    expect([for (final r in s.rows) r.session], ['Visit', 'Visit responses']);
    expect(s.matchTemplate(template('emoangel')).keys, ['Visit']);
    // Applying it again replaces, never piles up.
    s.applyTemplate(template('emoangel'), {'Visit': 'L3'});
    expect(s.analysisNames, ['Visit', 'Visit responses']);
    s.applyTemplate(template('erp_core'), {'Visit': 'N400'});
    expect(s.analysisNames, ['Visit']);
  });

  test('unticking a repeated run settles the warning', () {
    final a = StudyRecording(path: '/01a', subject: 'x', group: 'g'), b = StudyRecording(path: '/01b', subject: 'x', group: 'g');
    final s = GroupStudy()
      ..recordings.addAll([a, b])
      ..noteRepeats();
    expect(a.note, startsWith('2 recordings of this participant'));
    a.use = false;
    s.noteRepeats();
    expect(b.note, isNull);
    expect(a.note, contains('Another recording'));
    // Reading the folder again keeps it unticked.
    s.addScan({'files': [for (final p in ['/01a', '/01b']) {'path': p, 'subject': 'x', 'group': 'g', 'markers': {'1': 3}}]});
    expect((a.use, b.use, b.markers['1']), (false, true, 3));
    b
      ..markerPath = '/chosen.vmrk'
      ..markers = {'1': 7};
    s.addScan({'files': [{'path': '/01b', 'subject': 'x', 'group': 'g', 'issue': 'Marker file is missing', 'markers': {}}]});
    expect((b.use, b.issue, b.markers['1']), (true, null, 7));
  });

  testWidgets('key presses from E-Prime logs: a second analysis of the same recordings', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1500, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final root = Directory.systemTemp.createTempSync('presses');
    addTearDown(() => root.deleteSync(recursive: true));
    writeStudy(root);
    for (final v in Directory(root.path).listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.vhdr'))) {
      final log = StringBuffer('*** Header Start ***\r\n*** Header End ***\r\n');
      for (var k = 0; k < 40; k++) {
        // Marker at 1000 + 560 k samples of 2 ms; the log clock is 5 s ahead.
        log.write('*** LogFrame Start ***\r\nstimmarker: ${k.isOdd ? 2 : 1}\r\nProbe.OnsetTime: ${7000 + 1120 * k}\r\n'
            'Probe.RT: ${380 + k % 5 * 10}\r\nProbe.RESP: ${k % 4 < 2 ? 1 : 5}\r\nProbe.CRESP: 1\r\nProbe.ACC: ${k % 4 < 2 ? 1 : 0}\r\n*** LogFrame End ***\r\n');
      }
      File(v.path.replaceAll('.vhdr', '.txt')).writeAsStringSync('$log');
    }
    final e = GroupErpEngine(executable: engine);
    final study = GroupStudy();
    await tester.runAsync(() async => study.addScan(await e.scan(folders: [root.path])));
    expect(study.eventCodes('L1')['PRESS 5'], 20);
    expect(study.eventCodes('L1')['WRONG'], 20);
    study
      ..folder = '${root.path}/study'
      ..applyProtocol(jsonDecode(jsonEncode(protocol)) as Map<String, dynamic>);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ErpGroupCompareView(engine: e, study: study))));
    Future<void> settle(Finder until) async {
      for (var i = 0; i < 400 && until.evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(until, findsWidgets);
    }

    await tester.tap(find.byKey(const ValueKey('group-step-1')));
    await settle(find.text('Comparisons'));
    await tester.tap(find.byKey(const ValueKey('group-add-analysis')));
    await tester.pump();
    expect(find.textContaining('The L1 recordings again'), findsOneWidget);
    study.sessions.last
      ..conditions.addAll([StudyCondition('Right', ['CORRECT']), StudyCondition('Wrong', ['WRONG'])])
      ..comparisons.add(StudyComparison('Accuracy', 'Right', 'Wrong', [StudyComponent('ERN', 0, 100, -1, ['Fz', 'Cz'])]));
    await tester.tap(find.text('L1'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('group-step-2')));
    await settle(find.textContaining('included participants'));
    expect(study.rows.length, 16);
    expect(study.rows.where((r) => r.ready).length, 16);
    expect(study.rows.where((r) => r.linked).every((r) => (r.built!['accepted'] as List).join(',') == '20,20'), isTrue);
    // Leaving someone out counts for both analyses, unless decided otherwise.
    final first = study.used.first, twin = study.rows.firstWhere((r) => r.linked && r.path == first.path);
    study.decide(first, true, 'noisy');
    expect((twin.excluded, twin.reason), (true, 'noisy'));
    study.decide(twin, false, '');
    expect(first.excluded, isTrue);
    await tester.runAsync(study.save);
    final again = (await tester.runAsync(() => GroupStudy.open('${study.folder}/${GroupStudy.fileName}')))!;
    expect(again.analysisNames, ['L1', 'L1 responses']);
    expect(again.used.first.excluded, isTrue);
    expect(again.rows.firstWhere((r) => r.linked && r.path == first.path).excluded, isFalse);
    await tester.tap(find.byKey(const ValueKey('group-next')));
    await settle(find.byKey(const ValueKey('group-window-plot')));
    await tester.tap(find.text('L1 responses'));
    await tester.pump();
    expect(find.byKey(const ValueKey('strip--600')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('group-next')));
    await settle(find.text('Mean amplitude in the window'));
    expect(tester.takeException(), isNull);
  }, skip: engine == null);

  test('a design read from logs becomes conditions, delays and comparisons', () {
    Map<String, dynamic> codes(Map<String, String> m) => {
          'codes': [for (final e in m.entries) {'code': e.key, 'label': e.value, 'eeg': 50, 'logged': 50}],
        };
    Map<String, dynamic> level(String n, List<String> c, num count) => {'name': n, 'codes': c, 'count': count};
    final j = {
      'logs': 3,
      'recordings': [
        {'path': '/a.cnt', 'log': '/l/a.txt', 'experiment': 'Task7', 'matched': 90, 'trials': 100, 'note': null, 'responses': {'PRESS 1': 44}},
        {'path': '/b.cnt', 'note': 'No log matches this recording'},
      ],
      'sessions': [
        {
          'name': 'Run', 'recordings': 1, 'experiment': 'Task7', 'experiments': {'Task7': 1}, 'sure': false, 'practice': true,
          'answered': ['Pic'], 'keys': [{'key': '1', 'count': 44}, {'key': '2', 'count': 50}], 'correct': 85, 'wrong': 9,
          'clocks': [{'at': 100, 'why': 'snd with Beep'}, {'at': 0, 'why': 'pic with Pic'}],
          'columns': [
            {
              'name': 'picmark', ...codes({'11': 'LeftFaceFreq', '12': 'LeftFaceRare', '21': 'RightFaceFreq', '22': 'RightFaceRare'}),
              'times': {'Pic': {'lag': 0, 'scatter': .3}, 'Text': {'lag': -700, 'scatter': 80}},
              'mixed': [{'code': '22', 'names': ['RightFaceRare', 'RightHouseRare']}],
              'tells_answer': 1,
              'factors': [
                {'name': 'Left / Right', 'column': 'side', 'levels': [level('Left', ['11', '12'], 50), level('Right', ['21', '22'], 50)]},
                {'name': 'Freq / Rare', 'column': null, 'levels': [level('Rare', ['12', '22'], 20), level('Freq', ['11', '21'], 80)]},
              ],
            },
            {
              'name': 'sndmark', ...codes({'8': 'std', '9': 'deviant'}),
              'times': {'Pic': {'lag': 700, 'scatter': 90}, 'Beep': {'lag': 100, 'scatter': .4}, 'Late': {'lag': -500, 'scatter': 60}},
              'mixed': [], 'tells_answer': 0,
              'factors': [
                {'name': 'deviant / std', 'column': 'snd', 'levels': [level('deviant', ['9'], 20), level('std', ['8'], 80)]},
              ],
            },
          ],
        },
      ],
    };
    final d = ProtocolDraft.fromJson(jsonDecode(jsonEncode(j)) as Map<String, dynamic>);
    final s = d.usable.single;
    expect((d.problem, d.unmatched.single.path, s.responses), (null, '/b.cnt', true));
    expect([for (final m in s.markers) m.object], ['Pic', 'Beep']);
    s
      ..leftKey = '1'
      ..rightKey = '2';
    s.markers[1].late['9'] = 25;
    var out = s.build();
    StudyCondition c(int i, String n) => out[i].conditions.firstWhere((c) => c.name == n);
    expect((c(0, 'Rare').codes.join(' '), c(0, 'Rare').delayMs, c(0, 'std').delayMs), ('12 22', 100, 0));
    expect(c(0, 'deviant').codeDelays, {'9': 25});
    // Rare minus frequent, deviant minus standard.
    expect([for (final x in out[0].comparisons) '${x.b}-${x.a}'], ['Right-Left', 'Rare-Freq', 'deviant-std']);
    expect(out[0].practiceFromLog, isTrue);
    expect((c(1, 'Contralateral to hand').codes.single, c(1, 'Wrong response').delayMs), ('PRESS 1', 100));
    // Another answer to the open question moves every delay; a display at varying times uses the log.
    s
      ..clock = 1
      ..placeObjects();
    s.markers[1].object = 'Late';
    out = s.build();
    expect((c(0, 'Rare').delayMs, c(0, 'std').logOnset, c(0, 'std').delayMs), (0, 'Late', 0));

    final study = GroupStudy()
      ..recordings.addAll([
        StudyRecording(path: '/a.cnt', subject: 'a', session: 'Run'),
        StudyRecording(path: '/b.cnt', subject: 'b', session: 'Run')..experiment = 'Task6',
      ]);
    d.apply(study);
    expect(study.recordings[0].toInput()['log_path'], '/l/a.txt');
    expect(study.analysisNames, ['Run', 'Run responses']);
    expect(study.overlap, isTrue);
    expect(study.otherPrograms(study.sessions[0]), {'Task6': 1});
    // Every analysis tells the engine about the events of the other one.
    final built = study.buildSessions();
    expect([for (final x in (built[0]['overlap'] as Map)['also'] as List) (x as Map)['name']], contains('Correct response'));
    expect([for (final x in (built[1]['overlap'] as Map)['also'] as List) (x as Map)['name']], containsAll(['Rare', 'std']));
    final again = StudySession.fromJson(jsonDecode(jsonEncode(study.sessions[0].toJson())) as Map);
    expect(jsonEncode(again.toJson()), jsonEncode(study.sessions[0].toJson()));
  });

  testWidgets('E-Prime logs in another folder: design, both kinds of averages, both results', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1500, 2600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final root = Directory.systemTemp.createTempSync('design');
    addTearDown(() => root.deleteSync(recursive: true));
    writeStudy(root);
    // One log for all: this test task has the same order of trials for everybody.
    final log = StringBuffer('*** Header Start ***\r\nExperiment: Oddball_v3\r\n*** Header End ***\r\n');
    for (var k = 0; k < 40; k++) {
      log.write('*** LogFrame Start ***\r\nProcedure: TrialProc\r\npicmarker: ${k.isOdd ? 2 : 1}\r\nkind: ${k.isOdd ? 'Target' : 'Standard'}\r\n'
          'Probe.OnsetTime: ${7000 + 1120 * k}\r\nProbe.RT: ${380 + (k * 37) % 200}\r\nProbe.RESP: ${k.isOdd ? 5 : 1}\r\n'
          'Probe.CRESP: ${k.isOdd ? 5 : 1}\r\nProbe.ACC: ${k % 5 == 0 ? 0 : 1}\r\n*** LogFrame End ***\r\n');
    }
    Directory('${root.path}/logs').createSync();
    File('${root.path}/logs/Oddball_v3-12-1.txt').writeAsStringSync('$log');
    final before = FilePickerPlatform.instance;
    FilePickerPlatform.instance = _Pick('${root.path}/logs');
    addTearDown(() => FilePickerPlatform.instance = before);
    final e = GroupErpEngine(executable: engine);
    final study = GroupStudy()..folder = '${root.path}/study';
    await tester.runAsync(() async => study.addScan(await e.scan(folders: [root.path])));
    study.cleaning.reference = 'none';
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ErpGroupCompareView(engine: e, study: study))));
    Future<void> settle(Finder until) async {
      for (var i = 0; i < 400 && until.evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(until, findsWidgets);
    }

    await tester.tap(find.byKey(const ValueKey('group-step-1')));
    await settle(find.byKey(const ValueKey('group-from-logs')));
    await tester.tap(find.byKey(const ValueKey('group-from-logs')));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Choose the folder with the logs'));
    await settle(find.byKey(const ValueKey('group-draft')));
    expect(find.text('E-Prime program: Oddball_v3'), findsOneWidget);
    expect(find.textContaining('8 of 8 recordings were matched'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('draft-use')));
    await tester.pumpAndSettle();
    expect([for (final x in study.sessions) '${x.name}<${x.from}'], ['L1<', 'L1 responses<L1']);
    expect([for (final c in study.sessions.first.conditions) c.name], ['Standard', 'Target']);
    expect(find.byKey(const ValueKey('group-program')), findsOneWidget);
    study.sessions.first.comparisons.single.components.single.channels = ['Pz', 'P3'];
    study.sessions.last.comparisons.single.components.first.channels = ['Cz'];
    await tester.tap(find.byKey(const ValueKey('group-step-2')));
    await settle(find.byKey(const ValueKey('group-version')));
    expect(study.rows.every((r) => r.ready && r.built!['corrected'] == true), isTrue);
    await tester.tap(find.text('Overlap-corrected'));
    await tester.pump();
    expect(study.corrected, isTrue);
    await tester.tap(find.byKey(const ValueKey('group-next')));
    await settle(find.byKey(const ValueKey('group-side-by-side')));
    await tester.tap(find.byKey(const ValueKey('group-side-by-side')));
    await tester.pump();
    expect(find.byKey(const ValueKey('group-versions-plot')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('group-next')));
    await settle(find.byKey(const ValueKey('group-compare-versions')));
    await tester.tap(find.byKey(const ValueKey('group-compare-versions')));
    await settle(find.byKey(const ValueKey('group-versions-table')));
    expect(study.corrected, isTrue);
    await tester.tap(find.text('Plain'));
    await tester.pump();
    expect((study.corrected, find.byKey(const ValueKey('group-versions-table')).evaluate().length), (false, 1));
    await tester.tap(find.byKey(const ValueKey('group-save-results')));
    await settle(find.byType(SnackBar));
    expect(File('${study.resultsFolderOf(false)}/Report.html').readAsStringSync(), isNot(contains('Unfold')));
    expect(File('${study.resultsFolderOf(true)}/Report.html').readAsStringSync(), contains('Unfold'));
    expect(tester.takeException(), isNull);
  }, skip: engine == null);

  test('group choices: all by default, one unnamed group, deselection survives saving', () async {
    final dir = Directory.systemTemp.createTempSync('groups');
    addTearDown(() => dir.deleteSync(recursive: true));
    final three = GroupStudy()
      ..folder = dir.path
      ..recordings.addAll([
        for (final g in ['PD', 'HC', 'MSA']) StudyRecording(path: '/$g', subject: g, group: g),
      ])
      ..syncSessions();
    expect(three.groups, ['HC', 'MSA', 'PD']);
    three.groups.remove('PD');
    await three.save();
    expect((await GroupStudy.open('${dir.path}${Platform.pathSeparator}${GroupStudy.fileName}')).groups, ['HC', 'MSA']);
    final one = GroupStudy()..recordings.add(StudyRecording(path: '/a', subject: 'a'));
    one.nameOnlyGroup();
    expect(one.groups, ['Everyone']);
  });

  test('groups come from a sheet, whatever way the IDs are written', () {
    final people = ['SAMPLE013', 'SAMPLE014', 'SAMPLE015', 'SAMPLE099'];
    final rows = [
      ['1', 'sample-13', 'CON'],
      ['2', 'Sample_014', 'NOV'],
      ['3', 'SAMPLE015', 'NOV'],
      ['4', 'SAMPLE015', 'CON'],
    ];
    final (id, group) = SheetGroups.columns(people, ['Row', 'SubjectID', 'Group'], rows);
    expect((id, group), (1, 2));
    final m = SheetGroups.match(people, rows, id, group);
    expect(m.groupOf, {'SAMPLE013': 'CON', 'SAMPLE014': 'NOV'});
    expect(m.unclear, ['SAMPLE015']);
    expect(m.missing, ['SAMPLE099']);
    // Bare numbers, as in ERP CORE demographics or a hand-made list.
    final n = SheetGroups.match(people, [['13', 'F'], ['14.0', 'M']], 0, 1);
    expect(n.byNumber, isTrue);
    expect(n.groupOf, {'SAMPLE013': 'F', 'SAMPLE014': 'M'});
    expect(SheetGroups.key('sub-007'), SheetGroups.key('7'));
    expect(SheetGroups.key('1_2'), isNot(SheetGroups.key('12')));

    final s = GroupStudy()
      ..recordings.addAll([
        for (final p in people)
          for (final v in ['A', 'B']) StudyRecording(path: '/$p$v', subject: p, session: v),
      ])
      ..groupFromSheet(m, leaveOut: true);
    expect(s.used.length, 4);
    expect(s.groups, ['CON', 'NOV']);
    // A corrected sheet brings people back.
    s.groupFromSheet(SheetGroups.match(people, [for (final p in people) [p, 'X']], 0, 1), leaveOut: true);
    expect(s.used.length, 8);
    expect(s.recordings.every((r) => r.note == null), isTrue);
  });

  test('unused versions stay out, and cleaned files are not cleaned again', () async {
    final s = GroupStudy()
      ..addScan({
        'files': [
          {'path': '/d/1_MMN.edf', 'subject': '1', 'session': 'MMN', 'superseded': true, 'parts': ['1', 'MMN']},
          {'path': '/d/1_MMN_cleaned.edf', 'subject': '1', 'session': 'MMN', 'parts': ['1', 'MMN']},
        ],
      });
    expect(s.used.single.name, '1_MMN_cleaned.edf');
    expect(s.cleaning.rawInput, isFalse);
    s.applyTemplate(protocol, {'MMN': 'L1'});
    expect(s.cleaning.rawInput, isFalse);
    s.nameFromParts(s.recordings, ['ignore', 'participant'], cleared: {'session'});
    expect((s.used.single.subject, s.used.single.session), ('MMN', 'All'));
    final back = StudyRecording.fromJson(jsonDecode(jsonEncode(s.recordings.first.toJson())) as Map<String, dynamic>);
    expect((back.superseded, back.use), (true, false));
    expect(back.parts, ['1', 'MMN']);
  });

  testWidgets('any naming: sessions and groups found, corrected, and taken from a sheet', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1500, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final source = Directory.systemTemp.createTempSync('names-src');
    final root = Directory.systemTemp.createTempSync('names');
    addTearDown(() {
      source.deleteSync(recursive: true);
      root.deleteSync(recursive: true);
    });
    writeStudy(source);
    var id = 10;
    final sheet = StringBuffer('SubjectID,Group\n');
    for (final g in ['CP', 'NC']) {
      for (var k = 0; k < 4; k++, id++) {
        sheet.writeln('trial$id,${g == 'NC' ? 'CON' : 'ADV'}');
        for (final v in ['VISIT01', 'VISIT02']) {
          for (final x in ['eeg', 'vmrk', 'vhdr']) {
            final from = File('${source.path}/${g}_TaskL1/${g}person$k.$x');
            from.copySync('${root.path}/TRIAL0$id${v}_clean.$x');
            if (x == 'vhdr') {
              final to = File('${root.path}/TRIAL0$id${v}_clean.$x');
              to.writeAsStringSync(to.readAsStringSync().replaceAll('${g}person$k', 'TRIAL0$id${v}_clean'));
            }
          }
        }
      }
    }
    File('${root.path}/groups.csv').writeAsStringSync('$sheet');
    final engine = GroupErpEngine(executable: findEngine());
    final study = GroupStudy()..folder = '${root.path}/out';
    await tester.runAsync(() async => study.addScan(await engine.scan(folders: [root.path])));
    expect(study.sessionNames, ['VISIT01', 'VISIT02']);
    expect(study.used.map((r) => r.subject).toSet().length, 8);
    expect(study.cleaning.rawInput, isFalse);

    await tester.pumpWidget(MaterialApp(home: ErpGroupCompareView(engine: engine, study: study)));
    await tester.tap(find.text('Names from file names'));
    await tester.pumpAndSettle();
    expect(find.textContaining('8 different'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('name-part-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Not used').last);
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('Use these names'));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();
    expect(study.sessionNames, ['All']);
    expect(find.textContaining('2 recordings of this participant'), findsWidgets);

    FilePickerPlatform.instance = _Pick('${root.path}/groups.csv');
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('group-from-sheet')));
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
    await tester.pumpAndSettle();
    expect(find.text('8 of 8 participants found.'), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(find.text('Use these groups'));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();
    expect(study.groups, ['CON', 'ADV']);
    expect(tester.takeException(), isNull);
  }, skip: findEngine() == null);

  // Real engine, real files, every layout through the same screens.
  for (final (label, copy) in [
    ('one group, three levels', {'NC_TaskL1': ['NC_TaskL1', 'NC_TaskL2', 'NC_TaskL3']}),
    ('three groups, one level', {'NC_TaskL1': ['NC_TaskL1', 'MSA_TaskL1'], 'CP_TaskL1': ['CP_TaskL1']}),
    ('three groups, two levels', {
      'NC_TaskL1': ['NC_TaskL1', 'NC_TaskL2', 'MSA_TaskL1', 'MSA_TaskL2'],
      'CP_TaskL1': ['CP_TaskL1', 'CP_TaskL2'],
    }),
  ]) {
    testWidgets('layout: $label', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1500, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final source = Directory.systemTemp.createTempSync('layout-src');
      final root = Directory.systemTemp.createTempSync('layout');
      addTearDown(() {
        source.deleteSync(recursive: true);
        root.deleteSync(recursive: true);
      });
      writeStudy(source);
      copy.forEach((from, targets) {
        for (final to in targets) {
          Directory('${root.path}/$to').createSync();
          for (final f in Directory('${source.path}/$from').listSync().whereType<File>()) {
            f.copySync('${root.path}/$to/${f.uri.pathSegments.last}');
          }
        }
      });
      final e = GroupErpEngine(executable: engine);
      final study = GroupStudy();
      await tester.runAsync(() async => study.addScan(await e.scan(folders: [root.path])));
      final base = (protocol['sessions'] as List).first as Map;
      study
        ..folder = '${root.path}/study'
        ..applyProtocol(jsonDecode(jsonEncode({
          ...protocol,
          'sessions': [for (final n in study.sessionNames) {...base, 'name': n}],
        })) as Map<String, dynamic>);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: ErpGroupCompareView(engine: e, study: study))));
      Future<void> settle(Finder until) async {
        for (var i = 0; i < 400 && until.evaluate().isEmpty; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(until, findsWidgets);
      }

      await tester.tap(find.byKey(const ValueKey('group-step-2')));
      await settle(find.textContaining('included participants'));
      await tester.tap(find.byKey(const ValueKey('group-next')));
      await settle(find.byKey(const ValueKey('group-window-plot')));
      await tester.tap(find.byKey(const ValueKey('group-next')));
      await settle(find.text('Mean amplitude in the window'));
      final several = study.groups.length > 2;
      expect(find.textContaining('All groups:'), several ? findsNWidgets(2) : findsNothing);
      expect(find.byType(FilterChip), findsNWidgets((several ? 3 : 0) + (study.sessionNames.length > 1 ? 1 : 0)));
      if (study.sessionNames.length > 1) {
        await tester.tap(find.byKey(const ValueKey('group-across')));
        await tester.pump();
        expect(find.text('Change between sessions'), findsOneWidget);
        expect(find.textContaining('L2 vs L1 within NC'), findsWidgets);
      }
      expect(tester.takeException(), isNull);
    }, skip: engine == null);
  }
}

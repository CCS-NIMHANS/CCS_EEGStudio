part of 'group_compare_view.dart';

/// Step 2, taken over while a design read from E-Prime logs is checked.
extension _Draft on _ErpGroupCompareViewState {
  Future<void> readLogs({required bool choose}) async {
    var logs = const <String>[];
    if (choose) {
      final folder = await FilePicker.getDirectoryPath(dialogTitle: 'Folder with the E-Prime logs (.txt)');
      if (folder == null) return;
      logs = [folder];
    }
    await work('Reading the E-Prime logs', () async {
      final d = ProtocolDraft.fromJson(await engine.protocol(study, logs: logs, progress: showProgress));
      if (d.usable.isEmpty) {
        final why = d.unmatched.firstOrNull?.note;
        throw StateError('No design could be read from ${d.logs} E-Prime log${d.logs == 1 ? '' : 's'}. ${why ?? ''}');
      }
      draft = d;
      draftSession = d.usable.first.session;
    });
  }

  Widget _logsButton() => PopupMenuButton<bool>(
        key: const ValueKey('group-from-logs'),
        tooltip: 'Reads conditions, markers and timing from the E-Prime .txt logs of any experiment',
        onSelected: (v) => readLogs(choose: v),
        itemBuilder: (_) => const [
          PopupMenuItem(value: true, child: Text('Choose the folder with the logs…')),
          PopupMenuItem(value: false, child: Text('The logs are beside the recordings, with the same names')),
        ],
        child: const Padding(
          padding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.auto_fix_high_outlined, size: 18),
            SizedBox(width: 6),
            Text('Create from E-Prime logs'),
          ]),
        ),
      );

  Widget _draftPage(ColorScheme scheme) {
    final d = draft!;
    final s = d.usable.firstWhere((s) => s.session == draftSession, orElse: () => d.usable.first);
    final muted = TextStyle(color: scheme.onSurfaceVariant);
    final warn = TextStyle(color: CcsTheme.resolve(const Color(0xFFB45309)));
    final doubt = d.matches.entries.where((m) => m.value.note != null).toList();
    void touch(VoidCallback f) => update(f);
    String file(String p) => p.split(RegExp(r'[\\/]')).last;

    return ListView(key: const ValueKey('group-draft'), padding: const EdgeInsets.all(20), children: [
      Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        if (d.usable.length > 1)
          SegmentedButton<String>(
            showSelectedIcon: false,
            segments: [for (final x in d.usable) ButtonSegment(value: x.session, label: Text(x.session))],
            selected: {s.session},
            onSelectionChanged: (v) => touch(() => draftSession = v.first),
          ),
        FilledButton(
          key: const ValueKey('draft-use'),
          onPressed: d.problem != null
              ? null
              : () => edited(() {
                    d.apply(study);
                    draft = null;
                    openCodes.clear();
                    comparison = component = 0;
                    if (!study.analysisNames.contains(session)) session = study.analysisNames.first;
                    note = 'The design was filled in below. Change anything, then save it as a template for next time.';
                  }),
          child: Text(d.usable.length > 1 ? 'Use this design for all ${d.usable.length} sessions' : 'Use this design'),
        ),
        TextButton(
          key: const ValueKey('draft-cancel'),
          onPressed: () => touch(() => draft = null),
          child: const Text('Cancel'),
        ),
        if (d.problem != null) Text(d.problem!, style: warn),
      ]),
      const SizedBox(height: 14),
      _panel(context,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _heading('E-Prime program: ${s.experiment.isEmpty ? 'not named in the log' : s.experiment}'),
            Text('${d.matches.length} of ${d.matches.length + d.unmatched.length} recordings were matched to a log by the '
                'order and spacing of their trials, not by name.'),
            if (s.otherExperiments.isNotEmpty)
              Text('Some recordings of ${s.session} come from another program: ${s.otherExperiments.join(', ')}. '
                  'Put them in a session of their own in step 1.', style: warn),
            for (final u in d.unmatched.take(8)) Text('${file(u.path)}: ${u.note}', style: warn),
            if (d.unmatched.length > 8) Text('and ${d.unmatched.length - 8} more', style: warn),
            for (final m in doubt.take(8)) Text('${file(m.key)}: ${m.value.note} (${file(m.value.log)})', style: warn),
          ])),
      _panel(context, child: _draftClock(s, muted, warn, touch)),
      for (final m in s.markers) _panel(context, child: _draftMarker(s, m, muted, warn, touch)),
      if (s.keys.isNotEmpty) _panel(context, child: _draftKeys(s, muted, touch)),
    ]);
  }

  Widget _draftClock(SessionDraft s, TextStyle muted, TextStyle warn, void Function(VoidCallback) touch) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _heading('When do the markers come?',
            'E-Prime logs say when each display started, but not when its marker was sent. One marker that is sent at the '
            'very start of a display settles it for all others.'),
        if (s.clocks.isEmpty)
          Text('No marker keeps a constant distance to a display. Set the delays yourself after this page.', style: warn)
        else if (s.sure)
          Text('Settled by the data: ${s.clocks[s.clock].why}.'
              '${s.keyLag == null ? '' : ' Key presses, which are in the EEG and in the log, agree to within '
                  '${math.max(1, (s.keyLag! - s.clocks[s.clock].at).abs().round())} ms.'}')
        else ...[
          Text('The logs leave this open. Choose what is true in your program; the first is the most likely.', style: warn),
          RadioGroup<int>(
            groupValue: s.clock,
            onChanged: (v) => touch(() {
              s.clock = v!;
              s.placeObjects();
            }),
            child: Column(children: [
              for (final (i, c) in s.clocks.indexed)
                RadioListTile<int>(
                  key: ValueKey('draft-clock-$i'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: i,
                  title: Text(c.why),
                ),
            ]),
          ),
        ],
        const SizedBox(height: 6),
        Text('Check it in step 4. After a picture, the first peak at the back of the head (P1) comes at about 100 to 130 ms; '
            'after a sound, N1 at Cz comes at about 100 ms. If all peaks are late by the same amount, add that to the delay: '
            'screens and sound cards need time too, and no log shows it.', style: muted),
      ]);

  Widget _draftMarker(SessionDraft s, DraftMarker m, TextStyle muted, TextStyle warn, void Function(VoidCallback) touch) {
    final d = m.object.isEmpty ? null : s.delay(m, m.object);
    final sample = m.labels.entries.where((e) => e.value.isNotEmpty).take(4).map((e) => '${e.key} ${e.value}').join(', ');
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _heading('Marker "${m.name}"', '${m.labels.length} codes${sample.isEmpty ? '' : ', such as $sample'}'),
      for (final e in m.mixed.entries.take(4))
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text('Code ${e.key} is used for ${e.value.join(' and ')}. These trials cannot be told apart by their marker, '
              'so they are left out where the two differ.', style: warn),
        ),
      Text('Split the trials by', style: muted),
      const SizedBox(height: 4),
      if (m.factors.isEmpty) const Text('The log has no names for these codes.'),
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final f in m.factors)
          Tooltip(
            message: [for (final l in f.levels) '${l.name}: ${l.count.round()} trials per recording'].join('\n'),
            child: FilterChip(
              key: ValueKey('draft-${m.name}-${f.title}'),
              label: Text(f.title),
              selected: f.use,
              onSelected: (v) => touch(() => f.use = v),
            ),
          ),
      ]),
      if (m.used) ...[
        const SizedBox(height: 14),
        Text('Choose the display that really shows or plays this. Its marker may be sent earlier in the trial.', style: muted),
        const SizedBox(height: 8),
        Wrap(spacing: 16, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
          SizedBox(
            width: 300,
            child: DropdownButtonFormField<String>(
              key: ValueKey('draft-object-${m.name}-${m.object}-${s.clock}'),
              initialValue: m.times.containsKey(m.object) ? m.object : null,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Time zero: the start of', isDense: true),
              items: [for (final o in m.times.keys) DropdownMenuItem(value: o, child: Text(o))],
              onChanged: (v) => touch(() => m.object = v!),
            ),
          ),
          if (m.object.isNotEmpty)
            Text(d == null
                ? 'Not at a fixed time from the marker, so each trial is timed by the log.'
                : d == 0
                    ? 'The marker is sent at that moment.'
                    : '${d.abs().round()} ms ${d > 0 ? 'after' : 'before'} the marker.'),
          SegmentedButton<StimulusKind>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: StimulusKind.picture, label: Text('Picture')),
              ButtonSegment(value: StimulusKind.sound, label: Text('Sound')),
              ButtonSegment(value: StimulusKind.other, label: Text('Other')),
            ],
            selected: {m.kind},
            onSelectionChanged: (v) => touch(() => m.kind = v.first),
          ),
        ]),
        if (m.kind == StimulusKind.sound) ...[
          const SizedBox(height: 14),
          Text('Silence at the beginning of each sound file, if any. Nothing in the log shows it.', style: muted),
          const SizedBox(height: 8),
          Wrap(spacing: 10, runSpacing: 10, children: [
            for (final c in {for (final f in m.factors.where((f) => f.use)) for (final l in f.levels) ...l.codes}.toList()..sort())
              _Field('${m.labels[c]} ($c)', _num(m.late[c] ?? 0), (v) => touch(() => m.late[c] = double.tryParse(v) ?? 0),
                  key: ValueKey('draft-late-$c'), width: 130, suffix: 'ms'),
          ]),
        ],
      ],
    ]);
  }

  Widget _draftKeys(SessionDraft s, TextStyle muted, void Function(VoidCallback) touch) {
    Widget hand(String label, String? value, ValueChanged<String?> set) => SizedBox(
          width: 270,
          child: DropdownButtonFormField<String?>(
            key: ValueKey('draft-$label-$value'),
            initialValue: value,
            isExpanded: true,
            decoration: InputDecoration(labelText: label, isDense: true),
            items: [
              const DropdownMenuItem(value: null, child: Text('One hand, or not known')),
              for (final k in s.keys.keys) DropdownMenuItem(value: k, child: Text(k)),
            ],
            onChanged: (v) => touch(() => set(v)),
          ),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _heading('Key presses',
          '${s.keys.entries.map((k) => 'key ${k.key} ×${k.value.round()}').join(', ')} per recording. '
          '${s.correct.round()} correct, ${s.wrong.toStringAsFixed(s.wrong < 10 ? 1 : 0)} wrong.'),
      SwitchListTile(
        key: const ValueKey('draft-responses'),
        contentPadding: EdgeInsets.zero,
        title: const Text('Add an analysis around the key press, and correct for overlapping responses'),
        subtitle: const Text('Error negativity (ERN, Pe), and hand preparation (LRP) when you say which hand pressed which key.'),
        value: s.responses,
        onChanged: (v) => touch(() => s.responses = v),
      ),
      if (s.responses)
        Wrap(spacing: 12, runSpacing: 10, children: [
          hand('Left hand pressed', s.leftKey, (v) => s.leftKey = v),
          hand('Right hand pressed', s.rightKey, (v) => s.rightKey = v),
        ]),
      if (s.responses)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text('Keyboards report a press late, often by 20 to 80 ms. If the LRP is largest well before 0 in step 4, shorten the delay by that much.', style: muted),
        ),
      if (s.responses && s.wrong < study.minTrials)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text('Few errors: many participants will not reach ${study.minTrials} wrong answers and sit out the error comparison.', style: muted),
        ),
    ]);
  }
}

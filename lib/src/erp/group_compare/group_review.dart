part of 'group_compare_view.dart';

extension _Review on _ErpGroupCompareViewState {
  StudyComparison get _cmp => current.comparisons[comparison.clamp(0, current.comparisons.length - 1)];
  StudyComponent get _part => _cmp.components[component.clamp(0, _cmp.components.length - 1)];

  /// Lowest odd/even agreement first, so doubtful recordings are seen early. With names hidden
  /// this order also says nothing about the group.
  List<StudyRecording> get _sessionRows {
    final rows = study.rows.where((r) => r.session == session && r.ready).toList();
    double q(StudyRecording r) => (r.built!['split_half'] as num? ?? 0).toDouble();
    return rows..sort((a, b) => q(a).compareTo(q(b)));
  }

  String _alias(StudyRecording r) {
    if (!blind) return '${r.subject} (${r.group})';
    // The same person keeps one number across sessions.
    final people = {for (final x in study.rows) '${x.group}\u0000${x.subject}'}.toList()
      ..sort()
      ..shuffle(math.Random(shuffle));
    return 'Participant ${people.indexOf('${r.group}\u0000${r.subject}') + 1}';
  }

  void _decide(StudyRecording r, bool excluded, [String reason = '']) => edited(() {
        study.decide(r, excluded, excluded ? (reason.isEmpty ? 'Poor ERP waveform' : reason) : '');
      });

  List<ErpTrace> _traces(StudyRecording r) {
    final a = average(r);
    if (a == null) return const [];
    final x = a.wave(_cmp.a, _part.channels), y = a.wave(_cmp.b, _part.channels);
    return [
      if (x != null) ErpTrace(_cmp.a, x, const Color(0xFF475569), dashed: true),
      if (y != null) ErpTrace(_cmp.b, y, const Color(0xFF0F766E)),
    ];
  }

  Widget _measurePicker() => DropdownButton<(int, int)>(
        value: (comparison, component),
        underline: const SizedBox.shrink(),
        items: [
          for (var i = 0; i < current.comparisons.length; i++)
            for (var j = 0; j < current.comparisons[i].components.length; j++)
              DropdownMenuItem(
                value: (i, j),
                child: Text('${current.comparisons[i].name}: ${current.comparisons[i].components[j].name}'),
              ),
        ],
        onChanged: (v) => update(() {
          comparison = v!.$1;
          component = v.$2;
        }),
      );

  Widget _reviewStep(ColorScheme scheme) {
    final all = _sessionRows;
    final rows = [
      for (final r in all)
        if (show == 'All' || (show == 'Flagged' ? r.flags.isNotEmpty : r.excluded)) r,
    ];
    final failed = study.rows.where((r) => r.session == session && !r.ready).toList();
    final at = rows.indexWhere((r) => r.id == selected);
    final chosen = at >= 0 ? rows[at] : rows.firstOrNull;
    final traces = {for (final r in all) r.id: _traces(r)};
    // One extreme recording must not flatten everyone else's thumbnail.
    final peaks = [
      for (final t in traces.values)
        if (t.isNotEmpty) t.expand((x) => x.values).fold(0.0, (m, v) => math.max(m, v.abs())),
    ]..sort();
    final limit = peaks.isEmpty ? 5.0 : math.max(1.0, peaks[(peaks.length * .85).floor().clamp(0, peaks.length - 1)] * 1.1);
    final range = sameScale ? (-limit, limit) : null;

    void move(int by) {
      if (rows.isEmpty) return;
      final i = chosen == null ? 0 : rows.indexOf(chosen) + by;
      update(() => selected = rows[i.clamp(0, rows.length - 1)].path);
    }

    return Focus(
      focusNode: reviewFocus,
      autofocus: true,
      onKeyEvent: (_, e) {
        if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
        // Letters typed into a text box are not commands.
        if (!reviewFocus.hasPrimaryFocus) return KeyEventResult.ignored;
        final k = e.logicalKey;
        if (k == LogicalKeyboardKey.arrowRight || k == LogicalKeyboardKey.arrowDown) {
          move(1);
        } else if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.arrowUp) {
          move(-1);
        } else if (k == LogicalKeyboardKey.keyX && chosen != null) {
          _decide(chosen, true);
        } else if (k == LogicalKeyboardKey.keyK && chosen != null) {
          _decide(chosen, false);
        } else {
          return KeyEventResult.ignored;
        }
        return KeyEventResult.handled;
      },
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 6),
          child: Wrap(spacing: 14, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            sessionPicker(),
            _measurePicker(),
            versionPicker(),
            SegmentedButton<String>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(value: 'All', label: Text('All ${all.length}')),
                ButtonSegment(value: 'Flagged', label: Text('Flagged ${all.where((r) => r.flags.isNotEmpty).length}')),
                ButtonSegment(value: 'Excluded', label: Text('Excluded ${all.where((r) => r.excluded).length}')),
              ],
              selected: {show},
              onSelectionChanged: (v) => update(() => show = v.first),
            ),
            Tooltip(
              message: 'Judging waveforms without knowing the group keeps exclusions from favouring one result.',
              child: FilterChip(
                key: const ValueKey('group-blind'),
                label: const Text('Hide names and groups'),
                selected: blind,
                onSelected: (v) => update(() => blind = v),
              ),
            ),
            FilterChip(
              label: const Text('Same voltage scale'),
              selected: sameScale,
              onSelected: (v) => update(() => sameScale = v),
            ),
          ]),
        ),
        if (failed.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Not averaged: ${failed.map((r) => '${r.name} (${r.built?['error'] ?? 'not processed'})').join('; ')}',
                style: TextStyle(color: CcsTheme.resolve(const Color(0xFFB45309))),
              ),
            ),
          ),
        Expanded(
          child: LayoutBuilder(builder: (context, box) {
            final grid = rows.isEmpty
                ? Center(child: Text(show == 'Flagged' ? 'No recording in this session is flagged.' : 'Nothing to show here.'))
                : GridView.builder(
                    padding: const EdgeInsets.fromLTRB(20, 4, 12, 20),
                    gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 210, mainAxisExtent: 150, crossAxisSpacing: 10, mainAxisSpacing: 10),
                    itemCount: rows.length,
                    itemBuilder: (_, i) => _thumb(rows[i], traces[rows[i].id]!, range, rows[i] == chosen, scheme),
                  );
            _wantTrials(chosen);
            final detail = _detail(chosen, all, range, scheme);
            return box.maxWidth < 900
                ? Column(children: [Expanded(child: grid), SizedBox(height: box.maxHeight * .55, child: detail)])
                : Row(children: [
                    Expanded(flex: 5, child: grid),
                    const VerticalDivider(width: 1),
                    Expanded(flex: 6, child: detail),
                  ]);
          }),
        ),
      ]),
    );
  }

  Widget _thumb(StudyRecording r, List<ErpTrace> traces, (double, double)? range, bool here, ColorScheme scheme) =>
      InkWell(
        key: ValueKey('group-thumb-${r.id}'),
        borderRadius: BorderRadius.circular(8),
        onTap: () {
          reviewFocus.requestFocus();
          update(() => selected = r.id);
        },
        child: Container(
          decoration: BoxDecoration(
            border: Border.all(color: here ? scheme.primary : scheme.outlineVariant, width: here ? 2 : 1),
            borderRadius: BorderRadius.circular(8),
          ),
          padding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
          child: Column(children: [
            Row(children: [
              Expanded(
                child: Text(
                  _alias(r),
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    decoration: r.excluded ? TextDecoration.lineThrough : null,
                    color: r.excluded ? scheme.onSurfaceVariant : null,
                  ),
                ),
              ),
              if (r.flags.isNotEmpty)
                Tooltip(
                  message: r.flags.join('\n'),
                  child: Icon(Icons.flag, size: 16, color: CcsTheme.resolve(const Color(0xFFB45309))),
                ),
              SizedBox(
                height: 28,
                width: 32,
                child: Tooltip(
                  message: r.excluded ? 'Include' : 'Exclude',
                  child: Checkbox(
                    key: ValueKey('group-include-${r.id}'),
                    value: !r.excluded,
                    onChanged: (v) {
                      selected = r.id;
                      _decide(r, v != true);
                    },
                  ),
                ),
              ),
            ]),
            Expanded(
              child: Opacity(
                opacity: r.excluded ? .35 : 1,
                child: ColoredBox(
                  color: Colors.white,
                  child: traces.isEmpty
                      ? Center(child: Text(average(r) == null ? 'No correction' : 'No trials', style: const TextStyle(color: Colors.black54)))
                      : ErpWavePlot(
                          timesMs: averages[r.id]!.timesMs,
                          traces: traces,
                          window: (_part.startMs, _part.endMs),
                          range: range,
                          compact: true),
                ),
              ),
            ),
          ]),
        ),
      );

  Widget _detail(StudyRecording? r, List<StudyRecording> all, (double, double)? range, ColorScheme scheme) {
    final live = _liveAverage(r, all, scheme);
    return ListView(padding: const EdgeInsets.fromLTRB(16, 8, 20, 20), children: [
      if (r != null) ...[
        Row(children: [
          Text(_alias(r), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
          const SizedBox(width: 12),
          Expanded(
            child: r.excluded
                ? _Field('Why it is left out', r.reason, (v) => edited(() => r.reason = v),
                    key: ValueKey('reason-${r.id}'), width: null)
                : const SizedBox.shrink(),
          ),
          const SizedBox(width: 12),
          OutlinedButton(
            key: const ValueKey('group-keep'),
            onPressed: r.excluded ? () => _decide(r, false) : null,
            child: const Text('Keep (K)'),
          ),
          const SizedBox(width: 8),
          FilledButton(
            key: const ValueKey('group-exclude'),
            style: FilledButton.styleFrom(backgroundColor: scheme.error, foregroundColor: scheme.onError),
            onPressed: r.excluded ? null : () => _decide(r, true),
            child: const Text('Exclude (X)'),
          ),
        ]),
        const SizedBox(height: 8),
        for (final f in r.flags)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Row(children: [
              Icon(Icons.flag, size: 16, color: CcsTheme.resolve(const Color(0xFFB45309))),
              const SizedBox(width: 6),
              Expanded(child: Text(f)),
            ]),
          ),
        const SizedBox(height: 4),
      ],
      LayoutBuilder(builder: (context, box) {
        final own = r == null
            ? null
            : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text('This participant at ${_part.channels.join(', ')}',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 4),
                _plotBox(230, _traces(r), averages[r.id]?.timesMs ?? const [], null, range),
              ]);
        final average = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch, children: [live.head, const SizedBox(height: 4), live.plot]);
        // Side by side, so that the average is in view while deciding.
        return box.maxWidth > 520 && own != null
            ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: own),
                const SizedBox(width: 10),
                Expanded(child: average),
              ])
            : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (own != null) ...[own, const SizedBox(height: 10)],
                average,
              ]);
      }),
      const SizedBox(height: 6),
      ...live.text,
      if (r != null) ...[
        const Divider(height: 24),
        Text(_facts(r), style: TextStyle(color: scheme.onSurfaceVariant)),
        ..._trialSection(r, scheme),
      ],
      const SizedBox(height: 10),
      Text('Arrow keys move between participants. X excludes, K keeps.',
          style: TextStyle(color: scheme.onSurfaceVariant)),
    ]);
  }

  String _facts(StudyRecording r) {
    final b = r.built!;
    final c = [for (final x in b['conditions'] as List) '$x'];
    String trials(String n) {
      final i = c.indexOf(n);
      return i < 0 ? '' : '${b['accepted'][i]} of ${b['total'][i]} $n trials';
    }

    final bad = b['bad_channels'] as List;
    if (r.averaged) {
      return '${trials(_cmp.a)}, ${trials(_cmp.b)}. Saved average, so agreement between trials is not known.';
    }
    return '${trials(_cmp.a)}, ${trials(_cmp.b)} kept. '
        '${bad.isEmpty ? 'No bad electrodes' : '${bad.length} repaired (${bad.join(', ')})'}. '
        '${b['blinks']} blinks. '
        '${b['split_half'] is num ? 'Odd and even trials agree at r = ${(b['split_half'] as num).toStringAsFixed(2)}.' : ''}';
  }

  /// Averages of each participant who enters the comparison, by the same trial rule as the
  /// statistics. Recordings of one person belong together.
  List<List<ErpAverage>> _people(Iterable<StudyRecording> rows) {
    final by = <String, List<ErpAverage>>{};
    for (final r in rows) {
      final a = average(r);
      if (a != null) by.putIfAbsent('${r.group}\u0000${r.subject}', () => []).add(a);
    }
    bool enough(List<ErpAverage> p, String c) =>
        p.fold(0, (n, a) => n + a.trialsOf(c)) >= math.max(1, study.minTrials);
    return [for (final p in by.values) if (enough(p, _cmp.a) && enough(p, _cmp.b)) p];
  }

  ({List<double> mean, List<double> sem})? _grand(List<List<ErpAverage>> people, String condition) => meanAndSem([
        for (final p in people)
          if (meanAndSem([for (final a in p) ?a.wave(condition, _part.channels)]) case final m?) m.mean,
      ]);

  /// Largest distance between two averages over both conditions, and when it occurs.
  (double, double)? _shift(List<List<ErpAverage>> x, List<List<ErpAverage>> y) {
    (double, double)? out;
    for (final c in [_cmp.a, _cmp.b]) {
      final a = _grand(x, c)?.mean, b = _grand(y, c)?.mean;
      if (a == null || b == null) continue;
      for (var i = 0; i < math.min(a.length, b.length); i++) {
        final d = (a[i] - b[i]).abs();
        if (out == null || d > out.$1) out = (d, x.first.first.timesMs[i]);
      }
    }
    return out;
  }

  /// With groups hidden: one pooled average per condition. Otherwise one per group. Grey lines
  /// keep the average of everyone in view, because one person moves it very little.
  ({Widget head, Widget plot, List<Widget> text}) _liveAverage(StudyRecording? r, List<StudyRecording> all, ColorScheme scheme) {
    final kept = [for (final x in all) if (!x.excluded) x];
    final names = {for (final x in kept) '${x.group}\u0000${x.subject}'}.length;
    final people = _people(kept), everyone = _people(all);
    final muted = TextStyle(color: scheme.onSurfaceVariant);
    final changed = kept.length < all.length && people.isNotEmpty ? _shift(people, everyone) : null;
    final without = r == null || people.isEmpty ? const <List<ErpAverage>>[] : _people(kept.where((x) => x != r));
    final withThis = r == null ? const <List<ErpAverage>>[] : _people([...kept.where((x) => x != r), r]);
    final alone = without.isEmpty || withThis.length == without.length ? null : _shift(withThis, without);
    final traces = <ErpTrace>[], grey = <ErpTrace>[];
    void add(List<ErpTrace> to, List<List<ErpAverage>> p, String c, String label, Color color, bool dashed, {double? width}) {
      final m = _grand(p, c);
      if (m != null) {
        to.add(ErpTrace(label, m.mean, color, sem: width == null ? m.sem : null, dashed: dashed, width: width ?? 1.8));
      }
    }

    const pale = Color(0xFF94A3B8);
    add(grey, everyone, _cmp.a, 'With everyone', pale, true, width: 1.2);
    add(grey, everyone, _cmp.b, '', pale, false, width: 1.2);
    if (blind) {
      add(traces, people, _cmp.a, _cmp.a, const Color(0xFF475569), true);
      add(traces, people, _cmp.b, _cmp.b, const Color(0xFF0F766E), false);
    } else {
      for (var g = 0; g < study.groups.length; g++) {
        final rows = _people(kept.where((r) => r.group == study.groups[g]));
        add(traces, rows, _cmp.a, '${study.groups[g]} ${_cmp.a}', groupColor(g), true);
        add(traces, rows, _cmp.b, '${study.groups[g]} ${_cmp.b}', groupColor(g), false);
      }
    }
    final few = names - people.length;
    String uv(double v) => v.toStringAsFixed(v < .095 ? 2 : 1);
    return (
      head: Text('Average of $names included participants',
          key: const ValueKey('group-live-count'), style: const TextStyle(fontWeight: FontWeight.w600)),
      plot: people.isEmpty
          ? const Text('Nobody with enough trials is included.')
          // The scale also covers "everyone", so it stays put while people go in and out.
          : _plotBox(230, [if (blind && changed != null) ...grey, ...traces], people.first.first.timesMs, null,
              voltageRange([...grey, ...traces])),
      text: [
        if (changed != null)
          Text('Leaving out ${all.length - kept.length} changed this average by up to ${uv(changed.$1)} µV, at ${changed.$2.round()} ms. '
              '${blind ? 'Grey lines: with everyone.' : ''}', key: const ValueKey('group-live-change'), style: muted),
        if (alone != null && r != null)
          Text('${_alias(r)} alone ${r.excluded ? 'would change' : 'changes'} it by up to ${uv(alone.$1)} µV.', style: muted),
        if (few > 0)
          Text('$few of the included ${few == 1 ? 'has' : 'have'} fewer than ${study.minTrials} trials in a condition and '
              '${few == 1 ? 'is' : 'are'} not used in this comparison.', style: muted),
      ],
    );
  }

  Widget _plotBox(double height, List<ErpTrace> traces, List<double> times, String? title, (double, double)? range) =>
      Container(
        height: height,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(8)),
        child: traces.isEmpty
            ? const Center(child: Text('No accepted trials or matching channels', style: TextStyle(color: Colors.black54)))
            : ErpWavePlot(timesMs: times, traces: traces, window: (_part.startMs, _part.endMs), title: title, range: range),
      );

  // ── Single trials ──────────────────────────────────────────────────────

  /// Loads the trials of [r] shortly after it is selected; quick browsing loads nothing.
  void _wantTrials(StudyRecording? r) {
    if (!showTrials || r == null || trialsFor == r.id || busy) return;
    trialTimer?.cancel();
    trialEngine?.cancel();
    trialsFor = r.id;
    if (trials.containsKey(r.id) || trialErrors.containsKey(r.id)) return;
    trialTimer = Timer(const Duration(milliseconds: 350), () async {
      final mine = trialEngine = engine.another();
      try {
        final t = ErpTrials.decode(await File(await mine.trials(study, r)).readAsBytes());
        update(() {
          // About 10 MB each: keep the last few.
          if (trials.length > 7) trials.remove(trials.keys.first);
          trials[r.id] = t;
        });
      } on GroupErpCancelled {
        // Another recording was selected.
      } catch (e) {
        update(() => trialErrors[r.id] = '$e'.replaceFirst(RegExp(r'^(Bad state|FormatException): '), ''));
      }
    });
  }

  List<Widget> _trialSection(StudyRecording r, ColorScheme scheme) {
    final muted = TextStyle(color: scheme.onSurfaceVariant);
    final t = trials[r.id];
    final head = Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 6),
      child: Wrap(spacing: 10, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
        FilterChip(
          key: const ValueKey('group-trials'),
          label: const Text('Single trials (ERP image)'),
          selected: showTrials,
          onSelected: (v) => update(() {
            showTrials = v;
            trialsFor = null;
          }),
        ),
        if (showTrials && t != null) ...[
          FilterChip(
            label: const Text('Show rejected trials'),
            selected: showRejected,
            onSelected: (v) => update(() => showRejected = v),
          ),
          DropdownButton<int>(
            value: smoothTrials,
            underline: const SizedBox.shrink(),
            items: [
              for (final n in [1, 3, 5, 9])
                DropdownMenuItem(value: n, child: Text(n == 1 ? 'No smoothing' : 'Smooth over $n trials')),
            ],
            onChanged: (v) => update(() => smoothTrials = v!),
          ),
        ],
      ]),
    );
    if (!showTrials) return [head];
    if (t == null) {
      final e = trialErrors[r.id];
      return [
        head,
        if (e != null)
          Text(e, style: muted)
        else ...[
          const LinearProgressIndicator(),
          const SizedBox(height: 6),
          Text('Reading the trials of this recording. The first time takes a few seconds.', style: muted),
        ],
      ];
    }
    final key = '${r.id}|${_cmp.a}|${_cmp.b}|${_part.channels}|$showRejected';
    if (trialRowsKey != key) {
      trialRowsKey = key;
      trialRows = [
        for (final c in [_cmp.a, _cmp.b])
          [for (final x in t.of(c, _part.channels)) if (showRejected || x.$1.kept) x],
      ];
      // Robust limit from kept trials, so that artefacts do not wash out the rest.
      final v = [
        for (final x in trialRows.expand((x) => x))
          if (x.$1.kept)
            for (var i = 0; i < x.$2.length; i += 5) x.$2[i].abs(),
      ]..sort();
      trialLimit = v.isEmpty ? 10 : math.max(2, v[(v.length * .95).floor()]);
      trialHalves = [
        for (final h in [0, 1])
          () {
            final mine = [
              for (final x in {for (final c in t.conditions) for (final x in t.of(c, _part.channels)) x.$1: x.$2}.entries)
                if (x.key.half == h) x.value,
            ];
            return meanAndSem(mine)?.mean ?? const <double>[];
          }(),
      ];
    }
    final lost = [
      for (final c in [_cmp.a, _cmp.b])
        () {
          final all = [for (final x in t.rows) if (x.conditions.contains(t.conditions.indexOf(c))) x];
          final bad = all.where((x) => !x.kept).toList();
          final by = <String, int>{};
          for (final x in bad) {
            by[x.worst] = (by[x.worst] ?? 0) + 1;
          }
          final top = by.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
          return bad.isEmpty
              ? '$c: no trial rejected.'
              : '$c: ${bad.length} of ${all.length} rejected. Largest voltage at '
                  '${top.take(3).map((e) => '${e.key} (${e.value})').join(', ')}.';
        }(),
    ];
    Widget frame(double height, Widget child) => Container(
        height: height,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(8)),
        child: child);
    return [
      head,
      Row(children: [
        for (final (i, c) in [_cmp.a, _cmp.b].indexed) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(
            child: frame(
              300,
              ErpTrialImage(
                key: ValueKey('erp-image-$i'),
                title: c,
                timesMs: t.timesMs,
                trials: trialRows[i],
                limit: trialLimit,
                smooth: smoothTrials,
                window: (_part.startMs, _part.endMs),
              ),
            ),
          ),
        ],
      ]),
      const SizedBox(height: 6),
      Text('One line per trial, first trial on top, ${_part.channels.join(', ')}. Red is positive, blue is negative, '
          'full colour at ${trialLimit.round()} µV. Orange marks are rejected trials.', style: muted),
      for (final l in lost) Text(l, style: muted),
      const SizedBox(height: 8),
      frame(
        200,
        ErpWavePlot(
          title: 'Odd and even kept trials, all conditions. They should agree.',
          timesMs: t.timesMs,
          window: (_part.startMs, _part.endMs),
          traces: [
            if (trialHalves[0].isNotEmpty) ErpTrace('Odd', trialHalves[0], const Color(0xFF7E22CE)),
            if (trialHalves[1].isNotEmpty) ErpTrace('Even', trialHalves[1], const Color(0xFFB45309)),
          ],
        ),
      ),
    ];
  }
}

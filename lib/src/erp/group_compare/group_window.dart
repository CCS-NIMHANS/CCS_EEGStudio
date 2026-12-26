part of 'group_compare_view.dart';

/// Step 4. Everything here comes from all included participants pooled; no group is ever shown.
extension _Window on _ErpGroupCompareViewState {
  void _setWindow(double from, double to, bool done) {
    void set() {
      _part
        ..startMs = from
        ..endMs = to;
    }

    done ? edited(set) : update(set);
  }

  Widget _windowStep(ColorScheme scheme) {
    final kept = study.rows.where((r) => r.session == session && r.ready && !r.excluded);
    final people = _people(kept);
    final muted = TextStyle(color: scheme.onSurfaceVariant);
    final bar = Wrap(spacing: 14, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
      sessionPicker(),
      _measurePicker(),
      versionPicker(),
      if (bothVersions)
        FilterChip(
          key: const ValueKey('group-side-by-side'),
          label: const Text('Plain and corrected together'),
          selected: sideBySide,
          onSelected: (v) => update(() => sideBySide = v),
        ),
      PopupMenuButton<StudyComponent>(
        tooltip: 'Measure another component',
        onSelected: (v) => edited(() {
          _cmp.components.add(v);
          component = _cmp.components.length - 1;
        }),
        itemBuilder: (_) => [
          for (final p in StudyComponent.presets)
            if (p.startMs >= current.epochStart && p.endMs <= current.epochEnd)
              PopupMenuItem(value: p, child: Text('${p.name}, ${_num(p.startMs)} to ${_num(p.endMs)} ms')),
          PopupMenuItem(value: StudyComponent('My window', _part.startMs, _part.endMs, 0, [..._part.channels]), child: const Text('My own window')),
        ],
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Text('Add measurement', style: TextStyle(color: scheme.primary, fontWeight: FontWeight.w500)),
        ),
      ),
      if (_cmp.components.length > 1)
        TextButton(
          onPressed: () => edited(() {
            _cmp.components.remove(_part);
            component = 0;
          }),
          child: const Text('Remove this one'),
        ),
    ]);
    if (people.isEmpty) {
      return ListView(padding: const EdgeInsets.all(20), children: [
        bar,
        const SizedBox(height: 40),
        Center(child: Text('Nobody in this session has ${study.minTrials} or more trials in both conditions.')),
      ]);
    }
    final scalp = PooledScalp.compute(people, _cmp.a, _cmp.b, _part.startMs, _part.endMs);
    final labels = scalp?.labels ?? people.first.first.labels;
    final a = _grand(people, _cmp.a), b = _grand(people, _cmp.b);
    final times = people.first.first.timesMs;
    final difference = a == null || b == null
        ? null
        : [for (var i = 0; i < math.min(a.mean.length, b.mean.length); i++) b.mean[i] - a.mean[i]];
    final traces = [
      if (a != null) ErpTrace(_cmp.a, a.mean, const Color(0xFF475569), sem: a.sem, dashed: true),
      if (b != null) ErpTrace(_cmp.b, b.mean, const Color(0xFF0F766E), sem: b.sem),
      if (difference != null) ErpTrace('Difference', difference, const Color(0xFFBE123C), width: 1.4),
    ];
    final channels = {for (final c in _part.channels) c.toLowerCase()};
    final known = labels.where((l) => channels.contains(l.toLowerCase())).toList();

    Widget card(Widget child) => Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(8)),
        child: child);
    const heading = TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: Colors.black);
    const small = TextStyle(fontSize: 12, color: Color(0xFF475569));

    final waves = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (sideBySide && bothVersions) ...[_versions(kept, card), const SizedBox(height: 10)],
      SizedBox(
        height: 330,
        child: card(traces.isEmpty
            ? const Center(child: Text('Choose at least one electrode', style: TextStyle(color: Colors.black54)))
            : ErpWavePlot(
                key: const ValueKey('group-window-plot'),
                title: 'Average of ${people.length} participants, all groups together: ${known.join(', ')}',
                timesMs: times,
                traces: traces,
                window: (_part.startMs, _part.endMs),
                onWindow: _setWindow,
              )),
      ),
      const SizedBox(height: 10),
      Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        _Field('Name', _part.name, (v) => edited(() => _part.name = v), width: 120),
        _Field('From', _num(_part.startMs), (v) {
          final t = double.tryParse(v);
          edited(() {
            if (t != null && t >= current.epochStart && t < _part.endMs) _part.startMs = t;
          });
        }, key: const ValueKey('window-from'), width: 90, suffix: 'ms'),
        _Field('To', _num(_part.endMs), (v) {
          final t = double.tryParse(v);
          edited(() {
            if (t != null && t <= current.epochEnd && t > _part.startMs) _part.endMs = t;
          });
        }, key: const ValueKey('window-to'), width: 90, suffix: 'ms'),
        Text('Drag the amber band, or type.', style: muted),
      ]),
    ]);

    final picker = card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(child: Text('Channels averaged together: ${known.length}', style: heading)),
        TextButton(
          onPressed: known.isEmpty ? null : () => edited(() => _part.channels = []),
          child: const Text('Clear'),
        ),
      ]),
      Center(
        child: ElectrodePicker(
          labels: labels,
          chosen: _part.channels.toSet(),
          onToggle: (l) => edited(() {
            final had = _part.channels.any((c) => c.toLowerCase() == l.toLowerCase());
            _part.channels = [
              for (final c in _part.channels) if (c.toLowerCase() != l.toLowerCase()) c,
              if (!had) l,
            ];
          }),
        ),
      ),
    ]));

    return ListView(padding: const EdgeInsets.all(20), children: [
      bar,
      const SizedBox(height: 12),
      LayoutBuilder(
        builder: (context, box) => box.maxWidth < 1000
            ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [waves, const SizedBox(height: 12), picker])
            : Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: waves),
                const SizedBox(width: 12),
                SizedBox(width: 416, child: picker),
              ]),
      ),
      if (scalp != null) ...[
        const SizedBox(height: 14),
        card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Scalp in this window, ${_part.startMs.round()} to ${_part.endMs.round()} ms', style: heading),
          const SizedBox(height: 8),
          Wrap(spacing: 18, runSpacing: 10, children: [
            for (final (t, v) in [(_cmp.a, scalp.a), (_cmp.b, scalp.b)])
              ScalpMap(title: t, labels: labels, values: v, limit: mapLimit([scalp.a, scalp.b]), size: 190),
            ScalpMap(
              key: const ValueKey('group-window-difference'),
              title: 'Difference: ${_cmp.b} minus ${_cmp.a}',
              labels: labels,
              values: scalp.difference,
              limit: mapLimit([scalp.difference]),
              significant: [for (final q in scalp.q) q < .05],
              size: 190,
            ),
          ]),
          const SizedBox(height: 4),
          Text(
              'Red positive, blue negative. Full colour at ${mapLimit([scalp.a, scalp.b]).toStringAsFixed(1)} µV for the conditions and '
              '${mapLimit([scalp.difference]).toStringAsFixed(1)} µV for the difference. '
              'Ringed: ${scalp.q.where((q) => q < .05).length} of ${labels.length} electrodes with a difference between conditions '
              '(paired t test over all ${scalp.n} participants, FDR q < .05).',
              style: small),
        ])),
        const SizedBox(height: 14),
        card(_timeStrip(people, labels, heading, small)),
      ],
      const SizedBox(height: 12),
      Text('Groups are not shown in this step on purpose. Fix the window and channels here, then open the results.', style: muted),
    ]);
  }

  /// Both versions over each other, same participants, same trials.
  Widget _versions(Iterable<StudyRecording> kept, Widget Function(Widget) card) {
    final was = study.corrected;
    // Only people who have both, so that the two lines differ by the correction alone.
    final rows = kept.where((r) => averages[r.id]?.corrected != null).toList();
    List<List<ErpAverage>> of(bool corrected) {
      study.corrected = corrected;
      final out = _people(rows);
      study.corrected = was;
      return out;
    }

    final plain = of(false), corrected = of(true);
    if (plain.isEmpty) return const SizedBox.shrink();
    List<double>? wave(List<List<ErpAverage>> p, int k) {
      final a = _grand(p, _cmp.a)?.mean, b = _grand(p, _cmp.b)?.mean;
      if (a == null || b == null) return null;
      return k == 0 ? a : k == 1 ? b : [for (var i = 0; i < a.length; i++) b[i] - a[i]];
    }

    final panels = [
      for (final (k, name) in [_cmp.a, _cmp.b, 'Difference'].indexed)
        (
          name,
          [
            if (wave(plain, k) case final v?) ErpTrace('Plain', v, const Color(0xFF94A3B8), dashed: true),
            if (wave(corrected, k) case final v?) ErpTrace('Corrected', v, const Color(0xFF7E22CE)),
          ],
        ),
    ];
    final range = voltageRange(panels.expand((p) => p.$2));
    return Row(key: const ValueKey('group-versions-plot'), children: [
      for (final (i, p) in panels.indexed) ...[
        if (i > 0) const SizedBox(width: 8),
        Expanded(
          child: SizedBox(
            height: 220,
            child: card(ErpWavePlot(
              title: p.$1,
              timesMs: plain.first.first.timesMs,
              traces: p.$2,
              window: (_part.startMs, _part.endMs),
              range: range,
            )),
          ),
        ),
      ],
    ]);
  }

  /// Difference maps through the trial; one click takes over that time.
  Widget _timeStrip(List<List<ErpAverage>> people, List<String> labels, TextStyle heading, TextStyle small) {
    final last = people.expand((p) => p).map((a) => a.timesMs.last).reduce(math.min);
    final width = last - current.baseEnd <= 1000 ? 50.0 : 100.0;
    final key = '$session|${study.corrected}|${_cmp.name}|${_cmp.a}|${_cmp.b}|$builtWith|${current.baseEnd}|${study.minTrials}|'
        '${[for (final r in study.rows) if (r.session == session && r.excluded) r.id]}';
    if (key != stripKey) {
      stripKey = key;
      strip = [
        for (var t = math.max(current.baseEnd, people.first.first.timesMs.first); t + width <= last + 1; t += width)
          if (PooledScalp.compute(people, _cmp.a, _cmp.b, t, t + width) case final s?) ((t, t + width), s.difference),
      ];
    }
    final limit = mapLimit(strip.map((s) => s.$2));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Difference through the trial. Click a map to use its time.', style: heading),
      const SizedBox(height: 8),
      Wrap(spacing: 6, runSpacing: 8, children: [
        for (final s in strip)
          ScalpMap(
            key: ValueKey('strip-${s.$1.$1.round()}'),
            title: '${s.$1.$1.round()} to ${s.$1.$2.round()}',
            labels: labels,
            values: s.$2,
            limit: limit,
            size: 92,
            small: true,
            chosen: s.$1.$1 < _part.endMs - 1 && s.$1.$2 > _part.startMs + 1,
            onTap: () => _setWindow(s.$1.$1, s.$1.$2, true),
          ),
      ]),
      Text('Times in ms. Full colour at ${limit.toStringAsFixed(1)} µV.', style: small),
    ]);
  }
}

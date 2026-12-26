part of 'group_compare_view.dart';

List<double> _doubles(dynamic v) => [for (final x in v as List? ?? const []) (x as num).toDouble()];
String _p(dynamic v) {
  if (v is! num) return '';
  return v < .001 ? '< .001' : v.toStringAsFixed(3).replaceFirst('0.', '.');
}

String _minus(double v, [int digits = 2]) => v.toStringAsFixed(digits).replaceFirst('-', '−');

extension _Results on _ErpGroupCompareViewState {
  Widget _resultsStep(ColorScheme scheme) {
    final data = (results?['sessions'] as List?)?.cast<Map>().where((s) => s['name'] == session).firstOrNull;
    final left = study.rows.where((r) => r.excluded).length;
    final levels = (results?['across_sessions'] as List? ?? const []).cast<Map>();
    final across = acrossLevels && levels.isNotEmpty;
    final picker = Wrap(spacing: 14, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
      if (!across) sessionPicker(),
      if (!across && data != null) _measurePicker(),
      versionPicker(),
      if (study.groupNames.length > 2)
        for (final n in study.groupNames)
          FilterChip(
            label: Text(n),
            selected: study.groups.contains(n),
            onSelected: (on) async {
              if (!on && study.groups.length == 1) return;
              edited(() => on ? study.groups.add(n) : study.groups.remove(n));
              await compare();
            },
          ),
      if (levels.isNotEmpty)
        FilterChip(
          key: const ValueKey('group-across'),
          label: const Text('Compare sessions'),
          selected: acrossLevels,
          onSelected: (v) => update(() => acrossLevels = v),
        ),
      OutlinedButton(
        key: const ValueKey('group-change-window'),
        onPressed: () => go(3),
        child: const Text('Change window or channels'),
      ),
      FilledButton.icon(
        key: const ValueKey('group-save-results'),
        icon: const Icon(Icons.save_alt, size: 18),
        label: const Text('Save report and tables'),
        onPressed: saveResults,
      ),
      if (Directory(study.resultsFolder).existsSync())
        TextButton(
          onPressed: () => _reveal('${study.resultsFolder}${Platform.pathSeparator}Report.html'),
          child: const Text('Open report'),
        ),
    ]);
    if (across) {
      return ListView(padding: const EdgeInsets.all(20), children: [
        picker,
        const SizedBox(height: 12),
        Text('Later minus earlier session. Only participants recorded in both enter a test. '
            'A comparison appears here when it has the same name, conditions and measurement in several sessions.',
            style: TextStyle(color: scheme.onSurfaceVariant)),
        for (final l in levels) ..._levelBlock(l, scheme),
      ]);
    }
    if (data == null) {
      return ListView(padding: const EdgeInsets.all(20), children: [
        picker,
        const SizedBox(height: 40),
        const Center(child: Text('No included participants in this session.')),
      ]);
    }
    final cmp = (data['comparisons'] as List)[comparison.clamp(0, (data['comparisons'] as List).length - 1)] as Map;
    final parts = cmp['components'] as List? ?? const [];
    final part = parts.isEmpty ? null : parts[component.clamp(0, parts.length - 1)] as Map;
    final few = [for (final p in cmp['too_few_trials'] as List? ?? const []) '${p['subject']}'];
    // Keeps the place on the page while statistics run.
    return ListView(key: const PageStorageKey('group-results'), padding: const EdgeInsets.all(20), children: [
      picker,
      const SizedBox(height: 12),
      Text(
        [
          if (left > 0) '$left recording${left == 1 ? '' : 's'} excluded in review.' else 'Nobody was excluded in review.',
          if (few.isNotEmpty) 'Not in this comparison, fewer than ${study.minTrials} trials in a condition: ${few.join(', ')}.',
        ].join(' '),
        style: TextStyle(color: scheme.onSurfaceVariant),
      ),
      const SizedBox(height: 12),
      if (part == null || part['error'] != null)
        Text('${cmp['error'] ?? part?['error'] ?? 'No measurement to show.'}')
      else ...[
        _resultPlots(data, cmp, part),
        const SizedBox(height: 12),
        _scalpRow(data, cmp, part),
        const SizedBox(height: 16),
        _testTable(part, scheme),
        ..._bothVersions(part, scheme),
        const SizedBox(height: 20),
        _clusterList(cmp, scheme),
      ],
    ]);
  }

  List<Widget> _levelBlock(Map l, ColorScheme scheme) {
    final groups = (l['groups'] as List).cast<Map>();
    return [
      const SizedBox(height: 24),
      Text('${l['comparison']}, ${l['name']}: ${l['b']} minus ${l['a']}',
          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
      const SizedBox(height: 8),
      Align(
        alignment: Alignment.centerLeft,
        child: Container(
          width: 520,
          height: 280,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(8)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Mean difference ± standard error (µV)', style: TextStyle(fontSize: 13, color: Colors.black)),
            Wrap(spacing: 14, children: [
              for (var g = 0; g < groups.length; g++)
                Text('${groups[g]['group']}', style: TextStyle(color: groupColor(g), fontWeight: FontWeight.w600)),
            ]),
            Expanded(
              child: LevelPlot(
                levels: [for (final s in l['sessions'] as List) '$s'],
                groups: [
                  for (final g in groups)
                    (
                      '${g['group']}',
                      [
                        for (final v in (g['levels'] as List).cast<Map>())
                          v['difference'] == null
                              ? null
                              : ((v['difference'] as num).toDouble(), (v['difference_sem'] as num).toDouble()),
                      ],
                    ),
                ],
              ),
            ),
          ]),
        ),
      ),
      const SizedBox(height: 8),
      _testTable(l, scheme, 'Change between sessions'),
    ];
  }

  Widget _resultPlots(Map data, Map cmp, Map part) {
    final times = _doubles(data['times_ms']);
    final window = _doubles(part['window_ms']);
    final groups = (part['groups'] as List).cast<Map>().where((g) => g['n'] as int > 0).toList();
    ErpTrace trace(Map g, String key, String label, Color c, {bool dashed = false}) =>
        ErpTrace(label, _doubles(g[key]['mean']), c, sem: _doubles(g[key]['sem']), dashed: dashed);
    final panels = <(String, List<ErpTrace>)>[
      for (var i = 0; i < groups.length; i++)
        (
          '${groups[i]['group']} (n = ${groups[i]['n']})',
          [
            trace(groups[i], 'a', '${cmp['a']}', groupColor(i), dashed: true),
            trace(groups[i], 'b', '${cmp['b']}', groupColor(i)),
          ],
        ),
      (
        'Difference: ${cmp['b']} minus ${cmp['a']}',
        [for (var i = 0; i < groups.length; i++) trace(groups[i], 'difference', '${groups[i]['group']}', groupColor(i))],
      ),
    ];
    final range = voltageRange(panels.expand((p) => p.$2));
    Widget frame(Widget child) => Container(
          height: 300,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(8)),
          child: child,
        );
    return LayoutBuilder(builder: (context, box) {
      final cols = box.maxWidth > 1250 ? 4 : box.maxWidth > 700 ? 2 : 1;
      final w = (box.maxWidth - 12 * (cols - 1)) / cols;
      return Wrap(spacing: 12, runSpacing: 12, children: [
        for (final p in panels)
          SizedBox(
            width: w,
            child: frame(ErpWavePlot(timesMs: times, traces: p.$2, title: p.$1, window: (window[0], window[1]), range: range)),
          ),
        SizedBox(
          width: w,
          child: frame(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Each participant: difference in the window (µV)',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: Colors.black)),
            Expanded(
              child: GroupDotPlot(groups: [
                for (final g in groups)
                  (
                    '${g['group']}',
                    [for (final p in g['participants'] as List) ('${p['subject']}', (p['difference'] as num).toDouble())],
                  ),
              ]),
            ),
          ])),
        ),
      ]);
    });
  }

  /// The measured window at every electrode: the effect in each group, then between groups.
  Widget _scalpRow(Map data, Map cmp, Map part) {
    final maps = (part['scalp'] as List? ?? const []).cast<Map>();
    if (maps.isEmpty) return const SizedBox.shrink();
    final labels = [for (final l in data['labels'] as List) '$l'];
    final limit = mapLimit([for (final m in maps) _doubles(m['mean'])]);
    final w = _doubles(part['window_ms']);
    final chosen = [for (final m in maps) (m['q'] as List).where((q) => q is num && q < .05).length];
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(8)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${cmp['b']} minus ${cmp['a']} over the scalp, ${w[0].round()} to ${w[1].round()} ms',
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: Colors.black)),
        const SizedBox(height: 8),
        Wrap(spacing: 18, runSpacing: 10, children: [
          for (final (i, m) in maps.indexed)
            Column(children: [
              ScalpMap(
                title: '${m['name']}',
                labels: labels,
                values: _doubles(m['mean']),
                limit: limit,
                significant: [for (final q in m['q'] as List) q is num && q < .05],
                size: 180,
              ),
              Text(chosen[i] == 0 ? 'No significant electrode' : '${chosen[i]} significant',
                  style: const TextStyle(fontSize: 12, color: Color(0xFF475569))),
            ]),
        ]),
        const SizedBox(height: 6),
        Text('Red positive, blue negative, full colour at ${limit.toStringAsFixed(1)} µV. '
            'Ringed electrodes: FDR q < .05, corrected for the number of electrodes in that map.',
            style: const TextStyle(fontSize: 12, color: Color(0xFF475569))),
      ]),
    );
  }

  Widget _testTable(Map part, ColorScheme scheme, [String title = 'Mean amplitude in the window']) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          headingRowHeight: 40,
          dataRowMinHeight: 36,
          dataRowMaxHeight: 40,
          columns: [
            DataColumn(label: Text(title)),
            const DataColumn(label: Text('Difference (µV)'), numeric: true),
            const DataColumn(label: Text('95% CI'), numeric: true),
            const DataColumn(label: Text('Statistic (df)'), numeric: true),
            const DataColumn(label: Text('p'), numeric: true),
            const DataColumn(label: Text('FDR q'), numeric: true),
            const DataColumn(label: Text('Effect size'), numeric: true),
          ],
          rows: [
            for (final t in (part['tests'] as List).cast<Map>())
              DataRow(cells: [
                DataCell(Text('${t['test']}',
                    style: TextStyle(fontWeight: (t['q'] as num? ?? 1) < .05 ? FontWeight.w700 : null))),
                if (t['error'] != null) ...[
                  DataCell(Text('${t['error']}')),
                  for (var i = 0; i < 5; i++) const DataCell(Text('')),
                ] else if (t['f'] != null) ...[
                  const DataCell(Text('')),
                  const DataCell(Text('')),
                  DataCell(Text('F = ${(t['f'] as num).toStringAsFixed(2)} (${(t['df1'] as num).round()}, ${(t['df'] as num).toStringAsFixed(1)})')),
                  DataCell(Text(_p(t['p']))),
                  DataCell(Text(_p(t['q']))),
                  const DataCell(Text('')),
                ] else ...[
                  DataCell(Text(_minus((t['estimate'] as num).toDouble()))),
                  DataCell(Text('${_minus((t['ci_low'] as num).toDouble())} to ${_minus((t['ci_high'] as num).toDouble())}')),
                  DataCell(Text('t = ${_minus((t['t'] as num).toDouble())} (${(t['df'] as num).toStringAsFixed(1)})')),
                  DataCell(Text(_p(t['p']))),
                  DataCell(Text(_p(t['q']))),
                  DataCell(Text('${t['effect_name']} = ${_minus((t['effect'] as num).toDouble())}')),
                ],
              ]),
          ],
        ),
      );

  /// The same tests with plain and with corrected averages, side by side.
  List<Widget> _bothVersions(Map part, ColorScheme scheme) {
    if (!bothVersions) return const [];
    final muted = TextStyle(color: scheme.onSurfaceVariant);
    if (otherResults == null || otherResultsFor != _compareKey(!study.corrected)) {
      return [
        const SizedBox(height: 10),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton(
            key: const ValueKey('group-compare-versions'),
            onPressed: () async {
              // Compute the other version, then come back to the one in view.
              study.corrected = !study.corrected;
              final ok = await compare();
              study.corrected = !study.corrected;
              if (ok) await compare();
              update(() {});
            },
            child: const Text('Compare plain and corrected results'),
          ),
        ),
      ];
    }
    Map? twin() {
      final d = (otherResults!['sessions'] as List).cast<Map>().where((s) => s['name'] == session).firstOrNull;
      final c = (d?['comparisons'] as List? ?? const []).cast<Map>().where((c) => c['name'] == _cmp.name).firstOrNull;
      return (c?['components'] as List? ?? const []).cast<Map>().where((k) => k['name'] == part['name']).firstOrNull;
    }

    final other = twin();
    if (other == null || other['error'] != null) return const [];
    final plain = (study.corrected ? other : part)['tests'] as List, corrected = (study.corrected ? part : other)['tests'] as List;
    DataCell value(Map? t, String k) => DataCell(Text(t == null || t['error'] != null
        ? ''
        : k == 'q'
            ? _p(t['q'])
            : t['f'] != null
                ? 'F = ${(t['f'] as num).toStringAsFixed(2)}'
                : _minus((t['estimate'] as num).toDouble())));
    return [
      const SizedBox(height: 20),
      const Text('Plain and overlap-corrected side by side', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          key: const ValueKey('group-versions-table'),
          headingRowHeight: 40,
          dataRowMinHeight: 32,
          dataRowMaxHeight: 36,
          columns: const [
            DataColumn(label: Text('Mean amplitude in the window')),
            DataColumn(label: Text('Plain (µV)'), numeric: true),
            DataColumn(label: Text('Plain q'), numeric: true),
            DataColumn(label: Text('Corrected (µV)'), numeric: true),
            DataColumn(label: Text('Corrected q'), numeric: true),
          ],
          rows: [
            for (final t in plain.cast<Map>())
              () {
                final u = corrected.cast<Map>().where((x) => x['test'] == t['test']).firstOrNull;
                return DataRow(cells: [
                  DataCell(Text('${t['test']}')),
                  value(t, 'v'),
                  value(t, 'q'),
                  value(u, 'v'),
                  value(u, 'q'),
                ]);
              }(),
          ],
        ),
      ),
      Text('A difference that only appears without correction may come from the key press or another event, '
          'for example when one group answers faster.', style: muted),
    ];
  }

  Widget _clusterList(Map cmp, ColorScheme scheme) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Whole scalp, all time points (cluster permutation)',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
          const SizedBox(height: 6),
          for (final t in (cmp['clusters'] as List).cast<Map>())
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text('${t['test']}: ${_clusterText(t)}'),
            ),
          Text('A cluster supports a difference somewhere in the trial, not its exact start, end or electrodes.',
              style: TextStyle(color: scheme.onSurfaceVariant)),
        ],
      );

  String _clusterText(Map t) {
    if (t['error'] != null) return '${t['error']}';
    final all = (t['clusters'] as List).cast<Map>();
    final sig = all.where((c) => (c['p'] as num) < .05);
    if (sig.isEmpty) {
      return 'no significant cluster${all.isEmpty ? '' : ' (smallest p = ${_p(all.first['p'])})'}';
    }
    return sig.map((c) {
      final ch = c['channels'] as List;
      return '${c['direction']}, about ${(c['start_ms'] as num).round()} to ${(c['end_ms'] as num).round()} ms, '
          '${ch.length} electrodes (${ch.take(5).join(', ')}${ch.length > 5 ? '…' : ''}), p = ${_p(c['p'])}';
    }).join('; ');
  }

  Future<void> saveResults() async {
    final ok = await work('Writing the report', () async {
      for (final c in [study.corrected, if (bothVersions) !study.corrected]) {
        await engine.compare(study, output: study.resultsFolderOf(c), corrected: c);
        // Exclusions are a choice, so readers need to see the result without them.
        if (study.rows.any((r) => r.excluded)) {
          await engine.compare(study, output: study.resultsFolderOf(c, everyone: true), everyone: true, corrected: c);
        }
      }

      await study.save();
    });
    if (ok && mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        content: Text('Saved in ${study.folder}'),
        action: SnackBarAction(
          label: 'Open report',
          onPressed: () => _reveal('${study.resultsFolder}${Platform.pathSeparator}Report.html'),
        ),
      ));
    }
  }

  void _reveal(String path) {
    final (cmd, args) = Platform.isMacOS
        ? ('open', [path])
        : Platform.isWindows
            ? ('explorer', [path])
            : ('xdg-open', [path]);
    unawaited(Process.run(cmd, args).then((_) {}, onError: (Object e) {
      update(() => error = 'Could not open $path');
    }));
  }
}

part of 'group_compare_view.dart';

Widget _panel(BuildContext context, {required Widget child}) => Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(10),
      ),
      child: child,
    );

/// Text box that commits when editing ends and follows outside changes.
class _Field extends StatefulWidget {
  const _Field(this.label, this.value, this.onChanged,
      {super.key, this.width = 120, this.suffix, this.hint});
  final String label, value;
  final ValueChanged<String> onChanged;
  final double? width;
  final String? suffix, hint;
  @override
  State<_Field> createState() => _FieldState();
}

class _FieldState extends State<_Field> {
  late final controller = TextEditingController(text: widget.value);
  final focus = FocusNode();
  @override
  void initState() {
    super.initState();
    focus.addListener(() {
      if (!focus.hasFocus) commit();
    });
  }

  void commit() {
    if (controller.text != widget.value) widget.onChanged(controller.text.trim());
  }

  @override
  void didUpdateWidget(_Field old) {
    super.didUpdateWidget(old);
    if (!focus.hasFocus && controller.text != widget.value) controller.text = widget.value;
  }

  @override
  void dispose() {
    controller.dispose();
    focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
        width: widget.width,
        child: TextField(
          controller: controller,
          focusNode: focus,
          onSubmitted: (_) => commit(),
          onTapOutside: (_) => focus.unfocus(),
          decoration: InputDecoration(
            labelText: widget.label,
            hintText: widget.hint,
            suffixText: widget.suffix,
            isDense: true,
          ),
        ),
      );
}

String _num(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : '$v';

extension _Steps on _ErpGroupCompareViewState {
  // ── Step 1 ─────────────────────────────────────────────────────────────

  Widget _recordingsStep(ColorScheme scheme) {
    final folders = <String, List<StudyRecording>>{};
    final card = study.cards();
    for (final r in study.recordings) {
      folders.putIfAbsent(card[r]!, () => []).add(r);
    }
    return ListView(padding: const EdgeInsets.all(20), children: [
      Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        FilledButton.tonalIcon(
          key: const ValueKey('group-add-folder'),
          onPressed: () async {
            final path = await FilePicker.getDirectoryPath(dialogTitle: 'Folder with one group\'s recordings');
            if (path != null) {
              await addFolder(path);
              edited();
            }
          },
          icon: const Icon(Icons.create_new_folder_outlined, size: 18),
          label: const Text('Add folder'),
        ),
        OutlinedButton(
          onPressed: () async {
            final f = await FilePicker.pickFiles(
              dialogTitle: 'Open a saved group study',
              type: FileType.custom,
              allowedExtensions: ['ccsgroup'],
            );
            final path = f?.files.single.path;
            if (path != null) await openStudy(path);
          },
          child: const Text('Open saved study'),
        ),
        if (study.recordings.isNotEmpty)
          OutlinedButton(
            key: const ValueKey('group-new'),
            onPressed: () => update(() {
              _load(GroupStudy());
              session = '';
              note = 'New study. The previous one stays saved in its folder.';
            }),
            child: const Text('New study'),
          ),
        if (study.recordings.isNotEmpty)
          OutlinedButton(
            key: const ValueKey('group-from-sheet'),
            onPressed: _groupsFromSheet,
            child: const Text('Groups from a spreadsheet'),
          ),
        if (study.folder.isNotEmpty)
          TextButton.icon(
            icon: const Icon(Icons.folder_outlined, size: 18),
            label: Text('Study saved in ${study.folder}', overflow: TextOverflow.ellipsis),
            onPressed: () async {
              final p = await FilePicker.getDirectoryPath(dialogTitle: 'Where to keep the study and its results');
              if (p != null) edited(() => study.folder = p);
            },
          ),
      ]),
      const SizedBox(height: 16),
      if (folders.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 40),
          child: Text(
            'One folder per group, one per group and session, or everything in one folder all work.\n'
            'So do BIDS datasets, a single group, and more than two groups.\n'
            'BrainVision, Neuroscan, EDF, BDF, FIF, XDF and CCSEEG recordings work, raw or already epoched.\n'
            'So do the condition averages (.ccserp) of an earlier analysis.\n\n'
            'Participants and sessions are read from the file names. You can correct them, '
            'and take groups from a spreadsheet.',
            textAlign: TextAlign.center,
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
        )
      else
        _countTable(scheme),
      for (final e in folders.entries) _folderCard(e.key, e.value, scheme),
    ]);
  }

  Widget _countTable(ColorScheme scheme) {
    final groups = study.groupNames, sessions = study.sessionNames;
    if (study.used.isEmpty) return const SizedBox.shrink();
    final loose = study.used.any((r) => r.group.isEmpty);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Align(
        alignment: Alignment.centerLeft,
        child: SingleChildScrollView(scrollDirection: Axis.horizontal, child: DataTable(
          headingRowHeight: 36,
          dataRowMinHeight: 32,
          dataRowMaxHeight: 32,
          columns: [
            const DataColumn(label: Text('Participants')),
            for (final s in sessions) DataColumn(label: Text(s), numeric: true),
          ],
          rows: [
            for (final g in [...groups, if (loose) ''])
              DataRow(cells: [
                DataCell(Text(g.isEmpty ? 'No group yet' : g)),
                for (final s in sessions)
                  DataCell(Text('${study.used.where((r) => r.group == g && r.session == s).map((r) => r.subject).toSet().length}')),
              ]),
          ],
        )),
      ),
    );
  }

  Widget _folderCard(String folder, List<StudyRecording> all, ColorScheme scheme) {
    // Versions that are not used only matter when someone looks for them.
    final others = all.where((r) => r.superseded && !r.use).toList();
    final rows = others.length == all.length ? all : all.where((r) => !others.contains(r)).toList();
    String common(String Function(StudyRecording) f) {
      final v = rows.map(f).toSet();
      return v.length == 1 ? v.first : '';
    }

    void rename(void Function(StudyRecording) f) => edited(() {
          all.forEach(f);
          study.syncSessions();
          if (!study.analysisNames.contains(session)) session = study.sessionNames.firstOrNull ?? '';
        });
    final open = openFolders.contains(folder);
    final mixed = {for (final r in rows) '${r.group}\u0000${r.session}'}.length > 1;
    final apart = mixed || perRecording.contains(folder);
    final parts = folder.split(RegExp(r'[\\/]'));
    return _panel(
      context,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(spacing: 12, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
          SizedBox(
            width: 330,
            child: Tooltip(
              message: folder,
              child: Text(parts.last, style: const TextStyle(fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis),
            ),
          ),
          _Field('Group', common((r) => r.group), (v) => rename((r) => r.group = v),
              key: ValueKey('group-of-$folder'), hint: mixed ? 'Several' : 'e.g. Patients'),
          _Field('Session or level', common((r) => r.session), (v) => rename((r) => r.session = v.isEmpty ? 'All' : v), width: 160, hint: mixed ? 'Several' : null),
          Text('${rows.where((r) => r.use).length} of ${rows.length} recordings'),
          IconButton(
            tooltip: 'Remove this folder from the study',
            icon: const Icon(Icons.close, size: 18),
            onPressed: () => edited(() {
              study.recordings.removeWhere(all.contains);
              study.syncSessions();
            }),
          ),
        ]),
        if (others.isNotEmpty)
          Text(
            '${others.length} other version${others.length == 1 ? '' : 's'} of these recordings '
            '${others.length == 1 ? 'is' : 'are'} here and not used, such as the raw file next to a cleaned one.',
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
        Wrap(spacing: 4, children: [
          TextButton.icon(
            key: ValueKey('group-open-$folder'),
            icon: Icon(open ? Icons.expand_less : Icons.expand_more, size: 20),
            label: Text(open ? 'Hide recordings' : 'Show all ${all.length} recordings'),
            onPressed: () => update(() => open ? openFolders.remove(folder) : openFolders.add(folder)),
          ),
          if (rows.any((r) => r.parts.length > 1))
            TextButton(
              key: ValueKey('group-names-$folder'),
              onPressed: () => _namesFromFiles(all),
              child: const Text('Names from file names'),
            ),
          if (!mixed)
            TextButton(
              onPressed: () => update(() {
                apart ? perRecording.remove(folder) : perRecording.add(folder);
                if (!apart) openFolders.add(folder);
              }),
              child: Text(apart ? 'Set group for the whole folder' : 'Set group per recording'),
            ),
        ]),
        for (final r in rows.where((r) => r.issue != null || r.note != null)) _recordingRow(r, scheme, apart),
        if (open)
          for (final r in [...rows, if (rows.length < all.length) ...others].where((r) => r.issue == null && r.note == null)) _recordingRow(r, scheme, apart),
      ]),
    );
  }

  Widget _recordingRow(StudyRecording r, ColorScheme scheme, bool apart) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(children: [
          Checkbox(
            value: r.use,
            onChanged: r.issue != null
                ? null
                : (v) => edited(() {
                      r.use = v ?? false;
                      study.noteRepeats();
                      study.syncSessions();
                    }),
          ),
          _Field('Participant', r.subject, (v) => edited(() => r.subject = v), width: 170),
          const SizedBox(width: 12),
          if (apart) ...[
            _Field('Group', r.group, (v) => edited(() {
                  r.group = v;
                  study.syncSessions();
                }), width: 110),
            const SizedBox(width: 8),
            _Field('Session', r.session, (v) => edited(() {
                  r.session = v.isEmpty ? 'All' : v;
                  study.syncSessions();
                  if (!study.analysisNames.contains(session)) session = study.sessionNames.firstOrNull ?? '';
                }), width: 100),
            const SizedBox(width: 12),
          ],
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(r.name, overflow: TextOverflow.ellipsis),
              if (r.issue != null || r.note != null)
                Text(r.issue ?? r.note!,
                    style: TextStyle(fontSize: 12.5, color: CcsTheme.resolve(const Color(0xFFB45309))))
              else if (r.superseded)
                Text('Another version of this recording is used',
                    style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
            ]),
          ),
          if (r.name.toLowerCase().endsWith('.vhdr') && (r.issue != null || r.markerPath.isNotEmpty))
            TextButton(
              onPressed: () async {
                final f = await FilePicker.pickFiles(
                  dialogTitle: 'Marker file for ${r.name}',
                  type: FileType.custom,
                  allowedExtensions: ['vmrk'],
                );
                final path = f?.files.single.path;
                if (path == null) return;
                r.markerPath = path;
                await work('Reading markers', () async => study.addScan(await engine.scan(recordings: [r])));
                edited();
              },
              child: Text(r.markerPath.isEmpty ? 'Choose marker file' : 'Change marker file'),
            ),
          SizedBox(
            width: 84,
            child: Text(
              r.averaged ? 'Averaged' : r.epoched ? 'Epoched' : r.minutes == null ? '' : '${r.minutes!.toStringAsFixed(1)} min',
              textAlign: TextAlign.right,
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          ),
        ]),
      );

  // ── Step 2 ─────────────────────────────────────────────────────────────

  Widget _conditionsStep(ColorScheme scheme) {
    if (draft != null) return _draftPage(scheme);
    final s = current;
    final codes = study.eventCodes(s.name);
    final channels = study.used.any((r) => r.epoched);
    return ListView(padding: const EdgeInsets.all(20), children: [
      Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        sessionPicker(),
        PopupMenuButton<Object>(
          key: const ValueKey('group-templates'),
          tooltip: 'Start from a template',
          onSelected: (v) async {
            try {
              String? text;
              if (v is String) {
                text = await rootBundle.loadString(v);
              } else if (v is File) {
                text = await v.readAsString();
              } else {
                final f = await FilePicker.pickFiles(
                    dialogTitle: 'Template or saved study',
                    type: FileType.custom,
                    allowedExtensions: ['ccsprotocol', 'ccsgroup', 'json']);
                final path = f?.files.single.path;
                if (path != null) text = await File(path).readAsString();
              }
              if (text != null) await loadProtocol(jsonDecode(text) as Map<String, dynamic>);
            } catch (_) {
              update(() => error = 'That file could not be read as a template.');
            }
          },
          itemBuilder: (_) {
            final mine = templates.saved();
            return [
              for (final e in StudyTemplates.builtIn.entries) PopupMenuItem(value: e.value, child: Text(e.key)),
              if (mine.isNotEmpty) const PopupMenuDivider(),
              for (final e in mine.entries) PopupMenuItem(value: e.value, child: Text(e.key)),
              const PopupMenuDivider(),
              const PopupMenuItem(value: true, child: Text('From a file…')),
            ];
          },
          child: const Padding(
            padding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.file_open_outlined, size: 18),
              SizedBox(width: 6),
              Text('Use a template'),
            ]),
          ),
        ),
        if (study.canCorrect) _logsButton(),
        TextButton(
          key: const ValueKey('group-save-template'),
          onPressed: _saveTemplate,
          child: const Text('Save as template'),
        ),
        if (s.from.isEmpty)
          Tooltip(
            message: 'Uses these recordings a second time with other trial timing, for example around the key press.',
            child: TextButton(
              key: const ValueKey('group-add-analysis'),
              onPressed: () => edited(() => session = study.addAnalysis(s.name).name),
              child: const Text('Add response analysis'),
            ),
          )
        else
          TextButton(
            onPressed: () => edited(() {
              study.sessions.remove(s);
              session = s.from;
              comparison = component = 0;
            }),
            child: const Text('Remove this analysis'),
          ),
      ]),
      if (s.from.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            'The ${s.from} recordings again, with their own trial timing. Key presses come from the EEG markers or '
            'from the E-Prime log beside each recording: PRESS and the key, CORRECT, WRONG.',
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
        ),
      if (s.eprime.isNotEmpty) ...[
        const SizedBox(height: 8),
        () {
          final others = study.otherPrograms(s);
          final known = study.used.any((r) => r.experiment.isNotEmpty);
          return others.isEmpty
              ? Text(
                  'Codes and delays below belong to the E-Prime program ${s.eprime}.'
                  '${known ? '' : ' No log beside these recordings shows which program they used, so make sure it is the same.'}',
                  key: const ValueKey('group-program'),
                  style: TextStyle(color: scheme.onSurfaceVariant))
              : Text(
                  'These settings are for the E-Prime program ${s.eprime}, but '
                  '${others.entries.map((e) => '${e.value} recordings come from ${e.key}').join(' and ')}. '
                  'Codes and timing may differ: use "Create from E-Prime logs".',
                  key: const ValueKey('group-program'),
                  style: TextStyle(color: CcsTheme.resolve(const Color(0xFFB45309)), fontWeight: FontWeight.w600));
        }(),
      ],
      const SizedBox(height: 16),
      _panel(context, child: _conditionList(s, codes, scheme)),
      _panel(context, child: _comparisonList(s, scheme)),
      _panel(context, child: _timing(s)),
      _panel(context, child: _cleaning(channels, scheme)),
      _panel(context, child: _overlap(s, scheme)),
    ]);
  }

  Future<void> _saveTemplate() async {
    final name = await showDialog<String>(context: context, builder: (_) => const _TemplateName());
    if (name == null || name.trim().isEmpty) return;
    try {
      await templates.save(name.trim(), study);
      update(() => note = 'Saved. "${name.trim()}" is now under Use a template for every study.');
    } catch (e) {
      update(() => error = 'The template could not be saved: $e');
    }
  }

  Widget _heading(String text, [String? help]) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(text, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
          if (help != null)
            Text(help, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ]),
      );

  Widget _conditionList(StudySession s, Map<String, double> codes, ColorScheme scheme) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _heading('Conditions', 'Each condition is a set of event codes, shown with their average count per recording. A code may be used in several conditions.'),
          for (final c in [...s.conditions])
            Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                _Field('Name', c.name, (v) => edited(() {
                      for (final k in s.comparisons) {
                        if (k.a == c.name) k.a = v;
                        if (k.b == c.name) k.b = v;
                      }
                      c.name = v;
                    }), width: 190),
                const SizedBox(width: 12),
                Expanded(
                  child: Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    for (final e in codes.entries)
                      if (openCodes.contains(c) || c.codes.isEmpty || c.codes.contains(e.key))
                      FilterChip(
                        visualDensity: VisualDensity.compact,
                        showCheckmark: false,
                        selected: c.codes.contains(e.key),
                        label: Text('${e.key}  ×${e.value.round()}'),
                        tooltip: '${e.value.toStringAsFixed(1)} events per recording on average',
                        onSelected: (on) => edited(() {
                          openCodes.add(c);
                          on ? c.codes.add(e.key) : c.codes.remove(e.key);
                        }),
                      ),
                    // Codes named by the protocol that never occur here.
                    for (final m in c.codes.where((x) => !codes.containsKey(x)).toList())
                      InputChip(
                        visualDensity: VisualDensity.compact,
                        backgroundColor: scheme.errorContainer,
                        label: Text('$m  not found', style: TextStyle(color: scheme.onErrorContainer)),
                        onDeleted: () => edited(() => c.codes.remove(m)),
                      ),
                    if (c.codes.isNotEmpty)
                      TextButton(
                        onPressed: () => update(() => openCodes.contains(c) ? openCodes.remove(c) : openCodes.add(c)),
                        child: Text(openCodes.contains(c) ? 'Done' : 'Change codes'),
                      ),
                  ]),
                ),
                const SizedBox(width: 12),
                if (c.rule != null || c.mirrorCodes.isNotEmpty || c.logOnset.isNotEmpty || c.codeDelays.isNotEmpty)
                  Container(
                    width: 220,
                    padding: const EdgeInsets.only(right: 12),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      if (c.ruleText != null) ...[
                        Text('${c.ruleText}.', style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
                        TextButton(
                          onPressed: () => edited(() => c.rule = null),
                          child: const Text('Use all trials'),
                        ),
                      ],
                      if (c.logOnset.isNotEmpty)
                        Text('Timed by the E-Prime log (${c.logOnset}), not by the EEG marker.',
                            style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
                      if (c.codeDelays.isNotEmpty)
                        Text('Later still: ${c.codeDelays.entries.map((e) => '${e.key} by ${_num(e.value)} ms').join(', ')}.',
                            style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
                      if (c.mirrorCodes.isNotEmpty)
                        Text('Left and right electrodes exchanged for ${c.mirrorCodes.join(', ')}.',
                            style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
                    ]),
                  ),
                Tooltip(
                  message: 'Use this when the trigger was sent before the stimulus appeared.',
                  child: _Field('Stimulus delay', _num(c.delayMs),
                      (v) => edited(() => c.delayMs = double.tryParse(v) ?? c.delayMs), suffix: 'ms'),
                ),
                IconButton(
                  tooltip: 'Remove condition',
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () => edited(() => s.conditions.remove(c)),
                ),
              ]),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Add condition'),
              onPressed: () => edited(() {
                var n = s.conditions.length + 1;
                while (s.conditions.any((c) => c.name == 'Condition $n')) {
                  n++;
                }
                s.conditions.add(StudyCondition('Condition $n', []));
              }),
            ),
          ),
        ],
      );

  Widget _comparisonList(StudySession s, ColorScheme scheme) {
    final names = [for (final c in s.conditions) c.name];
    Widget pick(String label, String value, ValueChanged<String> set) => SizedBox(
          width: 210,
          child: DropdownButtonFormField<String>(
            key: ValueKey('$label-$value-${names.join('|')}'),
            initialValue: names.contains(value) ? value : null,
            isExpanded: true,
            decoration: InputDecoration(labelText: label, isDense: true),
            items: [for (final n in names) DropdownMenuItem(value: n, child: Text(n, overflow: TextOverflow.ellipsis))],
            onChanged: (v) => edited(() => set(v!)),
          ),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _heading('Comparisons', 'The difference wave is the second condition minus the first.'),
      for (final c in [...s.comparisons]) ...[
        Wrap(spacing: 12, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
          _Field('Name', c.name, (v) => edited(() => c.name = v), width: 190),
          pick('First condition', c.a, (v) => c.a = v),
          pick('Second condition', c.b, (v) => c.b = v),
          PopupMenuButton<StudyComponent>(
            tooltip: 'Add a measurement window',
            onSelected: (v) => edited(() => c.components.add(v)),
            itemBuilder: (_) => [
              for (final p in StudyComponent.presets)
                PopupMenuItem(value: p, child: Text('${p.name}, ${_num(p.startMs)} to ${_num(p.endMs)} ms')),
              PopupMenuItem(value: StudyComponent('My window', 300, 500, 0, ['Pz']), child: const Text('My own window')),
            ],
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Text('Add measurement', style: TextStyle(color: scheme.primary, fontWeight: FontWeight.w500)),
            ),
          ),
          IconButton(
            tooltip: 'Remove comparison',
            icon: const Icon(Icons.close, size: 18),
            onPressed: () => edited(() => s.comparisons.remove(c)),
          ),
        ]),
        for (final k in [...c.components])
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 10, 0, 0),
            child: Row(children: [
              _Field('Measurement', k.name, (v) => edited(() => k.name = v), width: 130),
              const SizedBox(width: 8),
              _Field('From', _num(k.startMs), (v) => edited(() => k.startMs = double.tryParse(v) ?? k.startMs), width: 90, suffix: 'ms'),
              const SizedBox(width: 8),
              _Field('To', _num(k.endMs), (v) => edited(() => k.endMs = double.tryParse(v) ?? k.endMs), width: 90, suffix: 'ms'),
              const SizedBox(width: 8),
              Expanded(
                child: _Field('Channels, averaged together', k.channels.join(', '),
                    (v) => edited(() => k.channels = [for (final x in v.split(RegExp(r'[,\s]+'))) if (x.isNotEmpty) x]),
                    width: null),
              ),
              IconButton(
                tooltip: 'Remove measurement',
                icon: const Icon(Icons.close, size: 18),
                onPressed: () => edited(() => c.components.remove(k)),
              ),
            ]),
          ),
        const Divider(height: 28),
      ],
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          icon: const Icon(Icons.add, size: 18),
          label: const Text('Add comparison'),
          onPressed: names.length < 2
              ? null
              : () => edited(() => s.comparisons.add(StudyComparison(
                  'Comparison ${s.comparisons.length + 1}', names[0], names[1], [StudyComponent.presets[4]]))),
        ),
      ),
    ]);
  }

  Widget _timing(StudySession s) {
    Widget ms(String l, double v, ValueChanged<double> set) =>
        _Field(l, _num(v), (t) => edited(() => set(double.tryParse(t) ?? v)), suffix: 'ms');
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _heading('Trial timing', 'Relative to the stimulus.'),
      Wrap(spacing: 12, runSpacing: 10, children: [
        ms('Trial start', s.epochStart, (v) => s.epochStart = v),
        ms('Trial end', s.epochEnd, (v) => s.epochEnd = v),
        ms('Baseline start', s.baseStart, (v) => s.baseStart = v),
        ms('Baseline end', s.baseEnd, (v) => s.baseEnd = v),
        Tooltip(
          message: 'Practice trials that share codes with real trials are dropped: everything before the '
              'last pause of this length near the start of the recording. 0 keeps all trials.',
          child: _Field('Skip practice before a pause of', _num(s.practiceGap),
              (t) => edited(() => s.practiceGap = double.tryParse(t) ?? s.practiceGap), width: 230, suffix: 's'),
        ),
        if (s.eprime.isNotEmpty || s.practiceFromLog)
          FilterChip(
            label: const Text('Skip practice trials named in the log'),
            selected: s.practiceFromLog,
            onSelected: (v) => edited(() => s.practiceFromLog = v),
          ),
      ]),
    ]);
  }

  /// Plain averages are always made; this adds the corrected ones.
  Widget _overlap(StudySession s, ColorScheme scheme) {
    final base = s.from.isEmpty ? s : study.sessions.firstWhere((x) => x.name == s.from, orElse: () => s);
    final spare = study.unusedCodes(s);
    final codes = study.eventCodes(s.name), muted = TextStyle(color: scheme.onSurfaceVariant);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _heading('Overlapping responses',
          'When a key press or the next stimulus follows within a second, the brain responses add up. This estimates each one '
          'and takes the others out (the method of the Unfold toolbox). You get both versions and can switch between them.'),
      SwitchListTile(
        key: const ValueKey('group-overlap'),
        contentPadding: EdgeInsets.zero,
        title: const Text('Also make overlap-corrected averages'),
        subtitle: study.canCorrect ? null : const Text('Needs continuous recordings; these are saved epochs or averages.'),
        value: study.overlap && study.canCorrect,
        onChanged: study.canCorrect
            ? (v) => edited(() {
                  study.overlap = v;
                  if (!v) study.corrected = false;
                })
            : null,
      ),
      if (study.overlap && study.canCorrect) ...[
        Text('All conditions of ${base.name} and its other analyses are taken into account'
            '${spare.any((k) => k.startsWith('PRESS ')) ? ', and all key presses' : ''}.', style: muted),
        if (spare.any((k) => !k.startsWith('PRESS '))) ...[
          const SizedBox(height: 8),
          Text('Do any of these events also evoke a response? Choose only real stimuli or presses, not technical markers.', style: muted),
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final k in spare.where((k) => !k.startsWith('PRESS ')))
              FilterChip(
                visualDensity: VisualDensity.compact,
                label: Text('$k  ×${(codes[k] ?? 0).round()}'),
                selected: base.otherEvents.contains(k),
                onSelected: (on) => edited(() => on ? base.otherEvents.add(k) : base.otherEvents.remove(k)),
              ),
          ]),
        ],
      ],
    ]);
  }

  Widget _cleaning(bool epoched, ColorScheme scheme) {
    final c = study.cleaning;
    final cleaned = study.used.where((r) => r.looksCleaned).length, total = study.used.length;
    final doubt = c.rawInput && cleaned > 0
        ? '$cleaned of $total recordings look cleaned already, going by their names. They would be cleaned twice.'
        : !c.rawInput && cleaned < total
            ? '${total - cleaned} of $total recordings do not say in their name that they are cleaned. They are used as they are.'
            : null;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _heading('Cleaning'),
      Align(
        alignment: Alignment.centerLeft,
        child: SegmentedButton<bool>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: true, label: Text('Raw recordings: clean them')),
            ButtonSegment(value: false, label: Text('Already cleaned: use as they are')),
          ],
          selected: {c.rawInput},
          onSelectionChanged: (v) => edited(() => c.rawInput = v.first),
        ),
      ),
      if (doubt != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(doubt, style: TextStyle(color: CcsTheme.resolve(const Color(0xFFB45309)))),
        ),
      if (epoched)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text('Saved epochs are never filtered again.', style: TextStyle(color: scheme.onSurfaceVariant)),
        ),
      const SizedBox(height: 12),
      Wrap(spacing: 12, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
        if (c.rawInput) ...[
          _Field('High-pass', _num(c.highPass), (t) => edited(() => c.highPass = double.tryParse(t) ?? c.highPass), suffix: 'Hz'),
          _Field('Low-pass', _num(c.lowPass), (t) => edited(() => c.lowPass = double.tryParse(t) ?? c.lowPass), suffix: 'Hz'),
          _Field('Reference', c.reference, (t) => edited(() => c.reference = t.isEmpty ? 'average' : t),
              width: 190, hint: 'average, or TP9, TP10'),
          Tooltip(
            message: 'Reference electrode used while recording. It is added back as a channel.',
            child: _Field('Recording reference', c.onlineReference, (t) => edited(() => c.onlineReference = t),
                width: 170, hint: 'e.g. FCz'),
          ),
        ],
        _Field('Reject trials beyond', _num(c.rejectUv),
            (t) => edited(() => c.rejectUv = double.tryParse(t) ?? c.rejectUv), width: 170, suffix: 'µV'),
        if (c.rawInput) ...[
          FilterChip(
            label: const Text('Repair bad electrodes'),
            selected: c.interpolateBad,
            onSelected: (v) => edited(() => c.interpolateBad = v),
          ),
          FilterChip(
            label: const Text('Remove blinks'),
            selected: c.removeBlinks,
            onSelected: (v) => edited(() => c.removeBlinks = v),
          ),
        ],
      ]),
    ]);
  }
}

class _TemplateName extends StatefulWidget {
  const _TemplateName();
  @override
  State<_TemplateName> createState() => _TemplateNameState();
}

class _TemplateNameState extends State<_TemplateName> {
  final name = TextEditingController();
  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Save as template'),
        content: SizedBox(
          width: 380,
          child: TextField(
            controller: name,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: 'Template name',
              helperText: 'Keeps event codes, comparisons, timing and cleaning. No participants.',
              helperMaxLines: 2,
            ),
            onSubmitted: (v) => Navigator.pop(context, v),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, name.text), child: const Text('Save template')),
        ],
      );
}

/// Which part of the template belongs to which session of this study.
class _TemplateMatch extends StatefulWidget {
  const _TemplateMatch(this.match, this.parts);
  final Map<String, String?> match;
  final List<String> parts;
  @override
  State<_TemplateMatch> createState() => _TemplateMatchState();
}

class _TemplateMatchState extends State<_TemplateMatch> {
  late final chosen = {...widget.match};
  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Match the template to your sessions'),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              const Text('Suggested from the event codes in your recordings.'),
              const SizedBox(height: 12),
              for (final s in chosen.keys.toList())
                Row(children: [
                  Expanded(child: Text(s == 'All' ? 'All recordings' : s)),
                  DropdownButton<String?>(
                    value: chosen[s],
                    items: [
                      for (final p in widget.parts) DropdownMenuItem(value: p, child: Text(p)),
                      const DropdownMenuItem(value: null, child: Text('Leave as it is')),
                    ],
                    onChanged: (v) => setState(() => chosen[s] = v),
                  ),
                ]),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, chosen), child: const Text('Use template')),
        ],
      );
}

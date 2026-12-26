part of 'group_compare_view.dart';

extension _Names on _ErpGroupCompareViewState {
  void _renamed(VoidCallback f) => edited(() {
        f();
        if (!study.analysisNames.contains(session)) session = study.sessionNames.firstOrNull ?? '';
      });

  Future<void> _namesFromFiles(List<StudyRecording> rows) async {
    // Files named another way keep their names; the most common pattern is the one shown.
    final count = <int, int>{};
    for (final r in rows) {
      count[r.parts.length] = (count[r.parts.length] ?? 0) + 1;
    }
    final n = count.entries.reduce((a, b) => b.value > a.value ? b : a).key;
    final same = rows.where((r) => r.parts.length == n).toList();
    final before = GroupStudy.rolesOf(same);
    final roles = await showDialog<List<String>>(
      context: context,
      builder: (_) => _NameParts(same, before, rows.length - same.length),
    );
    if (roles == null) return;
    _renamed(() => study.nameFromParts(same, roles, cleared: before.toSet().difference(roles.toSet())));
  }

  Future<void> _groupsFromSheet() async {
    final f = await FilePicker.pickFiles(
      dialogTitle: 'Spreadsheet with participants and groups',
      type: FileType.custom,
      allowedExtensions: ['xlsx', 'csv', 'tsv'],
    );
    final path = f?.files.single.path;
    if (path != null) await groupsFrom(path);
  }

  Future<void> groupsFrom(String path) async {
    final ({List<String> headers, List<List<String>> rows}) sheet;
    try {
      sheet = await SheetGroups.read(path);
    } catch (e) {
      update(() => error = e is FormatException ? e.message : 'That spreadsheet could not be read: $e');
      return;
    }
    if (!mounted) return;
    final people = {
      for (final r in study.recordings)
        if (r.use || r.excludedBySheet) r.subject,
    };
    final chosen = await showDialog<(SheetGroups, bool)>(
      context: context,
      builder: (_) => _SheetMatch(people, sheet.headers, sheet.rows),
    );
    if (chosen == null) return;
    _renamed(() => study.groupFromSheet(chosen.$1, leaveOut: chosen.$2));
  }
}

/// Says what each part of a file name stands for.
class _NameParts extends StatefulWidget {
  const _NameParts(this.rows, this.roles, this.others);
  final List<StudyRecording> rows;
  final List<String> roles;
  final int others;
  @override
  State<_NameParts> createState() => _NamePartsState();
}

class _NamePartsState extends State<_NameParts> {
  late final roles = [...widget.roles];
  static const names = {
    'participant': 'Participant',
    'group': 'Group',
    'session': 'Session',
    'ignore': 'Not used',
  };

  @override
  Widget build(BuildContext context) {
    final muted = TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant);
    final example = widget.rows.first;
    String of(String role) => [
          for (var i = 0; i < roles.length; i++)
            if (roles[i] == role) example.parts[i],
        ].join(' ');
    return AlertDialog(
      title: const Text('Names from file names'),
      content: SizedBox(
        width: 540,
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text('Say what each part means. Example: ${example.name}'),
            const SizedBox(height: 12),
            for (var i = 0; i < roles.length; i++)
              Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(example.parts[i], style: const TextStyle(fontWeight: FontWeight.w600)),
                    Text(_others(i), style: muted.copyWith(fontSize: 12.5), overflow: TextOverflow.ellipsis),
                  ]),
                ),
                const SizedBox(width: 12),
                DropdownButton<String>(
                  key: ValueKey('name-part-$i'),
                  value: roles[i],
                  items: [for (final e in names.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
                  onChanged: (v) => setState(() => roles[i] = v!),
                ),
              ]),
            const SizedBox(height: 14),
            Text([
              'Participant ${of('participant').isEmpty ? example.subject : of('participant')}',
              if (of('group').isNotEmpty) 'group ${of('group')}',
              if (of('session').isNotEmpty) 'session ${of('session')}',
            ].join(', ')),
            if (widget.others > 0)
              Text('${widget.others} files are named another way and keep their names.', style: muted),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, roles), child: const Text('Use these names')),
      ],
    );
  }

  String _others(int i) {
    final v = {for (final r in widget.rows) r.parts[i]};
    if (v.length == 1) return 'The same in every file';
    return '${v.length} different: ${v.take(4).join(', ')}${v.length > 4 ? '…' : ''}';
  }
}

/// Which columns of a participant list to use, and who is missing from it.
class _SheetMatch extends StatefulWidget {
  const _SheetMatch(this.people, this.headers, this.rows);
  final Set<String> people;
  final List<String> headers;
  final List<List<String>> rows;
  @override
  State<_SheetMatch> createState() => _SheetMatchState();
}

class _SheetMatchState extends State<_SheetMatch> {
  int id = 0, group = 0;
  bool leaveOut = true;

  @override
  void initState() {
    super.initState();
    final c = SheetGroups.columns(widget.people, widget.headers, widget.rows);
    id = c.$1;
    group = c.$2;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final m = SheetGroups.match(widget.people, widget.rows, id, group);
    final sizes = <String, int>{};
    for (final g in m.groupOf.values) {
      sizes[g] = (sizes[g] ?? 0) + 1;
    }
    final left = [...m.missing, ...m.unclear];
    Widget column(String label, int value, ValueChanged<int> set) => Expanded(
          child: DropdownButtonFormField<int>(
            initialValue: value,
            isExpanded: true,
            decoration: InputDecoration(labelText: label, isDense: true),
            items: [
              for (var i = 0; i < widget.headers.length; i++)
                DropdownMenuItem(
                  value: i,
                  child: Text(widget.headers[i].isEmpty ? 'Column ${i + 1}' : widget.headers[i],
                      overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (v) => setState(() => set(v!)),
          ),
        );
    final keys = sizes.keys.toList()..sort();
    return AlertDialog(
      title: const Text('Groups from a spreadsheet'),
      content: SizedBox(
        width: 540,
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            const SizedBox(height: 6),
            Row(children: [
              column('Participant column', id, (v) => id = v),
              const SizedBox(width: 12),
              column('Group column', group, (v) => group = v),
            ]),
            const SizedBox(height: 16),
            Text('${m.groupOf.length} of ${widget.people.length} participants found'
                '${m.byNumber ? ', matched on their number only' : ''}.'),
            if (keys.length <= 12)
              for (final g in keys) Text('$g: ${sizes[g]}')
            else
              Text('${keys.length} different values. Is this the group column?', style: TextStyle(color: scheme.error)),
            if (m.missing.isNotEmpty) ...[
              const SizedBox(height: 12),
              SelectableText('Not in the sheet: ${m.missing.join(', ')}'),
            ],
            if (m.unclear.isNotEmpty) ...[
              const SizedBox(height: 12),
              SelectableText('More than one possible group: ${m.unclear.join(', ')}'),
            ],
            if (left.isNotEmpty)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text('Leave out ${left.length == 1 ? 'this participant' : 'these ${left.length} participants'}'),
                value: leaveOut,
                onChanged: (v) => setState(() => leaveOut = v!),
              ),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: m.groupOf.isEmpty || id == group ? null : () => Navigator.pop(context, (m, leaveOut)),
          child: const Text('Use these groups'),
        ),
      ],
    );
  }
}

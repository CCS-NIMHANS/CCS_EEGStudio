import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../recording_storage.dart';
import '../theme.dart';
import '../topostats/mne_constants.dart';
import 'unfold_sim.dart';

class UnfoldSimStudio extends StatefulWidget {
  const UnfoldSimStudio({super.key, this.allowLoadIntoWorkspace = true});

  final bool allowLoadIntoWorkspace;

  @override
  State<UnfoldSimStudio> createState() => _UnfoldSimStudioState();
}

class _UnfoldSimStudioState extends State<UnfoldSimStudio>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  late String _presetId;
  late UnfoldDesign _design;
  late List<UnfoldComponent> _components;
  late UnfoldOnset _onset;
  late UnfoldNoise _noise;

  List<SubjectSimData> _subjects = const [];
  int _previewSubjectIdx = 0;
  String _previewChannel = 'Pz';
  bool _negativeUp = true;
  bool _busyExport = false;
  String _status = '';

  final _conditionsCtrl = TextEditingController();
  final _groupsCtrl = TextEditingController();

  static const _palette = [
    Color(0xFF0072B2),
    Color(0xFFD55E00),
    Color(0xFF009E73),
    Color(0xFFCC79A7),
    Color(0xFFB45309),
  ];

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 3, vsync: this);
    _applyPreset(UnfoldSimEngine.presets().first, initial: true);
  }

  @override
  void dispose() {
    _tabs.dispose();
    _conditionsCtrl.dispose();
    _groupsCtrl.dispose();
    super.dispose();
  }

  void _applyPreset(UnfoldSimPreset preset, {bool initial = false}) {
    _presetId = preset.id;
    _design = preset.design;
    _components = List<UnfoldComponent>.from(preset.components);
    _onset = preset.onset;
    _noise = preset.noise;
    _conditionsCtrl.text = _design.conditions.join(', ');
    _groupsCtrl.text = _design.groups.join(', ');
    _previewSubjectIdx = 0;
    if (_components.isNotEmpty) {
      _previewChannel = _components.last.targetChannel;
    }
    _runSimulation(updateState: !initial);
  }

  void _runSimulation({bool updateState = true}) {
    final res = UnfoldSimEngine.simulate(
      design: _design,
      components: _components,
      onset: _onset,
      noise: _noise,
    );
    _subjects = res;
    if (_previewSubjectIdx >= _subjects.length) _previewSubjectIdx = 0;
    final labels = _subjects.isNotEmpty ? _subjects.first.labels : const [];
    if (labels.isNotEmpty && !labels.contains(_previewChannel)) {
      _previewChannel = labels.contains('Pz') ? 'Pz' : labels.first;
    }
    if (updateState && mounted) setState(() {});
  }

  Future<void> _loadIntoStudio() async {
    if (_subjects.isEmpty) return;
    setState(() => _busyExport = true);
    try {
      final subj = _subjects[_previewSubjectIdx];
      final dirPath = RecordingStorage.workingDirectory?.trim();
      final dir = (dirPath != null && dirPath.isNotEmpty)
          ? Directory(dirPath)
          : await Directory.systemTemp.createTemp('ccs-unfoldsim-');
      if (!await dir.exists()) await dir.create(recursive: true);
      final outPath =
          '${dir.path}${Platform.pathSeparator}UnfoldSim_${subj.subjectId}_${_presetId}.ccseeg';
      await File(outPath).writeAsString(UnfoldSimEngine.toCcseegJson(subj));
      if (!mounted) return;
      Navigator.of(context).pop(outPath);
    } catch (e) {
      if (mounted) setState(() => _status = 'Failed to prepare .ccseeg: $e');
    } finally {
      if (mounted) setState(() => _busyExport = false);
    }
  }

  Future<void> _exportDataset() async {
    if (_subjects.isEmpty || _busyExport) return;
    final dirPath = await FilePicker.getDirectoryPath(
      dialogTitle: 'Choose folder to export UnfoldSim dataset',
    );
    if (dirPath == null || !mounted) return;
    setState(() {
      _busyExport = true;
      _status = 'Exporting ${_subjects.length} simulated subject(s)…';
    });
    try {
      final sep = Platform.pathSeparator;
      for (final s in _subjects) {
        final stem = '${s.subjectId}_${s.group}';
        await File(
          '$dirPath$sep$stem.ccseeg',
        ).writeAsString(UnfoldSimEngine.toCcseegJson(s));
        await File('$dirPath${sep}${stem}_events.tsv').writeAsString(
          UnfoldSimEngine.toBidsEventsTsv(
            s,
            covariateName: _design.covariateName,
          ),
        );
        await File('$dirPath${sep}${stem}_covariates.csv').writeAsString(
          UnfoldSimEngine.toTrialCovariatesCsv(
            s,
            covariateName: _design.covariateName,
          ),
        );
      }
      await File(
        '$dirPath${sep}participants.csv',
      ).writeAsString(UnfoldSimEngine.toParticipantsCsv(_subjects));
      final gtSummary = {
        'simulator': 'UnfoldSim (CCS EEG Studio)',
        'preset': _presetId,
        'sample_rate': _design.sampleRate,
        'conditions': _design.conditions,
        'groups': _design.groups,
        'components': [
          for (final c in _components)
            {
              'name': c.name,
              'onset_ms': c.onsetMs,
              'width_ms': c.widthMs,
              'amplitude_uv': c.amplitudeUv,
              'basis': c.basisShape.name,
              'target_channel': c.targetChannel,
              'condition_effects': c.conditionEffects,
              'group_effects': c.groupEffects,
              'covariate_slope': c.covariateSlope,
              'covariate_quad': c.covariateQuad,
            },
        ],
        'subjects': [
          for (final s in _subjects)
            {
              'subject_id': s.subjectId,
              'group': s.group,
              'mean_isi_ms': s.meanIsiMs,
              'overlap_fraction': s.overlapFraction,
            },
        ],
      };
      await File(
        '$dirPath${sep}ground_truth.json',
      ).writeAsString(const JsonEncoder.withIndent('  ').convert(gtSummary));
      if (mounted) {
        setState(
          () => _status =
              'Exported ${_subjects.length} .ccseeg file(s), BIDS _events.tsv, covariates CSV, participants.csv, and ground_truth.json to $dirPath.',
        );
      }
    } catch (e) {
      if (mounted) setState(() => _status = 'Export failed: $e');
    } finally {
      if (mounted) setState(() => _busyExport = false);
    }
  }

  Future<void> _editComponentDialog(int? index) async {
    final base = index != null
        ? _components[index]
        : UnfoldComponent(
            name: 'C${_components.length + 1}',
            onsetMs: 200,
            widthMs: 120,
            amplitudeUv: 4.0,
            targetChannel: 'Cz',
          );
    final nameCtrl = TextEditingController(text: base.name);
    final onsetCtrl = TextEditingController(text: '${base.onsetMs.round()}');
    final widthCtrl = TextEditingController(text: '${base.widthMs.round()}');
    final ampCtrl = TextEditingController(text: '${base.amplitudeUv}');
    final slopeCtrl = TextEditingController(text: '${base.covariateSlope}');
    final quadCtrl = TextEditingController(text: '${base.covariateQuad}');
    var shape = base.basisShape;
    var targetCh = base.targetChannel;
    final condEff = Map<String, double>.from(base.conditionEffects);
    final grpEff = Map<String, double>.from(base.groupEffects);
    final availCh = UnfoldSimEngine.channelLabelsFor(_design.channelSet);
    if (!availCh.contains(targetCh)) targetCh = availCh.first;

    final saved = await showDialog<UnfoldComponent>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(
            index == null ? 'Add ERP component' : 'Edit ${base.name}',
          ),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      SizedBox(
                        width: 140,
                        child: TextField(
                          controller: nameCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Name',
                            isDense: true,
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 115,
                        child: TextField(
                          controller: onsetCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Onset (ms)',
                            isDense: true,
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 115,
                        child: TextField(
                          controller: widthCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Width (ms)',
                            isDense: true,
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 115,
                        child: TextField(
                          controller: ampCtrl,
                          keyboardType: const TextInputType.numberWithOptions(
                            signed: true,
                            decimal: true,
                          ),
                          decoration: const InputDecoration(
                            labelText: 'Base (µV)',
                            isDense: true,
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 145,
                        child: DropdownButtonFormField<UnfoldBasisShape>(
                          initialValue: shape,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Basis shape',
                            isDense: true,
                          ),
                          items: [
                            for (final s in UnfoldBasisShape.values)
                              DropdownMenuItem(value: s, child: Text(s.name)),
                          ],
                          onChanged: (v) => setDlg(() => shape = v ?? shape),
                        ),
                      ),
                      SizedBox(
                        width: 145,
                        child: DropdownButtonFormField<String>(
                          initialValue: targetCh,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Peak channel',
                            isDense: true,
                          ),
                          items: [
                            for (final ch in availCh)
                              DropdownMenuItem(value: ch, child: Text(ch)),
                          ],
                          onChanged: (v) =>
                              setDlg(() => targetCh = v ?? targetCh),
                        ),
                      ),
                      SizedBox(
                        width: 135,
                        child: TextField(
                          controller: slopeCtrl,
                          keyboardType: const TextInputType.numberWithOptions(
                            signed: true,
                            decimal: true,
                          ),
                          decoration: const InputDecoration(
                            labelText: 'Covariate slope',
                            isDense: true,
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 135,
                        child: TextField(
                          controller: quadCtrl,
                          keyboardType: const TextInputType.numberWithOptions(
                            signed: true,
                            decimal: true,
                          ),
                          decoration: const InputDecoration(
                            labelText: 'Covariate quad',
                            isDense: true,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Condition amplitude offsets (µV):',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final cond in _design.conditions)
                        SizedBox(
                          width: 120,
                          child: TextFormField(
                            initialValue: '${condEff[cond] ?? 0.0}',
                            keyboardType: const TextInputType.numberWithOptions(
                              signed: true,
                              decimal: true,
                            ),
                            decoration: InputDecoration(
                              labelText: cond,
                              isDense: true,
                            ),
                            onChanged: (v) =>
                                condEff[cond] = double.tryParse(v) ?? 0.0,
                          ),
                        ),
                    ],
                  ),
                  if (_design.groups.length >= 2) ...[
                    const SizedBox(height: 12),
                    const Text(
                      'Between-group amplitude offsets (µV):',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final grp in _design.groups)
                          SizedBox(
                            width: 120,
                            child: TextFormField(
                              initialValue: '${grpEff[grp] ?? 0.0}',
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                    signed: true,
                                    decimal: true,
                                  ),
                              decoration: InputDecoration(
                                labelText: grp,
                                isDense: true,
                              ),
                              onChanged: (v) =>
                                  grpEff[grp] = double.tryParse(v) ?? 0.0,
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                Navigator.pop(
                  ctx,
                  base.copyWith(
                    name: nameCtrl.text.trim().isEmpty
                        ? 'Comp'
                        : nameCtrl.text.trim(),
                    onsetMs: double.tryParse(onsetCtrl.text) ?? base.onsetMs,
                    widthMs: double.tryParse(widthCtrl.text) ?? base.widthMs,
                    amplitudeUv:
                        double.tryParse(ampCtrl.text) ?? base.amplitudeUv,
                    basisShape: shape,
                    targetChannel: targetCh,
                    conditionEffects: condEff,
                    groupEffects: grpEff,
                    covariateSlope:
                        double.tryParse(slopeCtrl.text) ?? base.covariateSlope,
                    covariateQuad:
                        double.tryParse(quadCtrl.text) ?? base.covariateQuad,
                  ),
                );
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    nameCtrl.dispose();
    onsetCtrl.dispose();
    widthCtrl.dispose();
    ampCtrl.dispose();
    slopeCtrl.dispose();
    quadCtrl.dispose();

    if (saved != null && mounted) {
      setState(() {
        if (index == null) {
          _components = [..._components, saved];
        } else {
          _components = [
            for (var i = 0; i < _components.length; i++)
              if (i == index) saved else _components[i],
          ];
        }
        _runSimulation(updateState: false);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final presets = UnfoldSimEngine.presets();
    final activeSubj =
        _subjects.isNotEmpty ? _subjects[_previewSubjectIdx] : null;

    return Theme(
      data: buildCcsLightTheme(),
      child: Scaffold(
        backgroundColor: CcsTheme.panel,
        appBar: AppBar(
          title: const Text('UnfoldSim EEG / ERP Simulator'),
          actions: [
            if (widget.allowLoadIntoWorkspace)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: FilledButton.icon(
                  onPressed: _busyExport || activeSubj == null
                      ? null
                      : _loadIntoStudio,
                  icon: const Icon(Icons.play_arrow, size: 17),
                  label: const Text('Load into Studio'),
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: OutlinedButton.icon(
                onPressed: _busyExport || _subjects.isEmpty
                    ? null
                    : _exportDataset,
                icon: const Icon(Icons.save_alt, size: 16),
                label: const Text('Export Dataset…'),
              ),
            ),
          ],
        ),
        body: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 1020;
            final configPane = _buildConfigPane(presets);
            final previewPane = _buildPreviewPane(activeSubj);
            if (wide) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(width: 440, child: configPane),
                  const VerticalDivider(width: 1),
                  Expanded(child: previewPane),
                ],
              );
            }
            return SingleChildScrollView(
              child: Column(
                children: [
                  configPane,
                  SizedBox(height: 640, child: previewPane),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildConfigPane(List<UnfoldSimPreset> presets) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Simulation Preset (UnfoldSim.jl)',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                      color: CcsTheme.text,
                    ),
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    initialValue: _presetId,
                    isExpanded: true,
                    decoration: const InputDecoration(isDense: true),
                    items: [
                      for (final p in presets)
                        DropdownMenuItem(value: p.id, child: Text(p.name)),
                    ],
                    onChanged: (v) {
                      final hit = presets.where((p) => p.id == v).firstOrNull;
                      if (hit != null) _applyPreset(hit);
                    },
                  ),
                  const SizedBox(height: 6),
                  Text(
                    presets
                        .firstWhere(
                          (p) => p.id == _presetId,
                          orElse: () => presets.first,
                        )
                        .description,
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: CcsTheme.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          // 1. Design
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '1. Design (Conditions, Subjects & Covariates)',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                      color: CcsTheme.text,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      SizedBox(
                        width: 110,
                        child: TextFormField(
                          key: ValueKey('subj-${_design.nSubjects}-$_presetId'),
                          initialValue: '${_design.nSubjects}',
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Subjects',
                            isDense: true,
                          ),
                          onChanged: (v) {
                            final n = (int.tryParse(v) ?? 1).clamp(1, 100);
                            _design = _design.copyWith(nSubjects: n);
                            _runSimulation();
                          },
                        ),
                      ),
                      SizedBox(
                        width: 115,
                        child: TextFormField(
                          key: ValueKey(
                            'trials-${_design.nTrialsPerCondition}-$_presetId',
                          ),
                          initialValue: '${_design.nTrialsPerCondition}',
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Trials / cond',
                            isDense: true,
                          ),
                          onChanged: (v) {
                            final n = (int.tryParse(v) ?? 30).clamp(5, 300);
                            _design = _design.copyWith(nTrialsPerCondition: n);
                            _runSimulation();
                          },
                        ),
                      ),
                      SizedBox(
                        width: 145,
                        child: DropdownButtonFormField<UnfoldChannelSet>(
                          initialValue: _design.channelSet,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Montage',
                            isDense: true,
                          ),
                          items: const [
                            DropdownMenuItem(
                              value: UnfoldChannelSet.standard19,
                              child: Text('10-20 (19 ch)'),
                            ),
                            DropdownMenuItem(
                              value: UnfoldChannelSet.standard32,
                              child: Text('10-20 (32 ch)'),
                            ),
                          ],
                          onChanged: (v) {
                            if (v == null) return;
                            _design = _design.copyWith(channelSet: v);
                            _runSimulation();
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _conditionsCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Conditions (comma separated)',
                      isDense: true,
                    ),
                    onSubmitted: (v) {
                      final list = v
                          .split(',')
                          .map((e) => e.trim())
                          .where((e) => e.isNotEmpty)
                          .toList();
                      if (list.isNotEmpty) {
                        _design = _design.copyWith(conditions: list);
                        _runSimulation();
                      }
                    },
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _groupsCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Groups (comma separated)',
                            isDense: true,
                          ),
                          onSubmitted: (v) {
                            final list = v
                                .split(',')
                                .map((e) => e.trim())
                                .where((e) => e.isNotEmpty)
                                .toList();
                            if (list.isNotEmpty) {
                              _design = _design.copyWith(groups: list);
                              _runSimulation();
                            }
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilterChip(
                        label: Text(
                          _design.covariateName,
                          style: const TextStyle(fontSize: 11),
                        ),
                        selected: _design.hasContinuousCovariate,
                        onSelected: (v) {
                          _design = _design.copyWith(hasContinuousCovariate: v);
                          _runSimulation();
                        },
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          // 2. Components
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '2. ERP Components & Topography',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                            color: CcsTheme.text,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: () => _editComponentDialog(null),
                        icon: const Icon(Icons.add, size: 15),
                        label: const Text('Add'),
                      ),
                    ],
                  ),
                  for (var i = 0; i < _components.length; i++)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        '${_components[i].name} · ${_components[i].amplitudeUv.toStringAsFixed(1)} µV @ ${_components[i].targetChannel}',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      subtitle: Text(
                        '${_components[i].onsetMs.round()}–${(_components[i].onsetMs + _components[i].widthMs).round()} ms (${_components[i].basisShape.name})${_components[i].covariateQuad != 0 ? " · non-linear" : ""}',
                        style: const TextStyle(
                          fontSize: 11,
                          color: CcsTheme.textSecondary,
                        ),
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.edit, size: 16),
                            onPressed: () => _editComponentDialog(i),
                          ),
                          if (_components.length > 1)
                            IconButton(
                              icon: const Icon(Icons.delete_outline, size: 16),
                              onPressed: () {
                                _components = [
                                  for (var j = 0; j < _components.length; j++)
                                    if (j != i) _components[j],
                                ];
                                _runSimulation();
                              },
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          // 3. Onsets & Overlap
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '3. Onset Distribution (Event Overlap)',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                      color: CcsTheme.text,
                    ),
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<UnfoldOnsetType>(
                    initialValue: _onset.type,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Distribution',
                      isDense: true,
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: UnfoldOnsetType.uniform,
                        child: Text('UniformOnset (offset + U[0, width])'),
                      ),
                      DropdownMenuItem(
                        value: UnfoldOnsetType.logNormal,
                        child: Text('LogNormalOnset (skewed RT-like ISI)'),
                      ),
                      DropdownMenuItem(
                        value: UnfoldOnsetType.exponential,
                        child: Text('ExponentialOnset (Poisson jitter)'),
                      ),
                      DropdownMenuItem(
                        value: UnfoldOnsetType.fixed,
                        child: Text('Fixed / No jitter'),
                      ),
                    ],
                    onChanged: (v) {
                      if (v == null) return;
                      _onset = _onset.copyWith(type: v);
                      _runSimulation();
                    },
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Min offset: ${_onset.offsetMs.round()} ms',
                              style: const TextStyle(fontSize: 11),
                            ),
                            Slider(
                              min: 100,
                              max: 1200,
                              divisions: 22,
                              value: _onset.offsetMs.clamp(100, 1200),
                              onChanged: (v) {
                                _onset = _onset.copyWith(offsetMs: v);
                                _runSimulation();
                              },
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Spread: ${_onset.spreadMs.round()} ms',
                              style: const TextStyle(fontSize: 11),
                            ),
                            Slider(
                              min: 0,
                              max: 800,
                              divisions: 16,
                              value: _onset.spreadMs.clamp(0, 800),
                              onChanged: (v) {
                                _onset = _onset.copyWith(spreadMs: v);
                                _runSimulation();
                              },
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          // 4. Noise
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '4. Noise & Artifacts',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                      color: CcsTheme.text,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<UnfoldNoiseType>(
                          initialValue: _noise.type,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Spectrum',
                            isDense: true,
                          ),
                          items: const [
                            DropdownMenuItem(
                              value: UnfoldNoiseType.pink,
                              child: Text('PinkNoise (1/f)'),
                            ),
                            DropdownMenuItem(
                              value: UnfoldNoiseType.red,
                              child: Text('RedNoise (1/f²)'),
                            ),
                            DropdownMenuItem(
                              value: UnfoldNoiseType.white,
                              child: Text('WhiteNoise'),
                            ),
                            DropdownMenuItem(
                              value: UnfoldNoiseType.none,
                              child: Text('Noiseless'),
                            ),
                          ],
                          onChanged: (v) {
                            if (v == null) return;
                            _noise = _noise.copyWith(type: v);
                            _runSimulation();
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'RMS: ${_noise.rmsUv.toStringAsFixed(1)} µV',
                              style: const TextStyle(fontSize: 11),
                            ),
                            Slider(
                              min: 0,
                              max: 15,
                              divisions: 30,
                              value: _noise.rmsUv.clamp(0, 15),
                              onChanged: (v) {
                                _noise = _noise.copyWith(rmsUv: v);
                                _runSimulation();
                              },
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      FilterChip(
                        label: const Text(
                          '10 Hz Alpha',
                          style: TextStyle(fontSize: 11),
                        ),
                        selected: _noise.alphaBurstUv > 0,
                        onSelected: (v) {
                          _noise = _noise.copyWith(alphaBurstUv: v ? 1.2 : 0.0);
                          _runSimulation();
                        },
                      ),
                      FilterChip(
                        label: const Text(
                          'Eye blinks',
                          style: TextStyle(fontSize: 11),
                        ),
                        selected: _noise.blinkRatePerMin > 0,
                        onSelected: (v) {
                          _noise = _noise.copyWith(
                            blinkRatePerMin: v ? 6.0 : 0.0,
                          );
                          _runSimulation();
                        },
                      ),
                      FilterChip(
                        label: const Text(
                          '50 Hz line',
                          style: TextStyle(fontSize: 11),
                        ),
                        selected: _noise.lineNoiseHz > 0,
                        onSelected: (v) {
                          _noise = _noise.copyWith(lineNoiseHz: v ? 50.0 : 0.0);
                          _runSimulation();
                        },
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPreviewPane(SubjectSimData? subj) {
    if (subj == null) {
      return const Center(child: Text('No simulated data.'));
    }
    final overlapPct = (subj.overlapFraction * 100).toStringAsFixed(0);
    return Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Wrap(
                spacing: 14,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    '${_subjects.length} subject(s) · ${subj.labels.length} ch · ${subj.durationSeconds.toStringAsFixed(1)} s @ ${subj.sampleRate.round()} Hz',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 12.5,
                      color: CcsTheme.text,
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: subj.overlapFraction > 0.25
                          ? const Color(0xFFFEF3C7)
                          : const Color(0xFFDCFCE7),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      'Overlap: $overlapPct% of trials (mean ISI ${subj.meanIsiMs.round()} ms)',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: subj.overlapFraction > 0.25
                            ? const Color(0xFF92400E)
                            : const Color(0xFF166534),
                      ),
                    ),
                  ),
                  if (_subjects.length > 1)
                    DropdownButton<int>(
                      value: _previewSubjectIdx,
                      items: [
                        for (var i = 0; i < _subjects.length; i++)
                          DropdownMenuItem(
                            value: i,
                            child: Text(
                              '${_subjects[i].subjectId} (${_subjects[i].group})',
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => _previewSubjectIdx = v);
                      },
                    ),
                  DropdownButton<String>(
                    value: subj.labels.contains(_previewChannel)
                        ? _previewChannel
                        : subj.labels.first,
                    items: [
                      for (final ch in subj.labels)
                        DropdownMenuItem(
                          value: ch,
                          child: Text(
                            'Ch: $ch',
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                    ],
                    onChanged: (v) {
                      if (v != null) setState(() => _previewChannel = v);
                    },
                  ),
                  FilterChip(
                    label: const Text(
                      'Negative up',
                      style: TextStyle(fontSize: 11),
                    ),
                    selected: _negativeUp,
                    onSelected: (v) => setState(() => _negativeUp = v),
                  ),
                ],
              ),
            ),
          ),
          if (_status.isNotEmpty) ...[
            const SizedBox(height: 6),
            SelectableText(
              _status,
              style: const TextStyle(fontSize: 11.5, color: CcsTheme.text),
            ),
          ],
          const SizedBox(height: 8),
          TabBar(
            controller: _tabs,
            labelColor: CcsTheme.accentBlue,
            unselectedLabelColor: CcsTheme.textSecondary,
            tabs: const [
              Tab(text: 'Ground-Truth vs Overlap ERP'),
              Tab(text: 'Continuous EEG & ISI'),
              Tab(text: 'Events Table'),
            ],
          ),
          const SizedBox(height: 8),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: [
                _buildErpComparisonTab(subj),
                _buildContinuousTab(subj),
                _buildEventsTableTab(subj),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildErpComparisonTab(SubjectSimData subj) {
    final chIdx = subj.labels.indexOf(_previewChannel);
    if (chIdx < 0) return const SizedBox.shrink();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 14,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Text(
                  'Solid = Ground-truth ERP  |  Dashed = Conventional epoched average (shows overlap distortion)',
                  style: TextStyle(fontSize: 11.5, color: CcsTheme.textSecondary),
                ),
                for (var i = 0; i < _design.conditions.length; i++)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 14,
                        height: 3,
                        color: _palette[i % _palette.length],
                      ),
                      const SizedBox(width: 4),
                      Text(
                        _design.conditions[i],
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Expanded(
              flex: 3,
              child: CustomPaint(
                painter: _SimErpPainter(
                  timesMs: subj.timesMs,
                  conditions: _design.conditions,
                  groundTruth: {
                    for (final c in _design.conditions)
                      c: subj.groundTruthByCondition[c]![chIdx],
                  },
                  conventional: {
                    for (final c in _design.conditions)
                      c: subj.conventionalAverageByCondition[c]![chIdx],
                  },
                  palette: _palette,
                  negativeUp: _negativeUp,
                ),
              ),
            ),
            const SizedBox(height: 10),
            const Text(
              'Component Spatial Topographies (normalized projection):',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: CcsTheme.textSecondary,
              ),
            ),
            const SizedBox(height: 6),
            SizedBox(
              height: 120,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _components.length,
                separatorBuilder: (_, __) => const SizedBox(width: 16),
                itemBuilder: (_, i) {
                  final comp = _components[i];
                  final w = UnfoldSimEngine.spatialTopography(
                    subj.labels,
                    comp.targetChannel,
                    comp.spatialSigma,
                  );
                  final sign = comp.amplitudeUv >= 0 ? 1.0 : -1.0;
                  return SizedBox(
                    width: 108,
                    child: Column(
                      children: [
                        Expanded(
                          child: CustomPaint(
                            size: const Size(92, 92),
                            painter: _SimMiniTopoPainter(
                              labels: subj.labels,
                              values: [for (final v in w) v * sign],
                            ),
                          ),
                        ),
                        Text(
                          '${comp.name} (${comp.targetChannel})',
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildContinuousTab(SubjectSimData subj) {
    final chIdx = subj.labels.indexOf(_previewChannel);
    if (chIdx < 0) return const SizedBox.shrink();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'First 8 seconds of continuous EEG (${subj.labels[chIdx]}) with stimulus onsets',
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: CcsTheme.text,
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              flex: 2,
              child: CustomPaint(
                painter: _ContinuousTracePainter(
                  samples: subj.channels[chIdx],
                  sampleRate: subj.sampleRate,
                  markers: subj.markers,
                  windowSeconds: 8.0,
                ),
              ),
            ),
            const SizedBox(height: 10),
            const Text(
              'Inter-Stimulus Interval (ISI) distribution across trials:',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: CcsTheme.text,
              ),
            ),
            const SizedBox(height: 6),
            Expanded(
              child: CustomPaint(
                painter: _IsiHistogramPainter(
                  isisMs: [for (final e in subj.events) e.isiMs],
                  overlapFlags: [for (final e in subj.events) e.overlapping],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEventsTableTab(SubjectSimData subj) {
    return Card(
      child: SingleChildScrollView(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DataTable(
            columns: [
              const DataColumn(label: Text('#')),
              const DataColumn(label: Text('Onset (s)')),
              const DataColumn(label: Text('Condition')),
              const DataColumn(label: Text('ISI (ms)')),
              const DataColumn(label: Text('Overlap')),
              if (_design.hasContinuousCovariate)
                DataColumn(label: Text(_design.covariateName)),
            ],
            rows: [
              for (final ev in subj.events.take(80))
                DataRow(
                  cells: [
                    DataCell(Text('${ev.index + 1}')),
                    DataCell(Text(ev.onsetSeconds.toStringAsFixed(3))),
                    DataCell(Text(ev.condition)),
                    DataCell(Text(ev.isiMs.toStringAsFixed(1))),
                    DataCell(Text(ev.overlapping ? 'Yes' : 'No')),
                    if (_design.hasContinuousCovariate)
                      DataCell(Text(ev.covariateValue.toStringAsFixed(1))),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SimErpPainter extends CustomPainter {
  const _SimErpPainter({
    required this.timesMs,
    required this.conditions,
    required this.groundTruth,
    required this.conventional,
    required this.palette,
    required this.negativeUp,
  });

  final List<double> timesMs;
  final List<String> conditions;
  final Map<String, List<double>> groundTruth;
  final Map<String, List<double>> conventional;
  final List<Color> palette;
  final bool negativeUp;

  @override
  void paint(Canvas canvas, Size size) {
    if (timesMs.isEmpty || size.width < 40 || size.height < 40) return;
    const lp = 42.0, rp = 12.0, tp = 12.0, bp = 24.0;
    final pw = math.max(1.0, size.width - lp - rp);
    final ph = math.max(1.0, size.height - tp - bp);
    var maxAbs = 2.0;
    for (final c in conditions) {
      for (final v in groundTruth[c] ?? const <double>[]) {
        maxAbs = math.max(maxAbs, v.abs());
      }
      for (final v in conventional[c] ?? const <double>[]) {
        maxAbs = math.max(maxAbs, v.abs());
      }
    }
    maxAbs *= 1.15;
    final tMin = timesMs.first, tMax = timesMs.last;
    double xOf(double ms) => lp + ((ms - tMin) / math.max(1e-6, tMax - tMin)) * pw;
    double yOf(double uv) {
      final norm = (uv / maxAbs).clamp(-1.0, 1.0);
      return tp + ph * 0.5 * (1.0 + (negativeUp ? norm : -norm));
    }

    canvas.drawRect(
      Rect.fromLTWH(lp, tp, pw, ph),
      Paint()
        ..color = const Color(0xFFCBD5E1)
        ..style = PaintingStyle.stroke,
    );
    final zeroPaint = Paint()
      ..color = const Color(0xFF94A3B8)
      ..strokeWidth = 1.0;
    canvas.drawLine(Offset(lp, yOf(0)), Offset(lp + pw, yOf(0)), zeroPaint);
    canvas.drawLine(Offset(xOf(0), tp), Offset(xOf(0), tp + ph), zeroPaint);

    for (var ci = 0; ci < conditions.length; ci++) {
      final c = conditions[ci];
      final col = palette[ci % palette.length];
      final gt = groundTruth[c] ?? const <double>[];
      final conv = conventional[c] ?? const <double>[];

      if (conv.length == timesMs.length) {
        final pConv = Paint()
          ..color = col.withValues(alpha: 0.65)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6;
        for (var i = 0; i < timesMs.length - 1; i += 2) {
          canvas.drawLine(
            Offset(xOf(timesMs[i]), yOf(conv[i])),
            Offset(xOf(timesMs[i + 1]), yOf(conv[i + 1])),
            pConv,
          );
        }
      }
      if (gt.length == timesMs.length) {
        final path = Path();
        for (var i = 0; i < timesMs.length; i++) {
          final pt = Offset(xOf(timesMs[i]), yOf(gt[i]));
          if (i == 0) {
            path.moveTo(pt.dx, pt.dy);
          } else {
            path.lineTo(pt.dx, pt.dy);
          }
        }
        canvas.drawPath(
          path,
          Paint()
            ..color = col
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.4,
        );
      }
    }

    for (final uv in [maxAbs, 0.0, -maxAbs]) {
      final tpLbl = TextPainter(
        text: TextSpan(
          text: uv.toStringAsFixed(1),
          style: const TextStyle(color: Color(0xFF475569), fontSize: 10),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tpLbl.paint(canvas, Offset(4, yOf(uv) - tpLbl.height / 2));
    }
    for (final ms in [-200.0, 0.0, 200.0, 400.0, 600.0, 800.0]) {
      final tpLbl = TextPainter(
        text: TextSpan(
          text: '${ms.round()}',
          style: const TextStyle(color: Color(0xFF475569), fontSize: 10),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tpLbl.paint(canvas, Offset(xOf(ms) - tpLbl.width / 2, tp + ph + 4));
    }
  }

  @override
  bool shouldRepaint(covariant _SimErpPainter oldDelegate) => true;
}

class _SimMiniTopoPainter extends CustomPainter {
  const _SimMiniTopoPainter({required this.labels, required this.values});
  final List<String> labels;
  final List<double> values;

  @override
  void paint(Canvas canvas, Size size) {
    final r = math.min(size.width, size.height) * 0.40;
    final c = Offset(size.width / 2, size.height / 2 + 2);
    final coords = <Offset>[];
    final vals = <double>[];
    for (var i = 0; i < labels.length; i++) {
      final xy = kStandard1020Topo[labels[i]];
      if (xy == null) continue;
      coords.add(Offset(c.dx + xy[0] * r / 0.105, c.dy - xy[1] * r / 0.105));
      vals.add(values[i]);
    }
    canvas.save();
    canvas.clipPath(Path()..addOval(Rect.fromCircle(center: c, radius: r)));
    const n = 22;
    final step = (2 * r) / n;
    for (var gy = 0; gy < n; gy++) {
      for (var gx = 0; gx < n; gx++) {
        final pt = Offset(c.dx - r + (gx + 0.5) * step, c.dy - r + (gy + 0.5) * step);
        if ((pt - c).distance > r) continue;
        var wSum = 0.0, vSum = 0.0;
        for (var i = 0; i < coords.length; i++) {
          final d2 = (pt - coords[i]).distanceSquared + 16.0;
          final w = 1.0 / (d2 * d2);
          wSum += w;
          vSum += w * vals[i];
        }
        final v = (vSum / math.max(1e-9, wSum)).clamp(-1.0, 1.0);
        final col = v >= 0
            ? Color.lerp(Colors.white, const Color(0xFFB91C1C), v)!
            : Color.lerp(Colors.white, const Color(0xFF1D4ED8), -v)!;
        canvas.drawRect(
          Rect.fromCenter(center: pt, width: step + 0.8, height: step + 0.8),
          Paint()..color = col,
        );
      }
    }
    canvas.restore();
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..color = const Color(0xFF0F172A)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
    final nose = Path()
      ..moveTo(c.dx - r * 0.1, c.dy - r)
      ..lineTo(c.dx, c.dy - r * 1.13)
      ..lineTo(c.dx + r * 0.1, c.dy - r);
    canvas.drawPath(
      nose,
      Paint()
        ..color = const Color(0xFF0F172A)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
    for (final pt in coords) {
      canvas.drawCircle(pt, 1.8, Paint()..color = Colors.white);
      canvas.drawCircle(
        pt,
        1.8,
        Paint()
          ..color = const Color(0xFF1E293B)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.6,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _SimMiniTopoPainter oldDelegate) => true;
}

class _ContinuousTracePainter extends CustomPainter {
  const _ContinuousTracePainter({
    required this.samples,
    required this.sampleRate,
    required this.markers,
    required this.windowSeconds,
  });

  final List<double> samples;
  final double sampleRate;
  final List<dynamic> markers;
  final double windowSeconds;

  @override
  void paint(Canvas canvas, Size size) {
    final nWin = math.min(samples.length, (windowSeconds * sampleRate).round());
    if (nWin < 2) return;
    var maxAbs = 5.0;
    for (var i = 0; i < nWin; i++) {
      maxAbs = math.max(maxAbs, samples[i].abs());
    }
    maxAbs *= 1.15;
    const lp = 36.0, rp = 10.0, tp = 12.0, bp = 20.0;
    final pw = math.max(1.0, size.width - lp - rp);
    final ph = math.max(1.0, size.height - tp - bp);
    double xOf(double sec) => lp + (sec / windowSeconds).clamp(0.0, 1.0) * pw;
    double yOf(double uv) => tp + ph * 0.5 * (1.0 - (uv / maxAbs).clamp(-1.0, 1.0));

    canvas.drawRect(
      Rect.fromLTWH(lp, tp, pw, ph),
      Paint()
        ..color = const Color(0xFFCBD5E1)
        ..style = PaintingStyle.stroke,
    );
    for (final m in markers) {
      final sec = (m.startSeconds as double);
      if (sec < 0 || sec > windowSeconds) continue;
      final x = xOf(sec);
      canvas.drawLine(
        Offset(x, tp),
        Offset(x, tp + ph),
        Paint()
          ..color = const Color(0xFFD97706).withValues(alpha: 0.7)
          ..strokeWidth = 1.1,
      );
    }
    final path = Path();
    for (var i = 0; i < nWin; i++) {
      final pt = Offset(xOf(i / sampleRate), yOf(samples[i]));
      if (i == 0) {
        path.moveTo(pt.dx, pt.dy);
      } else {
        path.lineTo(pt.dx, pt.dy);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = const Color(0xFF0072B2)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
  }

  @override
  bool shouldRepaint(covariant _ContinuousTracePainter oldDelegate) => true;
}

class _IsiHistogramPainter extends CustomPainter {
  const _IsiHistogramPainter({
    required this.isisMs,
    required this.overlapFlags,
  });

  final List<double> isisMs;
  final List<bool> overlapFlags;

  @override
  void paint(Canvas canvas, Size size) {
    if (isisMs.isEmpty) return;
    const lp = 36.0, rp = 10.0, tp = 8.0, bp = 20.0;
    final pw = math.max(1.0, size.width - lp - rp);
    final ph = math.max(1.0, size.height - tp - bp);
    final minV = isisMs.reduce(math.min);
    final maxV = math.max(minV + 50.0, isisMs.reduce(math.max));
    const nBins = 16;
    final counts = List<int>.filled(nBins, 0);
    final overlapCounts = List<int>.filled(nBins, 0);
    for (var i = 0; i < isisMs.length; i++) {
      final b = (((isisMs[i] - minV) / (maxV - minV)) * nBins)
          .floor()
          .clamp(0, nBins - 1);
      counts[b]++;
      if (overlapFlags[i]) overlapCounts[b]++;
    }
    final maxC = math.max(1, counts.reduce(math.max));
    final bw = pw / nBins;
    for (var b = 0; b < nBins; b++) {
      final h = (counts[b] / maxC) * ph;
      final col = overlapCounts[b] > counts[b] * 0.5
          ? const Color(0xFFD97706)
          : const Color(0xFF009E73);
      canvas.drawRect(
        Rect.fromLTWH(lp + b * bw + 1, tp + ph - h, math.max(2.0, bw - 2), h),
        Paint()..color = col.withValues(alpha: 0.75),
      );
    }
    for (final v in [minV, 0.5 * (minV + maxV), maxV]) {
      final x = lp + ((v - minV) / (maxV - minV)) * pw;
      final tpLbl = TextPainter(
        text: TextSpan(
          text: '${v.round()} ms',
          style: const TextStyle(color: Color(0xFF475569), fontSize: 9.5),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tpLbl.paint(
        canvas,
        Offset((x - tpLbl.width / 2).clamp(lp, lp + pw - tpLbl.width), tp + ph + 3),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _IsiHistogramPainter oldDelegate) => true;
}

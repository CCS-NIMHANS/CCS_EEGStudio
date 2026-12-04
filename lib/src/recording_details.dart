import 'theme.dart';
import 'ica_review.dart';
import 'package:flutter/material.dart';
import 'models.dart';
import 'preprocessing_outcome_log.dart';

Map<String, dynamic> _map(Object? value) =>
    value is Map ? Map<String, dynamic>.from(value) : {};

List<String> recordingWarnings(EegRecording recording) =>
    (_map(recording.provenance['summary'])['warnings'] as List? ?? [])
        .map((w) => '$w')
        .where(
          (w) => !w.startsWith(
            'Blink detection filters saved trials independently',
          ),
        )
        .toList();

/// Recorded outcomes are kept separate from requested settings.
List<(String, String)> recordingHistory(EegRecording r) {
  final p = r.provenance;
  final summary = _map(p['summary']);
  final settings = _map(p['preprocessing']);
  final ica = _map(_map(summary['ica'])['ica']);
  final history = <(String, String)>[
    for (final note in ica['notes'] as List? ?? []) ('Method note', '$note'),
    for (final note in summary['warnings'] as List? ?? [])
      if ('$note'.startsWith(
        'Blink detection filters saved trials independently',
      ))
        ('Method note', '$note'),
    (
      'Data',
      '${r.labels.length} channels · ${r.sampleRate.toStringAsFixed(1)} Hz',
    ),
    (
      'Structure',
      r.isEpoched
          ? '${r.epochCount} trials · ${r.epochDurationSeconds.toStringAsFixed(3)} s/trial'
          : 'Continuous',
    ),
    if (r.isEpoched && r.epochTmin != null)
      (
        'Event timing',
        'Trial starts ${r.epochTmin} s relative to its locking event',
      ),
    if (p['source_path'] != null) ('Source', '${p['source_path']}'),
    if (p['created_at'] != null) ('Saved', '${p['created_at']}'),
  ];
  if (summary.isNotEmpty) {
    history.add((
      'Preprocessing',
      recordingWarnings(r).isEmpty ? 'Completed' : 'Completed with warnings',
    ));
    for (final name in ['blink_stage', 'other_stage']) {
      final stage = _map(ica[name]);
      if (stage.isNotEmpty)
        history.add((
          name == 'blink_stage' ? 'ICA: eye / ECG' : 'ICA: other artifacts',
          stage['ran'] == true
              ? '${(stage['removed'] as List? ?? []).length} of ${stage['components']} components removed'
              : 'Skipped${stage['note'] == null ? '' : ': ${stage['note']}'}',
        ));
    }
    if (settings['ica_method'] != null &&
        settings['ica_method'] != 'none' &&
        ica.isEmpty) {
      history.add((
        'ICA / ICLabel',
        'Requested but not completed — see warnings',
      ));
    }
    if (settings['gedai'] == true)
      history.add((
        'GEDAI',
        summary['gedai_reference'] == null
            ? 'Not completed — see warnings'
            : 'Completed · ${summary['gedai_reference']} reference',
      ));
    final bad = summary['bad_channels'] as List? ?? [];
    history.add((
      'Bad channels',
      settings['badchannel'] == false
          ? 'Detection off'
          : bad.isEmpty
          ? 'None detected'
          : bad.join(', '),
    ));
    final interp = summary['interpolated_channels'] as List? ?? [];
    final skipped = summary['skipped_interpolation_channels'] as List? ?? [];
    if (interp.isNotEmpty || skipped.isNotEmpty) {
      history.add((
        'Interpolation',
        'Interpolated: ${interp.isEmpty ? 'none' : interp.join(', ')}'
            '${skipped.isNotEmpty ? ' · Skipped (edge/surround): ${skipped.join(', ')}' : ''}',
      ));
    }
    final outcomes = _map(summary['outcomes']);
    if (outcomes.isNotEmpty) {
      final lost = (outcomes['signal_lost_pct'] as num?)?.toDouble() ?? 0.0;
      final durLost = (outcomes['duration_lost_sec'] as num?)?.toDouble() ?? 0.0;
      history.add((
        'Signal lost',
        '${lost.toStringAsFixed(1)}% (${durLost.toStringAsFixed(2)} s)',
      ));
      final nrmse = (outcomes['signal_change_nrmse_pct'] as num?)?.toDouble();
      final corr = (outcomes['signal_correlation_median'] as num?)?.toDouble();
      final inRms = (outcomes['input_rms_uv'] as num?)?.toDouble() ?? 0.0;
      final outRms = (outcomes['output_rms_uv'] as num?)?.toDouble() ?? 0.0;
      history.add((
        'Signal change',
        '${nrmse != null ? '${nrmse.toStringAsFixed(1)}% NRMSE (r=${corr?.toStringAsFixed(3) ?? '-'}) · ' : ''}'
            'RMS ${inRms.toStringAsFixed(1)} → ${outRms.toStringAsFixed(1)} µV',
      ));
      final outMin = (outcomes['output_range_min_uv'] as num?)?.toDouble() ?? 0.0;
      final outMax = (outcomes['output_range_max_uv'] as num?)?.toDouble() ?? 0.0;
      final p01 = (outcomes['output_p01_uv'] as num?)?.toDouble() ?? 0.0;
      final p99 = (outcomes['output_p99_uv'] as num?)?.toDouble() ?? 0.0;
      history.add((
        'New signal range',
        '[${outMin.toStringAsFixed(1)}, ${outMax.toStringAsFixed(1)}] µV · P1..P99 [${p01.toStringAsFixed(1)}, ${p99.toStringAsFixed(1)}] µV',
      ));
    }
  }
  if (p['epoch_protocol'] != null)
    history.add(('Epoching', 'Saved event protocol and condition labels'));
  if (settings.isNotEmpty) {
    history.add((
      'Filter settings',
      settings['filter'] == true
          ? '${settings['low_hz']}–${settings['high_hz']} Hz · notch ${settings['notch_hz']} Hz'
          : 'Off',
    ));
    history.add((
      'Reference setting',
      '${settings['reference_mode'] ?? 'keep existing'}',
    ));
    history.add((
      'ICA training-copy ASR',
      settings['ica_fit_asr'] == true ? 'Enabled for fit copy only' : 'Off',
    ));
    history.add(('Standalone output ASR', '${settings['asr_mode'] ?? 'off'}'));
  }
  if (p.isEmpty)
    history.add((
      'History',
      'No processing history supplied by this file. The filename alone is not proof of cleaning.',
    ));
  return history;
}

List<String> _earlierSteps(Map<String, dynamic> p, [int depth = 0]) {
  if (depth > 12 || p.isEmpty) return [];
  final protocol = _map(p['epoch_protocol']);
  final summary = _map(p['summary']);
  return [
    if (p['source_path'] != null) 'Source: ${p['source_path']}',
    if (protocol.isNotEmpty)
      'Event trials: ${protocol['tmin']}…${protocol['tmax']} s; conditions ${_map(protocol['marker_groups']).keys.join(', ')}',
    if (summary.isNotEmpty)
      'Preprocessing: ${summary['channels']} channels, ${summary['sample_rate']} Hz',
    for (final warning in summary['warnings'] as List? ?? [])
      'Warning: $warning',
    ..._earlierSteps(_map(p['parent_provenance']), depth + 1),
  ];
}

Future<void> showRecordingDetails(BuildContext context, EegRecording r) =>
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Recording history'),
        content: SizedBox(
          width: 620,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(r.path),
                const SizedBox(height: 12),
                for (final entry in recordingHistory(r))
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 155,
                          child: Text(
                            entry.$1,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                        Expanded(child: SelectableText(entry.$2)),
                      ],
                    ),
                  ),
                if (recordingWarnings(r).isNotEmpty) ...[
                  const Divider(),
                   Text(
                    'Warnings',
                    style: TextStyle(color: CcsTheme.resolve(Color(0xFFD97706), background: false, border: false)),
                  ),
                  for (final warning in recordingWarnings(r))
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: SelectableText(warning),
                    ),
                ],
                if (r.provenance['parent_provenance'] is Map &&
                    (r.provenance['parent_provenance'] as Map).isNotEmpty)
                  ExpansionTile(
                    title: const Text('Earlier processing'),
                    children: [
                      SelectableText(
                        _earlierSteps(
                          _map(r.provenance['parent_provenance']),
                        ).join('\n\n'),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
        actions: [
          if (_map(r.provenance['summary']).isNotEmpty)
            TextButton.icon(
              onPressed: () => showSinglePreprocessingOutcomeDialog(
                context,
                PreprocessingOutcomeEntry.fromRecording(r),
              ),
              icon: const Icon(Icons.fact_check_outlined),
              label: const Text('Outcome log & CSV…'),
            ),
          if (icaReviewReport(r).isNotEmpty)
            TextButton.icon(
              onPressed: () => showIcaReview(context, r),
              icon: const Icon(Icons.grid_view),
              label: const Text('ICA components…'),
            ),

          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );

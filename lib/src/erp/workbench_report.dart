import 'dart:io';
import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'workbench_figures.dart';

Future<String> writeErpWorkbenchReport(
  Map<String, dynamic> result,
  String output, {
  String filename = 'erp_report.pdf',
}) async {
  final font = pw.Font.ttf(
    await rootBundle.load('assets/fonts/DejaVuSans.ttf'),
  );
  final doc = pw.Document(
    title: 'ERP analysis report',
    creator: 'CCS EEG Studio',
    theme: pw.ThemeData.withFont(base: font, bold: font),
  );
  final groups = (result['groups'] as List? ?? []).map(erpMap).toList();
  final files = (result['files'] as List? ?? []).map(erpMap).toList();
  final failures = (result['failures'] as List? ?? []).map(erpMap).toList();
  const blue = PdfColor.fromInt(0xFF1D4ED8),
      muted = PdfColor.fromInt(0xFF64748B);
  String f(dynamic value, [int digits = 3]) =>
      value is num ? value.toStringAsFixed(digits) : 'not available';
  pw.Widget note(String text) =>
      pw.Text(text, style: const pw.TextStyle(fontSize: 9, color: muted));
  pw.Widget title(String text) => pw.Text(
    text,
    style: pw.TextStyle(
      fontSize: 20,
      color: blue,
      fontWeight: pw.FontWeight.bold,
    ),
  );
  pw.Widget table(List<List<String>> data) => pw.TableHelper.fromTextArray(
    data: data,
    headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9),
    cellStyle: const pw.TextStyle(fontSize: 9),
    headerDecoration: const pw.BoxDecoration(
      color: PdfColor.fromInt(0xFFEFF6FF),
    ),
    cellPadding: const pw.EdgeInsets.all(5),
  );
  pw.Widget footer(pw.Context context) => pw.Row(
    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
    children: [
      note('CCS EEG Studio | ERP workbench'),
      note('${context.pageNumber} / ${context.pagesCount}'),
    ],
  );
  for (final g in groups) {
    final wave = await erpPainterPng(
      ErpWorkbenchWavePainter(g),
      width: 1350,
      height: 480,
    );
    final topo = await erpPainterPng(
      ErpWorkbenchTopoPainter(g),
      width: 450,
      height: 450,
    );
    final profile = erpMap(g['profile']);
    final window = erpNumbers(profile['window']),
        baseline = erpNumbers(profile['baseline']);
    final taskFiles = files.where((f) => f['task'] == g['task'] || f['task'] == null).toList();
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4.landscape,
        margin: const pw.EdgeInsets.all(28),
        footer: footer,
        build: (_) => [
          title(
            '${result['report_label'] ?? g['component_name'] ?? g['task']} — grand average',
          ),
          pw.SizedBox(height: 5),
          pw.Text('${g['n_subjects']} participants · ${g['n_files'] ?? taskFiles.length} recordings',
            style: const pw.TextStyle(fontSize: 12)),
          pw.SizedBox(height: 8),
          if (result['recovery_notice'] is String) ...[
            note(result['recovery_notice'] as String),
            pw.SizedBox(height: 6),
          ],
          note('How to read this: lines show the average response to each condition. '
            'The highlighted time window is used for measurements. '
            'The difference line is condition B minus condition A; it is not itself a significance test.'),
          pw.SizedBox(height: 6),
          note(
            'Channels: ${(profile['roi'] as List? ?? []).join(', ')} · Measurement: ${(window.first * 1000).round()}–${(window.last * 1000).round()} ms · Baseline: ${(baseline.first * 1000).round()}–${(baseline.last * 1000).round()} ms · Positive values point upward',
          ),
          pw.SizedBox(height: 8),
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(flex: 3, child: pw.Image(pw.MemoryImage(wave))),
              pw.SizedBox(width: 8),
              pw.Expanded(child: pw.Image(pw.MemoryImage(topo))),
            ],
          ),
          if (g['grand_difference_measurements'] is Map) ...[
            pw.SizedBox(height: 7),
            note(
              'Grand-average difference wave (descriptive): mean ${f(erpMap(g['grand_difference_measurements'])['mean'])} µV; peak ${f(erpMap(g['grand_difference_measurements'])['peak_amplitude'])} µV at ${f((erpMap(g['grand_difference_measurements'])['peak_latency'] as num) * 1000, 1)} ms; 50% area ${f(erpMap(g['grand_difference_measurements'])['fractional_area_latency'] is num ? (erpMap(g['grand_difference_measurements'])['fractional_area_latency'] as num) * 1000 : null, 1)} ms.',
            ),
          ],
          pw.SizedBox(height: 10),
          if (files.length == 1) table([
            ['Component / condition', 'Accepted trials', 'Mean (µV)', 'Peak (µV)', 'Peak latency (ms)', 'Signed AUC (µV s)'],
            for (final row in (files.first['component_measurements'] as List? ?? []).map(erpMap))
              [
                '${row['component']} / ${row['condition']}', '${row['n_trials']}',
                f(erpMap(row['measures'])['mean']), f(erpMap(row['measures'])['peak_amplitude']),
                f(erpMap(row['measures'])['peak_latency'] is num ? (erpMap(row['measures'])['peak_latency'] as num) * 1000 : null, 1),
                f(erpMap(row['measures'])['signed_auc']),
              ],
          ]) else if ((g['statistics'] as List? ?? []).isNotEmpty) table([
            [
              'Measure (B - A across paired participants)',
              'N',
              'Mean difference',
              'p',
              'q (FDR)',
            ],
            for (final s
                in (g['statistics'] as List? ?? [])
                    .map(erpMap)
                    .where((s) => (s['n_subjects'] as num? ?? 0) > 0))
              [
                {
                      'mean': 'Mean amplitude (µV)',
                      'signed_auc': 'Signed AUC (µV s)',
                      'peak_amplitude': 'Peak amplitude (µV)',
                      'peak_latency': 'Peak latency (ms)',
                      'fractional_area_latency': '50% area latency (ms)',
                    }[s['metric']] ??
                    '${s['metric']}',
                '${s['n_subjects']}',
                f(
                  s['mean_difference'] is num &&
                          s['metric'].toString().endsWith('latency')
                      ? (s['mean_difference'] as num) * 1000
                      : s['mean_difference'],
                ),
                s['p'] is num && (s['p'] as num) < .001 ? '<.001' : f(s['p']),
                s['q_fdr'] is num && (s['q_fdr'] as num) < .001
                    ? '<.001'
                    : f(s['q_fdr']),
              ],
          ]),
          if (files.length > 1 && (g['statistics'] as List? ?? []).isEmpty)
            note('Descriptive results only: no participant-level statistical test is available for this component.'),
          pw.SizedBox(height: 8),
          note(
            'Scalp map: where condition B differs from condition A during the highlighted window. '
            '${files.length == 1 ? "This recording is descriptive; no participant-level significance test is reported." : (g['permutation_patterns'] as num? ?? 0) > 0 ? "Outlined channels pass the corrected statistical threshold (p ≤ .05)." : "No corrected spatial significance test is available."}',
          ),
          if (profile['lateralized'] == true)
            note(
              'Lateralized ERP: ipsilateral/contralateral ROI traces, canonical left-event scalp alignment. Maps are contra minus homologous ipsi (antisymmetric); decoding/regression use original physical left/right classes.',
            ),
          pw.SizedBox(height: 8),
          note(
            'Accepted event counts by recording: ${taskFiles.take(10).map((f) => '${f['subject']}: ${f['n_a']}/${f['n_b']}').join(' | ')}${taskFiles.length > 10 ? ' | full counts in JSON' : ''}. ${taskFiles.fold<int>(0, (n, f) => n + ((f['rejected_behavior'] as num?)?.toInt() ?? 0) + ((f['rejected_boundary'] as num?)?.toInt() ?? 0) + ((f['rejected_amplitude'] as num?)?.toInt() ?? 0))} events excluded by behavior, boundaries, or amplitude.',
          ),
        ],
      ),
    );
    final advanced = taskFiles
        .where(
          (f) =>
              f['regression'] != null ||
              f['deconvolution'] != null ||
              f['decoding'] != null,
        )
        .toList();
    if (advanced.isNotEmpty) {
      final first = advanced.first;
      final decoding = erpMap(first['decoding']);
      final png = decoding.isNotEmpty
          ? await erpPainterPng(
              ErpWorkbenchWavePainter(decoding, decode: true),
              width: 1300,
              height: 400,
            )
          : null;
      doc.addPage(
        pw.MultiPage(
          pageFormat: PdfPageFormat.a4.landscape,
          margin: const pw.EdgeInsets.all(30),
          footer: footer,
          build: (_) => [
            title('${g['task']} | advanced analyses'),
            pw.SizedBox(height: 10),
            table([
              [
                'Recording / participant',
                'rERP',
                'Overlap correction',
                'Decoding usable folds',
              ],
              for (final f0 in advanced.take(12))
                [
                  '${f0['subject']}',
                  f0['regression'] != null ? 'OLS fitted' : 'off',
                  f0['deconvolution'] != null ? 'FIR/LSQR fitted' : 'off',
                  '${erpMap(f0['decoding'])['folds_used'] ?? 'off'}',
                ],
            ]),
            pw.SizedBox(height: 12),
            if (png != null) ...[
              pw.Text(
                'Representative participant ${first['subject']} | time-resolved decoding',
                style: const pw.TextStyle(fontSize: 12),
              ),
              pw.Image(pw.MemoryImage(png), height: 215),
              note(
                'AUC and balanced accuracy use original physical event classes. Purged blocked CV avoids shared epoch samples across train/test; all scaling/covariance fitting is training-only. No permutation-based decoding p value is supplied.',
              ),
            ],
            note(
              'rERP exports intercept, class effect, centered RT (when complete), and any numeric trial metadata predictors at every channel/time bin. Overlap correction fits continuous data with class events and other stimulus/response nuisance events. Inspect convergence, event counts and coefficients in the Models tab and erp_results.ccserp. Conventional trial exclusions do not mask the continuous overlap model; its population/design must be reviewed separately.',
            ),
          ],
        ),
      );
    }
  }
  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4.landscape,
      margin: const pw.EdgeInsets.all(30),
      footer: footer,
      build: (_) => [
        title('Recording details & methods'),
        pw.SizedBox(height: 12),
        pw.Text(
          '${files.length} recordings analysed | ${groups.length} components | ${failures.length} files needing attention',
          style: const pw.TextStyle(fontSize: 13),
        ),
        pw.SizedBox(height: 14),
        table([
          ['Participant', 'Recording', 'Accepted trials (A / B)'],
          for (final file in files) [
            '${file['subject']}',
            '${file['path']}'.split(RegExp(r'[\\/]')).last,
            '${file['n_a']} / ${file['n_b']}',
          ],
        ]),
        pw.SizedBox(height: 8),
        table([
          ['Component', 'Participants', 'Recordings', 'Inference'],
          for (final g in groups)
            [
              '${g['component_name'] ?? g['task']}',
              '${g['n_subjects']}',
              '${g['n_files']}',
              (g['n_subjects'] as num? ?? 0) > 1
                  ? ((g['statistics'] as List? ?? []).isEmpty ? 'Descriptive only' : 'Paired subject-level')
                  : 'Descriptive only',
            ],
        ]),
        pw.SizedBox(height: 14),
        note(
          'Suggestions and event classes were reviewed in the workbench. Presets are starting points, not a claim of reproducing every ERP CORE preprocessing or behavioral exclusion. No extra filtering or monitor-delay correction is silently applied.',
        ),
        pw.SizedBox(height: 8),
        note(
          'Mean amplitudes use the sample mean in the reviewed window; signed/positive/negative AUC use trapezoids (µV s). Peak and fractional latency definitions are in the methods documentation. Difference-wave measurements are measured on B minus A, not obtained by subtracting condition peak latencies.',
        ),
        pw.SizedBox(height: 8),
        note(
          'Group inference uses participants, averaging repeated recordings within participant. The shaded difference band is between-participant SEM. Max-|t| sign-flip correction controls the reported channel or channel-time family; TANOVA compares normalized component-window maps. Measurement p values have within-component BH-FDR q values. Trial-level details and all model coefficients remain in the CSV/JSON exports.',
        ),
        for (final g in groups) ...[
          pw.SizedBox(height: 6),
          note('${g['component_name'] ?? g['task']}: TANOVA GMD ${f(g['tanova_gmd'])}, p ${f(g['tanova_p'])}; ${g['permutation_patterns'] ?? 0} sign patterns. ${g['warning'] ?? ''}'),
        ],
        if (files.any(
          (file) => (file['warnings'] as List? ?? []).any(
            (w) => '$w'.startsWith('Input preprocessing:'),
          ),
        )) ...[
          pw.SizedBox(height: 12),
          pw.Text(
            'Input processing warnings',
            style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
          ),
          for (final file in files)
            for (final warning
                in (file['warnings'] as List? ?? [])
                    .where((w) => '$w'.startsWith('Input preprocessing:'))
                    .take(6))
              note('${file['subject']}: $warning'),
        ],
        if (failures.isNotEmpty) ...[
          pw.SizedBox(height: 14),
          pw.Text(
            'Files needing attention',
            style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
          ),
          for (final failure in failures.take(8))
            note(
              '${failure['path'].toString().split(RegExp(r'[\\/]')).last}: ${failure['error']}',
            ),
          if (failures.length > 8)
            note('All failures are listed in erp_results.ccserp.'),
        ],
        pw.SizedBox(height: 18),
        note(
          'References: Kappenman et al. (2021), ERP CORE, doi:10.1016/j.neuroimage.2020.117465. Ehinger & Dimigen (2019), Unfold, doi:10.7717/peerj.7838. The native overlap model implements sparse FIR/stick-basis least squares; it is not the entire Unfold toolbox. Decoding uses purged blocked CV and train-fold scaling; scores alone do not establish above-chance significance.',
        ),
      ],
    ),
  );
  final bytes = await doc.save();
  final file = File('$output/$filename');
  await file.writeAsBytes(bytes);
  if (files.length == 1 && filename == 'erp_report.pdf') {
    final stem = (files.first['path'] as String? ?? '')
        .split(RegExp(r'[/\\]'))
        .last
        .replaceAll(
          RegExp(
            r'(?:\.(?:json|ccseeg|edf|set|vhdr|fif|mat|orb|xdf|signal))+$',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(
          RegExp(r'(?:[-_]epo(?:ched)?|_clean)+$', caseSensitive: false),
          '',
        );
    if (stem.isNotEmpty && stem != 'erp') {
      try {
        final namedFile = File('$output/${stem}_erp_report.pdf');
        await namedFile.writeAsBytes(bytes);
      } catch (_) {}
    }
  }
  return file.path;
}

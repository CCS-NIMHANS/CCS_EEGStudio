import 'dart:convert';
import 'dart:io';

String erpAnalysisFolderForTable(String csvPath) {
  final parent = File(csvPath).parent;
  final separator = RegExp(r'[/\\]');
  if (parent.path.split(separator).last != 'Group_Statistics') {
    return parent.path;
  }
  final above = parent.parent;
  return above.path.split(separator).last == 'Details'
      ? above.parent.path
      : above.path;
}

/// One reopening file, one report and one measurement table at the top level.
/// Supporting exports are retained, never deleted. Legacy folders remain readable.
Future<void> organizeErpAnalysisOutput(
  String output,
  Map<String, dynamic> result,
) async {
  final directory = Directory(output);
  await directory.create(recursive: true);
  await File(
    '$output/erp_results.ccserp',
  ).writeAsString(jsonEncode(result), flush: true);
  const primary = {
    'erp_results.ccserp',
    'erp_report.pdf',
    'erp_component_measurements.csv',
  };
  final entries = await directory.list(followLinks: false).toList();
  for (final entry in entries.whereType<File>()) {
    final name = entry.uri.pathSegments.last;
    if (primary.contains(name)) continue;
    final recording =
        name.endsWith('_erp_results.ccserp') ||
        name.endsWith('_erp_report.pdf');
    final supporting =
        const {
          'erp_measurements.csv',
          'erp_group_statistics.csv',
          'erp_waveforms.csv',
          'erp_trial_measurements.csv',
          'erp_model_coefficients.csv',
          'erp_grand_average_waveforms.csv',
          'erp_figure_1_waveforms.svg',
          'erp_figure_3_interaction.svg',
        }.contains(name) ||
        name.endsWith('_erp_waveforms.csv') ||
        name.endsWith('_erp_measurements.csv') ||
        name.endsWith('_erp_model_coefficients.csv');
    if (!recording && !supporting) continue;
    final details = '$output/Details${recording ? '/Recordings' : '/Exports'}';
    await Directory(details).create(recursive: true);
    final target = File('$details/$name');
    // Replace only the same generated export; unrelated input files are untouched.
    await entry.copy(target.path);
    await entry.delete();
  }
  await Directory('$output/Details').create(recursive: true);
  await File('$output/Details/erp_analysis.json').writeAsString(
    jsonEncode({
      'schema': 'ccs-erp-analysis-v1',
      'base_directory': '..',
      'waveforms': 'erp_results.ccserp',
      'report': 'erp_report.pdf',
      'measurements': 'erp_component_measurements.csv',
      'details': 'Details',
      'recordings': (result['files'] as List? ?? []).length,
    }),
  );
  await File('$output/OPEN_ERP_ANALYSIS.txt').writeAsString(
    'OPEN THIS FOLDER IN CCS EEG STUDIO\n\n'
    'Use Open saved ERP analysis in the ERP batch header.\n'
    'erp_results.ccserp: reopen all recordings, conditions and waveforms.\n'
    'erp_report.pdf: readable report for viewing or sharing.\n'
    'erp_component_measurements.csv: measurement table including conditions and differences.\n'
    'Details: optional supporting exports and statistics inputs; not required to reopen.\n\n'
    'Statistics inputs are generated when you open group analysis. They are reshaped\n'
    'views of the measurement data, not another analysis to choose between.\n',
  );
}

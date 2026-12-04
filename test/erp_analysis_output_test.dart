import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:ccs_eeg_app/src/erp/analysis_output.dart';

void main() {
  test('analysis output has one canonical cache and retains details and inputs', () async {
    final dir = Directory.systemTemp.createTempSync('erp_analysis_output');
    addTearDown(() => dir.deleteSync(recursive: true));
    for (final name in ['erp_report.pdf', 'erp_component_measurements.csv',
      'erp_measurements.csv', 'erp_waveforms.csv', 'S01_erp_results.ccserp', 'input.edf', 'erp_notes.csv']) {
      File('${dir.path}/$name').writeAsStringSync(name);
    }
    await organizeErpAnalysisOutput(dir.path, {'schema': 'ccs-erp-workbench-v1', 'files': [{'subject': 'S01'}]});
    expect(File('${dir.path}/erp_report.pdf').existsSync(), isTrue);
    expect(File('${dir.path}/erp_component_measurements.csv').existsSync(), isTrue);
    expect(File('${dir.path}/Details/Exports/erp_measurements.csv').readAsStringSync(), 'erp_measurements.csv');
    expect(File('${dir.path}/Details/Recordings/S01_erp_results.ccserp').existsSync(), isTrue);
    expect(File('${dir.path}/input.edf').readAsStringSync(), 'input.edf');
    expect(File('${dir.path}/erp_notes.csv').existsSync(), isTrue);
    final manifest = jsonDecode(File('${dir.path}/Details/erp_analysis.json').readAsStringSync());
    expect(manifest['waveforms'], 'erp_results.ccserp');
    await organizeErpAnalysisOutput(dir.path, {'files': [{'subject':'S02'}]});
    expect(jsonDecode(File('${dir.path}/erp_results.ccserp').readAsStringSync())['files'][0]['subject'], 'S02');
  });
  test('statistics tables resolve both new and legacy analysis roots', () {
    expect(erpAnalysisFolderForTable('/data/Study/Details/Group_Statistics/input.csv'), '/data/Study');
    expect(erpAnalysisFolderForTable('/data/Study/Group_Statistics/input.csv'), '/data/Study');
    expect(erpAnalysisFolderForTable('/data/Study/input.csv'), '/data/Study');
  });
}

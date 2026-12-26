import '../recording_subject.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import '../extraction_service.dart';

class ErpWorkbenchService {
  Process? _process;
  void cancel() => _process?.kill();
  Future<Map<String, dynamic>> execute(
    List<Map<String, dynamic>> inputs,
    Map<String, dynamic> options,
    String output, {
    bool inspect = false,
    void Function(double, String)? progress,
  }) async {
    final temp = await Directory.systemTemp.createTemp('ccs_erp_workbench_');
    try {
      final job = File('${temp.path}/job.json');
      await job.writeAsString(
        jsonEncode({
          'job_type': inspect ? 'inspect_erp' : 'erp_workbench',
          'inputs': inputs,
          'output': output,
          'options': options,
        }),
      );
      if (inspect) {
        final result = await Process.run(ExtractionService.findEngine(), [
          job.path,
        ]);
        if (result.exitCode != 0) throw StateError('${result.stderr}');
        return Map<String, dynamic>.from(jsonDecode('${result.stdout}') as Map);
      }
      final process = await Process.start(ExtractionService.findEngine(), [
        job.path,
      ]);
      _process = process;
      final done = process.stdout.drain<void>();
      final errors = <String>[];
      final stderr = process.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
            if (line.startsWith('PROGRESS ')) {
              final fields = line.split(' ');
              progress?.call(
                (double.tryParse(fields[1]) ?? 0) / 100,
                fields.skip(2).join(' '),
              );
            } else {
              errors.add(line);
            }
          });
      final code = await process.exitCode;
      await done;
      await stderr.cancel();
      _process = null;
      if (code != 0)
        throw StateError(
          errors.isEmpty ? 'ERP engine stopped' : errors.join('\n'),
        );
      final isPreview = options['grand_average_preview'] == true;
      final outPath = isPreview
          ? '$output/grand_average_preview.json'
          : (await File('$output/erp_results.ccserp').exists()
              ? '$output/erp_results.ccserp'
              : '$output/erp_results.json');
      // Batch waveform files can reach hundreds of megabytes: decode them off the UI thread.
      return await _decodeFile(outPath);
    } finally {
      if (await temp.exists()) await temp.delete(recursive: true);
    }
  }

  static Future<Map<String, dynamic>> _decodeFile(String path) => Isolate.run(
    () => Map<String, dynamic>.from(
      jsonDecode(File(path).readAsStringSync()) as Map,
    ),
  );

  Future<Map<String, dynamic>> runErspItc(Map<String, dynamic> payload) async {
    return _runDirectJob({'job_type': 'ersp_itc', ...payload});
  }

  Future<Map<String, dynamic>> runGroupErspItc(
    Map<String, dynamic> payload,
  ) async {
    return _runDirectJob({'job_type': 'group_ersp_itc', ...payload});
  }

  Future<Map<String, dynamic>> runWithinErpStats(
    Map<String, dynamic> payload,
  ) async {
    return _runDirectJob({'job_type': 'erp_within_stats', ...payload});
  }

  Future<Map<String, dynamic>> _runDirectJob(
    Map<String, dynamic> payload,
  ) async {
    final temp = await Directory.systemTemp.createTemp('ccs_erp_direct_');
    try {
      final job = File('${temp.path}/job.json');
      await job.writeAsString(jsonEncode(payload));
      final result = await Process.run(ExtractionService.findEngine(), [
        job.path,
      ]);
      if (result.exitCode != 0) {
        throw StateError(
          '${result.stderr}'.trim().isEmpty
              ? 'Engine error (exit ${result.exitCode})'
              : '${result.stderr}',
        );
      }
      return Map<String, dynamic>.from(jsonDecode('${result.stdout}') as Map);
    } finally {
      if (await temp.exists()) await temp.delete(recursive: true);
    }
  }
}

/// Extract participant / subject identifier generically from path, directory hierarchy,
/// or BIDS entities, avoiding across-file collisions when filenames share default names.
String extractRecordingSubject(String path) {
  final explicit = recordingSubject(path);
  if (explicit != null) return explicit;
  final file = File(path);
  final stem = file.uri.pathSegments.isNotEmpty
      ? file.uri.pathSegments.last.replaceFirst(RegExp(r'\.[^.]+$'), '')
      : '';
  final parent = file.parent.uri.pathSegments.length >= 2
      ? file.parent.uri.pathSegments[file.parent.uri.pathSegments.length - 2]
      : '';
  final parentClean = parent.trim().toLowerCase();
  const genericDirs = {
    'eeg',
    'raw',
    'data',
    'sourcedata',
    'eegdata',
    'bids',
    'desktop',
    'downloads',
    'documents',
    'temp',
    'tmp',
    'default',
    'run',
    'session',
  };

  final isGenericStem =
      stem.toLowerCase().startsWith('sub-p001_ses-s001_task-default') ||
      stem.toLowerCase() == 'eeg' ||
      stem.toLowerCase() == 'recording' ||
      stem.toLowerCase() == 'data' ||
      stem.toLowerCase() == 'raw';

  if (parent.isNotEmpty && !genericDirs.contains(parentClean) && isGenericStem) {
    return parent;
  }

  if (parent.startsWith('sub-')) {
    return parent.substring(4);
  }

  final subMatch = RegExp(r'\bsub-([a-zA-Z0-9]+)\b').firstMatch(stem);
  if (subMatch != null) {
    final sub = subMatch.group(1)!;
    if ((sub == 'P001' || sub.toLowerCase() == 'default') &&
        parent.isNotEmpty &&
        !genericDirs.contains(parentClean)) {
      return parent;
    }
    return sub;
  }

  final first = stem.split('_').first.trim();
  if (first.isNotEmpty && first != 'unknown') {
    var clean = first.replaceAll(
      RegExp(r'(?:-epo|_clean)+$', caseSensitive: false),
      '',
    );
    // Split concatenated subject+session IDs (e.g. SAMPLE013SESSION03 -> SAMPLE013).
    final concatMatch = RegExp(
      r'^([A-Za-z]+[-_]?\d+)(?:[-_]?(?:session|ses|visit|run|tp)\d+.*)$',
      caseSensitive: false,
    ).firstMatch(clean);
    if (concatMatch != null) {
      clean = concatMatch.group(1)!;
    }
    if (clean.isNotEmpty) return clean;
  }

  if (parent.isNotEmpty && !genericDirs.contains(parentClean)) {
    return parent;
  }

  return 'unknown';
}

/// Prefer cleaned counterparts, preserve subject/task pairs, skip resource forks.
List<String> discoverErpRecordings(String directory, {int firstSubjects = 0}) {
  final paths = Directory(directory)
      .listSync(recursive: true, followLinks: false)
      .whereType<File>()
      .map((f) => f.path)
      .where(
        (p) =>
            !p.split(Platform.pathSeparator).last.startsWith('._') &&
            (p.toLowerCase().endsWith('.edf') ||
                p.toLowerCase().endsWith('.fif') ||
                p.toLowerCase().endsWith('.xdf') ||
                (p.toLowerCase().endsWith('.ccseeg.json') ||
                    p.toLowerCase().endsWith('.ccseeg'))),
      )
      .toList();
  final existing = paths.toSet();
  final chosen = paths
      .where(
        (p) =>
            !p.toLowerCase().endsWith('.edf') ||
            p.toLowerCase().endsWith('.fif') ||
            p.toLowerCase().endsWith('.xdf') ||
            p.toLowerCase().endsWith('_cleaned.edf') ||
            !existing.contains(
              p.replaceFirst(
                RegExp(r'\.edf$', caseSensitive: false),
                '_cleaned.edf',
              ),
            ),
      )
      .toList();
  chosen.sort((a, b) {
    final x = int.tryParse(
          a.split(Platform.pathSeparator).last.split('_').first,
        ),
        y = int.tryParse(b.split(Platform.pathSeparator).last.split('_').first);
    if (x != null && y != null && x != y) return x.compareTo(y);
    return a.compareTo(b);
  });
  if (firstSubjects <= 0) return chosen;
  final subjects = <String>{};
  return chosen.where((p) {
    final subject = extractRecordingSubject(p);
    if (subjects.contains(subject)) return true;
    if (subjects.length >= firstSubjects) return false;
    subjects.add(subject);
    return true;
  }).toList();
}

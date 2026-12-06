import '../theme.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xml/xml.dart';

import 'workbench_service.dart';

/// Reads `.xlsx`, `.csv`, and `.tsv` sheets in pure Dart.
class TabularSheetReader {
  static Future<({List<String> headers, List<List<String>> rows})> read(
    String path,
  ) async {
    final lower = path.toLowerCase();
    if (lower.endsWith('.xlsx')) {
      return _readXlsx(path);
    }
    final content = await File(path).readAsString();
    final delim = lower.endsWith('.tsv') ? '\t' : ',';
    final lines = const LineSplitter()
        .convert(content)
        .where((l) => l.trim().isNotEmpty)
        .toList();
    if (lines.isEmpty) return (headers: <String>[], rows: <List<String>>[]);
    final parsed = lines.map((l) => _splitDelimitedLine(l, delim)).toList();
    final headers = parsed.first.map((h) => h.trim()).toList();
    final rows = parsed.skip(1).toList();
    return (headers: headers, rows: rows);
  }

  static List<String> _splitDelimitedLine(String line, String delim) {
    if (delim == '\t') return line.split('\t').map((e) => e.trim()).toList();
    final out = <String>[];
    final buf = StringBuffer();
    var inQuotes = false;
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (ch == '"') {
        if (inQuotes && i + 1 < line.length && line[i + 1] == '"') {
          buf.write('"');
          i++;
        } else {
          inQuotes = !inQuotes;
        }
      } else if (ch == ',' && !inQuotes) {
        out.add(buf.toString().trim());
        buf.clear();
      } else {
        buf.write(ch);
      }
    }
    out.add(buf.toString().trim());
    return out;
  }

  static Future<({List<String> headers, List<List<String>> rows})> _readXlsx(
    String path,
  ) async {
    final bytes = await File(path).readAsBytes();
    final archive = ZipDecoder().decodeBytes(bytes);

    final sharedStrings = <String>[];
    final ssEntry = archive.files
        .where((f) => f.name == 'xl/sharedStrings.xml')
        .firstOrNull;
    if (ssEntry != null) {
      final doc = XmlDocument.parse(utf8.decode(ssEntry.content as List<int>));
      for (final si in doc.findAllElements('si')) {
        final buf = StringBuffer();
        for (final t in si.findAllElements('t')) {
          buf.write(t.innerText);
        }
        sharedStrings.add(buf.toString());
      }
    }

    final sheetEntry = archive.files
        .where(
          (f) =>
              f.name.startsWith('xl/worksheets/sheet') &&
              f.name.endsWith('.xml'),
        )
        .toList()
      ..sort((a, b) => a.name.compareTo(b.name));
    if (sheetEntry.isEmpty) {
      return (headers: <String>[], rows: <List<String>>[]);
    }

    final doc = XmlDocument.parse(
      utf8.decode(sheetEntry.first.content as List<int>),
    );
    final rawRows = <List<String>>[];
    var maxCols = 0;

    for (final rowEl in doc.findAllElements('row')) {
      final rowMap = <int, String>{};
      var fallbackCol = 0;
      for (final cEl in rowEl.findElements('c')) {
        final ref = cEl.getAttribute('r') ?? '';
        final colIdx = ref.isNotEmpty ? _colRefToIndex(ref) : fallbackCol;
        fallbackCol = colIdx + 1;
        final type = cEl.getAttribute('t') ?? '';
        var val = '';
        if (type == 'inlineStr') {
          val = cEl.findAllElements('t').map((e) => e.innerText).join();
        } else {
          final vEl = cEl.findElements('v').firstOrNull;
          final rawVal = vEl?.innerText ?? '';
          if (type == 's') {
            final idx = int.tryParse(rawVal);
            val = (idx != null && idx >= 0 && idx < sharedStrings.length)
                ? sharedStrings[idx]
                : rawVal;
          } else {
            val = rawVal;
          }
        }
        rowMap[colIdx] = val.trim();
        if (colIdx + 1 > maxCols) maxCols = colIdx + 1;
      }
      if (rowMap.isNotEmpty) {
        rawRows.add(List.generate(maxCols, (i) => rowMap[i] ?? ''));
      }
    }

    if (rawRows.isEmpty) return (headers: <String>[], rows: <List<String>>[]);
    final headers = rawRows.first
        .map((h) => h.trim())
        .toList();
    final rows = rawRows
        .skip(1)
        .where((r) => r.any((c) => c.trim().isNotEmpty))
        .map((r) => List.generate(headers.length, (i) => i < r.length ? r[i] : ''))
        .toList();
    return (headers: headers, rows: rows);
  }

  static int _colRefToIndex(String ref) {
    var col = 0;
    for (var i = 0; i < ref.length; i++) {
      final code = ref.codeUnitAt(i);
      if (code >= 65 && code <= 90) {
        col = col * 26 + (code - 64);
      } else if (code >= 97 && code <= 122) {
        col = col * 26 + (code - 96);
      } else {
        break;
      }
    }
    return math.max(0, col - 1);
  }
}

/// Rule inferred from an interactive filename crop.
class FilenameCropRule {
  const FilenameCropRule({
    required this.label,
    required this.pattern,
    required this.isFixedSlice,
    required this.start,
    required this.end,
  });

  final String label;
  final String pattern;
  final bool isFixedSlice;
  final int start;
  final int end;

  String apply(String filename) {
    if (isFixedSlice) {
      if (start >= filename.length) return '';
      return filename.substring(start, math.min(end, filename.length));
    }
    final m = RegExp(pattern).firstMatch(filename);
    if (m == null) return '';
    return m.groupCount >= 1 ? (m.group(1) ?? m.group(0) ?? '') : (m.group(0) ?? '');
  }

  /// Automatically infers candidate extraction rules from [sampleName]
  /// and the user-cropped range `[start, end)`.
  static List<FilenameCropRule> inferCandidates(
    String sampleName,
    int start,
    int end,
  ) {
    if (start < 0 || end <= start || end > sampleName.length) return const [];
    final cropped = sampleName.substring(start, end);
    final before = sampleName.substring(0, start);
    final after = sampleName.substring(end);

    final out = <FilenameCropRule>[];

    // 1. Alpha-prefix + digits pattern (e.g., SESSION03 -> SESSION\d+, SKYMED013 -> SKYMED\d+)
    final alphaNum = RegExp(r'^([A-Za-z]+)(\d+)$').firstMatch(cropped);
    if (alphaNum != null) {
      final prefix = alphaNum.group(1)!;
      final digits = alphaNum.group(2)!;
      out.add(
        FilenameCropRule(
          label: 'Keyword + digits ($prefix\\d+)',
          pattern: '(${RegExp.escape(prefix)}\\d+)',
          isFixedSlice: false,
          start: start,
          end: end,
        ),
      );
      out.add(
        FilenameCropRule(
          label: 'Alpha(${prefix.length})+Digits(${digits.length})',
          pattern: '([A-Za-z]{${prefix.length}}\\d{${digits.length}})',
          isFixedSlice: false,
          start: start,
          end: end,
        ),
      );
    }

    // 2. Delimiter-bounded token if surrounded by _ or - or start/end
    final leftDelim = before.isEmpty ? '^' : (before.endsWith('_') || before.endsWith('-') ? RegExp.escape(before[before.length - 1]) : null);
    final rightDelim = after.isEmpty ? r'$' : (after.startsWith('_') || after.startsWith('-') || after.startsWith('.') ? RegExp.escape(after[0]) : null);
    if (leftDelim != null && rightDelim != null) {
      out.add(
        FilenameCropRule(
          label: 'Delimiter-bounded token',
          pattern: '$leftDelim([^_\\-.]+)$rightDelim',
          isFixedSlice: false,
          start: start,
          end: end,
        ),
      );
    }

    // 3. Context-anchored pattern (prefix/suffix literal)
    final preCtx = before.length >= 3 ? before.substring(before.length - 3) : before;
    final postCtx = after.length >= 3 ? after.substring(0, 3) : after;
    if (preCtx.isNotEmpty || postCtx.isNotEmpty) {
      final prePat = preCtx.isEmpty
          ? '^'
          : RegExp.escape(preCtx).replaceAll(RegExp(r'\d'), r'\d');
      final postPat = postCtx.isEmpty
          ? r'$'
          : RegExp.escape(postCtx).replaceAll(RegExp(r'\d'), r'\d');
      out.add(
        FilenameCropRule(
          label: 'Context-anchored (${preCtx.isEmpty ? "^" : preCtx} … ${postCtx.isEmpty ? "\$" : postCtx})',
          pattern: '$prePat(.{${cropped.length}})$postPat',
          isFixedSlice: false,
          start: start,
          end: end,
        ),
      );
    }

    // 4. Fixed character position slice
    out.add(
      FilenameCropRule(
        label: 'Fixed position [$start:$end]',
        pattern: 'slice:$start:$end',
        isFixedSlice: true,
        start: start,
        end: end,
      ),
    );

    return out;
  }
}

class FactorGroupingResult {
  const FactorGroupingResult({
    required this.fileFactors,
    required this.participantGroups,
    required this.excludedFiles,
    required this.factorNames,
    this.primaryGroupFactor,
    this.excludedLevelsByFactor = const {},
  });

  final Map<String, Map<String, String>> fileFactors;
  final Map<String, String> participantGroups;
  final Set<String> excludedFiles;
  final List<String> factorNames;
  final String? primaryGroupFactor;
  final Map<String, Set<String>> excludedLevelsByFactor;
}

/// Interactive Factor & Grouping Designer:
/// - Auto-detects factors from folder/BIDS structure, CSV/Excel sheets, and filenames.
/// - Interactive filename cropper to infer factor extraction rules automatically.
/// - Interactive grouping tree and per-factor level chips to include/reject levels or files.
class FactorGroupingDesignerDialog extends StatefulWidget {
  const FactorGroupingDesignerDialog({
    super.key,
    required this.filePaths,
    this.initialFileFactors = const {},
    this.initialParticipantGroups = const {},
    this.initialExcludedFiles = const {},
    this.initialPrimaryGroupFactor,
  });

  final List<String> filePaths;
  final Map<String, Map<String, String>> initialFileFactors;
  final Map<String, String> initialParticipantGroups;
  final Set<String> initialExcludedFiles;
  final String? initialPrimaryGroupFactor;

  static Future<FactorGroupingResult?> show(
    BuildContext context, {
    required List<String> filePaths,
    Map<String, Map<String, String>> initialFileFactors = const {},
    Map<String, String> initialParticipantGroups = const {},
    Set<String> initialExcludedFiles = const {},
    String? initialPrimaryGroupFactor,
  }) {
    return showDialog<FactorGroupingResult>(
      context: context,
      builder: (_) => FactorGroupingDesignerDialog(
        filePaths: filePaths,
        initialFileFactors: initialFileFactors,
        initialParticipantGroups: initialParticipantGroups,
        initialExcludedFiles: initialExcludedFiles,
        initialPrimaryGroupFactor: initialPrimaryGroupFactor,
      ),
    );
  }

  /// Extracts a session token from BIDS (`ses-02`) or concatenated IDs (`SKYMED013SESSION03`).
  static String? extractSessionToken(String stem) {
    final bids = RegExp(
      r'(?:^|_)ses-([A-Za-z0-9]+)',
      caseSensitive: false,
    ).firstMatch(stem);
    if (bids != null) return bids.group(1);

    final concat = RegExp(
      r'(?:^|_|(?<=\d))(?:(session[-_]?\d+)|(visit[-_]?\d+))',
      caseSensitive: false,
    ).firstMatch(stem);
    if (concat != null) {
      return (concat.group(1) ?? concat.group(2))?.toUpperCase();
    }
    return null;
  }

  /// Boundary-safe longest-key match between a metadata lookup and a recording file.
  static Map<String, String>? matchSheetRow(
    String filePath,
    String extractedSubject,
    Map<String, Map<String, String>> lookup,
  ) {
    final subj = extractedSubject.trim().toLowerCase();
    final subjNoPrefix = subj.replaceFirst(RegExp(r'^sub-'), '');
    final base = filePath.split(RegExp(r'[/\\]')).last;
    final stem = base.replaceFirst(RegExp(r'\.[^.]+$'), '').toLowerCase();

    final exact = lookup[subj] ?? lookup[subjNoPrefix] ?? lookup[stem];
    if (exact != null) return exact;

    final sortedEntries = lookup.entries.toList()
      ..sort((a, b) => b.key.length.compareTo(a.key.length));
    for (final entry in sortedEntries) {
      final key = entry.key.trim().toLowerCase();
      if (key.length < 3) continue;
      final candidateTargets = [subj, stem];
      for (final target in candidateTargets) {
        final idx = target.indexOf(key);
        if (idx < 0) continue;
        final afterIdx = idx + key.length;
        final keyEndsDigit = RegExp(r'\d$').hasMatch(key);
        final nextCharIsDigit =
            afterIdx < target.length &&
            RegExp(r'^\d').hasMatch(target.substring(afterIdx, afterIdx + 1));
        if (keyEndsDigit && nextCharIsDigit) continue;
        final prevOk =
            idx == 0 ||
            !RegExp(r'[A-Za-z0-9]$').hasMatch(target.substring(idx - 1, idx));
        if (prevOk || target == subj) {
          return entry.value;
        }
      }
    }
    return null;
  }

  @override
  State<FactorGroupingDesignerDialog> createState() =>
      _FactorGroupingDesignerDialogState();
}

class _FactorGroupingDesignerDialogState
    extends State<FactorGroupingDesignerDialog> {
  final List<String> _factorNames = [];
  // filePath -> {factorName: value}
  final Map<String, Map<String, String>> _fileFactors = {};
  final Set<String> _excludedFiles = {};
  String _primaryGroupFactor = 'Group';
  String _sheetStatus = '';

  // Filename cropper state
  int _cropSampleIndex = 0;
  int _cropStart = 0;
  int _cropEnd = 9;
  final TextEditingController _cropFactorCtrl = TextEditingController(
    text: 'Session',
  );
  int _selectedRuleIdx = 0;

  // Sheet mapping state
  final TextEditingController _sheetPathCtrl = TextEditingController();
  List<String> _sheetHeaders = [];
  List<List<String>> _sheetRows = [];
  String? _sheetKeyCol;
  final Set<String> _sheetImportCols = {};

  // Spreadsheet editor state
  final TextEditingController _gridSearchCtrl = TextEditingController();
  final ScrollController _gridHScroll = ScrollController();
  final ScrollController _gridVScroll = ScrollController();
  String _gridStatus = '';
  int _gridRevision = 0;

  @override
  void initState() {
    super.initState();
    _excludedFiles.addAll(widget.initialExcludedFiles);
    for (final p in widget.filePaths) {
      _fileFactors[p] = Map<String, String>.from(
        widget.initialFileFactors[p] ?? {},
      );
    }
    _autoDetectFactors(initial: true);
    if (widget.filePaths.isNotEmpty) {
      final firstStem = _stem(widget.filePaths.first);
      _cropStart = 0;
      _cropEnd = math.min(9, firstStem.length);
    }
  }

  @override
  void dispose() {
    _cropFactorCtrl.dispose();
    _sheetPathCtrl.dispose();
    _gridSearchCtrl.dispose();
    _gridHScroll.dispose();
    _gridVScroll.dispose();
    super.dispose();
  }

  String _filename(String path) => path.split(RegExp(r'[/\\]')).last;
  String _stem(String path) =>
      _filename(path).replaceFirst(RegExp(r'\.[^.]+$'), '');

  void _ensureFactor(String name) {
    if (!_factorNames.contains(name)) _factorNames.add(name);
  }

  void _autoDetectFactors({bool initial = false}) {
    if (widget.filePaths.isEmpty) return;

    // 1. Subject ID
    _ensureFactor('Subject');
    for (final p in widget.filePaths) {
      final parsedSubj = extractRecordingSubject(p);
      if (!initial || (_fileFactors[p]!['Subject'] ?? '').isEmpty) {
        _fileFactors[p]!['Subject'] = parsedSubj;
      }
    }

    // 2. Session & BIDS entities from filename / path
    final sessionVals = <String, String>{};
    for (final p in widget.filePaths) {
      final ses = FactorGroupingDesignerDialog.extractSessionToken(_stem(p));
      if (ses != null && ses.isNotEmpty) {
        sessionVals[p] = ses;
      }
    }
    if (sessionVals.values.toSet().length >= 2) {
      _ensureFactor('Session');
      for (final p in widget.filePaths) {
        _fileFactors[p]!['Session'] = sessionVals[p] ?? 'Unknown';
      }
    }

    final bidsEntities = <String, RegExp>{
      'Task': RegExp(r'(?:^|_)task-([^_]+)', caseSensitive: false),
      'Run': RegExp(r'(?:^|_)run-([^_]+)', caseSensitive: false),
    };
    for (final entry in bidsEntities.entries) {
      final vals = <String, String>{};
      for (final p in widget.filePaths) {
        final m = entry.value.firstMatch(_stem(p));
        if (m != null) vals[p] = m.group(1)!;
      }
      if (vals.values.toSet().length >= 2) {
        _ensureFactor(entry.key);
        for (final p in widget.filePaths) {
          _fileFactors[p]![entry.key] = vals[p] ?? 'Unknown';
        }
      }
    }

    // 3. Folder structure levels (parent, grandparent) if they vary meaningfully
    final parentVals = <String, String>{};
    final grandVals = <String, String>{};
    for (final p in widget.filePaths) {
      final segs = File(p).uri.pathSegments.where((s) => s.isNotEmpty).toList();
      if (segs.length >= 2) parentVals[p] = segs[segs.length - 2];
      if (segs.length >= 3) grandVals[p] = segs[segs.length - 3];
    }
    if (parentVals.values.toSet().length >= 2 &&
        parentVals.values.toSet().length < widget.filePaths.length) {
      final subjVals = widget.filePaths
          .map((p) => _fileFactors[p]!['Subject'] ?? '')
          .toSet();
      if (!parentVals.values.toSet().every((v) => subjVals.contains(v))) {
        _ensureFactor('Folder_L1');
        for (final p in widget.filePaths) {
          _fileFactors[p]!['Folder_L1'] = parentVals[p] ?? 'Unknown';
        }
      }
    }
    if (grandVals.values.toSet().length >= 2 &&
        grandVals.values.toSet().length <= 12) {
      _ensureFactor('Folder_L2');
      for (final p in widget.filePaths) {
        _fileFactors[p]!['Folder_L2'] = grandVals[p] ?? 'Unknown';
      }
    }

    // 4. Initial participant groups if provided
    if (initial && widget.initialParticipantGroups.isNotEmpty) {
      _ensureFactor('Group');
      for (final p in widget.filePaths) {
        final subj = _fileFactors[p]!['Subject'] ?? extractRecordingSubject(p);
        final g = widget.initialParticipantGroups[subj];
        if (g != null && g.isNotEmpty) {
          _fileFactors[p]!['Group'] = g;
        } else {
          _fileFactors[p]!['Group'] ??= 'Unknown';
        }
      }
    }

    // Collect any pre-existing factors from initialFileFactors
    for (final map in _fileFactors.values) {
      for (final k in map.keys) {
        _ensureFactor(k);
      }
    }
    final preferred = widget.initialPrimaryGroupFactor;
    if (preferred != null && _factorNames.contains(preferred)) {
      _primaryGroupFactor = preferred;
    } else if (_factorNames.contains('Group')) {
      _primaryGroupFactor = 'Group';
    } else if (_factorNames.isNotEmpty) {
      _primaryGroupFactor = _factorNames.first;
    }
    if (mounted && !initial) setState(() {});
  }

  Future<void> _pickAndLoadSheet() async {
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['xlsx', 'csv', 'tsv'],
      dialogTitle: 'Select Group / Factor Mapping Sheet (.xlsx, .csv, .tsv)',
    );
    if (picked == null || picked.files.single.path == null || !mounted) return;
    final path = picked.files.single.path!;
    try {
      final parsed = await TabularSheetReader.read(path);
      if (parsed.headers.isEmpty) {
        setState(() => _sheetStatus = 'Sheet is empty: $path');
        return;
      }
      final keyCol = parsed.headers.firstWhere(
        (h) {
          final l = h.toLowerCase();
          return l.contains('subj') ||
              l == 'id' ||
              l.contains('participant') ||
              l.contains('file');
        },
        orElse: () => parsed.headers.first,
      );
      final importCols = parsed.headers
          .where((h) {
            final l = h.toLowerCase();
            return h != keyCol && l != 'sl.no.' && l != 'sno' && l != 'index';
          })
          .toSet();
      setState(() {
        _sheetPathCtrl.text = path;
        _sheetHeaders = parsed.headers;
        _sheetRows = parsed.rows;
        _sheetKeyCol = keyCol;
        _sheetImportCols
          ..clear()
          ..addAll(importCols);
        _sheetStatus =
            'Loaded ${parsed.rows.length} rows, ${parsed.headers.length} columns.';
      });
    } catch (e) {
      setState(() => _sheetStatus = 'Failed to read sheet: $e');
    }
  }

  void _applySheetMapping() {
    if (_sheetKeyCol == null || _sheetImportCols.isEmpty) return;
    final keyIdx = _sheetHeaders.indexOf(_sheetKeyCol!);
    if (keyIdx < 0) return;

    final lookup = <String, Map<String, String>>{};
    for (final row in _sheetRows) {
      if (keyIdx >= row.length) continue;
      final key = row[keyIdx].trim();
      if (key.isEmpty) continue;
      final map = <String, String>{};
      for (final col in _sheetImportCols) {
        final cIdx = _sheetHeaders.indexOf(col);
        if (cIdx >= 0 && cIdx < row.length) {
          map[col] = row[cIdx].trim();
        }
      }
      lookup[key.toLowerCase()] = map;
    }

    var matched = 0;
    for (final col in _sheetImportCols) {
      _ensureFactor(col);
    }
    for (final p in widget.filePaths) {
      final subj = _fileFactors[p]?['Subject'] ?? extractRecordingSubject(p);
      final hit = FactorGroupingDesignerDialog.matchSheetRow(p, subj, lookup);
      if (hit != null) {
        matched++;
        for (final col in _sheetImportCols) {
          final v = (hit[col] ?? '').trim();
          _fileFactors[p]![col] = v.isEmpty ? 'Unknown' : v;
        }
      } else {
        for (final col in _sheetImportCols) {
          final cur = _fileFactors[p]![col];
          _fileFactors[p]![col] = (cur == null || cur.isEmpty) ? 'Unknown' : cur;
        }
      }
    }
    if (_sheetImportCols.contains('Group')) {
      _primaryGroupFactor = 'Group';
    }
    setState(() {
      _sheetStatus =
          'Mapped ${_sheetImportCols.join(", ")} to $matched / ${widget.filePaths.length} files.';
    });
  }

  void _applyCropRule(FilenameCropRule rule) {
    final name = _cropFactorCtrl.text.trim();
    if (name.isEmpty) return;
    _ensureFactor(name);
    for (final p in widget.filePaths) {
      final val = rule.apply(_filename(p));
      _fileFactors[p]![name] = val.isEmpty ? 'Unknown' : val;
    }
    setState(() {});
  }

  void _removeFactor(String name) {
    setState(() {
      _factorNames.remove(name);
      for (final m in _fileFactors.values) {
        m.remove(name);
      }
      if (_primaryGroupFactor == name) {
        _primaryGroupFactor =
            _factorNames.isNotEmpty ? _factorNames.first : '';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final sampleName = widget.filePaths.isNotEmpty
        ? _filename(widget.filePaths[_cropSampleIndex % widget.filePaths.length])
        : 'SKYMED013SESSION03.edf';
    final safeStart = _cropStart.clamp(0, math.max<int>(0, sampleName.length - 1));
    final safeEnd = _cropEnd.clamp(safeStart + 1, sampleName.length);
    final rules = FilenameCropRule.inferCandidates(
      sampleName,
      safeStart,
      safeEnd,
    );
    final activeRule = rules.isNotEmpty
        ? rules[_selectedRuleIdx.clamp(0, rules.length - 1)]
        : null;

    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.account_tree_outlined, size: 20),
          const SizedBox(width: 8),
          const Expanded(
            child: Text('Factor & Grouping Designer (Folder / Sheet / Filename)'),
          ),
          Text(
            '${widget.filePaths.length - _excludedFiles.length} / ${widget.filePaths.length} files active',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
      content: SizedBox(
        width: 1040,
        height: 640,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildDetectedSummaryBanner(),
            const SizedBox(height: 8),
            Expanded(
              child: Row(
                children: [
                  // Left: Detected Factors, Sheet Import, Filename Extraction
                  Expanded(
                    flex: 5,
                    child: DefaultTabController(
                      length: 4,
                      child: Column(
                        children: [
                          const TabBar(
                            labelPadding: EdgeInsets.symmetric(horizontal: 6),
                            labelStyle: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
                            tabs: [
                              Tab(text: '1. Factors'),
                              Tab(text: '2. Sheet (.xlsx/.csv)'),
                              Tab(text: '3. Filename'),
                              Tab(text: '4. Spreadsheet'),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Expanded(
                            child: TabBarView(
                              children: [
                                _buildFactorsTab(),
                                _buildSheetTab(),
                                _buildCropperTab(
                                  sampleName,
                                  safeStart,
                                  safeEnd,
                                  rules,
                                  activeRule,
                                ),
                                _buildSpreadsheetTab(),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const VerticalDivider(width: 20),
                  // Right: Interactive Grouping Tree
                  Expanded(
                    flex: 4,
                    child: _buildGroupingTree(),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          onPressed: () {
            final groups = <String, String>{};
            final excludedLevels = <String, Set<String>>{};
            for (final factor in _factorNames) {
              final filesByLevel = <String, List<String>>{};
              for (final p in widget.filePaths) {
                final v = (_fileFactors[p]?[factor] ?? '').trim();
                final val = v.isEmpty ? 'Unknown' : v;
                filesByLevel.putIfAbsent(val, () => []).add(p);
              }
              final excludedForFactor = <String>{};
              for (final e in filesByLevel.entries) {
                if (e.value.isNotEmpty &&
                    e.value.every(_excludedFiles.contains)) {
                  excludedForFactor.add(e.key);
                }
              }
              if (excludedForFactor.isNotEmpty) {
                excludedLevels[factor] = excludedForFactor;
              }
            }
            for (final p in widget.filePaths) {
              if (_excludedFiles.contains(p)) continue;
              final subj =
                  _fileFactors[p]?['Subject'] ?? extractRecordingSubject(p);
              final grp = _fileFactors[p]?[_primaryGroupFactor] ?? '';
              if (subj.isNotEmpty && grp.isNotEmpty) {
                groups[subj] = grp;
              }
            }
            Navigator.pop(
              context,
              FactorGroupingResult(
                fileFactors: _fileFactors,
                participantGroups: groups,
                excludedFiles: _excludedFiles,
                factorNames: List<String>.from(_factorNames),
                primaryGroupFactor: _primaryGroupFactor,
                excludedLevelsByFactor: excludedLevels,
              ),
            );
          },
          icon: const Icon(Icons.check, size: 16),
          label: const Text('Apply Factors & Grouping'),
        ),
      ],
    );
  }

  Widget _buildCropperTab(
    String sampleName,
    int safeStart,
    int safeEnd,
    List<FilenameCropRule> rules,
    FilenameCropRule? activeRule,
  ) {
    final cropped = sampleName.substring(safeStart, safeEnd);
    return ListView(
      children: [
         Text(
          'Highlight/crop the part of a sample filename representing a factor (e.g., Subject or Session). Logic is inferred automatically for all files.',
          style: TextStyle(fontSize: 11.5, color: CcsTheme.resolve(Color(0xFF475569))),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _cropFactorCtrl,
                decoration: const InputDecoration(
                  labelText: 'Factor Name (e.g. Session, Subject, Condition)',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton(
              onPressed: widget.filePaths.isEmpty
                  ? null
                  : () => setState(() {
                      _cropSampleIndex =
                          (_cropSampleIndex + 1) % widget.filePaths.length;
                    }),
              child: const Text('Next Sample'),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: CcsTheme.resolve(const Color(0xFFF8F9FB), background: true),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: const Color(0xFFCBD5E1)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              RichText(
                text: TextSpan(
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 15,
                  ),
                  children: [
                    TextSpan(
                      text: sampleName.substring(0, safeStart),
                      style:  TextStyle(color: CcsTheme.resolve(Color(0xFF64748B))),
                    ),
                    TextSpan(
                      text: cropped,
                      style:  TextStyle(
                        color: CcsTheme.resolve(Colors.black),
                        backgroundColor: CcsTheme.resolve(Color(0xFFFBBF24), background: true),
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    TextSpan(
                      text: sampleName.substring(safeEnd),
                      style:  TextStyle(color: CcsTheme.resolve(Color(0xFF64748B))),
                    ),
                  ],
                ),
              ),
              RangeSlider(
                min: 0,
                max: math.max<int>(1, sampleName.length).toDouble(),
                divisions: math.max<int>(1, sampleName.length),
                values: RangeValues(safeStart.toDouble(), safeEnd.toDouble()),
                onChanged: (rv) {
                  setState(() {
                    _cropStart = rv.start.round();
                    _cropEnd = math.max(_cropStart + 1, rv.end.round());
                    _selectedRuleIdx = 0;
                  });
                },
              ),
              Text(
                'Cropped: "$cropped" (chars $safeStart..$safeEnd)',
                style:  TextStyle(fontSize: 11.5, color: CcsTheme.resolve(Color(0xFFD97706))),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        if (rules.isNotEmpty) ...[
          DropdownButtonFormField<int>(
            initialValue: _selectedRuleIdx.clamp(0, rules.length - 1),
            decoration: const InputDecoration(
              labelText: 'Auto-Inferred Extraction Logic',
              isDense: true,
              border: OutlineInputBorder(),
            ),
            items: [
              for (var i = 0; i < rules.length; i++)
                DropdownMenuItem(value: i, child: Text(rules[i].label)),
            ],
            onChanged: (v) {
              if (v != null) setState(() => _selectedRuleIdx = v);
            },
          ),
          const SizedBox(height: 8),
          if (activeRule != null) ...[
            Text(
              'Live preview across ${widget.filePaths.length} files (${widget.filePaths.map((p) => activeRule.apply(_filename(p))).toSet().length} unique values):',
              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            Container(
              height: 150,
              decoration: BoxDecoration(
                border: Border.all(color: const Color(0xFFCBD5E1)),
                borderRadius: BorderRadius.circular(6),
              ),
              child: ListView.builder(
                itemCount: math.min(30, widget.filePaths.length),
                itemExtent: 28,
                itemBuilder: (_, i) {
                  final fn = _filename(widget.filePaths[i]);
                  final val = activeRule.apply(fn);
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            fn,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11),
                          ),
                        ),
                        const Icon(Icons.arrow_forward, size: 12),
                        const SizedBox(width: 6),
                        Text(
                          val.isEmpty ? '(no match)' : val,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: CcsTheme.resolve(val.isEmpty
                                ? Color(0xFFDC2626)
                                : Color(0xFF16A34A)),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 8),
            FilledButton.icon(
              onPressed: () => _applyCropRule(activeRule),
              icon: const Icon(Icons.add_circle_outline, size: 16),
              label: Text('Extract Factor "${_cropFactorCtrl.text.trim()}"'),
            ),
          ],
        ],
      ],
    );
  }

  Widget _buildSheetTab() {
    return ListView(
      children: [
         Text(
          'Load an Excel (.xlsx) or CSV/TSV mapping sheet (e.g. Groups.xlsx) and map columns onto recordings.',
          style: TextStyle(fontSize: 11.5, color: CcsTheme.resolve(Color(0xFF475569))),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _sheetPathCtrl,
                readOnly: true,
                decoration: const InputDecoration(
                  labelText: 'Mapping Sheet Path',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.tonalIcon(
              onPressed: _pickAndLoadSheet,
              icon: const Icon(Icons.upload_file, size: 16),
              label: const Text('Browse…'),
            ),
          ],
        ),
        if (_sheetStatus.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            _sheetStatus,
            style:  TextStyle(fontSize: 11.5, color: CcsTheme.resolve(Color(0xFF3B6EA5))),
          ),
        ],
        if (_sheetHeaders.isNotEmpty) ...[
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            initialValue: _sheetKeyCol,
            decoration: const InputDecoration(
              labelText: 'Join Key Column (matches Subject ID or Filename)',
              isDense: true,
              border: OutlineInputBorder(),
            ),
            items: [
              for (final h in _sheetHeaders)
                DropdownMenuItem(value: h, child: Text(h)),
            ],
            onChanged: (v) => setState(() => _sheetKeyCol = v),
          ),
          const SizedBox(height: 10),
          const Text(
            'Columns to import as Factors:',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final h in _sheetHeaders)
                if (h != _sheetKeyCol)
                  FilterChip(
                    label: Text(h),
                    selected: _sheetImportCols.contains(h),
                    onSelected: (sel) => setState(() {
                      if (sel) {
                        _sheetImportCols.add(h);
                      } else {
                        _sheetImportCols.remove(h);
                      }
                    }),
                  ),
            ],
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _sheetImportCols.isEmpty ? null : _applySheetMapping,
            icon: const Icon(Icons.merge_type, size: 16),
            label: const Text('Map Sheet Columns to Files'),
          ),
        ],
      ],
    );
  }

  Future<void> _addSpreadsheetColumnDialog() async {
    final nameCtrl = TextEditingController();
    final defCtrl = TextEditingController(text: 'Unknown');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add Factor Column'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtrl,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Factor / Column Name (e.g. Group, Diagnosis, Site)',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: defCtrl,
              decoration: const InputDecoration(
                labelText: 'Default Value for Rows',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Add Column'),
          ),
        ],
      ),
    );
    final name = nameCtrl.text.trim();
    final defVal = defCtrl.text.trim().isEmpty ? 'Unknown' : defCtrl.text.trim();
    nameCtrl.dispose();
    defCtrl.dispose();
    if (ok == true && name.isNotEmpty && mounted) {
      setState(() {
        _ensureFactor(name);
        for (final p in widget.filePaths) {
          _fileFactors[p] ??= {};
          _fileFactors[p]![name] =
              (_fileFactors[p]![name] ?? '').trim().isEmpty
                  ? defVal
                  : _fileFactors[p]![name]!;
        }
        if (_primaryGroupFactor.isEmpty || name.toLowerCase() == 'group') {
          _primaryGroupFactor = name;
        }
        _gridRevision++;
        _gridStatus = 'Added column "$name".';
      });
    }
  }

  Future<void> _deleteSpreadsheetColumnDialog() async {
    final deletable = _factorNames.where((f) => f != 'Subject').toList();
    if (deletable.isEmpty) return;
    var selected = deletable.first;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('Delete Factor Column'),
          content: DropdownButtonFormField<String>(
            initialValue: selected,
            decoration: const InputDecoration(
              labelText: 'Select column to remove',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            items: [
              for (final f in deletable)
                DropdownMenuItem(value: f, child: Text(f)),
            ],
            onChanged: (v) {
              if (v != null) setDlg(() => selected = v);
            },
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Delete'),
            ),
          ],
        ),
      ),
    );
    if (ok == true && mounted) {
      _removeFactor(selected);
      setState(() {
        _gridRevision++;
        _gridStatus = 'Removed column "$selected".';
      });
    }
  }

  Future<void> _fillColumnDialog(List<String> visiblePaths) async {
    if (_factorNames.isEmpty) return;
    var col = _factorNames.contains(_primaryGroupFactor)
        ? _primaryGroupFactor
        : _factorNames.first;
    var onlyUnknown = false;
    final valCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('Fill Column Values'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: col,
                decoration: const InputDecoration(
                  labelText: 'Target Column',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                items: [
                  for (final f in _factorNames)
                    DropdownMenuItem(value: f, child: Text(f)),
                ],
                onChanged: (v) {
                  if (v != null) setDlg(() => col = v);
                },
              ),
              const SizedBox(height: 10),
              TextField(
                controller: valCtrl,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Value to fill (e.g. Control, Patient, Session1)',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 6),
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: onlyUnknown,
                onChanged: (v) => setDlg(() => onlyUnknown = v ?? false),
                title: const Text(
                  'Only fill empty or "Unknown" cells',
                  style: TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Fill'),
            ),
          ],
        ),
      ),
    );
    final val = valCtrl.text.trim();
    valCtrl.dispose();
    if (ok == true && val.isNotEmpty && mounted) {
      var updated = 0;
      setState(() {
        for (final p in visiblePaths) {
          final cur = (_fileFactors[p]?[col] ?? '').trim();
          if (onlyUnknown && cur.isNotEmpty && cur.toLowerCase() != 'unknown') {
            continue;
          }
          _fileFactors[p] ??= {};
          _fileFactors[p]![col] = val;
          updated++;
        }
        _gridRevision++;
        _gridStatus = 'Filled "$col" = "$val" on $updated row(s).';
      });
    }
  }

  Future<void> _pasteFromClipboard() async {
    final clip = await Clipboard.getData(Clipboard.kTextPlain);
    final text = clip?.text ?? '';
    if (text.trim().isEmpty) {
      if (mounted) {
        setState(() => _gridStatus = 'Clipboard is empty.');
      }
      return;
    }
    final lines = const LineSplitter()
        .convert(text)
        .where((l) => l.trim().isNotEmpty)
        .toList();
    if (lines.isEmpty) return;

    final delim = lines.first.contains('\t') ? '\t' : ',';
    List<String> splitRow(String l) => l
        .split(delim)
        .map((c) => c.trim().replaceAll(RegExp(r'^"|"$'), ''))
        .toList();

    final parsed = lines.map(splitRow).toList();
    if (parsed.isEmpty) return;

    // Detect if first row looks like a header
    final firstLower = parsed.first.map((c) => c.toLowerCase()).toList();
    final hasHeader = firstLower.any(
      (c) =>
          c == 'subject' ||
          c == 'filename' ||
          c == 'file' ||
          c == 'group' ||
          _factorNames.any((f) => f.toLowerCase() == c),
    );

    if (hasHeader && parsed.length >= 2) {
      final headers = parsed.first;
      final keyIdx = headers.indexWhere((h) {
        final l = h.toLowerCase();
        return l == 'filename' ||
            l == 'file' ||
            l.contains('subj') ||
            l == 'id';
      });
      if (keyIdx >= 0) {
        final importCols = <int, String>{};
        for (var i = 0; i < headers.length; i++) {
          if (i == keyIdx) continue;
          final h = headers[i].trim();
          if (h.isEmpty || h.toLowerCase() == 'include') continue;
          _ensureFactor(h);
          importCols[i] = h;
        }
        final lookup = <String, Map<String, String>>{};
        for (final r in parsed.skip(1)) {
          if (keyIdx >= r.length) continue;
          final k = r[keyIdx].trim().toLowerCase();
          if (k.isEmpty) continue;
          final m = <String, String>{};
          for (final e in importCols.entries) {
            if (e.key < r.length) m[e.value] = r[e.key].trim();
          }
          lookup[k] = m;
        }
        var matched = 0;
        setState(() {
          for (final p in widget.filePaths) {
            final subj =
                _fileFactors[p]?['Subject'] ?? extractRecordingSubject(p);
            final hit = FactorGroupingDesignerDialog.matchSheetRow(
              p,
              subj,
              lookup,
            );
            if (hit != null) {
              matched++;
              _fileFactors[p] ??= {};
              for (final e in hit.entries) {
                if (e.value.isNotEmpty) _fileFactors[p]![e.key] = e.value;
              }
            }
          }
          _gridRevision++;
          _gridStatus = 'Pasted header table: matched $matched / ${widget.filePaths.length} rows.';
        });
        return;
      }
    }

    // Fallback: positional paste into rows (single column -> primaryGroupFactor, or multi-column -> factorNames)
    final startRow = hasHeader ? 1 : 0;
    final dataRows = parsed.skip(startRow).toList();
    final targetCols = dataRows.isNotEmpty && dataRows.first.length == 1
        ? [
            _factorNames.contains(_primaryGroupFactor)
                ? _primaryGroupFactor
                : (_factorNames.isNotEmpty ? _factorNames.first : 'Group'),
          ]
        : List<String>.from(_factorNames);
    for (final c in targetCols) {
      _ensureFactor(c);
    }
    var updated = 0;
    setState(() {
      for (var i = 0; i < dataRows.length && i < widget.filePaths.length; i++) {
        final p = widget.filePaths[i];
        final r = dataRows[i];
        _fileFactors[p] ??= {};
        for (var c = 0; c < targetCols.length && c < r.length; c++) {
          final v = r[c].trim();
          if (v.isNotEmpty) {
            _fileFactors[p]![targetCols[c]] = v;
          }
        }
        updated++;
      }
      _gridRevision++;
      _gridStatus = 'Pasted $updated row(s) into ${targetCols.join(", ")}.';
    });
  }

  Future<void> _exportSpreadsheetCsv() async {
    final outPath = await FilePicker.saveFile(
      dialogTitle: 'Export Grouping Table CSV',
      fileName: 'grouping_factors.csv',
      type: FileType.custom,
      allowedExtensions: ['csv'],
    );
    if (outPath == null || outPath.trim().isEmpty) return;
    String esc(String s) => '"${s.replaceAll('"', '""')}"';
    final buf = StringBuffer();
    buf.writeln(
      ['Include', 'Filename', ..._factorNames].map(esc).join(','),
    );
    for (final p in widget.filePaths) {
      final row = <String>[
        _excludedFiles.contains(p) ? '0' : '1',
        _filename(p),
        for (final f in _factorNames) _fileFactors[p]?[f] ?? '',
      ];
      buf.writeln(row.map(esc).join(','));
    }
    await File(outPath).writeAsString(buf.toString());
    if (mounted) {
      setState(() => _gridStatus = 'Exported CSV to ${_filename(outPath)}.');
    }
  }

  Widget _buildSpreadsheetTab() {
    final q = _gridSearchCtrl.text.trim().toLowerCase();
    final visiblePaths = widget.filePaths.where((p) {
      if (q.isEmpty) return true;
      if (_filename(p).toLowerCase().contains(q)) return true;
      final map = _fileFactors[p] ?? const {};
      return map.values.any((v) => v.toLowerCase().contains(q));
    }).toList();

    final suggestionsByFactor = <String, List<String>>{
      for (final f in _factorNames)
        f: {
          for (final p in widget.filePaths)
            if ((_fileFactors[p]?[f] ?? '').trim().isNotEmpty)
              (_fileFactors[p]![f]!).trim(),
        }.toList()
          ..sort(),
    };

    const includeW = 54.0;
    const fileW = 195.0;
    const colW = 130.0;
    final totalW = includeW + fileW + _factorNames.length * colW;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton.tonalIcon(
              onPressed: _addSpreadsheetColumnDialog,
              icon: const Icon(Icons.add_box_outlined, size: 15),
              label: const Text('+ Add Column', style: TextStyle(fontSize: 11)),
            ),
            OutlinedButton.icon(
              onPressed: _factorNames.any((f) => f != 'Subject')
                  ? _deleteSpreadsheetColumnDialog
                  : null,
              icon: const Icon(Icons.delete_sweep_outlined, size: 15),
              label: const Text('Delete Column', style: TextStyle(fontSize: 11)),
            ),
            OutlinedButton.icon(
              onPressed: () => _fillColumnDialog(visiblePaths),
              icon: const Icon(Icons.format_color_fill, size: 15),
              label: const Text('Fill Column…', style: TextStyle(fontSize: 11)),
            ),
            OutlinedButton.icon(
              onPressed: _pasteFromClipboard,
              icon: const Icon(Icons.content_paste, size: 15),
              label: const Text('Paste (Excel/CSV)', style: TextStyle(fontSize: 11)),
            ),
            OutlinedButton.icon(
              onPressed: _exportSpreadsheetCsv,
              icon: const Icon(Icons.download_outlined, size: 15),
              label: const Text('Export CSV', style: TextStyle(fontSize: 11)),
            ),
            SizedBox(
              width: 170,
              child: TextField(
                controller: _gridSearchCtrl,
                decoration: const InputDecoration(
                  hintText: 'Filter rows…',
                  prefixIcon: Icon(Icons.search, size: 15),
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                  border: OutlineInputBorder(),
                ),
                style: const TextStyle(fontSize: 11.5),
                onChanged: (_) => setState(() {}),
              ),
            ),
          ],
        ),
        if (_gridStatus.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            _gridStatus,
            style: TextStyle(
              fontSize: 11,
              color: CcsTheme.resolve(const Color(0xFF0284C7)),
            ),
          ),
        ],
        const SizedBox(height: 6),
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              border: Border.all(color: const Color(0xFFCBD5E1)),
              borderRadius: BorderRadius.circular(6),
              color: CcsTheme.resolve(Colors.white, background: true),
            ),
            child: Scrollbar(
              controller: _gridHScroll,
              thumbVisibility: true,
              child: SingleChildScrollView(
                controller: _gridHScroll,
                scrollDirection: Axis.horizontal,
                child: SizedBox(
                  width: math.max(totalW, 480.0),
                  child: Column(
                    children: [
                      // Header Row
                      Container(
                        height: 34,
                        decoration: BoxDecoration(
                          color: CcsTheme.resolve(const Color(0xFFF1F5F9), background: true),
                          border: const Border(
                            bottom: BorderSide(color: Color(0xFFCBD5E1)),
                          ),
                        ),
                        child: Row(
                          children: [
                            const SizedBox(
                              width: includeW,
                              child: Center(
                                child: Text(
                                  'Use',
                                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                                ),
                              ),
                            ),
                            const SizedBox(
                              width: fileW,
                              child: Padding(
                                padding: EdgeInsets.symmetric(horizontal: 8),
                                child: Text(
                                  'Recording File',
                                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                                ),
                              ),
                            ),
                            for (final f in _factorNames)
                              Container(
                                width: colW,
                                padding: const EdgeInsets.symmetric(horizontal: 8),
                                decoration: const BoxDecoration(
                                  border: Border(
                                    left: BorderSide(color: Color(0xFFE2E8F0)),
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        f == _primaryGroupFactor ? '$f ★' : f,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                      // Data Rows
                      Expanded(
                        child: Scrollbar(
                          controller: _gridVScroll,
                          thumbVisibility: true,
                          child: ListView.builder(
                            controller: _gridVScroll,
                            itemCount: visiblePaths.length,
                            itemExtent: 36,
                            itemBuilder: (_, idx) {
                              final p = visiblePaths[idx];
                              final included = !_excludedFiles.contains(p);
                              final rowMap = _fileFactors[p] ?? const <String, String>{};
                              return Container(
                                decoration: BoxDecoration(
                                  color: included
                                      ? (idx.isEven
                                            ? Colors.transparent
                                            : CcsTheme.resolve(const Color(0xFFF8FAFC), background: true))
                                      : CcsTheme.resolve(const Color(0xFFFEF2F2), background: true),
                                  border: const Border(
                                    bottom: BorderSide(color: Color(0xFFE2E8F0)),
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    SizedBox(
                                      width: includeW,
                                      child: Checkbox(
                                        value: included,
                                        visualDensity: VisualDensity.compact,
                                        onChanged: (v) => setState(() {
                                          if (v == true) {
                                            _excludedFiles.remove(p);
                                          } else {
                                            _excludedFiles.add(p);
                                          }
                                        }),
                                      ),
                                    ),
                                    SizedBox(
                                      width: fileW,
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(horizontal: 8),
                                        child: Tooltip(
                                          message: p,
                                          child: Text(
                                            _filename(p),
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 11,
                                              decoration: included
                                                  ? null
                                                  : TextDecoration.lineThrough,
                                              color: included
                                                  ? null
                                                  : const Color(0xFFDC2626),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    for (final f in _factorNames)
                                      Container(
                                        width: colW,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 4,
                                          vertical: 3,
                                        ),
                                        decoration: const BoxDecoration(
                                          border: Border(
                                            left: BorderSide(color: Color(0xFFE2E8F0)),
                                          ),
                                        ),
                                        child: _SpreadsheetCellField(
                                          key: ValueKey('cell-$_gridRevision-$p-$f'),
                                          initialValue: rowMap[f] ?? '',
                                          suggestions: suggestionsByFactor[f] ?? const [],
                                          onChanged: (val) {
                                            _fileFactors[p] ??= {};
                                            _fileFactors[p]![f] = val.trim();
                                            setState(() {});
                                          },
                                        ),
                                      ),
                                  ],
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Map<String, List<String>> _filesByLevelForFactor(String factor) {
    final grouped = <String, List<String>>{};
    for (final p in widget.filePaths) {
      final raw = (_fileFactors[p]?[factor] ?? '').trim();
      final val = raw.isEmpty ? 'Unknown' : raw;
      grouped.putIfAbsent(val, () => []).add(p);
    }
    return grouped;
  }

  List<String> _activeUnknownFiles() {
    final out = <String>[];
    for (final p in widget.filePaths) {
      if (_excludedFiles.contains(p)) continue;
      final isUnknownPrimary =
          (_fileFactors[p]?[_primaryGroupFactor] ?? '').trim().toLowerCase() ==
          'unknown';
      final isUnknownAny = _factorNames.any(
        (f) => (_fileFactors[p]?[f] ?? '').trim().toLowerCase() == 'unknown',
      );
      if (isUnknownPrimary || isUnknownAny) {
        out.add(p);
      }
    }
    return out;
  }

  void _excludeAllUnknown() {
    final unknownFiles = _activeUnknownFiles();
    if (unknownFiles.isEmpty) return;
    setState(() => _excludedFiles.addAll(unknownFiles));
  }

  Widget _buildFactorsTab() {
    final activeUnknown = _activeUnknownFiles();
    return ListView(
      padding: const EdgeInsets.only(top: 12, right: 6, bottom: 8),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            FilledButton.tonalIcon(
              onPressed: () => _autoDetectFactors(initial: false),
              icon: const Icon(Icons.auto_fix_high, size: 16),
              label: const Text('Auto-Detect BIDS & Folders'),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: DropdownButtonFormField<String>(
                initialValue: _factorNames.contains(_primaryGroupFactor)
                    ? _primaryGroupFactor
                    : null,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Primary Group Factor',
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 12,
                  ),
                  border: OutlineInputBorder(),
                ),
                items: [
                  for (final f in _factorNames)
                    DropdownMenuItem(
                      value: f,
                      child: Text(f, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => _primaryGroupFactor = v);
                },
              ),
            ),
          ],
        ),
        if (activeUnknown.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: CcsTheme.resolve(Colors.amber.withValues(alpha: 0.10), background: true),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.amber.withValues(alpha: 0.35)),
            ),
            child: Row(
              children: [
                 Icon(
                  Icons.filter_alt_outlined,
                  size: 16,
                  color: CcsTheme.resolve(Color(0xFFB45309)),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${activeUnknown.length} active recording(s) currently tagged "Unknown".',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                ),
                FilledButton.tonal(
                  onPressed: _excludeAllUnknown,
                  child: const Text(
                    'Exclude "Unknown"',
                    style: TextStyle(fontSize: 11),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 12),
        const Text(
          'Defined Factors (click level chips to include / deselect, or reorder hierarchy):',
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 6),
        for (var i = 0; i < _factorNames.length; i++)
          Builder(
            builder: (context) {
              final factor = _factorNames[i];
              final byLevel = _filesByLevelForFactor(factor);
              final sortedLevels = byLevel.keys.toList()..sort();
              return Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 8, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '$factor (${sortedLevels.length} level${sortedLevels.length == 1 ? "" : "s"})',
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.arrow_upward, size: 16),
                            onPressed: i == 0
                                ? null
                                : () => setState(() {
                                    final item = _factorNames.removeAt(i);
                                    _factorNames.insert(i - 1, item);
                                  }),
                          ),
                          IconButton(
                            icon: const Icon(Icons.arrow_downward, size: 16),
                            onPressed: i == _factorNames.length - 1
                                ? null
                                : () => setState(() {
                                    final item = _factorNames.removeAt(i);
                                    _factorNames.insert(i + 1, item);
                                  }),
                          ),
                          if (factor != 'Subject')
                            IconButton(
                              icon: const Icon(Icons.delete_outline, size: 16),
                              onPressed: () => _removeFactor(factor),
                            ),
                        ],
                      ),
                      if (sortedLevels.length <= 40) ...[
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final lvl in sortedLevels)
                              Builder(
                                builder: (context) {
                                  final lvlFiles = byLevel[lvl]!;
                                  final activeCount = lvlFiles
                                      .where((p) => !_excludedFiles.contains(p))
                                      .length;
                                  final isIncluded = activeCount > 0;
                                  final isUnknown =
                                      lvl.toLowerCase() == 'unknown';
                                  return FilterChip(
                                    selected: isIncluded,
                                    visualDensity: VisualDensity.compact,
                                    label: Text(
                                      '$lvl ($activeCount/${lvlFiles.length})',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: CcsTheme.resolve(isUnknown && isIncluded
                                            ? const Color(0xFFB45309)
                                            : null),
                                      ),
                                    ),
                                    onSelected: (selected) => setState(() {
                                      if (selected) {
                                        _excludedFiles.removeAll(lvlFiles);
                                      } else {
                                        _excludedFiles.addAll(lvlFiles);
                                      }
                                    }),
                                  );
                                },
                              ),
                          ],
                        ),
                      ] else
                        Text(
                          '${sortedLevels.length} unique values (use Grouping Tree to toggle individually)',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
      ],
    );
  }

  Widget _buildDetectedSummaryBanner() {
    final activeFiles = [
      for (final p in widget.filePaths)
        if (!_excludedFiles.contains(p)) p,
    ];
    final summaryParts = <Widget>[];
    for (final factor in _factorNames) {
      final counts = <String, int>{};
      for (final p in activeFiles) {
        final raw = (_fileFactors[p]?[factor] ?? '').trim();
        final v = raw.isEmpty ? 'Unknown' : raw;
        counts[v] = (counts[v] ?? 0) + 1;
      }
      final sorted = counts.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      final preview = sorted
          .take(5)
          .map((e) => '${e.key}: ${e.value}')
          .join(', ');
      final extra = sorted.length > 5 ? ', +${sorted.length - 5} more' : '';
      final hasUnknown = counts.keys.any((k) => k == 'Unknown');
      summaryParts.add(
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: CcsTheme.resolve(hasUnknown
                ? Colors.amber.withValues(alpha: 0.14)
                : const Color(0xFFF0F4F8), background: true),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(
              color: hasUnknown
                  ? Colors.amber.withValues(alpha: 0.5)
                  : Color(0xFF0284C7).withValues(alpha: 0.35),
            ),
          ),
          child: Text(
            '$factor (${sorted.length}): $preview$extra',
            style: TextStyle(
              fontSize: 11,
              color: CcsTheme.resolve(hasUnknown ? Color(0xFFD97706) : Color(0xFF0284C7)),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: CcsTheme.resolve(const Color(0xFFF0F4F8), background: true),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0xFFCBD5E1)),
      ),
      child: Row(
        children: [
          Icon(
            _factorNames.isEmpty ? Icons.info_outline : Icons.check_circle_outline,
            size: 16,
            color: CcsTheme.resolve(_factorNames.isEmpty ? const Color(0xFFB45309) : const Color(0xFF16A34A)),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _factorNames.isEmpty
                ?  Text(
                    'No factors detected yet — load a sheet (Tab 2) or extract from filenames (Tab 3).',
                    style: TextStyle(fontSize: 11.5, color: CcsTheme.resolve(Color(0xFFD97706))),
                  )
                : Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: summaryParts,
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildGroupingTree() {
    // Build hierarchical tree using _factorNames (excluding Subject at top if others exist)
    final treeFactors = _factorNames.where((f) => f != 'Subject').toList();
    if (treeFactors.isEmpty) treeFactors.addAll(_factorNames);
    final activeUnknown = _activeUnknownFiles();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 6,
          runSpacing: 2,
          children: [
            const Text(
              'Grouping Tree (Check to Include)',
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold),
            ),
            if (activeUnknown.isNotEmpty)
              TextButton(
                onPressed: _excludeAllUnknown,
                child: Text(
                  'Exclude Unknown (${activeUnknown.length})',
                  style:  TextStyle(fontSize: 11, color: CcsTheme.resolve(Color(0xFFB45309))),
                ),
              ),
            TextButton(
              onPressed: () => setState(() => _excludedFiles.clear()),
              child: const Text(
                'Include All',
                style: TextStyle(fontSize: 11),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              border: Border.all(color: const Color(0xFFCBD5E1)),
              borderRadius: BorderRadius.circular(8),
            ),
            child: ListView(
              children: _buildTreeLevel(widget.filePaths, treeFactors, 0),
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _buildTreeLevel(
    List<String> files,
    List<String> factors,
    int depth,
  ) {
    if (depth >= factors.length) {
      return [
        for (final p in files)
          CheckboxListTile(
            dense: true,
            controlAffinity: ListTileControlAffinity.leading,
            value: !_excludedFiles.contains(p),
            onChanged: (v) => setState(() {
              if (v == true) {
                _excludedFiles.remove(p);
              } else {
                _excludedFiles.add(p);
              }
            }),
            title: Text(
              _filename(p),
              style: const TextStyle(fontSize: 11.5),
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              'Subject: ${_fileFactors[p]?["Subject"] ?? ""}',
              style: const TextStyle(fontSize: 10),
            ),
          ),
      ];
    }

    final factor = factors[depth];
    final grouped = <String, List<String>>{};
    for (final p in files) {
      final val = _fileFactors[p]?[factor] ?? 'Unknown';
      grouped.putIfAbsent(val, () => []).add(p);
    }
    final keys = grouped.keys.toList()..sort();

    return [
      for (final k in keys)
        Builder(
          builder: (context) {
            final branchFiles = grouped[k]!;
            final activeCount =
                branchFiles.where((p) => !_excludedFiles.contains(p)).length;
            final allChecked = activeCount == branchFiles.length;
            final noneChecked = activeCount == 0;
            return ExpansionTile(
              initiallyExpanded: depth == 0 && keys.length <= 6,
              leading: Checkbox(
                tristate: true,
                value: allChecked ? true : (noneChecked ? false : null),
                onChanged: (v) => setState(() {
                  if (v == true) {
                    _excludedFiles.removeAll(branchFiles);
                  } else {
                    _excludedFiles.addAll(branchFiles);
                  }
                }),
              ),
              title: Text(
                '$factor: $k ($activeCount/${branchFiles.length})',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
                overflow: TextOverflow.ellipsis,
              ),
              childrenPadding: const EdgeInsets.only(left: 16),
              children: _buildTreeLevel(branchFiles, factors, depth + 1),
            );
          },
        ),
    ];
  }
}

class _SpreadsheetCellField extends StatefulWidget {
  const _SpreadsheetCellField({
    super.key,
    required this.initialValue,
    required this.suggestions,
    required this.onChanged,
  });

  final String initialValue;
  final List<String> suggestions;
  final ValueChanged<String> onChanged;

  @override
  State<_SpreadsheetCellField> createState() => _SpreadsheetCellFieldState();
}

class _SpreadsheetCellFieldState extends State<_SpreadsheetCellField> {
  late final TextEditingController _ctrl = TextEditingController(
    text: widget.initialValue,
  );

  @override
  void didUpdateWidget(covariant _SpreadsheetCellField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialValue != widget.initialValue &&
        _ctrl.text != widget.initialValue) {
      _ctrl.text = widget.initialValue;
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: TextField(
            controller: _ctrl,
            style: const TextStyle(fontSize: 11),
            decoration: const InputDecoration(
              isDense: true,
              contentPadding: EdgeInsets.symmetric(horizontal: 6, vertical: 6),
              border: OutlineInputBorder(),
            ),
            onChanged: widget.onChanged,
          ),
        ),
        if (widget.suggestions.length > 1)
          PopupMenuButton<String>(
            tooltip: 'Pick existing level',
            padding: EdgeInsets.zero,
            icon: const Icon(Icons.arrow_drop_down, size: 16),
            onSelected: (v) {
              _ctrl.text = v;
              widget.onChanged(v);
            },
            itemBuilder: (_) => [
              for (final s in widget.suggestions)
                PopupMenuItem(
                  value: s,
                  height: 28,
                  child: Text(s, style: const TextStyle(fontSize: 11)),
                ),
            ],
          ),
      ],
    );
  }
}

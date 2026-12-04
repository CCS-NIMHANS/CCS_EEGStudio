import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

bool _directoryPickerBusy = false;

bool _isSlowNetworkMount(String path) =>
    path.startsWith('/Volumes/') || path.startsWith(r'\\');

/// Resolves a fast, reachable initial directory for native folder dialogs so
/// macOS NSOpenPanel does not freeze restoring a slow SMB/network
/// `NSNavLastRootDirectory`.
Future<String?> resolveSafeInitialDirectory({
  String? currentDirectory,
  String? fallbackFilePath,
}) async {
  Future<bool> quickExists(String dirPath) async {
    if (dirPath.trim().isEmpty) return false;
    try {
      return await Directory(dirPath)
          .exists()
          .timeout(const Duration(milliseconds: 250), onTimeout: () => false);
    } catch (_) {
      return false;
    }
  }

  final cur = currentDirectory?.trim();
  if (cur != null && cur.isNotEmpty && await quickExists(cur)) {
    return cur;
  }
  final fallback = fallbackFilePath?.trim();
  if (fallback != null && fallback.isNotEmpty) {
    final parent = File(fallback).parent.path;
    if (!_isSlowNetworkMount(parent) && await quickExists(parent)) {
      return parent;
    }
  }
  final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
  if (home != null && home.isNotEmpty && await quickExists(home)) {
    return home;
  }
  return null;
}

/// Opens the native folder picker with re-entrancy protection and a safe
/// non-blocking `initialDirectory` fallback.
Future<String?> pickDirectorySafe({
  String? dialogTitle,
  String? currentDirectory,
  String? fallbackFilePath,
}) async {
  if (_directoryPickerBusy) return null;
  _directoryPickerBusy = true;
  try {
    final initialDir = await resolveSafeInitialDirectory(
      currentDirectory: currentDirectory,
      fallbackFilePath: fallbackFilePath,
    );
    await Future<void>.delayed(Duration.zero);
    return await FilePicker.getDirectoryPath(
      dialogTitle: dialogTitle,
      initialDirectory: initialDir,
      lockParentWindow: !Platform.isMacOS,
    );
  } finally {
    _directoryPickerBusy = false;
  }
}

bool matchesFilename(String path, String patterns) {
  final name = path.split(RegExp(r'[\\/]')).last;
  return patterns.split(';').where((s) => s.trim().isNotEmpty).any((pattern) {
    final regex = pattern
        .trim()
        .split('')
        .map(
          (c) => c == '*'
              ? '.*'
              : c == '?'
              ? '.'
              : RegExp.escape(c),
        )
        .join();
    return RegExp('^$regex\$', caseSensitive: false).hasMatch(name);
  });
}

/// Plain filename keywords; wildcard syntax remains available separately.
bool matchesFilenameKeywords(String path, String query, {bool matchAll = true}) {
  final name = path.split(RegExp(r'[\\/]')).last.toLowerCase();
  final words = query.split(RegExp(r'[,;\n]+'))
      .map((s) => s.trim().toLowerCase()).where((s) => s.isNotEmpty).toList();
  if (words.isEmpty) return true;
  return matchAll ? words.every(name.contains) : words.any(name.contains);
}

/// Check a small header, never decode a multi-hundred-MB signal just to list it.
bool isEegRecordingFile(String path) {
  final lower = path.toLowerCase();
  const signalExtensions = [
    'edf',
    'set',
    'fif',
    'vhdr',
    'mat',
    'orb',
    'signal',
    'ccseeg',
    'xdf',
    'json',
  ];
  if (!signalExtensions.any((ext) => lower.endsWith('.$ext'))) return false;
  if (!lower.endsWith('.json')) return true;
  if (RegExp(
    r'\.(?:preprocessing|preparation|analysis)\.json$',
  ).hasMatch(lower))
    return false;
  try {
    final file = File(path).openSync();
    try {
      final header = utf8.decode(file.readSync(65536), allowMalformed: true);
      return RegExp(r'"format"\s*:\s*"ccseeg-v1"').hasMatch(header);
    } finally {
      file.closeSync();
    }
  } catch (_) {
    return false;
  }
}

/// A role label, not a new filename: companion files stay beside the signal.
String recordingFileDescription(String path) {
  final lower = path.toLowerCase();
  if (lower.endsWith('.xdf'))
    return 'XDF container · choose signal stream on open';
  final trialName = RegExp(
    r'(?:-epo|_epo|_epoched)(?:[_.-]|$)',
  ).hasMatch(lower);
  final cleaned = RegExp(r'(?:_clean|-clean|_preprocessed)').hasMatch(lower);
  var epochs = trialName;
  if (lower.endsWith('.ccseeg') || lower.endsWith('.json')) {
    try {
      final file = File(path).openSync();
      try {
        final head = utf8.decode(file.readSync(65536), allowMalformed: true);
        epochs =
            epochs ||
            RegExp(r'"source_epoch_samples"\s*:\s*[1-9]').hasMatch(head);
      } finally {
        file.closeSync();
      }
    } catch (_) {
      /* The loader reports unreadable recordings on open. */
    }
  } else {
    try {
      final sidecar = File('$path.ccsmeta');
      if (sidecar.existsSync() && sidecar.lengthSync() < 4 * 1024 * 1024) {
        final meta = jsonDecode(sidecar.readAsStringSync()) as Map;
        epochs = epochs || ((meta['source_epoch_samples'] as num?) ?? 0) > 0;
      }
    } catch (_) {
      /* Companion validation happens during loading. */
    }
  }
  return '${epochs
          ? 'Saved epochs → ERP averaging'
          : cleaned
          ? 'Preprocessed EEG → Epochs / features'
          : 'EEG recording → inspect / preprocess / epoch'}'
      '${lower.endsWith('.json') ? ' · legacy signal JSON' : ''}';
}

Future<FilePickerResult?> pickFilteredFiles(
  BuildContext context, {
  bool allowMultiple = false,
  FileType type = FileType.custom,
  List<String>? allowedExtensions,
  String? dialogTitle,
  bool recordingsOnly = false,
  List<String> initialPaths = const [],
}) async {
  final pattern = TextEditingController();
  var paths = initialPaths.toSet().toList();
  final selected = <String>{};
  var matchAll = true;
  var wildcards = false;
  String? error;
  bool matches(String p) => wildcards
      ? matchesFilename(p, pattern.text.trim().isEmpty ? '*' : pattern.text)
      : matchesFilenameKeywords(p, pattern.text, matchAll: matchAll);
  void addPaths(Iterable<String> added) {
    final accepted = added.where((p) => !recordingsOnly || isEegRecordingFile(p)).toList();
    paths = {...paths, ...accepted}.toList();
    if (allowMultiple) selected.addAll(accepted.where(matches));
    error = accepted.isEmpty ? 'No matching recording files found in this selection.' : null;
  }
  final route = DialogRoute<List<String>>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: Text(
          dialogTitle ??
              (recordingsOnly ? 'Open an EEG recording' : 'Open files'),
        ),
        content: SizedBox(
          width: 600,
          height: 420,
          child: Column(
            children: [
              TextField(
                controller: pattern,
                decoration: InputDecoration(
                  labelText: wildcards ? 'Filename pattern' : 'Search filenames',
                  hintText: wildcards ? '*Rest*.edf; *Task*.edf' : 'Reading, clean',
                  helperText: wildcards ? 'Use * for any text; separate patterns with semicolons.' : 'Separate keywords with commas. Search applies to filenames.',
                ),
                onChanged: (_) => setState(() {}),
              ),
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (!wildcards) ...[
                    ChoiceChip(label: const Text('All keywords'), selected: matchAll,
                      onSelected: (_) => setState(() => matchAll = true)),
                    ChoiceChip(label: const Text('Any keyword'), selected: !matchAll,
                      onSelected: (_) => setState(() => matchAll = false)),
                  ],
                  FilterChip(label: const Text('Advanced patterns'), selected: wildcards,
                    onSelected: (v) => setState(() { wildcards = v; pattern.clear(); })),
                ],
              ),
              Row(
                children: [
                  TextButton.icon(
                    icon: const Icon(Icons.folder_open),
                    label: const Text('Add files…'),
                    onPressed: () async {
                      final pick = await FilePicker.pickFiles(
                        allowMultiple: allowMultiple,
                        type: type,
                        allowedExtensions: allowedExtensions,
                      );
                      if (pick != null && context.mounted)
                        setState(() {
                          final added = pick.files
                              .map((f) => f.path)
                              .whereType<String>()
                              .where(
                                (p) => !recordingsOnly || isEegRecordingFile(p),
                              )
                              .toList();
                          addPaths(added);
                          if (!allowMultiple && added.length == 1) {
                            selected..clear()..add(added.single);
                          }
                        });
                    },
                  ),
                  TextButton.icon(
                    icon: const Icon(Icons.folder),
                    label: const Text('Add folder…'),
                    onPressed: () async {
                      final directory = await pickDirectorySafe(
                        dialogTitle: 'Select folder',
                        fallbackFilePath: paths.firstOrNull,
                      );
                      if (directory == null) return;
                      try {
                        final entities = await Directory(
                          directory,
                        ).list(followLinks: false).toList();
                        final found =
                            entities
                                .whereType<File>()
                                .map((f) => f.path)
                                .where(
                                  (p) =>
                                      allowedExtensions == null ||
                                      allowedExtensions.any(
                                        (ext) => p.toLowerCase().endsWith(
                                          '.${ext.toLowerCase()}',
                                        ),
                                      ),
                                )
                                .where(
                                  (p) =>
                                      !recordingsOnly || isEegRecordingFile(p),
                                )
                                .toList()
                              ..sort();
                        if (context.mounted)
                          setState(() {
                            addPaths(found);
                          });
                      } catch (e) {
                        if (context.mounted) setState(() => error = '$e');
                      }
                    },
                  ),
                ],
              ),
              if (recordingsOnly)
                const Text(
                  'EEG recordings only · settings, protocols and metadata are hidden',
                  style: TextStyle(fontSize: 11),
                ),
              if (error != null) Text(error!),
              Text('${paths.length} files added · ${selected.length} selected · ${paths.where(matches).length} shown',
                style: const TextStyle(fontSize: 11)),
              Expanded(
                child: ListView(
                  children: [
                    for (final p in paths.where(
                      matches,
                    ))
                      CheckboxListTile(
                        dense: true,
                        title: Text(p.split(RegExp(r'[\\/]')).last),
                        subtitle: Text('${File(p).parent.path}${recordingsOnly ? '\n${recordingFileDescription(p)}' : ''}'),
                        value: selected.contains(p),
                        onChanged: (v) => setState(() {
                          if (!allowMultiple) selected.clear();
                          if (v == true) {
                            selected.add(p);
                          } else {
                            selected.remove(p);
                          }
                        }),
                      ),
                  ],
                ),
              ),
              if (allowMultiple)
                Wrap(
                  spacing: 8,
                  children: [
                    TextButton(onPressed: () => setState(() => selected.addAll(paths)),
                      child: const Text('Select all')),
                    TextButton(onPressed: () => setState(() => selected.addAll(paths.where(matches))),
                      child: const Text('Select shown')),
                    TextButton(onPressed: () => setState(selected.clear),
                      child: const Text('Select none')),
                  ],
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed:
                selected.isEmpty
                ? null
                : () => Navigator.pop(
                    context,
                    paths
                        .where(
                          (p) =>
                              selected.contains(p),
                        )
                        .toList(),
                  ),
            child: Text(allowMultiple ? 'Open ${selected.length} selected' : 'Open'),
          ),
        ],
      ),
    ),
  );
  final result = await Navigator.of(context, rootNavigator: true).push(route);
  await route.completed;
  pattern.dispose();
  if (result == null) return null;
  return FilePickerResult([
    for (final p in result)
      PlatformFile(
        name: p.split(RegExp(r'[\\/]')).last,
        path: p,
        size: File(p).lengthSync(),
      ),
  ]);
}

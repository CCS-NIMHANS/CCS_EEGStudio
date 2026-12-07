import 'dart:io';
import 'package:flutter/material.dart';

import 'theme.dart';

class CacheLocationEntry {
  const CacheLocationEntry({
    required this.category,
    required this.path,
    required this.bytes,
    required this.isDirectory,
  });

  final String category;
  final String path;
  final int bytes;
  final bool isDirectory;
}

class CacheScanSummary {
  const CacheScanSummary({required this.entries});

  final List<CacheLocationEntry> entries;

  int get totalBytes => entries.fold(0, (sum, e) => sum + e.bytes);
  int get count => entries.length;
  bool get isEmpty => entries.isEmpty;

  Map<String, int> get bytesByCategory {
    final map = <String, int>{};
    for (final e in entries) {
      map[e.category] = (map[e.category] ?? 0) + e.bytes;
    }
    return map;
  }

  static String formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}

class CacheClearResult {
  const CacheClearResult({
    required this.freedBytes,
    required this.deletedCount,
    required this.failedCount,
  });

  final int freedBytes;
  final int deletedCount;
  final int failedCount;
}

class AppCacheCleaner {
  static String defaultAppCacheDirectory() {
    final taskHome = Platform.isWindows
        ? (Platform.environment['LOCALAPPDATA'] ??
            Platform.environment['APPDATA'] ??
            Platform.environment['USERPROFILE'] ??
            Directory.systemTemp.path)
        : (Platform.environment['HOME'] ?? Directory.systemTemp.path);
    return Platform.isMacOS
        ? '$taskHome/Library/Application Support/CCS EEG Studio/preprocessing_cache'
        : '$taskHome${Platform.pathSeparator}CCS EEG Studio${Platform.pathSeparator}preprocessing_cache';
  }

  static String _norm(String p) {
    final clean = File(p).absolute.path.replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '');
    return Platform.isWindows ? clean.toLowerCase() : clean;
  }

  static bool _isProtected(String candidate, Set<String> protectedNorm) {
    final c = _norm(candidate);
    for (final p in protectedNorm) {
      if (p.isEmpty) continue;
      if (c == p || p.startsWith('$c/') || c.startsWith('$p/')) {
        return true;
      }
    }
    return false;
  }

  static int _measureEntityBytes(FileSystemEntity entity) {
    try {
      if (entity is File) {
        return entity.lengthSync();
      }
      if (entity is Directory) {
        var total = 0;
        for (final sub in entity.listSync(recursive: true, followLinks: false)) {
          if (sub is File) {
            try {
              total += sub.lengthSync();
            } catch (_) {}
          }
        }
        return total;
      }
    } catch (_) {}
    return 0;
  }

  static String _baseName(String path) =>
      path.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty).lastOrNull ?? '';

  static Future<CacheScanSummary> scan({
    Set<String> activePaths = const {},
    List<String> extraCacheRoots = const [],
    Directory? systemTempOverride,
    Directory? appCacheOverride,
  }) async {
    final protectedNorm = {for (final p in activePaths) if (p.trim().isNotEmpty) _norm(p)};
    final entries = <CacheLocationEntry>[];
    final seenPaths = <String>{};

    void addIfEligible(String category, FileSystemEntity entity) {
      final norm = _norm(entity.path);
      if (seenPaths.contains(norm) || _isProtected(entity.path, protectedNorm)) {
        return;
      }
      final bytes = _measureEntityBytes(entity);
      seenPaths.add(norm);
      entries.add(
        CacheLocationEntry(
          category: category,
          path: entity.path,
          bytes: bytes,
          isDirectory: entity is Directory,
        ),
      );
    }

    final sysTemp = systemTempOverride ?? Directory.systemTemp;

    // 1. Mapped recordings & nested preprocessing cache inside systemTemp/ccs_mapped
    final mappedDir = Directory('${sysTemp.path}${Platform.pathSeparator}ccs_mapped');
    if (mappedDir.existsSync()) {
      try {
        for (final child in mappedDir.listSync(followLinks: false)) {
          final name = _baseName(child.path);
          if (name == '.ccs_eegstudio_cache' && child is Directory) {
            for (final fp in child.listSync(followLinks: false)) {
              addIfEligible('Interactive Preprocessing Cache', fp);
            }
          } else {
            addIfEligible('Mapped Recordings Cache', child);
          }
        }
      } catch (_) {}
    }

    // 2. Temporary working folders and installer archives in systemTemp
    if (sysTemp.existsSync()) {
      try {
        for (final child in sysTemp.listSync(followLinks: false)) {
          final name = _baseName(child.path);
          if (name.startsWith('ccs-update-') || name.startsWith('ccs_eeg_update_')) {
            addIfEligible('Update Installer Temps', child);
          } else if (name.startsWith('ccs_eeg_work_') ||
              name.startsWith('ccs_physio_') ||
              name.startsWith('ccs_plot_sessions_') ||
              name.startsWith('ccs-stats-') ||
              name.startsWith('ccs_erp_workbench_') ||
              name == 'ccs_erp_group_cache' ||
              RegExp(r'^ccs_.*\.ccseeg\.json$').hasMatch(name)) {
            addIfEligible('Session & Working Temps', child);
          }
        }
      } catch (_) {}
    }

    // 3. Persistent app-support preprocessing_cache
    final appCache = appCacheOverride ?? Directory(defaultAppCacheDirectory());
    if (appCache.existsSync()) {
      try {
        for (final child in appCache.listSync(followLinks: false)) {
          addIfEligible('Interactive Preprocessing Cache', child);
        }
      } catch (_) {}
    }

    // 4. Caller-provided .ccs_eegstudio_cache roots (e.g. beside opened files)
    for (final rootPath in extraCacheRoots) {
      final root = Directory(rootPath);
      if (!root.existsSync()) continue;
      try {
        for (final child in root.listSync(followLinks: false)) {
          addIfEligible('Interactive Preprocessing Cache', child);
        }
      } catch (_) {}
    }

    entries.sort((a, b) => b.bytes.compareTo(a.bytes));
    return CacheScanSummary(entries: entries);
  }

  static Future<CacheClearResult> clear(
    CacheScanSummary summary, {
    Set<String> activePaths = const {},
  }) async {
    final protectedNorm = {for (final p in activePaths) if (p.trim().isNotEmpty) _norm(p)};
    var freed = 0;
    var deleted = 0;
    var failed = 0;
    for (final entry in summary.entries) {
      if (_isProtected(entry.path, protectedNorm)) continue;
      try {
        if (entry.isDirectory) {
          final d = Directory(entry.path);
          if (d.existsSync()) {
            await d.delete(recursive: true);
            freed += entry.bytes;
            deleted++;
          }
        } else {
          final f = File(entry.path);
          if (f.existsSync()) {
            await f.delete();
            freed += entry.bytes;
            deleted++;
          }
        }
      } catch (_) {
        failed++;
      }
    }
    return CacheClearResult(
      freedBytes: freed,
      deletedCount: deleted,
      failedCount: failed,
    );
  }
}

Future<void> showCacheCleanerDialog(
  BuildContext context, {
  CacheScanSummary? initialSummary,
  Set<String> activePaths = const {},
  List<String> extraCacheRoots = const [],
  void Function(String)? onLog,
  bool isStartupPrompt = false,
}) async {
  var summary = initialSummary ??
      await AppCacheCleaner.scan(
        activePaths: activePaths,
        extraCacheRoots: extraCacheRoots,
      );
  if (!context.mounted) return;
  var busy = false;
  CacheClearResult? result;

  await showDialog<void>(
    context: context,
    barrierDismissible: !busy,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDialogState) {
        final byCat = summary.bytesByCategory.entries.toList()
          ..sort((a, b) => b.value.compareTo(a.value));
        final canClear = !busy && summary.count > 0;
        return AlertDialog(
          title: Row(
            children: [
              Icon(
                Icons.cleaning_services_outlined,
                color: CcsTheme.resolve(
                  summary.totalBytes > 0 ? CcsTheme.accentAmber : CcsTheme.accentGreen,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  isStartupPrompt
                      ? 'Previous Temporary Caches Found'
                      : 'Check & Clear Temporary Caches',
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: 520,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isStartupPrompt
                      ? 'CCS EEG Studio found ${CacheScanSummary.formatBytes(summary.totalBytes)} '
                          'of temporary files from previous sessions (${summary.count} items). '
                          'Clearing them frees disk space without affecting your saved recordings or finalized outputs.'
                      : summary.count == 0
                      ? 'No stale temporary caches found (${CacheScanSummary.formatBytes(summary.totalBytes)}).'
                      : 'Found ${CacheScanSummary.formatBytes(summary.totalBytes)} across ${summary.count} temporary item(s). '
                          'Currently open session files are protected and never deleted.',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: CcsTheme.resolve(CcsTheme.textSecondary),
                  ),
                ),
                if (byCat.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: CcsTheme.resolve(const Color(0xFFF8FAFC), background: true),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: CcsTheme.resolve(CcsTheme.border, border: true),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final e in byCat)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 3),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    e.key,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                                Text(
                                  CacheScanSummary.formatBytes(e.value),
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
                if (busy) ...[
                  const SizedBox(height: 12),
                  const LinearProgressIndicator(),
                ],
                if (result != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    '✓ Cleared ${result!.deletedCount} item(s), freed ${CacheScanSummary.formatBytes(result!.freedBytes)}'
                    '${result!.failedCount > 0 ? ' (${result!.failedCount} in use skipped)' : ''}.',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: CcsTheme.resolve(CcsTheme.accentGreen),
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            if (!isStartupPrompt)
              TextButton(
                onPressed: busy
                    ? null
                    : () async {
                        setDialogState(() => busy = true);
                        final fresh = await AppCacheCleaner.scan(
                          activePaths: activePaths,
                          extraCacheRoots: extraCacheRoots,
                        );
                        if (!ctx.mounted) return;
                        setDialogState(() {
                          summary = fresh;
                          busy = false;
                        });
                      },
                child: const Text('Rescan'),
              ),
            TextButton(
              onPressed: busy ? null : () => Navigator.pop(ctx),
              child: Text(isStartupPrompt && result == null ? 'Later' : 'Close'),
            ),
            if (canClear)
              FilledButton.icon(
                onPressed: () async {
                  setDialogState(() => busy = true);
                  final res = await AppCacheCleaner.clear(
                    summary,
                    activePaths: activePaths,
                  );
                  onLog?.call(
                    'Cleared ${res.deletedCount} temporary cache item(s), freed ${CacheScanSummary.formatBytes(res.freedBytes)}.',
                  );
                  final fresh = await AppCacheCleaner.scan(
                    activePaths: activePaths,
                    extraCacheRoots: extraCacheRoots,
                  );
                  if (!ctx.mounted) return;
                  setDialogState(() {
                    result = res;
                    summary = fresh;
                    busy = false;
                  });
                },
                icon: const Icon(Icons.delete_sweep_outlined, size: 16),
                label: const Text('Clear Caches'),
              ),
          ],
        );
      },
    ),
  );
}

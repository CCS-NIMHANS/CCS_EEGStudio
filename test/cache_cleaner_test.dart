import 'dart:io';
import 'package:ccs_eeg_app/src/cache_cleaner.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('AppCacheCleaner scans stale caches, protects active paths, and clears safely', () async {
    final fakeTemp = await Directory.systemTemp.createTemp('ccs_cleaner_sys_');
    final fakeAppCache = await Directory.systemTemp.createTemp('ccs_cleaner_app_');
    try {
      final mappedDir = Directory('${fakeTemp.path}${Platform.pathSeparator}ccs_mapped');
      await mappedDir.create(recursive: true);
      final staleMapped = File('${mappedDir.path}${Platform.pathSeparator}old_eeg_mapped.ccseeg');
      final activeMapped = File('${mappedDir.path}${Platform.pathSeparator}active_eeg_mapped.fif');
      await staleMapped.writeAsBytes(List.filled(2048, 1));
      await activeMapped.writeAsBytes(List.filled(1024, 2));

      final stalePlot = Directory('${fakeTemp.path}${Platform.pathSeparator}ccs_plot_sessions_old');
      await stalePlot.create(recursive: true);
      await File('${stalePlot.path}${Platform.pathSeparator}part.csv').writeAsString('a,b\n1,2\n');

      final activeWork = Directory('${fakeTemp.path}${Platform.pathSeparator}ccs_eeg_work_active');
      await activeWork.create(recursive: true);
      await File('${activeWork.path}${Platform.pathSeparator}job.json').writeAsString('{}');

      final staleFp = Directory('${fakeAppCache.path}${Platform.pathSeparator}deadbeef1234');
      await staleFp.create(recursive: true);
      await File('${staleFp.path}${Platform.pathSeparator}stage.ccseeg').writeAsBytes(List.filled(4096, 3));

      final summary = await AppCacheCleaner.scan(
        activePaths: {activeMapped.path, activeWork.path},
        systemTempOverride: fakeTemp,
        appCacheOverride: fakeAppCache,
      );

      expect(summary.count, 3);
      expect(summary.totalBytes, greaterThan(6000));
      expect(summary.entries.any((e) => e.path == activeMapped.path), isFalse);
      expect(summary.entries.any((e) => e.path == activeWork.path), isFalse);

      final cleared = await AppCacheCleaner.clear(
        summary,
        activePaths: {activeMapped.path, activeWork.path},
      );
      expect(cleared.deletedCount, 3);
      expect(cleared.failedCount, 0);
      expect(staleMapped.existsSync(), isFalse);
      expect(stalePlot.existsSync(), isFalse);
      expect(staleFp.existsSync(), isFalse);
      expect(activeMapped.existsSync(), isTrue);
      expect(activeWork.existsSync(), isTrue);
    } finally {
      if (fakeTemp.existsSync()) await fakeTemp.delete(recursive: true);
      if (fakeAppCache.existsSync()) await fakeAppCache.delete(recursive: true);
    }
  });

  testWidgets('showCacheCleanerDialog renders breakdown safely', (tester) async {
    const summary = CacheScanSummary(
      entries: [
        CacheLocationEntry(
          category: 'Update Installer Temps',
          path: '/tmp/ccs-update-old',
          bytes: 8192,
          isDirectory: true,
        ),
        CacheLocationEntry(
          category: 'Mapped Recordings Cache',
          path: '/tmp/ccs_mapped/old_eeg_mapped.ccseeg',
          bytes: 4096,
          isDirectory: false,
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () => showCacheCleanerDialog(
                context,
                initialSummary: summary,
                isStartupPrompt: true,
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.text('Previous Temporary Caches Found'), findsOneWidget);
    expect(find.text('Update Installer Temps'), findsOneWidget);
    expect(find.text('Mapped Recordings Cache'), findsOneWidget);
    expect(find.text('Clear Caches'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

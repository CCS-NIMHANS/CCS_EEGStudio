// Executed as a Flutter widget test despite living with the developer tools.
// ignore_for_file: invalid_use_of_visible_for_testing_member
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:ccs_eeg_app/src/app.dart';
import 'package:ccs_eeg_app/src/theme.dart';
import 'package:ccs_eeg_app/src/ui_settings.dart';
import 'package:ccs_eeg_app/src/erp/erp_workbench_view.dart';

void main() {
  testWidgets('render adaptive app and real ERP review scenes', (tester) async {
    final result = Platform.environment['CCS_ERP_PREVIEW_FILE'];
    final output = Directory('output/ui_preview')..createSync(recursive: true);
    tester.view.physicalSize = const Size(1800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await (FontLoader(
      'DejaVuSans',
    )..addFont(rootBundle.load('assets/fonts/DejaVuSans.ttf'))).load();
    for (final family in ['.AppleSystemUIFont', 'Roboto']) {
      await (FontLoader(
        family,
      )..addFont(rootBundle.load('assets/fonts/DejaVuSans.ttf'))).load();
    }
    final icons = File(
      '/opt/homebrew/share/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
    );
    if (icons.existsSync())
      await (FontLoader('MaterialIcons')..addFont(
            Future.value(ByteData.sublistView(icons.readAsBytesSync())),
          ))
          .load();
    PackageInfo.setMockInitialValues(
      appName: 'CCS EEG Studio',
      packageName: 'ccs',
      version: '1.2.70',
      buildNumber: '71',
      buildSignature: '',
    );
    final boundaryKey = GlobalKey();
    Future<void> capture(String name) async {
      expect(tester.takeException(), isNull);
      final boundary =
          boundaryKey.currentContext!.findRenderObject()
              as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await boundary.toImage();
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File(
          '${output.path}/$name.png',
        ).writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
    }

    await UiSettings.instance.update(themeMode: ThemeMode.light);
    await tester.pumpWidget(
      RepaintBoundary(key: boundaryKey, child: const CcsEegApp()),
    );
    await tester.pumpAndSettle();
    await tester.pumpAndSettle();
    await capture('preprocessing_light');
    await UiSettings.instance.update(themeMode: ThemeMode.dark);
    await tester.pumpAndSettle();
    await capture('preprocessing_dark');
    await tester.tap(find.byKey(const ValueKey('app-file-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('UI settings…'));
    await tester.pumpAndSettle();
    await capture('settings_dark');
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    if (result != null) {
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundaryKey,
          child: ListenableBuilder(
            listenable: UiSettings.instance,
            builder: (_, _) => MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildCcsLightTheme(),
              home: Scaffold(body: ErpWorkbenchView(initialResultPath: result)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await capture('erp_grand_average_dark');
      await tester.tap(find.byKey(const ValueKey('erp-toggle-workflow')));
      await tester.pumpAndSettle();
      await capture('erp_focus_dark');
      if (find.text('Within subject').evaluate().isNotEmpty) {
        await tester.tap(find.text('Within subject'));
        await tester.pumpAndSettle();
        await capture('erp_individual_dark');
      }
      await UiSettings.instance.update(themeMode: ThemeMode.light);
      await tester.pumpAndSettle();
      await capture('erp_individual_light');
    }
  });
}

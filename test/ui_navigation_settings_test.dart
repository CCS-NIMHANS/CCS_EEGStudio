import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:ccs_eeg_app/src/app.dart';
import 'package:ccs_eeg_app/src/eeg_viewer.dart';
import 'package:ccs_eeg_app/src/ui_settings.dart';

void main() {
  testWidgets(
    'Recording opens directly and panel controls change viewer space',
    (tester) async {
      PackageInfo.setMockInitialValues(
        appName: 'CCS EEG Studio',
        packageName: 'ccs',
        version: '1.2.70',
        buildNumber: '71',
        buildSignature: '',
      );
      tester.view.physicalSize = const Size(1800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(const CcsEegApp());
      await tester.pumpAndSettle();
      expect(find.text('Choose where to begin'), findsNothing);
      expect(find.byKey(const ValueKey('workflow-home-toggle')), findsNothing);
      expect(tester.takeException(), isNull);
      final viewer = tester.state(find.byType(EegViewer));
      final originalWidth = tester.getSize(find.byType(EegViewer)).width;
      await tester.tap(find.byKey(const ValueKey('toggle-side-panels')));
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byType(EegViewer)).width,
        greaterThan(originalWidth),
      );
      await tester.tap(find.byKey(const ValueKey('toggle-side-panels')));
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(EegViewer)).width, originalWidth);
      expect(identical(tester.state(find.byType(EegViewer)), viewer), isTrue);
      await tester.tap(find.byKey(const ValueKey('focus-app-view')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('restore-app-panels')), findsOneWidget);
      expect(find.byKey(const ValueKey('app-file-menu')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('restore-app-panels')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('app-file-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('UI settings…'));
      await tester.pumpAndSettle();
      expect(find.text('UI settings'), findsOneWidget);
      expect(find.text('Coordinated accent palette'), findsOneWidget);
      expect(find.text('Text size: 100%'), findsOneWidget);
      await tester.tap(find.text('Follow system'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dark').last);
      await tester.pumpAndSettle();
      expect(UiSettings.instance.isDark, isTrue);
      expect(
        tester.widget<MaterialApp>(find.byType(MaterialApp)).theme!.brightness,
        Brightness.dark,
      );
      await tester.tap(find.text('Clinical blue'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Teal').last);
      await tester.pumpAndSettle();
      expect(UiSettings.instance.palette, 'Teal');
      await tester.tap(find.text('Contour bands'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Smooth').last);
      await tester.pumpAndSettle();
      expect(UiSettings.instance.smoothScalpMaps, isTrue);
      final slider = tester.widget<Slider>(find.byType(Slider));
      slider.onChanged!(1.25);
      await tester.pumpAndSettle();
      expect(find.text('Text size: 125%'), findsOneWidget);
      expect(MediaQuery.textScalerOf(tester.element(find.byType(EegViewer)))
          .scale(16), 20);

      await UiSettings.instance.update(
        themeMode: ThemeMode.light,
        palette: 'Clinical blue',
        textScale: 1,
        smoothScalpMaps: false,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('toggle-ui-theme'))); await tester.pumpAndSettle();
      expect(UiSettings.instance.isDark, isTrue);
      await tester.tap(find.byKey(const ValueKey('toggle-ui-theme'))); await tester.pumpAndSettle();
      expect(UiSettings.instance.isDark, isFalse);
      expect(tester.takeException(), isNull);
    },
  );
}

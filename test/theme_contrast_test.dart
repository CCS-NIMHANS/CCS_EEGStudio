import 'dart:math' as math;
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ccs_eeg_app/src/theme.dart';
import 'package:ccs_eeg_app/src/ui_settings.dart';

double contrast(Color a, Color b) =>
    (math.max(a.computeLuminance(), b.computeLuminance()) + .05) /
    (math.min(a.computeLuminance(), b.computeLuminance()) + .05);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('theme, coordinated palette and text scale survive a restart', () async {
    final directory = Directory.systemTemp.createTempSync('ui_preferences');
    addTearDown(() => directory.deleteSync(recursive: true));
    final settings = UiSettings(
      preferencesFile: '${directory.path}/appearance.ccssettings',
    );
    final reopened = UiSettings(preferencesFile: settings.path);
    addTearDown(settings.dispose);
    addTearDown(reopened.dispose);
    await Future.wait([
      settings.update(themeMode: ThemeMode.dark, palette: 'Teal'),
      settings.update(textScale: 1.2, smoothScalpMaps: true),
    ]);
    await reopened.loadOnce();
    expect(reopened.themeMode, ThemeMode.dark);
    expect(reopened.palette, 'Teal');
    expect(reopened.textScale, 1.2);
    expect(reopened.smoothScalpMaps, isTrue);
  });
  test(
    'every coordinated palette has readable surface and button text in both themes',
    () async {
      for (final mode in [ThemeMode.light, ThemeMode.dark]) {
        for (final palette in UiSettings.palettes.keys) {
          await UiSettings.instance.update(themeMode: mode, palette: palette);
          final scheme = buildCcsLightTheme().colorScheme;
          expect(
            contrast(scheme.onSurface, scheme.surface),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            contrast(scheme.onPrimary, scheme.primary),
            greaterThanOrEqualTo(4.5),
          );
          if (mode == ThemeMode.dark) {
            final bg = CcsTheme.resolve(CcsTheme.surface, background: true);
            for (final text in [
              CcsTheme.text,
              CcsTheme.textSecondary,
              CcsTheme.textMuted,
              CcsTheme.accentBlue,
              CcsTheme.accentRed,
              CcsTheme.accentAmber,
            ]) {
              expect(
                contrast(CcsTheme.resolve(text), bg),
                greaterThanOrEqualTo(4.5),
              );
            }
            expect(CcsTheme.resolve(Colors.grey), isA<MaterialColor>());
            expect(
              CcsTheme.resolve(Colors.blueAccent),
              isA<MaterialAccentColor>(),
            );
            expect(CcsTheme.resolve<Color?>(null), isNull);
            expect(CcsTheme.resolve(Colors.transparent), Colors.transparent);
          }
        }
      }
      await UiSettings.instance.update(
        themeMode: ThemeMode.light,
        palette: 'Clinical blue',
      );
    },
  );
}

import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'recording_storage.dart';

class UiSettings extends ChangeNotifier with WidgetsBindingObserver {
  UiSettings({this.preferencesFile}) {
    WidgetsBinding.instance.addObserver(this);
  }
  final String? preferencesFile;
  Future<void> _pendingWrite = Future.value();
  static final instance = UiSettings();
  static const palettes = <String, Color>{
    'Clinical blue': Color(0xFF3B6EA5),
    'Teal': Color(0xFF00796B),
    'Violet': Color(0xFF6D28D9),
  };
  String palette = 'Clinical blue';
  ThemeMode themeMode = ThemeMode.system;
  bool get isDark =>
      themeMode == ThemeMode.dark ||
      (themeMode == ThemeMode.system &&
          WidgetsBinding.instance.platformDispatcher.platformBrightness ==
              Brightness.dark);
  @override
  void didChangePlatformBrightness() => notifyListeners();
  double textScale = 1;
  bool smoothScalpMaps = false;
  bool _loaded = false;
  String? saveError;
  Color get accent => palettes[palette]!;
  String get path =>
      preferencesFile ??
      '${File(RecordingStorage.preferencesPath).parent.path}/appearance.ccssettings';
  Future<void> loadOnce() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final saved = jsonDecode(await File(path).readAsString()) as Map;
      if (palettes.containsKey(saved['palette']))
        palette = saved['palette'] as String;
      themeMode =
          ThemeMode.values
              .where((mode) => mode.name == saved['theme_mode'])
              .firstOrNull ??
          ThemeMode.system;
      smoothScalpMaps = saved['smooth_scalp_maps'] == true;
      final scale = saved['text_scale'];
      if (scale is num && scale.isFinite)
        textScale = scale.toDouble().clamp(0.9, 1.4);
      notifyListeners();
    } catch (_) {
      /* First launch retains readable defaults. */
    }
  }

  Future<void> update({
    String? palette,
    double? textScale,
    ThemeMode? themeMode,
    bool? smoothScalpMaps,
  }) async {
    if (palette != null && palettes.containsKey(palette))
      this.palette = palette;
    if (textScale != null && textScale.isFinite)
      this.textScale = textScale.clamp(0.9, 1.4);
    if (themeMode != null) this.themeMode = themeMode;
    if (smoothScalpMaps != null) this.smoothScalpMaps = smoothScalpMaps;
    saveError = null;
    notifyListeners();
    if (Platform.environment['FLUTTER_TEST'] == 'true' &&
        preferencesFile == null)
      return;
    final payload = jsonEncode({
      'palette': this.palette,
      'text_scale': this.textScale,
      'smooth_scalp_maps': this.smoothScalpMaps,
      'theme_mode': this.themeMode.name,
    });
    final write = _pendingWrite.catchError((_) {}).then((_) async {
      final file = File(path);
      await file.parent.create(recursive: true);
      await file.writeAsString(payload);
    });
    _pendingWrite = write;
    try {
      await write;
    } catch (e) {
      saveError = 'These settings apply now but could not be saved: $e';
      notifyListeners();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}

Future<void> showUiSettings(BuildContext context) => showDialog<void>(
  context: context,
  builder: (context) => ListenableBuilder(
    listenable: UiSettings.instance,
    builder: (context, _) {
      final settings = UiSettings.instance;
      return AlertDialog(
        title: const Text('UI settings'),
        scrollable: true,
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<ThemeMode>(
                key: ValueKey(settings.themeMode),
                initialValue: settings.themeMode,
                decoration: const InputDecoration(labelText: 'Theme'),
                items: const [
                  DropdownMenuItem(
                    value: ThemeMode.system,
                    child: Text('Follow system'),
                  ),
                  DropdownMenuItem(
                    value: ThemeMode.light,
                    child: Text('Light'),
                  ),
                  DropdownMenuItem(value: ThemeMode.dark, child: Text('Dark')),
                ],
                onChanged: (v) => settings.update(themeMode: v),
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                key: ValueKey('accent-${settings.palette}'),
                initialValue: settings.palette,
                decoration: const InputDecoration(
                  labelText: 'Coordinated accent palette',
                ),
                items: [
                  for (final name in UiSettings.palettes.keys)
                    DropdownMenuItem(value: name, child: Text(name)),
                ],
                onChanged: (v) => settings.update(palette: v),
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<bool>(
                key: ValueKey('scalp-map-style-${settings.smoothScalpMaps}'),
                initialValue: settings.smoothScalpMaps,
                decoration: const InputDecoration(labelText: 'Scalp map style'),
                items: const [
                  DropdownMenuItem(value: false, child: Text('Contour bands')),
                  DropdownMenuItem(value: true, child: Text('Smooth')),
                ],
                onChanged: (value) => settings.update(smoothScalpMaps: value),
              ),
              const SizedBox(height: 18),
              Text('Text size: ${(settings.textScale * 100).round()}%'),
              Slider(
                value: settings.textScale,
                min: .9,
                max: 1.4,
                divisions: 10,
                label: '${(settings.textScale * 100).round()}%',
                onChanged: (v) => settings.update(textScale: v),
              ),
              const Text(
                'Changes apply immediately. Focus view hides app and workflow panels; Show app panels restores them.',
              ),
              if (settings.saveError != null) Text(settings.saveError!),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => settings.update(
              palette: 'Clinical blue',
              textScale: 1,
              smoothScalpMaps: false,
              themeMode: ThemeMode.system,
            ),
            child: const Text('Reset appearance'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Done'),
          ),
        ],
      );
    },
  ),
);

import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ccs_eeg_app/src/erp/workbench_figures.dart';
import 'package:ccs_eeg_app/src/ui_settings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('scalp map style changes the rendered export', () async {
    final settings = UiSettings.instance;
    addTearDown(() => settings.update(smoothScalpMaps: false));
    final plot = ErpWorkbenchTopoPainter({
      'labels': ['Fp1', 'Fp2', 'O1', 'O2', 'Cz'],
      'topo_difference': [-2.0, 3.0, -1.0, 2.0, 0.0],
    });
    await settings.update(smoothScalpMaps: false);
    final bands = await erpPainterPng(plot, width: 360, height: 300);
    await settings.update(smoothScalpMaps: true);
    final smooth = await erpPainterPng(plot, width: 360, height: 300);
    expect(smooth, isNot(orderedEquals(bands)));
  });
  test(
    'condition and difference topomaps share a symmetric scale without altering values or p-values',
    () {
      final panels = extractErpConditionTopos({
        'labels': ['Fz', 'Cz', 'Pz', 'Oz'],
        'condition_names': ['Standard', 'Rare'],
        'topo_a': [1.0, 0.0, -2.0, 3.0],
        'topo_b': [4.0, 2.0, -1.0, 3.0],
        'topo_difference': [3.0, 2.0, 1.0, 0.0],
        'topo_p_fwer': [.01, .1, .5, .9],
        'profile': {},
      });
      expect(panels, hasLength(3));
      expect(panels.map((p) => p['scale']).toSet(), {4.0});
      expect(panels[0]['values'], [1.0, 0.0, -2.0, 3.0]);
      expect(panels[2]['values'], [3.0, 2.0, 1.0, 0.0]);
      expect(panels[2]['p_fwer'], [.01, .1, .5, .9]);
    },
  );
  test(
    'waveform PNG presentation is invariant under a UI theme change',
    () async {
      await (FontLoader(
        'DejaVuSans',
      )..addFont(rootBundle.load('assets/fonts/DejaVuSans.ttf'))).load();
      final data = <String, dynamic>{
        'times': [-.2, 0.0, .2],
        'condition_names': ['Standard', 'Rare'],
        'condition_waves': {
          'Standard': [0.0, 1.0, 2.0],
          'Rare': [1.0, 3.0, 2.0],
        },
        'difference': [1.0, 2.0, 0.0],
        'profile': {
          'window': [.05, .15],
          'a_name': 'Standard',
          'b_name': 'Rare',
        },
      };
      await UiSettings.instance.update(themeMode: ThemeMode.light);
      final light = await erpPainterPng(
        ErpWorkbenchWavePainter(data),
        width: 800,
        height: 300,
      );
      await UiSettings.instance.update(themeMode: ThemeMode.dark);
      final dark = await erpPainterPng(
        ErpWorkbenchWavePainter(data),
        width: 800,
        height: 300,
      );
      expect(dark, orderedEquals(light));
      await UiSettings.instance.update(themeMode: ThemeMode.light);
    },
  );
}

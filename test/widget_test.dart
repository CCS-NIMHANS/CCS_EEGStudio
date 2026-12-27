import 'package:ccs_eeg_app/src/app.dart';
import 'package:ccs_eeg_app/src/models.dart';
import 'package:ccs_eeg_app/src/processing_progress.dart';
import 'package:ccs_eeg_app/src/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Finder module(String label) =>
      find.byWidgetPredicate((widget) => widget is Text &&
          RegExp(r'^\d+\. ' + RegExp.escape(label) + r'$').hasMatch(widget.data ?? ''));

  Future<void> pumpApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1600, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(const CcsEegApp());
    await tester.pumpAndSettle();
  }

  testWidgets(
    'Start fresh resets Microstates and ERP to an empty recording workspace',
    (tester) async {
      await pumpApp(tester);
      for (final mode in ['EEG Microstates', 'ERP Analysis']) {
        await tester.tap(find.text('Continuous EEG').first);
        await tester.pumpAndSettle();
        await tester.tap(find.text(mode).last);
        await tester.pumpAndSettle();
        if (mode == 'EEG Microstates') {
          await tester.tap(module('Microstates'));
          await tester.pumpAndSettle();
        }
        expect(find.text('Start fresh'), findsOneWidget);
        await tester.tap(find.text('Start fresh'));
        await tester.pumpAndSettle();
        expect(find.text('Open Recording…'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.tap(find.text(mode).first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Continuous EEG').last);
        await tester.pumpAndSettle();
      }
    },
  );

  testWidgets('starts in the recording workspace with workflow sidebar', (
    tester,
  ) async {
    await pumpApp(tester);

    expect(find.text('CCS EEG'), findsOneWidget);
    expect(find.text('Studio'), findsOneWidget);

    expect(find.text('WORKFLOW MODULES'), findsOneWidget);
    expect(find.text('Open Recording…'), findsOneWidget);
    expect(find.text('Continuous EEG'), findsWidgets);
    expect(find.text('Choose where to begin'), findsNothing);
    expect(find.text('Open ERP Workbench & Saved Results…'), findsNothing);
    expect(find.text('Batch Workspace'), findsOneWidget);
    expect(find.text('Updates'), findsOneWidget);
  });

  testWidgets('single-recording mode exposes a Run button per stage', (
    tester,
  ) async {
    await pumpApp(tester);

    await tester.tap(module('Preprocess'));
    await tester.pumpAndSettle();
    expect(find.text('Apply selected & finalise…'), findsOneWidget);

    await tester.tap(module('Feature Extraction'));
    await tester.pumpAndSettle();
    expect(find.text('Run Feature Extraction'), findsOneWidget);

    await tester.tap(module('Source Space'));
    await tester.pumpAndSettle();
    expect(find.text('Apply source projection'), findsOneWidget);

    await tester.tap(module('Plots & Report'));
    await tester.pumpAndSettle();
    expect(find.text('Run Plot Generation'), findsOneWidget);
  });

  testWidgets('Load Raw is file management, not a preprocessing duplicate', (
    tester,
  ) async {
    await pumpApp(tester);

    expect(find.text('Open Recording…'), findsOneWidget);
    expect(find.text('Preprocessing Options'), findsNothing);
    expect(find.text('Apply selected & finalise…'), findsNothing);

    await tester.tap(module('Preprocess'));
    await tester.pumpAndSettle();
    expect(find.text('Preprocessing Options'), findsOneWidget);
    expect(find.text('Apply selected & finalise…'), findsOneWidget);
  });

  testWidgets(
    'preprocessing distinguishes saved windows from internal GEDAI windows',
    (tester) async {
      await pumpApp(tester);

      await tester.tap(module('Preprocess'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Preprocessing Options'));
      await tester.pumpAndSettle();

      expect(find.text('Fixed window length'), findsNothing);
      await tester.ensureVisible(find.text('6. Saved output data structure'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('6. Saved output data structure'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Continuous recording'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continuous recording'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Fixed-length windows').last);
      await tester.pumpAndSettle();
      expect(find.text('Fixed window length'), findsOneWidget);
      expect(
        find.text(
          'Feature Extraction reuses these windows; optional subepochs stay within each window.',
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets('batch saved windows allow reuse or subdivision only', (
    tester,
  ) async {
    await pumpApp(tester);
    await tester.tap(find.text('Batch Workspace'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Columns'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('6. Saved output data structure'));
    await tester.tap(find.text('6. Saved output data structure'));
    await tester.pumpAndSettle();
    expect(find.text('Epoch length (s)'), findsOneWidget);
    await tester.tap(find.text('Continuous recording'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fixed-length windows').last);
    await tester.pumpAndSettle();
    expect(find.text('SAVED EPOCHS'), findsOneWidget);
    expect(find.text('Epoch length (s)'), findsNothing);
    expect(find.text('Subepoch length (s)'), findsNothing);
    await tester.tap(find.text('Subdivide saved epochs'));
    await tester.pumpAndSettle();
    expect(find.text('Subepoch length (s)'), findsOneWidget);
    expect(find.text('Subepoch overlap (s)'), findsOneWidget);
    await tester.tap(find.text('Fixed-length windows'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continuous recording').last);
    await tester.pumpAndSettle();
    expect(find.text('Epoch length (s)'), findsOneWidget);
    expect(find.text('Subepoch length (s)'), findsNothing);
  });

  testWidgets('batch event epochs use compact ERP group editor entry', (
    tester,
  ) async {
    await pumpApp(tester);
    await tester.tap(find.text('Batch Workspace'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Columns'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('6. Saved output data structure'));
    await tester.tap(find.text('6. Saved output data structure'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continuous recording'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Event-based trials (ERP)').last);
    await tester.pumpAndSettle();
    expect(find.text('Define events & condition groups…'), findsOneWidget);
    expect(find.text('SAVED EPOCHS'), findsOneWidget);
    expect(find.text('Epoch length (s)'), findsNothing);
    expect(find.text('Fixed window length'), findsNothing);
    expect(find.text('Advanced marker matching'), findsNothing);
  });

  test('preprocessing epoch window is independent of feature epoch length', () {
    final config = AnalysisConfig()
      ..epochSeconds = 2
      ..preprocessingEpochSeconds = 4;

    final preprocessing = config.toPreprocessingOptions();
    expect(config.epochSeconds, 2);
    expect(config.preprocessingEpochSeconds, 4);
    expect(preprocessing.epochBeforeOutput, false);
  });

  testWidgets('channel types panel is present and empty before load', (
    tester,
  ) async {
    await pumpApp(tester);

    await tester.tap(module('Preprocess'));
    await tester.pumpAndSettle();
    final prepOpts = find.text('Preprocessing Options', skipOffstage: false);
    if (prepOpts.evaluate().isNotEmpty) {
      await tester.ensureVisible(prepOpts);
      await tester.tap(prepOpts);
      await tester.pumpAndSettle();
    }
    final setupFinder = find.text('1. Channel setup & montage', skipOffstage: false);
    if (setupFinder.evaluate().isNotEmpty) {
      await tester.ensureVisible(setupFinder);
      await tester.tap(setupFinder);
      await tester.pumpAndSettle();
    }
    final typesFinder = find.text('CHANNEL TYPES', skipOffstage: false);
    await tester.ensureVisible(typesFinder);
    expect(typesFinder, findsOneWidget);
    await tester.tap(typesFinder);
    await tester.pumpAndSettle();
    expect(
      find.text('Load a recording to detect channel types.'),
      findsOneWidget,
    );
  });

  testWidgets('batch mode offers the full feature family set', (tester) async {
    await pumpApp(tester);

    await tester.tap(find.text('Batch Workspace'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Columns'));
    await tester.pumpAndSettle();

    expect(find.text('BATCH QUEUE'), findsOneWidget);
    expect(find.text('Stage 1: Preprocessing'), findsWidgets);
    expect(find.text('Stage 2: Feature Extraction'), findsWidgets);
    expect(find.text('Stage 3: Plots'), findsWidgets);

    // Connectivity families used to be missing from Batch entirely — both tabs
    // now render the same shared widget, so they must appear here.
    final stage2 = find.ancestor(
      of: find.text('Stage 2: Feature Extraction'),
      matching: find.byWidgetPredicate(
        (widget) => widget is Material && widget.borderRadius != null,
      ),
    );
    expect(stage2, findsOneWidget);
    final stage2List = find
        .descendant(of: stage2, matching: find.byType(ListView))
        .first;
    final stage2Scroll = find
        .descendant(of: stage2List, matching: find.byType(Scrollable))
        .first;
    await tester.scrollUntilVisible(
      find.text('PSD band power'),
      250,
      scrollable: stage2Scroll,
    );

    for (final family in [
      'PSD band power',
      'FOOOF / specparam',
      'IRASA',
      'Nonlinear dynamics',
      'Autocorrelation window (ACW)',
      'MIC',
      'MIM',
      'Granger Causality',
      'GC-TR',
      'Coherence (COH)',
      'PLV',
      'ciPLV',
      'PLI',
      'wPLI',
    ]) {
      expect(
        find.text(family),
        findsWidgets,
        reason: 'Batch mode is missing the "$family" option',
      );
    }
  });

  testWidgets(
    'batch workspace can take over the screen and explains settings',
    (tester) async {
      await pumpApp(tester);

      await tester.tap(find.text('Batch Workspace'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Columns'));
      await tester.pumpAndSettle();

      expect(find.text('BATCH QUEUE'), findsOneWidget);
      expect(
        find.textContaining(
          'Batch parameters are configured inside each stage',
        ),
        findsOneWidget,
      );
      expect(
        find.text('BATCH PARAMETERS · SHARED WITH SINGLE RECORDING'),
        findsNWidgets(3),
      );
      expect(find.text('Close Batch'), findsOneWidget);
      expect(find.byTooltip('Close batch workspace'), findsOneWidget);
      expect(
        find.textContaining('or choose recordings directly'),
        findsOneWidget,
      );
      expect(
        find.textContaining('or choose feature CSVs directly'),
        findsOneWidget,
      );

      await tester.tap(find.text('Close Batch'));
      await tester.pumpAndSettle();
      expect(find.text('BATCH QUEUE'), findsNothing);
      expect(find.text('Batch Workspace'), findsOneWidget);
    },
  );

  testWidgets('batch mode offers per-file and combined CSV outputs', (
    tester,
  ) async {
    await pumpApp(tester);
    await tester.tap(find.text('Batch Workspace'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Columns'));
    await tester.pumpAndSettle();

    final stage2 = find.ancestor(
      of: find.text('Stage 2: Feature Extraction'),
      matching: find.byWidgetPredicate(
        (widget) => widget is Material && widget.borderRadius != null,
      ),
    );
    await tester.scrollUntilVisible(
      find.text('One CSV per file'),
      300,
      scrollable: find
          .descendant(
            of: find
                .descendant(of: stage2, matching: find.byType(ListView))
                .first,
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.text('One CSV per file'), findsOneWidget);
    expect(find.text('Combined CSV across files'), findsOneWidget);
  });

  testWidgets('batch plots can be split per recording', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.text('Batch Workspace'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Columns'));
    await tester.pumpAndSettle();

    final stage3 = find.ancestor(
      of: find.text('Stage 3: Plots'),
      matching: find.byWidgetPredicate(
        (widget) => widget is Material && widget.borderRadius != null,
      ),
    );
    await tester.scrollUntilVisible(
      find.text('One plots PDF per recording'),
      250,
      scrollable: find
          .descendant(
            of: find
                .descendant(of: stage3, matching: find.byType(ListView))
                .first,
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.text('One plots PDF per recording'), findsWidgets);
  });

  testWidgets('run buttons are disabled until there is something to run', (
    tester,
  ) async {
    await pumpApp(tester);

    FilledButton buttonWithLabel(String label) => tester.widget<FilledButton>(
      find.ancestor(of: find.text(label), matching: find.byType(FilledButton)),
    );

    await tester.tap(module('Preprocess'));
    await tester.pumpAndSettle();
    expect(
      buttonWithLabel('Apply selected & finalise…').onPressed,
      isNull,
      reason: 'no recording loaded yet',
    );
    await tester.tap(module('Feature Extraction'));
    await tester.pumpAndSettle();
    expect(
      buttonWithLabel('Run Feature Extraction').onPressed,
      isNull,
      reason: 'no recording loaded yet',
    );
  });

  testWidgets('microstates batch analysis is centralized in Batch Workspace', (
    tester,
  ) async {
    await pumpApp(tester);
    await tester.tap(find.text('Continuous EEG').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('EEG Microstates').last);
    await tester.pumpAndSettle();
    await tester.tap(module('Microstates'));
    await tester.pumpAndSettle();

    expect(find.text('MICROSTATE ANALYSIS'), findsOneWidget);
    expect(find.text('Choose recording'), findsOneWidget);
    expect(find.text('Input'), findsWidgets);
    expect(find.text('Configure'), findsWidgets);
    expect(find.text('Results'), findsWidgets);
    expect(
      find.textContaining('Active recording · use Batch Workspace'),
      findsOneWidget,
    );
    expect(find.text('Batch'), findsNothing);
    expect(find.text('Run Microstate Analysis'), findsOneWidget);

    await tester.tap(find.text('Batch Workspace'));
    await tester.pumpAndSettle();
    expect(find.text('Add recordings'), findsOneWidget);
    expect(find.text('ERP'), findsOneWidget);
    await tester.tap(find.text('ERP'));
    await tester.pumpAndSettle();
    // Group comparison is the default; the older workbench stays one tap away.
    expect(find.text('1. Recordings'), findsOneWidget);
    await tester.tap(find.text('Older workbench'));
    await tester.pumpAndSettle();
    expect(find.text('ERP batch workflow'), findsOneWidget);
    expect(find.byKey(const ValueKey('erp-stage-0')), findsOneWidget);
    await tester.tap(find.text('Microstates'));
    await tester.pumpAndSettle();
    expect(find.text('Add recordings'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'batch workspace supports tabbed navigation and global output folder',
    (tester) async {
      await pumpApp(tester);
      await tester.tap(find.text('Batch Workspace'));
      await tester.pumpAndSettle();

      // Verify global batch output directory bar is present
      expect(find.text('BATCH OUTPUT DIRECTORY (ALL STAGES)'), findsOneWidget);
      expect(find.textContaining('Next to source files'), findsWidgets);

      // Verify tabbed stage tabs
      expect(find.text('Stage 1: Preprocessing'), findsWidgets);
      expect(find.text('Stage 2: Feature Extraction'), findsWidgets);
      expect(find.text('Stage 3: Plots'), findsWidgets);
      expect(find.text('Stage 4: Group Statistics'), findsWidgets);

      // Tab 0 is active by default (Preprocessing)
      expect(find.text('1. Channel setup & montage'), findsOneWidget);

      // Switch to Stage 2: Feature Extraction
      await tester.tap(find.text('Stage 2: Feature Extraction').first);
      await tester.pumpAndSettle();
      expect(find.text('Run Feature Extraction Only'), findsOneWidget);

      // Switch to Stage 3: Plots
      await tester.tap(find.text('Stage 3: Plots').first);
      await tester.pumpAndSettle();
      expect(find.text('Run Plotting Only'), findsOneWidget);

      // Switch to Stage 4: Group Statistics
      await tester.tap(find.text('Stage 4: Group Statistics').first);
      await tester.pumpAndSettle();
      expect(find.text('Open Group Analysis Workbench'), findsOneWidget);
    },
  );

  testWidgets('ProcessingProgress uses readable light clinical contrast', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildCcsLightTheme(),
        home: Scaffold(
          body: ProcessingProgress(
            progress: 0.42,
            message: 'Extracting spectral features...',
            stopping: false,
            onCancel: () {},
          ),
        ),
      ),
    );
    final msg = tester.widget<Text>(
      find.text('Extracting spectral features...'),
    );
    expect(msg.style?.color, CcsTheme.text);
    final pct = tester.widget<Text>(find.text('Workflow progress: 42%'));
    expect(pct.style?.color, CcsTheme.textSecondary);
  });
}

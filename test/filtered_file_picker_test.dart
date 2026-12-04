import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:file_picker/src/platform/file_picker_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ccs_eeg_app/src/filtered_file_picker.dart';

class QueuedPicker extends FilePickerPlatform {
  QueuedPicker(this.paths);
  final List<String> paths;
  @override
  Future<FilePickerResult?> pickFiles({String? dialogTitle, String? initialDirectory,
    FileType type = FileType.any, List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading, int compressionQuality = 0,
    bool allowMultiple = false, bool withData = false, bool withReadStream = false,
    bool lockParentWindow = false, bool readSequential = false,
    bool cancelUploadOnWindowBlur = true}) async {
    final path = paths.removeAt(0);
    return FilePickerResult([PlatformFile(name: File(path).uri.pathSegments.last, path: path, size: 1)]);
  }
}

void main() {
  test('plain keywords support all/any, phrases and literal punctuation', () {
    expect(matchesFilenameKeywords('/a/Reading_clean.edf', 'reading, clean'), isTrue);
    expect(matchesFilenameKeywords('/a/Reading_clean.edf', 'reading, meditation'), isFalse);
    expect(matchesFilenameKeywords('/a/Reading_clean.edf', 'reading, meditation', matchAll: false), isTrue);
    expect(matchesFilenameKeywords('/Reading/Other.edf', 'Reading'), isFalse);
    expect(matchesFilenameKeywords('/a/S01 (rest).edf', '(rest)'), isTrue);
    expect(matchesFilenameKeywords('/a/a.edf', ''), isTrue);
  });

  testWidgets('separate picks accumulate and all/none preserve selection through search', (tester) async {
    final dir = Directory.systemTemp.createTempSync('multi_folder_picker');
    addTearDown(() => dir.deleteSync(recursive: true));
    final paths = [for (final name in ['Reading', 'Meditation']) '${dir.path}/$name/clean.edf'];
    for (final path in paths) { File(path).parent.createSync(recursive: true); File(path).writeAsStringSync('x'); }
    final old = FilePickerPlatform.instance;
    FilePickerPlatform.instance = QueuedPicker([...paths]);
    addTearDown(() => FilePickerPlatform.instance = old);
    FilePickerResult? result;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) => TextButton(
      onPressed: () async { result = await pickFilteredFiles(context, allowMultiple: true); },
      child: const Text('Choose files'),
    ))));
    await tester.tap(find.text('Choose files')); await tester.pumpAndSettle();
    await tester.tap(find.text('Add files…')); await tester.pumpAndSettle();
    await tester.tap(find.text('Add files…')); await tester.pumpAndSettle();
    expect(find.text('Open 2 selected'), findsOneWidget);
    await tester.tap(find.text('Select none')); await tester.pumpAndSettle();
    expect(find.text('Open 0 selected'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Search filenames'), 'nothing');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Select all')); await tester.pumpAndSettle();
    expect(find.text('Open 2 selected'), findsOneWidget);
    await tester.tap(find.text('Open 2 selected')); await tester.pumpAndSettle();
    expect(result!.paths, paths);
  });
}

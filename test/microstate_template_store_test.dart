import 'dart:convert';
import 'dart:io';

import 'package:ccs_eeg_app/src/microstate_template_store.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _RealHttpOverrides extends HttpOverrides {}

class _FakeStore extends MicrostateTemplateStore {
  _FakeStore({
    required super.supportDirectory,
    this.onDownload,
    this.fakeLocalPath,
  });

  final Future<String> Function()? onDownload;
  final String? fakeLocalPath;
  int downloadCalls = 0;
  bool continuedWithout = false;

  @override
  Future<String> downloadMetaMaps({
    void Function(int received, int total)? onProgress,
  }) async {
    downloadCalls++;
    if (onDownload != null) return onDownload!();
    final f = File(
      '${supportDirectory.path}${Platform.pathSeparator}$kMetaMapsFileName',
    );
    supportDirectory.createSync(recursive: true);
    f.writeAsStringSync('synthetic');
    return f.path;
  }

  @override
  Future<String> chooseLocalFile(String path) async => fakeLocalPath ?? path;

  @override
  Future<void> setContinueWithoutTemplates() async {
    continuedWithout = true;
  }
}

void main() {
  // Synthetic made-up payload only — no real template maps in any test.
  final fakePayload = utf8.encode('FAKE_SYNTHETIC_TEMPLATE_DATA_FOR_TEST_ONLY');
  final fakeSha256 = sha256.convert(fakePayload).toString();

  late Directory tempDir;
  HttpOverrides? prevOverrides;

  setUp(() async {
    prevOverrides = HttpOverrides.current;
    HttpOverrides.global = _RealHttpOverrides();
    tempDir = await Directory.systemTemp.createTemp('ccs_tpl_store_test_');
  });

  tearDown(() async {
    HttpOverrides.global = prevOverrides;
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<HttpServer> startFakeServer(
    List<int> body, {
    int statusCode = HttpStatus.ok,
    void Function()? onRequest,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      onRequest?.call();
      req.response.statusCode = statusCode;
      req.response.add(body);
      await req.response.close();
    });
    addTearDown(() => server.close(force: true));
    return server;
  }

  test('downloads and saves when byte size and SHA-256 are right', () async {
    final server = await startFakeServer(fakePayload);
    final support = Directory(
      '${tempDir.path}${Platform.pathSeparator}support',
    );
    final store = MicrostateTemplateStore(
      supportDirectory: support,
      downloadUri: Uri.parse('http://127.0.0.1:${server.port}/tpl.set'),
      expectedBytes: fakePayload.length,
      expectedSha256: fakeSha256,
    );

    final savedPath = await store.downloadMetaMaps();
    expect(File(savedPath).existsSync(), isTrue);
    expect(
      savedPath,
      '${support.path}${Platform.pathSeparator}$kMetaMapsFileName',
    );
    expect(await File(savedPath).readAsBytes(), fakePayload);

    final state = await store.loadState();
    expect(state.hasFile, isTrue);
    expect(state.fileName, kMetaMapsFileName);
    expect(state.isManagedDownload, isTrue);
    expect(state.continueWithoutTemplates, isFalse);
  });

  test('rejects wrong checksum and saves nothing', () async {
    final server = await startFakeServer(fakePayload);
    final support = Directory(
      '${tempDir.path}${Platform.pathSeparator}support_bad_sha',
    );
    final store = MicrostateTemplateStore(
      supportDirectory: support,
      downloadUri: Uri.parse('http://127.0.0.1:${server.port}/tpl.set'),
      expectedBytes: fakePayload.length,
      expectedSha256: '0' * 64,
    );

    await expectLater(
      store.downloadMetaMaps(),
      throwsA(
        isA<MicrostateTemplateException>().having(
          (e) => e.message,
          'message',
          contains('Checksum'),
        ),
      ),
    );
    final expectedFile = File(
      '${support.path}${Platform.pathSeparator}$kMetaMapsFileName',
    );
    expect(expectedFile.existsSync(), isFalse);
    final state = await store.loadState();
    expect(state.hasFile, isFalse);
  });

  test('rejects wrong size and saves nothing', () async {
    final server = await startFakeServer(fakePayload);
    final support = Directory(
      '${tempDir.path}${Platform.pathSeparator}support_bad_size',
    );
    final store = MicrostateTemplateStore(
      supportDirectory: support,
      downloadUri: Uri.parse('http://127.0.0.1:${server.port}/tpl.set'),
      expectedBytes: fakePayload.length + 10,
      expectedSha256: fakeSha256,
    );

    await expectLater(
      store.downloadMetaMaps(),
      throwsA(isA<MicrostateTemplateException>()),
    );
    expect(
      File(
        '${support.path}${Platform.pathSeparator}$kMetaMapsFileName',
      ).existsSync(),
      isFalse,
    );
  });

  test('handles unreachable server (no internet) without saving', () async {
    final probe = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final deadPort = probe.port;
    await probe.close(force: true);

    final support = Directory(
      '${tempDir.path}${Platform.pathSeparator}support_offline',
    );
    final store = MicrostateTemplateStore(
      supportDirectory: support,
      downloadUri: Uri.parse('http://127.0.0.1:$deadPort/tpl.set'),
      expectedBytes: fakePayload.length,
      expectedSha256: fakeSha256,
    );

    await expectLater(
      store.downloadMetaMaps(),
      throwsA(isA<MicrostateTemplateException>()),
    );
    expect((await store.loadState()).hasFile, isFalse);
  });

  test('chooses local file and removes preference without deleting user file', () async {
    final localFile = File(
      '${tempDir.path}${Platform.pathSeparator}user_custom.set',
    );
    await localFile.writeAsBytes(fakePayload);
    final support = Directory(
      '${tempDir.path}${Platform.pathSeparator}support_local',
    );
    final store = MicrostateTemplateStore(supportDirectory: support);

    final chosen = await store.chooseLocalFile(localFile.path);
    expect(chosen, localFile.absolute.path);
    var state = await store.loadState();
    expect(state.hasFile, isTrue);
    expect(state.fileName, 'user_custom.set');
    expect(state.isManagedDownload, isFalse);

    await store.removeTemplate();
    state = await store.loadState();
    expect(state.hasFile, isFalse);
    expect(localFile.existsSync(), isTrue);
  });

  test('continue without class letters persists and makes zero HTTP calls', () async {
    var hits = 0;
    final server = await startFakeServer(fakePayload, onRequest: () => hits++);
    final support = Directory(
      '${tempDir.path}${Platform.pathSeparator}support_skip',
    );
    final store = MicrostateTemplateStore(
      supportDirectory: support,
      downloadUri: Uri.parse('http://127.0.0.1:${server.port}/tpl.set'),
      expectedBytes: fakePayload.length,
      expectedSha256: fakeSha256,
    );

    await store.setContinueWithoutTemplates();
    final state = await store.loadState();
    expect(state.hasFile, isFalse);
    expect(state.continueWithoutTemplates, isTrue);
    expect(hits, 0);
  });

  testWidgets('prompt dialog shows exact text and 3 actions; downloads on click', (
    tester,
  ) async {
    final support = Directory(
      '${tempDir.path}${Platform.pathSeparator}support_dlg_ok',
    );
    final store = _FakeStore(supportDirectory: support);

    MicrostateTemplatePromptResult? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                result = await showMicrostateTemplatePromptDialog(
                  context,
                  store: store,
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.text(kMetaMapsPromptText), findsOneWidget);
    expect(find.text('Download MetaMaps (78 KB)'), findsOneWidget);
    expect(find.text('Choose file...'), findsOneWidget);
    expect(find.text('Continue without class letters'), findsOneWidget);
    // Must not download before click.
    expect(store.downloadCalls, 0);

    await tester.tap(find.text('Download MetaMaps (78 KB)'));
    await tester.pumpAndSettle();

    expect(store.downloadCalls, 1);
    expect(result, isNotNull);
    expect(result!.continueWithout, isFalse);
    expect(result!.templatePath, endsWith(kMetaMapsFileName));
  });

  testWidgets('prompt dialog shows error when download checksum fails', (
    tester,
  ) async {
    final support = Directory(
      '${tempDir.path}${Platform.pathSeparator}support_dlg_err',
    );
    final store = _FakeStore(
      supportDirectory: support,
      onDownload: () async =>
          throw const MicrostateTemplateException('Checksum check failed.'),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showMicrostateTemplatePromptDialog(
                context,
                store: store,
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Download MetaMaps (78 KB)'));
    await tester.pumpAndSettle();

    expect(find.text('Checksum check failed.'), findsOneWidget);
    expect(find.text('Download MetaMaps (78 KB)'), findsOneWidget);
  });

  testWidgets('prompt dialog supports Choose file and Continue without', (
    tester,
  ) async {
    final localPath =
        '${tempDir.path}${Platform.pathSeparator}offline_tpl.set';
    final support = Directory(
      '${tempDir.path}${Platform.pathSeparator}support_dlg_alt',
    );
    final store = _FakeStore(
      supportDirectory: support,
      fakeLocalPath: localPath,
    );

    MicrostateTemplatePromptResult? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                result = await showMicrostateTemplatePromptDialog(
                  context,
                  store: store,
                  pickFile: (_) async => localPath,
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose file...'));
    await tester.pumpAndSettle();
    expect(result?.templatePath, localPath);

    result = null;
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue without class letters'));
    await tester.pumpAndSettle();
    expect(store.continuedWithout, isTrue);
    expect(result?.continueWithout, isTrue);
    expect(result?.templatePath, isNull);
  });
}

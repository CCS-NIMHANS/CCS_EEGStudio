import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'filtered_file_picker.dart';
import 'theme.dart';

/// File name of the pinned MetaMaps template set (downloaded on user request).
const String kMetaMapsFileName = 'MetaMaps_2023_06.set';

/// Fixed upstream commit URL for [kMetaMapsFileName] (never bundled in repo).
final Uri kMetaMapsDownloadUri = Uri.parse(
  'https://raw.githubusercontent.com/ThomasKoenigBern/microstates/'
  '3e142e326078fb189848d97def048d91704e5419/Templates/MetaMaps_2023_06.set',
);

/// Expected byte size and SHA-256 digest for [kMetaMapsFileName].
const int kMetaMapsExpectedBytes = 77768;
const String kMetaMapsExpectedSha256 =
    'ea2e94c09ab5ff7e213847a8120b110d2818d77bea812e2a5333d1e96029f5c2';

/// Metadata displayed in results and reports for the MetaMaps template set.
const int kMetaMapsStudyMapSets = 40;
const String kMetaMapsReference =
    'Koenig et al. 2024, doi:10.1007/s10548-023-00993-6';

/// Exact explanation text shown before downloading or choosing a template file.
const String kMetaMapsPromptText =
    'The class letters A-G come from the MetaMaps template maps '
    '(Koenig et al. 2024). They are published by their authors under the GPL '
    'and are not part of CCS EEG Studio.';

/// True when [fileName] refers to the pinned MetaMaps template set.
bool isMetaMapsFileName(String? fileName) =>
    fileName != null &&
    fileName.trim().toLowerCase() == kMetaMapsFileName.toLowerCase();

/// Exception raised when downloading, checking, or choosing a template fails.
class MicrostateTemplateException implements Exception {
  const MicrostateTemplateException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Persisted state of the user's microstate template preference.
class MicrostateTemplateState {
  const MicrostateTemplateState({
    required this.activePath,
    required this.continueWithoutTemplates,
    required this.isManagedDownload,
  });

  final String? activePath;
  final bool continueWithoutTemplates;
  final bool isManagedDownload;

  bool get hasFile => activePath != null && activePath!.isNotEmpty;

  String? get fileName {
    final p = activePath;
    if (p == null || p.isEmpty) return null;
    final parts = p.split(RegExp(r'[\\/]'));
    return parts.isEmpty ? p : parts.last;
  }
}

/// Outcome of the prompt shown when no template file is configured.
class MicrostateTemplatePromptResult {
  const MicrostateTemplatePromptResult._({
    this.templatePath,
    this.continueWithout = false,
  });

  const MicrostateTemplatePromptResult.useFile(String path)
    : this._(templatePath: path);

  const MicrostateTemplatePromptResult.withoutLetters()
    : this._(continueWithout: true);

  final String? templatePath;
  final bool continueWithout;
}

/// Manages user-downloaded or user-selected microstate template `.set` files
/// inside the app's own support directory (never in the project or results).
class MicrostateTemplateStore {
  MicrostateTemplateStore({
    Directory? supportDirectory,
    Uri? downloadUri,
    int? expectedBytes,
    String? expectedSha256,
    HttpClient Function()? httpClientFactory,
  }) : _supportDirectoryOverride = supportDirectory,
       downloadUri = downloadUri ?? kMetaMapsDownloadUri,
       expectedBytes = expectedBytes ?? kMetaMapsExpectedBytes,
       expectedSha256 = (expectedSha256 ?? kMetaMapsExpectedSha256)
           .toLowerCase(),
       _httpClientFactory = httpClientFactory ?? HttpClient.new;

  final Directory? _supportDirectoryOverride;
  final Uri downloadUri;
  final int expectedBytes;
  final String expectedSha256;
  final HttpClient Function() _httpClientFactory;

  static Directory defaultSupportDirectory() {
    final sep = Platform.pathSeparator;
    if (Platform.isMacOS) {
      final home =
          Platform.environment['HOME'] ?? Directory.systemTemp.path;
      return Directory(
        '$home${sep}Library${sep}Application Support${sep}'
        'CCS EEG Studio${sep}microstate_templates',
      );
    }
    if (Platform.isWindows) {
      final base =
          Platform.environment['LOCALAPPDATA'] ??
          Platform.environment['APPDATA'] ??
          Platform.environment['USERPROFILE'] ??
          Directory.systemTemp.path;
      return Directory('$base${sep}CCS EEG Studio${sep}microstate_templates');
    }
    final xdg = Platform.environment['XDG_DATA_HOME'];
    final home = Platform.environment['HOME'] ?? Directory.systemTemp.path;
    final base = (xdg != null && xdg.trim().isNotEmpty)
        ? xdg.trim()
        : '$home${sep}.local${sep}share';
    return Directory('$base${sep}CCS EEG Studio${sep}microstate_templates');
  }

  Directory get supportDirectory =>
      _supportDirectoryOverride ?? defaultSupportDirectory();

  File get _configFile =>
      File('${supportDirectory.path}${Platform.pathSeparator}template_config.json');

  File get _managedTemplateFile =>
      File('${supportDirectory.path}${Platform.pathSeparator}$kMetaMapsFileName');

  bool _isInsideSupportDir(String path) {
    final normDir = Directory(supportDirectory.path).absolute.path
        .replaceAll('\\', '/')
        .replaceAll(RegExp(r'/+$'), '');
    final normPath = File(path).absolute.path.replaceAll('\\', '/');
    final d = Platform.isWindows ? normDir.toLowerCase() : normDir;
    final p = Platform.isWindows ? normPath.toLowerCase() : normPath;
    return p == d || p.startsWith('$d/');
  }

  Future<Map<String, dynamic>> _readConfig() async {
    try {
      if (!await _configFile.exists()) return const {};
      final decoded = jsonDecode(await _configFile.readAsString());
      return decoded is Map<String, dynamic> ? decoded : const {};
    } catch (_) {
      return const {};
    }
  }

  Future<void> _writeConfig({
    required String? activePath,
    required bool continueWithoutTemplates,
  }) async {
    await supportDirectory.create(recursive: true);
    final payload = <String, Object?>{
      'active_path': activePath,
      'continue_without_templates': continueWithoutTemplates,
    };
    await _configFile.writeAsString(
      const JsonEncoder.withIndent('  ').convert(payload),
    );
  }

  /// Loads current template preference and verifies the active file exists.
  Future<MicrostateTemplateState> loadState() async {
    final cfg = await _readConfig();
    final configuredPath = cfg['active_path'] as String?;
    final continueWithout = cfg['continue_without_templates'] == true;

    if (configuredPath != null && configuredPath.trim().isNotEmpty) {
      final f = File(configuredPath);
      if (await f.exists()) {
        return MicrostateTemplateState(
          activePath: f.path,
          continueWithoutTemplates: false,
          isManagedDownload: _isInsideSupportDir(f.path),
        );
      }
    }

    if (!continueWithout &&
        configuredPath == null &&
        await _managedTemplateFile.exists()) {
      return MicrostateTemplateState(
        activePath: _managedTemplateFile.path,
        continueWithoutTemplates: false,
        isManagedDownload: true,
      );
    }

    return MicrostateTemplateState(
      activePath: null,
      continueWithoutTemplates: continueWithout,
      isManagedDownload: false,
    );
  }

  /// Downloads [kMetaMapsFileName] from [downloadUri], verifies exact byte
  /// length and SHA-256 digest, and only then saves it atomically.
  Future<String> downloadMetaMaps({
    void Function(int received, int total)? onProgress,
  }) async {
    HttpClient? client;
    File? tempFile;
    try {
      client = _httpClientFactory()
        ..connectionTimeout = const Duration(seconds: 20);
      final req = await client.getUrl(downloadUri);
      final resp = await req.close().timeout(const Duration(seconds: 45));
      if (resp.statusCode != HttpStatus.ok) {
        throw MicrostateTemplateException(
          'Download failed (HTTP ${resp.statusCode}). No file was saved.',
        );
      }

      final total = resp.contentLength > 0 ? resp.contentLength : expectedBytes;
      final builder = BytesBuilder(copy: false);
      await for (final chunk in resp.timeout(const Duration(seconds: 45))) {
        builder.add(chunk);
        if (builder.length > expectedBytes) {
          throw MicrostateTemplateException(
            'Downloaded file exceeds expected size ($expectedBytes bytes). '
            'No file was saved.',
          );
        }
        onProgress?.call(builder.length, total);
      }

      final bytes = builder.takeBytes();
      if (bytes.length != expectedBytes) {
        throw MicrostateTemplateException(
          'Unexpected file size: got ${bytes.length} bytes, '
          'expected $expectedBytes bytes. No file was saved.',
        );
      }

      final digest = sha256.convert(bytes).toString().toLowerCase();
      if (digest != expectedSha256) {
        throw MicrostateTemplateException(
          'Checksum check failed (got ${digest.substring(0, 12)}…, '
          'expected ${expectedSha256.substring(0, 12)}…). No file was saved.',
        );
      }

      await supportDirectory.create(recursive: true);
      final stamp = DateTime.now().microsecondsSinceEpoch;
      tempFile = File(
        '${supportDirectory.path}${Platform.pathSeparator}.download_$stamp.tmp',
      );
      await tempFile.writeAsBytes(bytes, flush: true);
      if (await _managedTemplateFile.exists()) {
        await _managedTemplateFile.delete();
      }
      await tempFile.rename(_managedTemplateFile.path);
      tempFile = null;

      await _writeConfig(
        activePath: _managedTemplateFile.path,
        continueWithoutTemplates: false,
      );
      return _managedTemplateFile.path;
    } on MicrostateTemplateException {
      rethrow;
    } on SocketException catch (e) {
      throw MicrostateTemplateException(
        'No internet connection or host unreachable (${e.message}). '
        'You can choose a local .set file instead.',
      );
    } on TimeoutException {
      throw const MicrostateTemplateException(
        'Download timed out. Check your connection or choose a local .set file.',
      );
    } on HttpException catch (e) {
      throw MicrostateTemplateException(
        'Network error while downloading templates (${e.message}).',
      );
    } catch (e) {
      throw MicrostateTemplateException('Could not download templates: $e');
    } finally {
      if (tempFile != null && await tempFile.exists()) {
        try {
          await tempFile.delete();
        } catch (_) {}
      }
      client?.close(force: true);
    }
  }

  /// Registers a user-chosen local `.set` template file. The Rust engine
  /// performs full structure validation (`chanlocs` and `msinfo`).
  Future<String> chooseLocalFile(String path) async {
    final trimmed = path.trim();
    if (trimmed.isEmpty) {
      throw const MicrostateTemplateException('No template file path selected.');
    }
    final file = File(trimmed);
    if (!await file.exists()) {
      throw MicrostateTemplateException('File does not exist: $trimmed');
    }
    final length = await file.length();
    if (length == 0) {
      throw MicrostateTemplateException('Selected file is empty: $trimmed');
    }
    await _writeConfig(
      activePath: file.absolute.path,
      continueWithoutTemplates: false,
    );
    return file.absolute.path;
  }

  /// Saves the user's choice to run without class letter templates (`S1`, `S2`, …).
  Future<void> setContinueWithoutTemplates() async {
    await _writeConfig(activePath: null, continueWithoutTemplates: true);
  }

  /// Clears the active template selection. Deletes the managed downloaded copy
  /// inside [supportDirectory], while leaving external user files untouched.
  Future<void> removeTemplate() async {
    final cfg = await _readConfig();
    final configuredPath = cfg['active_path'] as String?;
    if (configuredPath != null && _isInsideSupportDir(configuredPath)) {
      final f = File(configuredPath);
      if (await f.exists()) {
        await f.delete();
      }
    }
    if (await _managedTemplateFile.exists()) {
      await _managedTemplateFile.delete();
    }
    await _writeConfig(activePath: null, continueWithoutTemplates: false);
  }
}

/// Shows the one-time prompt asking how to obtain microstate class templates.
/// Never starts any download until the user clicks **Download MetaMaps (78 KB)**.
Future<MicrostateTemplatePromptResult?> showMicrostateTemplatePromptDialog(
  BuildContext context, {
  required MicrostateTemplateStore store,
  Future<String?> Function(BuildContext context)? pickFile,
}) {
  return showDialog<MicrostateTemplatePromptResult>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => _MicrostateTemplatePromptDialog(
      store: store,
      pickFile: pickFile,
    ),
  );
}

class _MicrostateTemplatePromptDialog extends StatefulWidget {
  const _MicrostateTemplatePromptDialog({
    required this.store,
    this.pickFile,
  });

  final MicrostateTemplateStore store;
  final Future<String?> Function(BuildContext context)? pickFile;

  @override
  State<_MicrostateTemplatePromptDialog> createState() =>
      _MicrostateTemplatePromptDialogState();
}

class _MicrostateTemplatePromptDialogState
    extends State<_MicrostateTemplatePromptDialog> {
  bool _busy = false;
  String? _status;
  String? _error;

  Future<void> _download() async {
    setState(() {
      _busy = true;
      _error = null;
      _status = 'Downloading $kMetaMapsFileName (78 KB)…';
    });
    try {
      final path = await widget.store.downloadMetaMaps(
        onProgress: (received, total) {
          if (!mounted) return;
          final pct = total > 0 ? (received * 100 / total).round() : 0;
          setState(() => _status = 'Downloading… $pct%');
        },
      );
      if (!mounted) return;
      Navigator.of(context).pop(MicrostateTemplatePromptResult.useFile(path));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = null;
        _error = '$e';
      });
    }
  }

  Future<void> _chooseFile() async {
    setState(() {
      _busy = true;
      _error = null;
      _status = null;
    });
    try {
      final String? pickedPath;
      if (widget.pickFile != null) {
        pickedPath = await widget.pickFile!(context);
      } else {
        final picked = await pickFilteredFiles(
          context,
          allowMultiple: false,
          type: FileType.custom,
          allowedExtensions: const ['set'],
          dialogTitle: 'Choose a MICROSTATELAB .set template file',
        );
        pickedPath = picked == null || picked.files.isEmpty
            ? null
            : picked.files.first.path;
      }
      if (pickedPath == null) {
        if (mounted) setState(() => _busy = false);
        return;
      }
      final saved = await widget.store.chooseLocalFile(pickedPath);
      if (!mounted) return;
      Navigator.of(context).pop(MicrostateTemplatePromptResult.useFile(saved));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '$e';
      });
    }
  }

  Future<void> _continueWithout() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    await widget.store.setContinueWithoutTemplates();
    if (!mounted) return;
    Navigator.of(context).pop(
      const MicrostateTemplatePromptResult.withoutLetters(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final textSecondary = CcsTheme.resolve(const Color(0xFF475569));
    final errorColor = CcsTheme.resolve(const Color(0xFFB91C1C));
    return AlertDialog(
      title: const Text('Microstate class templates'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(kMetaMapsPromptText, style: TextStyle(height: 1.45)),
            const SizedBox(height: 12),
            Text(
              'Stored in the app support folder (${kMetaMapsExpectedBytes} bytes, '
              'SHA-256 verified). For offline computers, choose any '
              'MICROSTATELAB .set template file; the engine checks it.',
              style: TextStyle(fontSize: 12, color: textSecondary, height: 1.4),
            ),
            if (_status != null) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(_status!, style: const TextStyle(fontSize: 12)),
                  ),
                ],
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: TextStyle(fontSize: 12, color: errorColor, height: 1.35),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: _busy ? null : _continueWithout,
          child: const Text('Continue without class letters'),
        ),
        OutlinedButton(
          onPressed: _busy ? null : _chooseFile,
          child: const Text('Choose file...'),
        ),
        FilledButton(
          onPressed: _busy ? null : _download,
          child: const Text('Download MetaMaps (78 KB)'),
        ),
      ],
    );
  }
}

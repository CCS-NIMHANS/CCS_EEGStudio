import 'theme.dart';
import 'linux_user_install.dart';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';

import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

const _repoOwner = 'CCS-NIMHANS';
const _repoName = 'CCS_EEGStudio';

enum UpdatePlatform { macOS, windows, linuxDebian, linuxRpm }

class ReleaseAsset {
  const ReleaseAsset({
    required this.name,
    required this.downloadUrl,
    required this.sizeBytes,
    this.sha256Digest,
  });

  final String name;
  final String downloadUrl;
  final int sizeBytes;
  final String? sha256Digest;
}

class UpdateInfo {
  const UpdateInfo({
    required this.currentVersion,
    required this.latestVersion,
    required this.hasUpdate,
    required this.releaseNotes,
    required this.releaseUrl,
    required this.asset,
    this.isMicrosoftStoreInstall = false,
  });

  final String currentVersion;
  final String latestVersion;
  final bool hasUpdate;
  final String releaseNotes;
  final String releaseUrl;
  final ReleaseAsset? asset;
  final bool isMicrosoftStoreInstall;
}

class UpdateChecker {
  static int compareVersions(String first, String second) {
    List<int> parts(String value) {
      final match = RegExp(r'\d+(?:\.\d+){0,3}').firstMatch(value);
      return (match?.group(0) ?? '0')
          .split('.')
          .map((part) => int.tryParse(part) ?? 0)
          .toList();
    }

    final a = parts(first);
    final b = parts(second);
    final length = a.length > b.length ? a.length : b.length;
    for (var i = 0; i < length; i++) {
      final av = i < a.length ? a[i] : 0;
      final bv = i < b.length ? b[i] : 0;
      if (av != bv) return av.compareTo(bv);
    }
    return 0;
  }

  static bool isWindowsStorePackagePath(String executablePath) {
    final normalized = executablePath.replaceAll('/', '\\').toLowerCase();
    return normalized.contains('\\windowsapps\\');
  }

  static bool get isWindowsStoreInstall =>
      Platform.isWindows &&
      isWindowsStorePackagePath(Platform.resolvedExecutable);

  static UpdatePlatform get currentPlatform {
    if (Platform.isMacOS) return UpdatePlatform.macOS;
    if (Platform.isWindows) return UpdatePlatform.windows;
    try {
      final osRelease = File(
        '/etc/os-release',
      ).readAsStringSync().toLowerCase();
      const rpmFamilies = [
        'fedora',
        'rhel',
        'centos',
        'rocky',
        'almalinux',
        'opensuse',
        'suse',
      ];
      if (rpmFamilies.any(
        (family) =>
            osRelease.contains('id=$family') ||
            osRelease.contains('id_like=$family') ||
            osRelease.contains('id_like="$family'),
      )) {
        return UpdatePlatform.linuxRpm;
      }
    } on FileSystemException {
      // Debian packages remain the safest default when distro metadata is
      // unavailable (for example in a constrained desktop sandbox).
    }
    return UpdatePlatform.linuxDebian;
  }

  static ReleaseAsset? findAsset(
    List<dynamic> assets, {
    UpdatePlatform? platform,
  }) {
    final target = platform ?? currentPlatform;
    if (target == UpdatePlatform.linuxDebian ||
        target == UpdatePlatform.linuxRpm) {
      for (final raw in assets.whereType<Map<String, dynamic>>()) {
        if (raw['name'] == 'CCSEEGStudio-linux-x86_64.tar.gz') {
          return ReleaseAsset(
            name: raw['name'],
            downloadUrl: raw['browser_download_url'],
            sizeBytes: (raw['size'] as num?)?.toInt() ?? 0,
            sha256Digest: raw['digest'] as String?,
          );
        }
      }
    }
    ReleaseAsset? fallback;
    for (final raw in assets) {
      if (raw is! Map<String, dynamic>) continue;
      final originalName = raw['name'] as String? ?? '';
      final name = originalName.toLowerCase();
      final url = raw['browser_download_url'] as String? ?? '';
      if (url.isEmpty) continue;
      final asset = ReleaseAsset(
        name: originalName,
        downloadUrl: url,
        sizeBytes: (raw['size'] as num?)?.toInt() ?? 0,
        sha256Digest: raw['digest'] as String?,
      );
      switch (target) {
        case UpdatePlatform.macOS:
          if (name == 'ccseegstudio-macos.zip') return asset;
          if (name.endsWith('.zip') && name.contains('mac')) fallback ??= asset;
        case UpdatePlatform.windows:
          if (name == 'ccseegstudio-installer.exe') return asset;
          if (name.endsWith('.exe')) fallback ??= asset;
        case UpdatePlatform.linuxDebian:
          if (name == 'ccseegstudio-linux-amd64.deb') return asset;
          if (name.endsWith('.deb')) fallback ??= asset;
        case UpdatePlatform.linuxRpm:
          if (name == 'ccseegstudio-linux-x86_64.rpm') return asset;
          if (name.endsWith('.rpm')) fallback ??= asset;
      }
    }
    return fallback;
  }

  static Future<UpdateInfo> check() async {
    final package = await PackageInfo.fromPlatform();
    final currentVersion = package.version;
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12);
    try {
      final request = await client.getUrl(
        Uri.https('api.github.com', '/repos/$_repoOwner/$_repoName/releases', {
          'per_page': '30',
        }),
      );
      request.headers
        ..set(HttpHeaders.userAgentHeader, 'CCS-EEGStudio-Updater')
        ..set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException(
          'GitHub returned HTTP ${response.statusCode}',
          uri: request.uri,
        );
      }
      final releases = jsonDecode(body) as List<dynamic>;
      final candidates =
          releases.whereType<Map<String, dynamic>>().where((release) {
            final tag = release['tag_name'] as String? ?? '';
            return release['draft'] != true &&
                RegExp(r'^v?\d+\.\d+\.\d+').hasMatch(tag);
          }).toList()..sort(
            (a, b) => compareVersions(
              b['tag_name'] as String? ?? '',
              a['tag_name'] as String? ?? '',
            ),
          );
      if (candidates.isEmpty) {
        throw const FormatException(
          'No versioned CCS EEG Studio release was found.',
        );
      }
      final latest = candidates.first;
      final tag = latest['tag_name'] as String? ?? '';
      final latestVersion = tag.startsWith('v') ? tag.substring(1) : tag;
      return UpdateInfo(
        currentVersion: currentVersion,
        latestVersion: latestVersion,
        hasUpdate: compareVersions(latestVersion, currentVersion) > 0,
        releaseNotes: (latest['body'] as String?)?.trim().isNotEmpty == true
            ? (latest['body'] as String).trim()
            : 'No release notes were provided.',
        releaseUrl: latest['html_url'] as String? ?? '',
        asset: findAsset(latest['assets'] as List<dynamic>? ?? const []),
        isMicrosoftStoreInstall: isWindowsStoreInstall,
      );
    } on SocketException catch (error) {
      throw HttpException('Could not connect to GitHub: ${error.message}');
    } finally {
      client.close(force: true);
    }
  }

  static Future<File> download(
    ReleaseAsset asset,
    void Function(double progress, int received, int total) onProgress,
  ) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    try {
      final request = await client.getUrl(Uri.parse(asset.downloadUrl));
      request.headers.set(HttpHeaders.userAgentHeader, 'CCS-EEGStudio-Updater');
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw HttpException('Download returned HTTP ${response.statusCode}');
      }
      final total = response.contentLength > 0
          ? response.contentLength
          : asset.sizeBytes;
      final safeName = asset.name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
      final file = File(
        '${(await Directory.systemTemp.createTemp('ccs-update-$pid-')).path}${Platform.pathSeparator}$safeName',
      );
      if (file.existsSync()) file.deleteSync();
      final sink = file.openWrite();
      var received = 0;
      try {
        await for (final chunk in response) {
          sink.add(chunk);
          received += chunk.length;
          onProgress(
            total > 0 ? (received / total).clamp(0.0, 1.0).toDouble() : 0,
            received,
            total,
          );
        }
      } finally {
        await sink.flush();
        await sink.close();
      }
      if (total > 0 && received != total) {
        file.deleteSync();
        throw const FormatException('The downloaded update is incomplete.');
      }
      String? expected = asset.sha256Digest?.replaceFirst('sha256:', '');
      if (expected == null) {
        final uri = Uri.parse(asset.downloadUrl).replace(
          path: Uri.parse(
            asset.downloadUrl,
          ).path.replaceFirst(RegExp(r'[^/]+$'), 'SHA256SUMS.txt'),
        );
        final checksumRequest = await client.getUrl(uri);
        final response = await checksumRequest.close();
        if (response.statusCode != 200)
          throw const FormatException('Release checksum file is unavailable.');
        final lines = await response.transform(utf8.decoder).join();
        for (final line in lines.split('\n')) {
          final fields = line.trim().split(RegExp(r'\s+'));
          if (fields.length == 2 &&
              fields[1].replaceFirst('*', '') == asset.name)
            expected = fields[0];
        }
      }
      if (expected == null ||
          expected.length != 64 ||
          (await sha256.bind(file.openRead()).first).toString() !=
              expected.toLowerCase()) {
        await file.delete();
        throw const FormatException(
          'The update checksum did not match; download rejected.',
        );
      }
      return file;
    } finally {
      client.close(force: true);
    }
  }
}

class AppUpdateDialog extends StatefulWidget {
  const AppUpdateDialog({super.key, required this.info});

  final UpdateInfo info;

  @override
  State<AppUpdateDialog> createState() => _AppUpdateDialogState();
}

class _AppUpdateDialogState extends State<AppUpdateDialog> {
  final ScrollController _notesScrollCtrl = ScrollController();
  bool _downloading = false;
  double _progress = 0;
  String _status = '';
  File? _downloaded;

  @override
  void dispose() {
    _notesScrollCtrl.dispose();
    super.dispose();
  }

  String _megabytes(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1);

  Future<void> _downloadAndInstall() async {
    final asset = widget.info.asset;
    if (asset == null) return;
    setState(() {
      _downloading = true;
      _progress = 0;
      _status = 'Downloading ${asset.name}…';
    });
    try {
      final file = await UpdateChecker.download(asset, (
        progress,
        received,
        total,
      ) {
        if (!mounted) return;
        setState(() {
          _progress = progress;
          _status = total > 0
              ? '${_megabytes(received)} / ${_megabytes(total)} MB'
              : '${_megabytes(received)} MB downloaded';
        });
      });
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _downloaded = file;
        _status = 'Download complete.';
      });
      await _launchInstaller(file);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _status = 'Update failed: $error';
      });
    }
  }

  String? _currentMacApp() {
    var directory = File(Platform.resolvedExecutable).parent;
    while (directory.path != directory.parent.path) {
      if (directory.path.endsWith('.app')) return directory.path;
      directory = directory.parent;
    }
    return null;
  }

  Future<void> _launchInstaller(File file) async {
    if (Platform.isWindows) {
      await Process.start(file.path, const [], mode: ProcessStartMode.detached);
      if (mounted)
        setState(
          () => _status =
              'Installer launched. If Windows SmartScreen appears, click More info → Run anyway, and close the app when prompted.',
        );
      return;
    }
    if (Platform.isLinux) {
      await _installLinuxUpdate(file);
      return;
    }
    await _installMacUpdate(file);
  }

  Future<void> _installLinuxUpdate(File file) async {
    if (!file.path.endsWith('.tar.gz')) {
      throw const FormatException(
        'This older release has no per-user portable bundle. Install a current release using the documented no-sudo updater.',
      );
    }
    final info = widget.info;
    final staging = await Directory.systemTemp.createTemp('ccs-user-update-');
    final helper = File('${staging.path}/install.sh');
    await helper.writeAsString(LinuxUserInstaller.script);
    if (mounted)
      setState(
        () => _status =
            'Installing for this user without sudo; other instances keep running…',
      );
    final log = File('${staging.path}/install.log');
    final ready = File('${staging.path}/ready');
    final process = await Process.start('/bin/bash', [
      helper.path,
      file.path,
      info.latestVersion,
      pid.toString(),
      ready.path,
    ], mode: ProcessStartMode.detachedWithStdio);
    process.stdout.listen(
      (bytes) => log.writeAsBytesSync(bytes, mode: FileMode.append),
    );
    process.stderr.listen(
      (bytes) => log.writeAsBytesSync(bytes, mode: FileMode.append),
    );
    final timer = Stopwatch()..start();
    while (!await ready.exists()) {
      if (await File('${ready.path}.failed').exists() ||
          timer.elapsed > const Duration(minutes: 3))
        throw StateError('Update did not complete. Details: ${log.path}');
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    exit(0);
  }

  Future<void> _installMacUpdate(File archive) async {
    final currentApp = _currentMacApp();
    if (currentApp == null) {
      await Process.run('open', ['-R', archive.path]);
      if (mounted)
        setState(
          () => _status =
              'Archive revealed in Finder; development mode cannot replace itself.',
        );
      return;
    }
    final staging = await Directory.systemTemp.createTemp('ccs_eeg_update_');
    final extract = await Process.run('ditto', [
      '-x',
      '-k',
      archive.path,
      staging.path,
    ]);
    if (extract.exitCode != 0) {
      throw ProcessException(
        'ditto',
        const [],
        extract.stderr.toString(),
        extract.exitCode,
      );
    }
    final applications = staging
        .listSync(recursive: true, followLinks: false)
        .whereType<Directory>()
        .where((entry) => entry.path.endsWith('.app'))
        .toList();
    if (applications.isEmpty) {
      throw const FormatException(
        'The update archive contains no macOS application.',
      );
    }
    final newApp = applications.first.path;
    final verification = await Process.run('codesign', [
      '--verify',
      '--deep',
      '--strict',
      newApp,
    ]);
    if (verification.exitCode != 0) {
      throw const FormatException(
        'The downloaded macOS application failed signature verification.',
      );
    }
    if (mounted) setState(() => _status = 'Installing and restarting…');
    final helper = File(
      '${staging.path}${Platform.pathSeparator}install_update.sh',
    );
    await helper.writeAsString(r'''#!/bin/bash
PID="$1"
TARGET="$2"
NEW_APP="$3"
STAGING="$4"
ARCHIVE="$5"
BACKUP="${TARGET}.update-backup"

while kill -0 "$PID" 2>/dev/null; do sleep 0.25; done
rm -rf "$BACKUP"
if ! mv "$TARGET" "$BACKUP"; then
  open -R "$NEW_APP"
  exit 1
fi
if ditto "$NEW_APP" "$TARGET"; then
  xattr -rd com.apple.quarantine "$TARGET" 2>/dev/null || true
  touch "$TARGET"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$TARGET" 2>/dev/null || true
  open "$TARGET"
  rm -rf "$BACKUP" "$STAGING"
  rm -f "$ARCHIVE"
else
  rm -rf "$TARGET"
  mv "$BACKUP" "$TARGET"
  open -R "$NEW_APP"
fi
''');
    await Process.run('chmod', ['+x', helper.path]);
    await Process.start('/bin/bash', [
      helper.path,
      pid.toString(),
      currentApp,
      newApp,
      staging.path,
      archive.path,
    ], mode: ProcessStartMode.detached);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    exit(0);
  }

  Future<void> _openMicrosoftStore() async {
    try {
      await Process.start(
        'explorer.exe',
        const ['ms-windows-store://downloadsandupdates'],
        mode: ProcessStartMode.detached,
      );
      if (!mounted) return;
      setState(() {
        _status =
            'Opened Microsoft Store. Install the update from Downloads and updates.';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _status = 'Could not open Microsoft Store: $error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final info = widget.info;
    final updateColor = info.hasUpdate
        ? const Color(0xFF3B82F6)
        : const Color(0xFF22C55E);
    return AlertDialog(
      title: Row(
        children: [
          Icon(
            info.hasUpdate ? Icons.system_update_alt : Icons.verified_outlined,
            color: CcsTheme.resolve(updateColor),
          ),
          const SizedBox(width: 10),
          Text(info.hasUpdate ? 'CCS EEG Studio update' : 'You are up to date'),
        ],
      ),
      content: SizedBox(
        width: 640,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xFF1E293B)
                        : const Color(0xFFF1F5F9),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: Theme.of(context).brightness == Brightness.dark
                          ? const Color(0xFF334155)
                          : const Color(0xFFCBD5E1),
                    ),
                  ),
                  child: Text(
                    'Installed: v${info.currentVersion}',
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
                  ),
                ),
                const Icon(Icons.arrow_forward, size: 14),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: updateColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: updateColor.withValues(alpha: 0.45)),
                  ),
                  child: Text(
                    'Latest: v${info.latestVersion}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: updateColor,
                    ),
                  ),
                ),
              ],
            ),
            if (info.hasUpdate) ...[
              const SizedBox(height: 14),
              const Text(
                'Release notes',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
              ),
              const SizedBox(height: 8),
              Container(
                height: 300,
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Theme.of(context).brightness == Brightness.dark
                      ? const Color(0xFF0F172A)
                      : const Color(0xFFF8F9FB),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xFF334155)
                        : const Color(0xFFCBD5E1),
                  ),
                ),
                child: Scrollbar(
                  thumbVisibility: true,
                  controller: _notesScrollCtrl,
                  child: SingleChildScrollView(
                    controller: _notesScrollCtrl,
                    padding: const EdgeInsets.only(right: 10),
                    child: SelectionArea(
                      child: FormattedReleaseNotes(markdown: info.releaseNotes),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              if (info.isMicrosoftStoreInstall)
                const Text(
                  'Installed via Microsoft Store. Open the Microsoft Store to install the signed update.',
                )
              else if (info.asset == null)
                const Text(
                  'This release has no installer for the current operating system.',
                )
              else
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${info.asset!.name} • ${_megabytes(info.asset!.sizeBytes)} MB',
                    ),
                    if (info.asset!.name.toLowerCase().endsWith('.exe'))
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          'Direct .exe installer (unsigned, SHA-256 verified): if SmartScreen appears, click More info → Run anyway.',
                          style: TextStyle(
                            fontSize: 12,
                            color: CcsTheme.resolve(const Color(0xFF475569)),
                          ),
                        ),
                      ),
                  ],
                ),
              if (_downloading) ...[
                const SizedBox(height: 10),
                LinearProgressIndicator(
                  value: _progress > 0 ? _progress : null,
                ),
              ],
              if (_status.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(_status, style: const TextStyle(fontSize: 12)),
              ],
            ] else
              const Padding(
                padding: EdgeInsets.only(top: 14),
                child: Text('No newer versioned release is available.'),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _downloading ? null : () => Navigator.pop(context),
          child: const Text('Close'),
        ),
        if (info.hasUpdate && info.isMicrosoftStoreInstall)
          FilledButton.icon(
            onPressed: _openMicrosoftStore,
            icon: const Icon(Icons.store_outlined),
            label: const Text('Open Microsoft Store'),
          )
        else if (info.hasUpdate && info.asset != null && !_downloading)
          FilledButton.icon(
            onPressed: _downloaded == null
                ? _downloadAndInstall
                : () => _launchInstaller(_downloaded!),
            icon: Icon(_downloaded == null ? Icons.download : Icons.launch),
            label: Text(
              _downloaded == null ? 'Download & update' : 'Launch installer',
            ),
          ),
      ],
    );
  }
}

class FormattedReleaseNotes extends StatelessWidget {
  const FormattedReleaseNotes({super.key, required this.markdown});

  final String markdown;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bodyColor = isDark ? const Color(0xFFE2E8F0) : const Color(0xFF1E293B);
    final headingColor = isDark ? const Color(0xFFF8FAFC) : const Color(0xFF0F172A);
    final accentHeadingColor = isDark ? const Color(0xFF60A5FA) : const Color(0xFF2563EB);
    final subHeadingColor = isDark ? const Color(0xFFCBD5E1) : const Color(0xFF334155);
    final mutedColor = isDark ? const Color(0xFF94A3B8) : const Color(0xFF475569);
    final codeBg = isDark ? const Color(0xFF1E293B) : const Color(0xFFE2E8F0);
    final codeFg = isDark ? const Color(0xFF93C5FD) : const Color(0xFF1E3A8A);
    final codeBlockBg = isDark ? const Color(0xFF1E293B) : const Color(0xFFF0F4F8);
    final borderColor = isDark ? const Color(0xFF334155) : const Color(0xFFCBD5E1);
    final linkColor = isDark ? const Color(0xFF38BDF8) : const Color(0xFF0284C7);
    final bulletPrimary = isDark ? const Color(0xFF60A5FA) : const Color(0xFF1E88E5);
    final defaultBodyStyle = TextStyle(
      fontSize: 12.5,
      height: 1.45,
      color: bodyColor,
    );

    final lines = markdown.replaceAll('\r\n', '\n').split('\n');
    final children = <Widget>[];
    var inCodeBlock = false;
    final codeLines = <String>[];
    var lastWasBlank = false;

    void flushCodeBlock() {
      if (codeLines.isEmpty) return;
      children.add(
        Container(
          width: double.infinity,
          margin: const EdgeInsets.symmetric(vertical: 6),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: codeBlockBg,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: borderColor),
          ),
          child: Text(
            codeLines.join('\n'),
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: 11.5,
              height: 1.4,
              color: codeFg,
            ),
          ),
        ),
      );
      codeLines.clear();
      lastWasBlank = false;
    }

    Widget richInline(String text, {TextStyle? baseStyle}) {
      final style = baseStyle ?? defaultBodyStyle;
      return Text.rich(
        TextSpan(
          style: style,
          children: _inlineSpans(
            text,
            style,
            bodyColor: bodyColor,
            headingColor: headingColor,
            linkColor: linkColor,
            codeBg: codeBg,
            codeFg: codeFg,
          ),
        ),
      );
    }

    for (final raw in lines) {
      final line = raw.trimRight();
      final trimmed = line.trim();
      if (trimmed.startsWith('```')) {
        if (inCodeBlock) {
          inCodeBlock = false;
          flushCodeBlock();
        } else {
          inCodeBlock = true;
          codeLines.clear();
        }
        continue;
      }
      if (inCodeBlock) {
        codeLines.add(raw);
        continue;
      }
      if (trimmed.isEmpty) {
        if (!lastWasBlank && children.isNotEmpty) {
          children.add(const SizedBox(height: 6));
          lastWasBlank = true;
        }
        continue;
      }
      lastWasBlank = false;
      if (trimmed == '---' || trimmed == '***' || trimmed == '___') {
        children.add(Divider(height: 16, color: borderColor));
        continue;
      }
      if (trimmed.startsWith('#### ')) {
        children.add(
          Padding(
            padding: const EdgeInsets.only(top: 6, bottom: 2),
            child: richInline(
              trimmed.substring(5),
              baseStyle: TextStyle(
                fontSize: 12.5,
                height: 1.35,
                fontWeight: FontWeight.w700,
                color: subHeadingColor,
              ),
            ),
          ),
        );
        continue;
      }
      if (trimmed.startsWith('### ')) {
        children.add(
          Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 3),
            child: richInline(
              trimmed.substring(4),
              baseStyle: TextStyle(
                fontSize: 13.5,
                height: 1.35,
                fontWeight: FontWeight.w700,
                color: accentHeadingColor,
              ),
            ),
          ),
        );
        continue;
      }
      if (trimmed.startsWith('## ')) {
        children.add(
          Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 4),
            child: richInline(
              trimmed.substring(3),
              baseStyle: TextStyle(
                fontSize: 14.5,
                height: 1.35,
                fontWeight: FontWeight.w700,
                color: headingColor,
              ),
            ),
          ),
        );
        continue;
      }
      if (trimmed.startsWith('# ')) {
        children.add(
          Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 4),
            child: richInline(
              trimmed.substring(2),
              baseStyle: TextStyle(
                fontSize: 16,
                height: 1.35,
                fontWeight: FontWeight.bold,
                color: headingColor,
              ),
            ),
          ),
        );
        continue;
      }
      if (trimmed.startsWith('> ') || trimmed == '>') {
        final quoteBody = trimmed.length > 2 ? trimmed.substring(2).trimLeft() : '';
        children.add(
          Container(
            margin: const EdgeInsets.symmetric(vertical: 4),
            padding: const EdgeInsets.only(left: 10, top: 3, bottom: 3),
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(color: accentHeadingColor, width: 2.5),
              ),
            ),
            child: richInline(
              quoteBody,
              baseStyle: TextStyle(
                fontSize: 12,
                height: 1.45,
                fontStyle: FontStyle.italic,
                color: mutedColor,
              ),
            ),
          ),
        );
        continue;
      }
      final bulletMatch = RegExp(r'^(\s*)([-*]|\d+\.)\s+(.*)$').firstMatch(line);
      if (bulletMatch != null) {
        final leadingSpaces = bulletMatch.group(1)?.length ?? 0;
        final indent = leadingSpaces * 6.0;
        final marker = bulletMatch.group(2)!;
        final body = bulletMatch.group(3)!;
        final bulletSymbol = marker.endsWith('.')
            ? marker
            : (leadingSpaces >= 2 ? '◦' : '•');
        children.add(
          Padding(
            padding: EdgeInsets.only(left: 4 + indent, top: 2, bottom: 2),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: marker.endsWith('.') ? 22 : 14,
                  child: Text(
                    bulletSymbol,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: leadingSpaces >= 2 ? accentHeadingColor : bulletPrimary,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                Expanded(child: richInline(body)),
              ],
            ),
          ),
        );
        continue;
      }
      children.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: richInline(trimmed),
        ),
      );
    }
    if (inCodeBlock) {
      flushCodeBlock();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }

  List<InlineSpan> _inlineSpans(
    String text,
    TextStyle baseStyle, {
    required Color bodyColor,
    required Color headingColor,
    required Color linkColor,
    required Color codeBg,
    required Color codeFg,
  }) {
    final spans = <InlineSpan>[];
    final pattern = RegExp(
      r'(\[[^\]]+\]\([^)]+\)|\*\*[^*]+\*\*|`[^`]+`|(?<![A-Za-z0-9_])\*[^*\n]+\*(?![A-Za-z0-9_*])|(?<![A-Za-z0-9_])_[^_\n]+_(?![A-Za-z0-9_]))',
    );
    final linkPattern = RegExp(r'^\[([^\]]+)\]\(([^)]+)\)$');
    var start = 0;
    for (final m in pattern.allMatches(text)) {
      if (m.start > start) {
        spans.add(TextSpan(text: text.substring(start, m.start)));
      }
      final token = m.group(0)!;
      if (token.startsWith('[')) {
        final linkMatch = linkPattern.firstMatch(token);
        if (linkMatch != null) {
          final linkStyle = baseStyle.copyWith(
            color: linkColor,
            decoration: TextDecoration.underline,
            decorationColor: linkColor,
          );
          spans.addAll(
            _inlineSpans(
              linkMatch.group(1)!,
              linkStyle,
              bodyColor: bodyColor,
              headingColor: headingColor,
              linkColor: linkColor,
              codeBg: codeBg,
              codeFg: codeFg,
            ),
          );
        } else {
          spans.add(TextSpan(text: token));
        }
      } else if (token.startsWith('**') && token.endsWith('**')) {
        final boldStyle = baseStyle.copyWith(
          fontWeight: FontWeight.w700,
          color: baseStyle.color == bodyColor ? headingColor : baseStyle.color,
        );
        spans.addAll(
          _inlineSpans(
            token.substring(2, token.length - 2),
            boldStyle,
            bodyColor: bodyColor,
            headingColor: headingColor,
            linkColor: linkColor,
            codeBg: codeBg,
            codeFg: codeFg,
          ),
        );
      } else if (token.startsWith('`') && token.endsWith('`')) {
        spans.add(
          TextSpan(
            text: ' ${token.substring(1, token.length - 1)} ',
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: ((baseStyle.fontSize ?? 12.5) - 1.0).clamp(9.5, 16.0),
              backgroundColor: codeBg,
              color: codeFg,
            ),
          ),
        );
      } else if ((token.startsWith('*') && token.endsWith('*')) ||
          (token.startsWith('_') && token.endsWith('_'))) {
        final italicStyle = baseStyle.copyWith(fontStyle: FontStyle.italic);
        spans.addAll(
          _inlineSpans(
            token.substring(1, token.length - 1),
            italicStyle,
            bodyColor: bodyColor,
            headingColor: headingColor,
            linkColor: linkColor,
            codeBg: codeBg,
            codeFg: codeFg,
          ),
        );
      } else {
        spans.add(TextSpan(text: token));
      }
      start = m.end;
    }
    if (start < text.length) {
      spans.add(TextSpan(text: text.substring(start)));
    }
    return spans;
  }
}

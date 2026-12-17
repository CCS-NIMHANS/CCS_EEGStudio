import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'batch_channels.dart';
import 'channel_types.dart';
import 'recording_loader.dart';

/// Channel metadata extracted from a single recording file without loading full
/// waveform samples when a fast header path is available.
class FileChannelInfo {
  const FileChannelInfo({
    required this.path,
    required this.fileName,
    required this.labels,
    required this.canonicalLabels,
    required this.sampleRateHz,
    required this.autoNonEegLabels,
    this.error,
  });

  final String path;
  final String fileName;
  final List<String> labels;
  final List<String> canonicalLabels;
  final double sampleRateHz;
  final List<String> autoNonEegLabels;
  final String? error;

  int get channelCount => labels.length;
  bool get isOk => error == null;
}

/// Presence summary for a single canonical channel across a batch of files.
class ChannelPresence {
  const ChannelPresence({
    required this.canonicalLabel,
    required this.rawVariants,
    required this.presentInCount,
    required this.totalFiles,
    required this.missingInFiles,
    required this.autoKind,
  });

  final String canonicalLabel;
  final List<String> rawVariants;
  final int presentInCount;
  final int totalFiles;
  final List<String> missingInFiles;
  final ChannelKind autoKind;

  bool get isCommon => totalFiles > 0 && presentInCount == totalFiles;
  bool get isUncommon => !isCommon;
}

/// Group of files sharing the exact same canonical channel signature.
class ChannelSignatureGroup {
  const ChannelSignatureGroup({
    required this.channelCount,
    required this.canonicalLabels,
    required this.files,
  });

  final int channelCount;
  final List<String> canonicalLabels;
  final List<String> files;
}

/// Cross-file channel consistency audit for a batch queue.
class BatchChannelAudit {
  const BatchChannelAudit({
    required this.files,
    required this.randomTemplate,
    required this.allSameChannelCount,
    required this.allSameLabels,
    required this.allSameRawLabels,
    required this.allSameOrder,
    required this.allSameSampleRate,
    required this.channelCountGroups,
    required this.sampleRateCounts,
    required this.signatureGroups,
    required this.commonChannels,
    required this.channelPresences,
  });

  final List<FileChannelInfo> files;
  final FileChannelInfo? randomTemplate;
  final bool allSameChannelCount;
  final bool allSameLabels;
  final bool allSameRawLabels;
  final bool allSameOrder;
  final bool allSameSampleRate;
  final Map<int, List<String>> channelCountGroups;
  final Map<double, int> sampleRateCounts;
  final List<ChannelSignatureGroup> signatureGroups;
  final List<String> commonChannels;
  final List<ChannelPresence> channelPresences;

  int get totalFiles => files.length;
  int get validFileCount => files.where((f) => f.isOk).length;
  int get failedFileCount => files.where((f) => !f.isOk).length;

  List<ChannelPresence> get uncommonChannels =>
      channelPresences.where((c) => c.isUncommon).toList(growable: false);

  Set<String> get commonChannelSetLower => {
    for (final c in commonChannels) c.trim().toLowerCase(),
  };

  ChannelPresence? presenceFor(
    String rawOrCanonicalLabel, {
    List<String>? contextLabels,
  }) {
    final canon = suggestedEegName(
      rawOrCanonicalLabel,
      existingLabels: contextLabels,
    ).trim().toLowerCase();
    final rawLower = rawOrCanonicalLabel.trim().toLowerCase();
    for (final p in channelPresences) {
      if (p.canonicalLabel.toLowerCase() == canon ||
          p.canonicalLabel.toLowerCase() == rawLower) {
        return p;
      }
      if (p.rawVariants.any((v) => v.trim().toLowerCase() == rawLower)) {
        return p;
      }
    }
    return null;
  }

  List<String> toLogLines() {
    final lines = <String>[
      '── BATCH CHANNEL AUDIT ($validFileCount/$totalFiles readable files) ──',
    ];
    if (randomTemplate != null) {
      lines.add(
        '  Template file (random): ${randomTemplate!.fileName} '
        '(${randomTemplate!.channelCount} ch, ${randomTemplate!.sampleRateHz.toStringAsFixed(1)} Hz)',
      );
    }
    if (validFileCount == 0) {
      for (final f in files.where((f) => !f.isOk)) {
        lines.add('  ✗ ${f.fileName}: ${f.error}');
      }
      return lines;
    }

    final countSummary = channelCountGroups.entries
        .map((e) => '${e.key} ch (${e.value.length} file${e.value.length == 1 ? '' : 's'})')
        .join(', ');
    lines.add(
      allSameChannelCount
          ? '  Channel counts: uniform ($countSummary)'
          : '  ⚠ Channel counts DIFFER: $countSummary',
    );

    if (allSameLabels && allSameOrder && allSameRawLabels) {
      lines.add(
        '  Channel labels & order: exact match across all $validFileCount files',
      );
    } else if (allSameLabels && allSameOrder) {
      lines.add(
        '  Channel labels & order: canonical match across all $validFileCount files (minor raw label/case variants)',
      );
    } else if (allSameLabels) {
      lines.add(
        '  ⚠ Channel labels: same ${commonChannels.length} channels in all files, but channel ORDER differs (matching by label is safe)',
      );
    } else {
      lines.add(
        '  ⚠ Channel labels DIFFER across files: ${commonChannels.length} common, '
        '${uncommonChannels.length} uncommon (${signatureGroups.length} distinct channel layouts)',
      );
    }

    final rateSummary = sampleRateCounts.entries
        .map((e) => '${e.key.toStringAsFixed(1)} Hz (${e.value})')
        .join(', ');
    lines.add(
      allSameSampleRate
          ? '  Sample rate: uniform ($rateSummary)'
          : '  ⚠ Sample rates DIFFER: $rateSummary',
    );

    if (uncommonChannels.isNotEmpty) {
      lines.add('  Uncommon channels (${uncommonChannels.length}):');
      for (final ch in uncommonChannels.take(20)) {
        final missingSample = ch.missingInFiles.take(4).join(', ');
        final more = ch.missingInFiles.length > 4
            ? ' (+${ch.missingInFiles.length - 4} more)'
            : '';
        lines.add(
          '    • ${ch.canonicalLabel} [${ch.presentInCount}/$validFileCount files] — missing in: $missingSample$more',
        );
      }
      if (uncommonChannels.length > 20) {
        lines.add('    … and ${uncommonChannels.length - 20} more uncommon channels');
      }
      lines.add(
        '  ℹ Group stats guidance: choose "Keep common only (${commonChannels.length})" or reject uncommon channels so every file outputs identical columns.',
      );
    } else {
      lines.add(
        '  ✓ All ${commonChannels.length} channels are present in 100% of files — ready for consistent batch statistical analysis.',
      );
    }

    for (final f in files.where((f) => !f.isOk)) {
      lines.add('  ✗ Unreadable: ${f.fileName} (${f.error})');
    }
    return lines;
  }

  Map<String, dynamic> toJson() => {
    'total_files': totalFiles,
    'valid_files': validFileCount,
    'failed_files': failedFileCount,
    'random_template': randomTemplate?.fileName,
    'all_same_channel_count': allSameChannelCount,
    'all_same_labels': allSameLabels,
    'all_same_raw_labels': allSameRawLabels,
    'all_same_order': allSameOrder,
    'all_same_sample_rate': allSameSampleRate,
    'channel_count_groups': {
      for (final e in channelCountGroups.entries) '${e.key}': e.value,
    },
    'sample_rate_counts': {
      for (final e in sampleRateCounts.entries) '${e.key}': e.value,
    },
    'common_channels': commonChannels,
    'uncommon_channels': [
      for (final ch in uncommonChannels)
        {
          'channel': ch.canonicalLabel,
          'raw_variants': ch.rawVariants,
          'present_in_count': ch.presentInCount,
          'total_files': ch.totalFiles,
          'missing_in_files': ch.missingInFiles,
          'auto_kind': ch.autoKind.name,
        },
    ],
    'files': [
      for (final f in files)
        {
          'file': f.fileName,
          'path': f.path,
          'channel_count': f.channelCount,
          'sample_rate_hz': f.sampleRateHz,
          'labels': f.labels,
          'canonical_labels': f.canonicalLabels,
          'auto_non_eeg': f.autoNonEegLabels,
          if (f.error != null) 'error': f.error,
        },
    ],
  };

  String toCsv() {
    String esc(String v) =>
        v.contains(RegExp(r'[,"\n]')) ? '"${v.replaceAll('"', '""')}"' : v;
    final sb = StringBuffer()
      ..writeln('Channel,Raw_Variants,Auto_Type,Present_Count,Total_Files,Common_In_All,Missing_In_Files');
    for (final ch in channelPresences) {
      sb.writeln([
        esc(ch.canonicalLabel),
        esc(ch.rawVariants.join('; ')),
        esc(ch.autoKind.label),
        '${ch.presentInCount}',
        '${ch.totalFiles}',
        ch.isCommon ? 'yes' : 'no',
        esc(ch.missingInFiles.join('; ')),
      ].join(','));
    }
    return sb.toString();
  }
}

String _baseName(String path) =>
    path.split(RegExp(r'[\\/]')).where((s) => s.isNotEmpty).lastOrNull ?? path;

List<String> _canonicalizeLabels(List<String> labels) {
  final net = detectMontageNet(labels);
  return [
    for (final l in labels)
      suggestedEegName(l, net: net, existingLabels: labels).trim().isEmpty
          ? l.trim()
          : suggestedEegName(l, net: net, existingLabels: labels).trim(),
  ];
}

FileChannelInfo _buildFileChannelInfo(
  String path,
  List<String> labels,
  double sampleRateHz,
) {
  final canonical = _canonicalizeLabels(labels);
  final nonEeg = ChannelTypeMap.autoDetect(labels).nonEegChannels;
  return FileChannelInfo(
    path: path,
    fileName: _baseName(path),
    labels: List.unmodifiable(labels),
    canonicalLabels: List.unmodifiable(canonical),
    sampleRateHz: sampleRateHz,
    autoNonEegLabels: List.unmodifiable(nonEeg),
  );
}

FileChannelInfo? _tryInspectEdfHeader(String path) {
  final file = File(path);
  final raf = file.openSync();
  try {
    final len = raf.lengthSync();
    if (len < 256) return null;
    final fixed = raf.readSync(256);
    if (fixed.length < 256) return null;
    final headerBytes = int.tryParse(ascii.decode(fixed.sublist(184, 192), allowInvalid: true).trim());
    final dataRecordSec = double.tryParse(ascii.decode(fixed.sublist(244, 252), allowInvalid: true).trim());
    final signalCount = int.tryParse(ascii.decode(fixed.sublist(252, 256), allowInvalid: true).trim());
    if (headerBytes == null ||
        dataRecordSec == null ||
        signalCount == null ||
        signalCount <= 0 ||
        headerBytes < 256 + signalCount * 256 ||
        len < headerBytes) {
      return null;
    }
    final sigHeaderLen = signalCount * 256;
    final sig = raf.readSync(sigHeaderLen);
    if (sig.length < sigHeaderLen) return null;

    var off = 0;
    final labels = [
      for (var i = 0; i < signalCount; i++)
        ascii.decode(sig.sublist(off + i * 16, off + (i + 1) * 16), allowInvalid: true).trim(),
    ];
    off += signalCount * 16; // labels
    off += signalCount * 80; // transducer
    off += signalCount * 8; // physical dimension
    off += signalCount * 8; // physical min
    off += signalCount * 8; // physical max
    final digMin = [
      for (var i = 0; i < signalCount; i++)
        double.tryParse(ascii.decode(sig.sublist(off + i * 8, off + (i + 1) * 8), allowInvalid: true).trim()) ?? 0.0,
    ];
    off += signalCount * 8;
    final digMax = [
      for (var i = 0; i < signalCount; i++)
        double.tryParse(ascii.decode(sig.sublist(off + i * 8, off + (i + 1) * 8), allowInvalid: true).trim()) ?? 0.0,
    ];
    off += signalCount * 8;
    off += signalCount * 80; // prefiltering
    final samplesPerRecord = [
      for (var i = 0; i < signalCount; i++)
        int.tryParse(ascii.decode(sig.sublist(off + i * 8, off + (i + 1) * 8), allowInvalid: true).trim()) ?? 0,
    ];

    final keptLabels = <String>[];
    int? firstSamples;
    for (var i = 0; i < signalCount; i++) {
      final low = labels[i].toLowerCase();
      final isDisplay = low != 'edf annotations' && !low.contains('annotation');
      if (isDisplay && samplesPerRecord[i] > 0 && digMax[i] != digMin[i]) {
        keptLabels.add(labels[i]);
        firstSamples ??= samplesPerRecord[i];
      }
    }
    if (keptLabels.isEmpty || firstSamples == null) return null;
    final rate = firstSamples / math.max(dataRecordSec, 1e-9);
    return _buildFileChannelInfo(path, keptLabels, rate);
  } catch (_) {
    return null;
  } finally {
    raf.closeSync();
  }
}

FileChannelInfo? _tryInspectVhdrHeader(String path) {
  try {
    final lines = const LineSplitter().convert(File(path).readAsStringSync());
    var section = '';
    double? samplingIntervalUs;
    final numbered = <({int index, String label})>[];
    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith(';')) continue;
      if (line.startsWith('[') && line.endsWith(']')) {
        section = line.substring(1, line.length - 1).trim().toLowerCase();
        continue;
      }
      final eq = line.indexOf('=');
      if (eq <= 0) continue;
      final key = line.substring(0, eq).trim();
      final val = line.substring(eq + 1).trim();
      if (section == 'common infos' && key.toLowerCase() == 'samplinginterval') {
        samplingIntervalUs = double.tryParse(val);
      } else if (section == 'channel infos') {
        final m = RegExp(r'^ch(\d+)$', caseSensitive: false).firstMatch(key);
        if (m != null) {
          final idx = int.tryParse(m.group(1)!) ?? 0;
          final comma = val.indexOf(',');
          final label = (comma >= 0 ? val.substring(0, comma) : val)
              .replaceAll(r'\1', ',')
              .trim();
          if (label.isNotEmpty) {
            numbered.add((index: idx, label: label));
          }
        }
      }
    }
    if (numbered.isEmpty || samplingIntervalUs == null || samplingIntervalUs <= 0) {
      return null;
    }
    numbered.sort((a, b) => a.index.compareTo(b.index));
    final rate = 1e6 / samplingIntervalUs;
    return _buildFileChannelInfo(
      path,
      [for (final ch in numbered) ch.label],
      rate,
    );
  } catch (_) {
    return null;
  }
}

FileChannelInfo? _tryInspectSidecarOrCcseegHeader(String path) {
  try {
    final sidecar = File('$path.ccsmeta');
    if (sidecar.existsSync() && sidecar.lengthSync() < 4 * 1024 * 1024) {
      final meta = jsonDecode(sidecar.readAsStringSync());
      if (meta is Map && meta['labels'] is List && meta['sample_rate'] is num) {
        final labels = [for (final l in meta['labels'] as List) '$l'];
        final rate = (meta['sample_rate'] as num).toDouble();
        if (labels.isNotEmpty && rate.isFinite && rate > 0) {
          return _buildFileChannelInfo(path, labels, rate);
        }
      }
    }
    final lower = path.toLowerCase();
    if (lower.endsWith('.ccseeg') ||
        lower.endsWith('.ccseeg.json') ||
        lower.endsWith('.json')) {
      final raf = File(path).openSync();
      try {
        final len = math.min(raf.lengthSync(), 131072);
        final head = utf8.decode(raf.readSync(len), allowMalformed: true);
        final rateMatch = RegExp(r'"sample_rate"\s*:\s*([0-9]+(?:\.[0-9]+)?)').firstMatch(head);
        final labelsMatch = RegExp(r'"labels"\s*:\s*(\[[^\]]*\])').firstMatch(head);
        if (rateMatch != null && labelsMatch != null) {
          final rate = double.tryParse(rateMatch.group(1)!);
          final decodedLabels = jsonDecode(labelsMatch.group(1)!);
          if (rate != null && rate > 0 && decodedLabels is List && decodedLabels.isNotEmpty) {
            return _buildFileChannelInfo(
              path,
              [for (final l in decodedLabels) '$l'],
              rate,
            );
          }
        }
      } finally {
        raf.closeSync();
      }
    }
  } catch (_) {
    return null;
  }
  return null;
}

/// Inspects channel labels and sample rate for [path] using a fast header path
/// when available and falling back to [RecordingLoader] otherwise.
Future<FileChannelInfo> inspectRecordingChannels(
  String path, {
  RecordingLoader? loader,
}) async {
  final lower = path.toLowerCase();
  FileChannelInfo? fast;
  if (lower.endsWith('.edf')) {
    fast = _tryInspectEdfHeader(path);
  } else if (lower.endsWith('.vhdr')) {
    fast = _tryInspectVhdrHeader(path);
  } else if (lower.endsWith('.fif') ||
      lower.endsWith('.ccseeg') ||
      lower.endsWith('.ccseeg.json') ||
      lower.endsWith('.json')) {
    fast = _tryInspectSidecarOrCcseegHeader(path);
  }
  if (fast != null) return fast;

  try {
    final rec = await (loader ?? RecordingLoader()).load(path);
    return _buildFileChannelInfo(path, rec.labels, rec.sampleRate);
  } catch (e) {
    return FileChannelInfo(
      path: path,
      fileName: _baseName(path),
      labels: const [],
      canonicalLabels: const [],
      sampleRateHz: 0,
      autoNonEegLabels: const [],
      error: '$e',
    );
  }
}

/// Scans all [paths] and produces a cross-file consistency report plus a
/// randomly selected template recording.
Future<BatchChannelAudit> auditBatchChannels(
  List<String> paths, {
  math.Random? random,
  String? preferredTemplatePath,
  RecordingLoader? loader,
}) async {
  final resolvedLoader = loader ?? RecordingLoader();
  final infos = <FileChannelInfo>[];
  for (final p in paths) {
    infos.add(await inspectRecordingChannels(p, loader: resolvedLoader));
  }
  final valid = infos.where((f) => f.isOk && f.labels.isNotEmpty).toList();
  FileChannelInfo? template;
  if (valid.isNotEmpty) {
    if (preferredTemplatePath != null) {
      template = valid.cast<FileChannelInfo?>().firstWhere(
        (f) => f?.path == preferredTemplatePath,
        orElse: () => null,
      );
    }
    template ??= valid[(random ?? math.Random()).nextInt(valid.length)];
  }

  if (valid.isEmpty) {
    return BatchChannelAudit(
      files: infos,
      randomTemplate: template,
      allSameChannelCount: false,
      allSameLabels: false,
      allSameRawLabels: false,
      allSameOrder: false,
      allSameSampleRate: false,
      channelCountGroups: const {},
      sampleRateCounts: const {},
      signatureGroups: const [],
      commonChannels: const [],
      channelPresences: const [],
    );
  }

  final countGroups = <int, List<String>>{};
  final rateCounts = <double, int>{};
  final sigMap = <String, ({int count, List<String> labels, List<String> files})>{};

  for (final f in valid) {
    (countGroups[f.channelCount] ??= []).add(f.fileName);
    final roundedRate = (f.sampleRateHz * 100).round() / 100.0;
    rateCounts[roundedRate] = (rateCounts[roundedRate] ?? 0) + 1;

    final sortedCanon = f.canonicalLabels.map((e) => e.toLowerCase()).toList()..sort();
    final sigKey = '${f.channelCount}:${sortedCanon.join('\u0001')}';
    final entry = sigMap[sigKey];
    if (entry == null) {
      sigMap[sigKey] = (
        count: f.channelCount,
        labels: f.canonicalLabels,
        files: [f.fileName],
      );
    } else {
      entry.files.add(f.fileName);
    }
  }

  final signatureGroups = [
    for (final e in sigMap.values)
      ChannelSignatureGroup(
        channelCount: e.count,
        canonicalLabels: e.labels,
        files: e.files,
      ),
  ]..sort((a, b) => b.files.length.compareTo(a.files.length));

  final first = valid.first;
  final firstSetLower = first.canonicalLabels.map((e) => e.toLowerCase()).toSet();
  final firstOrderLower = [for (final c in first.canonicalLabels) c.toLowerCase()];
  final firstRawOrder = first.labels;

  var allSameOrder = true;
  var allSameRawLabels = true;
  var allSameLabels = true;
  for (final f in valid.skip(1)) {
    final setLower = f.canonicalLabels.map((e) => e.toLowerCase()).toSet();
    if (setLower.length != firstSetLower.length || !setLower.containsAll(firstSetLower)) {
      allSameLabels = false;
      allSameOrder = false;
      allSameRawLabels = false;
      continue;
    }
    final orderLower = [for (final c in f.canonicalLabels) c.toLowerCase()];
    if (orderLower.length != firstOrderLower.length) {
      allSameOrder = false;
      allSameRawLabels = false;
    } else {
      for (var i = 0; i < orderLower.length; i++) {
        if (orderLower[i] != firstOrderLower[i]) {
          allSameOrder = false;
          allSameRawLabels = false;
          break;
        }
        if (f.labels[i] != firstRawOrder[i]) {
          allSameRawLabels = false;
        }
      }
    }
  }

  // Build ordered unique canonical labels (template order first, then any extra).
  final orderedKeys = <String>[];
  final keyToCanon = <String, String>{};
  final rawVariantsByKey = <String, Set<String>>{};
  final filesWithKey = <String, Set<String>>{};
  final kindByKey = <String, ChannelKind>{};

  void recordFileLabels(FileChannelInfo f) {
    for (var i = 0; i < f.canonicalLabels.length; i++) {
      final canon = f.canonicalLabels[i];
      final raw = f.labels[i];
      final key = canon.toLowerCase();
      if (!keyToCanon.containsKey(key)) {
        keyToCanon[key] = canon;
        orderedKeys.add(key);
        kindByKey[key] = classifyChannel(raw);
      }
      (rawVariantsByKey[key] ??= <String>{}).add(raw);
      (filesWithKey[key] ??= <String>{}).add(f.path);
    }
  }

  if (template != null) recordFileLabels(template);
  for (final f in valid) {
    if (f.path != template?.path) recordFileLabels(f);
  }

  final presences = <ChannelPresence>[];
  final commonChannels = <String>[];
  for (final key in orderedKeys) {
    final canon = keyToCanon[key]!;
    final presentPaths = filesWithKey[key] ?? const <String>{};
    final missing = [
      for (final f in valid)
        if (!presentPaths.contains(f.path)) f.fileName,
    ];
    final p = ChannelPresence(
      canonicalLabel: canon,
      rawVariants: rawVariantsByKey[key]!.toList()..sort(),
      presentInCount: presentPaths.length,
      totalFiles: valid.length,
      missingInFiles: missing,
      autoKind: kindByKey[key] ?? ChannelKind.eeg,
    );
    presences.add(p);
    if (p.isCommon) {
      commonChannels.add(canon);
    }
  }

  return BatchChannelAudit(
    files: infos,
    randomTemplate: template,
    allSameChannelCount: countGroups.length == 1,
    allSameLabels: allSameLabels,
    allSameRawLabels: allSameRawLabels,
    allSameOrder: allSameOrder,
    allSameSampleRate: rateCounts.length == 1,
    channelCountGroups: countGroups,
    sampleRateCounts: rateCounts,
    signatureGroups: signatureGroups,
    commonChannels: commonChannels,
    channelPresences: presences,
  );
}

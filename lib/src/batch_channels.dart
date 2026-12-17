import 'models.dart';
import 'topostats/mne_constants.dart' show kStandard1020Topo;

final Map<String, String> _k1005CanonUpper = {
  for (final k in kStandard1020Topo.keys) k.toUpperCase(): k,
};

/// Supported high-density scalp montage families (auto-detected from labels).
enum MontageNet {
  standard1005OrEgi128,
  egi64,
  egi256,
  bioSemi128,
  bioSemi160,
  bioSemi256,
}

bool _isBioSemiNet(MontageNet net) =>
    net == MontageNet.bioSemi128 ||
    net == MontageNet.bioSemi160 ||
    net == MontageNet.bioSemi256;

String _stripAffixes(String input) => input
    .trim()
    .replaceFirst(RegExp(r'^EEG\s+', caseSensitive: false), '')
    .replaceFirst(
      RegExp(r'[-\s]+(?:Ref|LE|Avg|Average)$', caseSensitive: false),
      '',
    )
    .trim();

/// Detects whether a channel list belongs to Extended 10-05 / EGI 64/128/256
/// or BioSemi ActiveTwo 128/160/256 without colliding on shared names (`A1`, `E1..E32`).
MontageNet detectMontageNet(List<String> labels) {
  var biosemiTotal = 0;
  var biosemiExcl = 0;
  var hasBiosemiAb = false;
  var hasEBank = false;
  var hasGhBank = false;

  var egiCount = 0;
  var maxEgi = 0;

  for (final l in labels) {
    final upper = _stripAffixes(l).toUpperCase();
    final bm = RegExp(r'^([A-H])0*([1-9]\d{0,2})$').firstMatch(upper);
    if (bm != null) {
      final bank = bm.group(1)!;
      final num = int.tryParse(bm.group(2)!) ?? 0;
      if (num >= 1 && num <= 32) {
        biosemiTotal++;
        if (bank == 'A' || bank == 'B') hasBiosemiAb = true;
        if (bank == 'E') hasEBank = true;
        if (bank == 'G' || bank == 'H') hasGhBank = true;
        // Banks B/D/G/H never exist in 10-05 or EGI; A/C/F >= 13 never exist in 10-05 or EGI.
        if (bank == 'B' ||
            bank == 'D' ||
            bank == 'G' ||
            bank == 'H' ||
            ((bank == 'A' || bank == 'C' || bank == 'F') && num >= 13)) {
          biosemiExcl++;
        }
      }
      if (bank == 'E' && num >= 1 && num <= 257) {
        egiCount++;
        if (num > maxEgi) maxEgi = num;
      }
    }
  }

  if (biosemiExcl >= 16 && hasBiosemiAb) {
    if (hasGhBank || biosemiTotal >= 180) return MontageNet.bioSemi256;
    if (hasEBank || biosemiTotal >= 140) return MontageNet.bioSemi160;
    return MontageNet.bioSemi128;
  }

  if (maxEgi >= 130 || egiCount >= 140) return MontageNet.egi256;
  if (egiCount >= 20 && maxEgi <= 65 && labels.length <= 72) {
    return MontageNet.egi64;
  }
  return MontageNet.standard1005OrEgi128;
}

/// Returns true when the channel list looks like a 256-channel EGI HydroCel geodesic net.
bool isEgi256Montage(List<String> labels) =>
    detectMontageNet(labels) == MontageNet.egi256;

/// Cleans and standardizes an electrode label to canonical 10-05 / EGI / BioSemi naming:
/// - Strips leading `EEG ` and trailing `-Ref`, `-LE`, `-Avg`, whitespace.
/// - Handles legacy 10-20 aliases (`T3->T7`, `T4->T8`, `T5->P7`, `T6->P8`).
/// - Normalizes EGI HydroCel labels (`E005->E5`, `VREF->Cz`, `E65`/`E129`/`E257->Cz`)
///   and BioSemi ActiveTwo labels (`A05->A5`, `H32`, etc.).
/// - Restores canonical 10-05 mixed casing (`Fp1`, `Fz`, `AFz`, `FCC5h`, `CBz`, `Cz`, etc.).
String suggestedEegName(
  String input, {
  bool egi256 = false,
  MontageNet? net,
  Iterable<String>? existingLabels,
}) {
  final cleaned = _stripAffixes(input);
  if (cleaned.isEmpty) return '';
  final resolvedNet = net ??
      (egi256 ? MontageNet.egi256 : MontageNet.standard1005OrEgi128);
  final upper = cleaned.toUpperCase();

  if (_isBioSemiNet(resolvedNet)) {
    final bm = RegExp(r'^([A-H])0*([1-9]\d?)$').firstMatch(upper);
    if (bm != null) {
      final num = int.tryParse(bm.group(2)!) ?? 0;
      if (num >= 1 && num <= 32) return '${bm.group(1)}$num';
    }
    return _k1005CanonUpper[upper] ?? cleaned;
  }

  const legacyAliases = <String, String>{
    'T3': 'T7',
    'T4': 'T8',
    'T5': 'P7',
    'T6': 'P8',
    'M1': 'TP9',
    'M2': 'TP10',
    'VREF': 'Cz',
  };
  if (legacyAliases.containsKey(upper)) {
    final mapped = legacyAliases[upper]!;
    if ((upper == 'M1' || upper == 'M2') && existingLabels != null) {
      final targetUpper = mapped.toUpperCase();
      final collides = existingLabels.any((other) {
        final otherUpper = _stripAffixes(other).toUpperCase();
        return otherUpper != upper && otherUpper == targetUpper;
      });
      if (collides) return upper;
    }
    return mapped;
  }
  final egiMatch = RegExp(r'^E0*([1-9]\d{0,2})$').firstMatch(upper);
  if (egiMatch != null) {
    final num = int.tryParse(egiMatch.group(1)!) ?? 0;
    if (resolvedNet == MontageNet.egi64 && num == 65) return 'Cz';
    if (resolvedNet == MontageNet.standard1005OrEgi128 && num == 129) {
      return 'Cz';
    }
    if (resolvedNet == MontageNet.egi256 && num == 257) return 'Cz';
    if (num >= 1 && num <= 257) return 'E$num';
  }
  return _k1005CanonUpper[upper] ?? cleaned;
}

/// Standard 10-20 32-channel layout (retained only as a reference constant).
const List<String> kLiveAmp32ActiCapLabels = [
  'Fp1',
  'Fz',
  'F3',
  'F7',
  'FT9',
  'FC5',
  'FC1',
  'C3',
  'T7',
  'TP9',
  'CP5',
  'CP1',
  'Pz',
  'P3',
  'P7',
  'O1',
  'Oz',
  'O2',
  'P4',
  'P8',
  'TP10',
  'CP6',
  'CP2',
  'Cz',
  'C4',
  'T8',
  'FT10',
  'FC6',
  'FC2',
  'F4',
  'F8',
  'Fp2',
];

/// Standard 10-20 32-channel layout.
const List<String> kStandard32Labels = [
  'Fp1',
  'Fp2',
  'F7',
  'F3',
  'Fz',
  'F4',
  'F8',
  'FC5',
  'FC1',
  'FC2',
  'FC6',
  'T7',
  'C3',
  'Cz',
  'C4',
  'T8',
  'TP9',
  'CP5',
  'CP1',
  'CP2',
  'CP6',
  'TP10',
  'P7',
  'P3',
  'Pz',
  'P4',
  'P8',
  'PO9',
  'O1',
  'Oz',
  'O2',
  'PO10',
];

/// Standard 10-20 19-channel clinical layout.
const List<String> kStandard19Labels = [
  'Fp1',
  'Fp2',
  'F7',
  'F3',
  'Fz',
  'F4',
  'F8',
  'T7',
  'C3',
  'Cz',
  'C4',
  'T8',
  'P7',
  'P3',
  'Pz',
  'P4',
  'P8',
  'O1',
  'O2',
];

class BatchChannels {
  final Map<String, String> names;
  final Map<int, String> byIndex;
  BatchChannels(this.names, {this.byIndex = const {}});

  Map<String, dynamic> toJson() => {
    'names': names,
    'by_index': {for (final e in byIndex.entries) '${e.key}': e.value},
  };

  static BatchChannels? fromJson(Map<String, dynamic> json) {
    final rawNames = json['names'];
    final rawByIndex = json['by_index'];
    if (rawNames is! Map && rawByIndex is! Map) return null;
    final parsedNames = <String, String>{
      if (rawNames is Map)
        for (final e in rawNames.entries) '${e.key}': '${e.value ?? ''}',
    };
    final parsedByIndex = <int, String>{};
    if (rawByIndex is Map) {
      for (final e in rawByIndex.entries) {
        final idx = int.tryParse('${e.key}');
        if (idx != null) parsedByIndex[idx] = '${e.value ?? ''}';
      }
    }
    if (parsedNames.isEmpty && parsedByIndex.isEmpty) return null;
    return BatchChannels(parsedNames, byIndex: parsedByIndex);
  }

  static int? parseChannelNumber(String label) {
    final trimmed = label.trim();
    final direct = int.tryParse(trimmed);
    if (direct != null && direct > 0) return direct;
    final m = RegExp(
      r'^(?:ch|chan|channel|eeg)[_\-\s#]*0*(\d+)$',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (m != null) return int.tryParse(m.group(1)!);
    return null;
  }

  static Map<int, String> indexMapFromOrdered(Iterable<String> orderedNames) {
    final map = <int, String>{};
    var idx = 1;
    for (final name in orderedNames) {
      map[idx] = name.trim();
      idx++;
    }
    return map;
  }

  EegRecording apply(EegRecording r) {
    // Scalp montage selections must never rename or discard atlas regions.
    if (r.isSourceSpace) return r;
    final lowerNames = <String, String>{
      for (final e in names.entries) e.key.trim().toLowerCase(): e.value,
    };
    final normNames = <String, String>{
      for (final e in names.entries)
        suggestedEegName(e.key).toLowerCase(): e.value,
    };
    final targetValuesLower = {
      for (final v in names.values)
        if (v.trim().isNotEmpty) v.trim().toLowerCase(): v.trim(),
    };
    final selected = <int>[];
    final labels = <String>[];
    for (var i = 0; i < r.labels.length; i++) {
      final raw = r.labels[i];
      final rawLower = raw.trim().toLowerCase();
      final normLower = suggestedEegName(raw).toLowerCase();
      String? name = names[raw] ?? lowerNames[rawLower] ?? normNames[normLower];
      // Already named channels keep their identity even when their order differs
      // from the recording used to configure a numbered montage.
      name ??= targetValuesLower[rawLower] ?? targetValuesLower[normLower];
      if (name == null && byIndex.isNotEmpty) {
        final parsedNum = parseChannelNumber(raw);
        if (parsedNum != null) {
          name = byIndex[parsedNum];
        }
      }
      if (name == null || name.trim().isEmpty) continue;
      if (labels.any((x) => x.toLowerCase() == name!.trim().toLowerCase()))
        throw StateError('Duplicate mapped channel: $name');
      selected.add(i);
      labels.add(name.trim());
    }
    if (labels.length < 4)
      throw StateError(
        'Fewer than four selected EEG channels in ${r.path}. Review the batch channel mapping.',
      );
    return EegRecording(
      path: r.path,
      format: 'ccseeg',
      sampleRate: r.sampleRate,
      labels: labels,
      preview: [for (final i in selected) r.preview[i]],
      sampleCount: r.sampleCount,
      epochCount: r.epochCount,
      pointsPerEpoch: r.pointsPerEpoch,
      epochLabels: r.epochLabels,
      epochTmin: r.epochTmin,
      epochStartSeconds: r.epochStartSeconds,
      sourceDurationSeconds: r.sourceDurationSeconds,
      completedStages: r.completedStages,
      markers: [
        for (final m in r.markers)
          if (m.channelIndex == null || selected.contains(m.channelIndex))
            EegMarker(
              type: m.type,
              description: m.description,
              startSeconds: m.startSeconds,
              durationSeconds: m.durationSeconds,
              epochIndex: m.epochIndex,
              channelIndex: m.channelIndex == null
                  ? null
                  : selected.indexOf(m.channelIndex!),
            ),
      ],
      provenance: {
        ...r.provenance,
        'original_source': r.path,
        'batch_channel_mapping': names,
      },
    );
  }
}

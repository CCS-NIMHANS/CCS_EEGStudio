import 'models.dart';
import 'topostats/mne_constants.dart' show kStandard1020Topo;

final Map<String, String> _k1005CanonUpper = {
  for (final k in kStandard1020Topo.keys) k.toUpperCase(): k,
};

/// Returns true when the channel list looks like a 256-channel EGI HydroCel geodesic net.
bool isEgi256Montage(List<String> labels) {
  if (labels.length > 140) return true;
  for (final l in labels) {
    final s = l
        .trim()
        .toUpperCase()
        .replaceFirst(RegExp(r'^EEG\s+'), '')
        .replaceFirst(RegExp(r'[-\s]+(?:REF|LE|AVG|AVERAGE)$'), '')
        .trim();
    final m = RegExp(r'^E0*([1-9]\d{0,2})$').firstMatch(s);
    if (m != null) {
      final num = int.tryParse(m.group(1)!) ?? 0;
      if (num >= 130) return true;
    }
  }
  return false;
}

/// Cleans and standardizes an electrode label to canonical 10-05 / EGI naming:
/// - Strips leading `EEG ` and trailing `-Ref`, `-LE`, `-Avg`, whitespace.
/// - Handles legacy 10-20 aliases (`T3->T7`, `T4->T8`, `T5->P7`, `T6->P8`).
/// - Normalizes EGI HydroCel labels (`E005->E5`, `E011->E11`, `VREF->Cz`, `E129->Cz` / `E257->Cz`).
/// - Restores canonical 10-05 mixed casing (`Fp1`, `Fz`, `AFz`, `FCC5h`, `Cz`, etc.).
String suggestedEegName(String input, {bool egi256 = false}) {
  var cleaned = input
      .trim()
      .replaceFirst(RegExp(r'^EEG\s+', caseSensitive: false), '')
      .replaceFirst(
        RegExp(r'[-\s]+(?:Ref|LE|Avg|Average)$', caseSensitive: false),
        '',
      )
      .trim();
  if (cleaned.isEmpty) return '';
  final upper = cleaned.toUpperCase();
  const legacyAliases = <String, String>{
    'T3': 'T7',
    'T4': 'T8',
    'T5': 'P7',
    'T6': 'P8',
    'VREF': 'Cz',
  };
  if (legacyAliases.containsKey(upper)) {
    return legacyAliases[upper]!;
  }
  final egiMatch = RegExp(r'^E0*([1-9]\d{0,2})$').firstMatch(upper);
  if (egiMatch != null) {
    final num = int.tryParse(egiMatch.group(1)!) ?? 0;
    if (!egi256 && num == 129) return 'Cz';
    if (egi256 && num == 257) return 'Cz';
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

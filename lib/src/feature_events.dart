import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'models.dart';
import 'topostats/topostats_engine.dart' show splitFeatureCsvLine;

/// Source-time events. Epoch-local markers are restored to the source timeline;
/// copies created by overlapping windows are deduplicated for plotting.
List<Map<String, dynamic>> featureEvents(EegRecording recording) {
  final events = <String, Map<String, dynamic>>{};
  for (final marker in recording.markers) {
    final parent = marker.epochIndex;
    final onset =
        marker.startSeconds +
        (parent == null
            ? 0
            : parent < recording.epochStartSeconds.length
            ? recording.epochStartSeconds[parent]
            : parent *
                  (recording.pointsPerEpoch ?? recording.sampleCount) /
                  recording.sampleRate);
    final event = <String, dynamic>{
      'type': marker.type,
      'label': marker.label,
      'onset_s': onset,
      'duration_s': marker.durationSeconds,
      if (marker.channelIndex != null) 'channel_index': marker.channelIndex,
    };
    events[jsonEncode(event)] = event;
  }
  return events.values.toList()..sort(
    (a, b) => (a['onset_s'] as double).compareTo(b['onset_s'] as double),
  );
}

String _quote(String s) => '"${s.replaceAll('"', '""')}"';

/// Repeat an event in every intersecting epoch, retaining its exact onset.
/// Half-open intervals avoid assigning a boundary event to the preceding epoch.
Future<void> appendFeatureEvents(File file, EegRecording recording) async {
  final events = featureEvents(recording);
  final temporary = File('${file.path}.events.tmp');
  final sink = temporary.openWrite();
  var startIndex = -1, endIndex = -1;
  var header = true;
  try {
    await for (final line
        in file
            .openRead()
            .transform(utf8.decoder)
            .transform(const LineSplitter())) {
      final fields = splitFeatureCsvLine(line);
      if (header) {
        startIndex = fields.indexOf('epoch_start_s');
        endIndex = fields.indexOf('epoch_end_s');
        if (startIndex < 0 || endIndex < 0)
          throw const FormatException('Feature CSV lacks epoch timestamps');
        sink.writeln('$line,event_markers');
        header = false;
        continue;
      }
      if (line.trim().isEmpty) continue;
      final start = double.parse(fields[startIndex]),
          end = double.parse(fields[endIndex]);
      final selected = events.where((e) {
        final onset = e['onset_s'] as double,
            duration = e['duration_s'] as double;
        return onset < end &&
            (duration > 0 ? onset + duration > start : onset >= start);
      }).toList();
      sink.writeln('$line,${_quote(jsonEncode(selected))}');
    }
    await sink.flush();
  } finally {
    await sink.close();
  }
  await temporary.rename(file.path);
}

List<Map<String, dynamic>> readFeatureEvents(String path) {
  final file = File(path);
  if (!file.existsSync()) return const [];
  final events = <String, Map<String, dynamic>>{};
  final seenRaw = <String>{};
  final raf = file.openSync();
  var index = -1;
  try {
    const chunkBytes = 256 * 1024;
    final buf = Uint8List(chunkBytes);
    final carry = <int>[];

    void processBytes(List<int> slice) {
      if (slice.isEmpty) return;
      final line = utf8.decode(slice, allowMalformed: true).trimRight();
      if (line.isEmpty) return;
      if (index == -1) {
        index = splitFeatureCsvLine(line).indexOf('event_markers');
        return;
      }
      if (index < 0) return;
      final fields = splitFeatureCsvLine(line);
      if (fields.length <= index) return;
      final raw = fields[index].trim();
      if (raw.isEmpty || raw == '[]' || !seenRaw.add(raw)) return;
      try {
        final decoded = jsonDecode(raw) as List;
        for (final value in decoded) {
          final event = Map<String, dynamic>.from(value as Map);
          events[jsonEncode(event)] = event;
        }
      } catch (_) {}
    }

    while (true) {
      final n = raf.readIntoSync(buf);
      if (n <= 0) break;
      var start = 0;
      for (var i = 0; i < n; i++) {
        if (buf[i] == 10) {
          if (carry.isEmpty) {
            processBytes(Uint8List.sublistView(buf, start, i));
          } else {
            carry.addAll(Uint8List.sublistView(buf, start, i));
            processBytes(carry);
            carry.clear();
          }
          if (index == -2) break;
          start = i + 1;
        }
      }
      if (index < 0 && index != -1) break;
      if (start < n) {
        carry.addAll(Uint8List.sublistView(buf, start, n));
      }
    }
    if (carry.isNotEmpty && index >= 0) {
      processBytes(carry);
    }
  } finally {
    raf.closeSync();
  }
  return events.values.toList()..sort(
    (a, b) => (a['onset_s'] as num).toDouble().compareTo(
      (b['onset_s'] as num).toDouble(),
    ),
  );
}

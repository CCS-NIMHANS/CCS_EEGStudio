import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'erp/factor_grouping_designer.dart' show TabularSheetReader;
import 'models.dart';

enum MarkerTimeUnit { seconds, milliseconds, samples }

enum MarkerImportMergeMode { merge, replace }

enum AlignmentPreset { genericCustom, psychopyAngel, eprime }

class MarkerTableData {
  const MarkerTableData({
    required this.headers,
    required this.rows,
    required this.sourcePath,
    this.detectedFormat = 'tabular',
  });

  final List<String> headers;
  final List<List<String>> rows;
  final String sourcePath;
  final String detectedFormat;

  String? guessColumn(List<String> candidates) {
    final lowerHeaders = [for (final h in headers) h.toLowerCase().trim()];
    for (final cand in candidates) {
      final idx = lowerHeaders.indexOf(cand.toLowerCase());
      if (idx >= 0) return headers[idx];
    }
    for (final cand in candidates) {
      for (var i = 0; i < lowerHeaders.length; i++) {
        if (lowerHeaders[i].contains(cand.toLowerCase())) return headers[i];
      }
    }
    return null;
  }
}

class BurstExpectation {
  const BurstExpectation({
    required this.markerIndex,
    required this.sourceLabel,
    required this.burstKind,
    required this.externalTimeS,
  });

  final int markerIndex;
  final String sourceLabel;
  final String burstKind;
  final double externalTimeS;
}

class BurstMatchQcRow {
  const BurstMatchQcRow({
    required this.markerIndex,
    required this.sourceLabel,
    required this.burstKind,
    required this.externalTimeS,
    required this.predEdfS,
    required this.matchedHwIdx,
    required this.matchedHwS,
    required this.residualS,
  });

  final int markerIndex;
  final String sourceLabel;
  final String burstKind;
  final double externalTimeS;
  final double predEdfS;
  final int matchedHwIdx;
  final double? matchedHwS;
  final double? residualS;

  bool get matched => matchedHwIdx >= 0;
  double? get residualMs => residualS != null ? residualS! * 1000.0 : null;
}

class AlignedEventRecord {
  const AlignedEventRecord({
    required this.onsetS,
    this.durationS = 0.0,
    required this.trialType,
    this.externalTimestampS,
    this.trialGlobalIndex,
    this.blockName = '',
    this.source = 'aligned',
  });

  final double onsetS;
  final double durationS;
  final String trialType;
  final double? externalTimestampS;
  final int? trialGlobalIndex;
  final String blockName;
  final String source;

  EegMarker toEegMarker() => EegMarker(
    type: source.startsWith('edf') ? 'Hardware' : 'Event',
    description: trialType,
    startSeconds: onsetS,
    durationSeconds: durationS,
  );
}

class BurstKindStats {
  const BurstKindStats({
    required this.burstKind,
    required this.expectedInWindow,
    required this.matched,
    required this.matchRate,
    this.residualMedianMs,
    this.residualMeanMs,
    this.residualStdMs,
    this.residualMaxAbsMs,
  });

  final String burstKind;
  final int expectedInWindow;
  final int matched;
  final double matchRate;
  final double? residualMedianMs;
  final double? residualMeanMs;
  final double? residualStdMs;
  final double? residualMaxAbsMs;
}

class ClockAlignmentResult {
  const ClockAlignmentResult({
    required this.coarseOffsetB0S,
    required this.slopeA,
    required this.interceptBS,
    required this.clockDriftPpm,
    required this.markerDelayS,
    required this.pass1AnchorMatched,
    required this.pass2AnchorMatched,
    required this.pass2AnchorInliers,
    required this.totalHwTriggers,
    required this.hwTriggersExplained,
    required this.hwTriggersUnexplained,
    required this.unexplainedHwOnsetsS,
    required this.residualMedianMs,
    required this.residualMeanMs,
    required this.residualStdMs,
    required this.residualP5Ms,
    required this.residualP95Ms,
    required this.residualMaxAbsMs,
    required this.byBurstKind,
    required this.qcRows,
    required this.alignedEvents,
  });

  final double coarseOffsetB0S;
  final double slopeA;
  final double interceptBS;
  final double clockDriftPpm;
  final double markerDelayS;
  final int pass1AnchorMatched;
  final int pass2AnchorMatched;
  final int pass2AnchorInliers;
  final int totalHwTriggers;
  final int hwTriggersExplained;
  final int hwTriggersUnexplained;
  final List<double> unexplainedHwOnsetsS;
  final double residualMedianMs;
  final double residualMeanMs;
  final double residualStdMs;
  final double residualP5Ms;
  final double residualP95Ms;
  final double residualMaxAbsMs;
  final Map<String, BurstKindStats> byBurstKind;
  final List<BurstMatchQcRow> qcRows;
  final List<AlignedEventRecord> alignedEvents;

  List<EegMarker> toMarkers() => [
    for (final e in alignedEvents) e.toEegMarker(),
  ];
}

class MarkerImportService {
  static const double angelPairedS1OffsetS = 0.002;
  static const double angelPairedS2OffsetS = 0.518;
  static const double angelCdBurstOffsetS = 0.000;
  static const double angelDefaultMarkerDelayS = 0.060;

  /// Reads `.csv`, `.tsv`, BIDS `_events.tsv`, EEGLAB `.evt`, BrainVision `.vmrk`,
  /// E-Prime `.txt`/`.csv`, or `.xlsx` into a unified [MarkerTableData].
  static Future<MarkerTableData> readMarkerFile(String path) async {
    final lower = path.toLowerCase();
    if (lower.endsWith('.xlsx')) {
      final sheet = await TabularSheetReader.read(path);
      return MarkerTableData(
        headers: sheet.headers,
        rows: sheet.rows,
        sourcePath: path,
        detectedFormat: 'xlsx',
      );
    }
    if (lower.endsWith('.vmrk')) {
      return _readVmrk(path);
    }
    final content = await File(path).readAsString();
    final rawLines = const LineSplitter()
        .convert(content)
        .where((l) => l.trim().isNotEmpty)
        .toList();
    if (rawLines.isEmpty) {
      return MarkerTableData(
        headers: const [],
        rows: const [],
        sourcePath: path,
        detectedFormat: 'empty',
      );
    }

    // E-Prime exported text files sometimes start with metadata header lines.
    var startIdx = 0;
    if (rawLines.first.startsWith('*** Header Start ***')) {
      final endHdr = rawLines.indexWhere(
        (l) => l.startsWith('*** Header End ***'),
      );
      if (endHdr >= 0 && endHdr + 1 < rawLines.length) {
        startIdx = endHdr + 1;
      }
    }

    final firstDataLine = rawLines[startIdx];
    final isTab =
        lower.endsWith('.tsv') ||
        lower.endsWith('.evt') ||
        lower.endsWith('.txt') ||
        (firstDataLine.contains('\t') && !firstDataLine.contains(','));
    final delim = isTab ? '\t' : ',';

    final parsed = <List<String>>[
      for (final l in rawLines.skip(startIdx)) _splitDelimited(l, delim),
    ];
    if (parsed.isEmpty) {
      return MarkerTableData(
        headers: const [],
        rows: const [],
        sourcePath: path,
      );
    }
    final headers = parsed.first.map((h) => h.trim()).toList();
    final rows = parsed.skip(1).toList();

    var fmt = isTab ? 'tsv' : 'csv';
    if (lower.endsWith('.evt')) {
      fmt = 'eeglab_evt';
    } else if (headers.contains('timestamp_s') && headers.contains('label')) {
      fmt = 'psychopy_markers';
    } else if (headers.contains('trial_global_index') &&
        headers.any((h) => h.endsWith('_onset_global_s'))) {
      fmt = 'psychopy_trials';
    } else if (headers.any((h) => h.endsWith('.OnsetTime') || h == 'SessionTime')) {
      fmt = 'eprime';
    }

    return MarkerTableData(
      headers: headers,
      rows: rows,
      sourcePath: path,
      detectedFormat: fmt,
    );
  }

  static Future<MarkerTableData> _readVmrk(String path) async {
    final lines = await File(path).readAsLines();
    final rows = <List<String>>[];
    for (final line in lines) {
      final trimmed = line.trim();
      if (!trimmed.startsWith('Mk')) continue;
      final eq = trimmed.indexOf('=');
      if (eq < 0) continue;
      final parts = trimmed.substring(eq + 1).split(',');
      if (parts.length < 3) continue;
      final type = parts[0].trim();
      final desc = parts[1].trim();
      final posSamples = parts[2].trim();
      final sizeSamples = parts.length > 3 ? parts[3].trim() : '0';
      rows.add([
        type,
        desc.isNotEmpty ? desc : type,
        posSamples,
        sizeSamples,
      ]);
    }
    return MarkerTableData(
      headers: const ['type', 'label', 'onset_samples', 'duration_samples'],
      rows: rows,
      sourcePath: path,
      detectedFormat: 'vmrk',
    );
  }

  static List<String> _splitDelimited(String line, String delim) {
    if (delim == '\t') {
      return line.split('\t').map((e) => e.trim()).toList();
    }
    final out = <String>[];
    final buf = StringBuffer();
    var inQuotes = false;
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (ch == '"') {
        if (inQuotes && i + 1 < line.length && line[i + 1] == '"') {
          buf.write('"');
          i++;
        } else {
          inQuotes = !inQuotes;
        }
      } else if (ch == ',' && !inQuotes) {
        out.add(buf.toString().trim());
        buf.clear();
      } else {
        buf.write(ch);
      }
    }
    out.add(buf.toString().trim());
    return out;
  }

  static double _parseTimeToSeconds(
    String raw,
    MarkerTimeUnit unit,
    double sampleRate,
  ) {
    final v = double.tryParse(raw.trim());
    if (v == null || !v.isFinite) return double.nan;
    return switch (unit) {
      MarkerTimeUnit.seconds => v,
      MarkerTimeUnit.milliseconds => v / 1000.0,
      MarkerTimeUnit.samples => sampleRate > 0 ? v / sampleRate : v,
    };
  }

  /// Direct import of markers from a tabular file without hardware clock alignment.
  static List<EegMarker> importDirectMarkers({
    required MarkerTableData table,
    required String onsetColumn,
    required MarkerTimeUnit timeUnit,
    required double sampleRate,
    required String labelColumn,
    String? durationColumn,
    String? typeColumn,
    double constantOffsetMs = 0.0,
    double? maxDurationSeconds,
  }) {
    final onsetIdx = table.headers.indexOf(onsetColumn);
    final labelIdx = table.headers.indexOf(labelColumn);
    if (onsetIdx < 0 || labelIdx < 0) {
      throw ArgumentError('Missing selected onset or label column.');
    }
    final durIdx = durationColumn != null
        ? table.headers.indexOf(durationColumn)
        : -1;
    final typeIdx = typeColumn != null
        ? table.headers.indexOf(typeColumn)
        : -1;

    final offsetS = constantOffsetMs / 1000.0;
    final markers = <EegMarker>[];
    for (final row in table.rows) {
      if (onsetIdx >= row.length || labelIdx >= row.length) continue;
      final t = _parseTimeToSeconds(row[onsetIdx], timeUnit, sampleRate);
      if (!t.isFinite) continue;
      final onsetS = t + offsetS;
      if (onsetS < 0) continue;
      if (maxDurationSeconds != null && onsetS > maxDurationSeconds + 1.0) {
        continue;
      }
      final lbl = row[labelIdx].trim();
      if (lbl.isEmpty) continue;
      var dur = 0.0;
      if (durIdx >= 0 && durIdx < row.length) {
        final d = _parseTimeToSeconds(row[durIdx], timeUnit, sampleRate);
        if (d.isFinite && d >= 0) dur = d;
      }
      final mType = (typeIdx >= 0 && typeIdx < row.length && row[typeIdx].trim().isNotEmpty)
          ? row[typeIdx].trim()
          : 'Event';
      markers.add(
        EegMarker(
          type: mType,
          description: lbl,
          startSeconds: onsetS,
          durationSeconds: dur,
        ),
      );
    }
    markers.sort((a, b) => a.startSeconds.compareTo(b.startSeconds));
    return markers;
  }

  /// Merges or replaces markers on a recording.
  static List<EegMarker> combineMarkers(
    List<EegMarker> existing,
    List<EegMarker> incoming,
    MarkerImportMergeMode mode,
  ) {
    final out = mode == MarkerImportMergeMode.replace
        ? List<EegMarker>.from(incoming)
        : [...existing, ...incoming];
    out.sort((a, b) => a.startSeconds.compareTo(b.startSeconds));
    return out;
  }

  // ---------------------------------------------------------------------------
  // Clock Alignment Math (Full Parity with align_angel_edf_markers.py)
  // ---------------------------------------------------------------------------

  /// Finds coarse constant time shift b0 (`t_edf ≈ t_ext + b0`) via 20 ms histogram peak.
  static double estimateCoarseOffset(
    List<double> hwOnsetsS,
    List<double> extTimesS,
    double recordingDurationS, {
    double binS = 0.020,
  }) {
    if (hwOnsetsS.isEmpty || extTimesS.isEmpty) {
      throw ArgumentError('Both hardware triggers and external times must be non-empty.');
    }
    var extMax = extTimesS.first;
    for (final t in extTimesS) {
      if (t > extMax) extMax = t;
    }
    final loBound = -extMax - 10.0;
    final hiBound = recordingDurationS + 10.0;
    final diffs = <double>[];
    var minDiff = double.infinity;
    var maxDiff = -double.infinity;
    for (final h in hwOnsetsS) {
      for (final e in extTimesS) {
        final d = h - e;
        if (d >= loBound && d <= hiBound) {
          diffs.add(d);
          if (d < minDiff) minDiff = d;
          if (d > maxDiff) maxDiff = d;
        }
      }
    }
    if (diffs.isEmpty) {
      throw StateError('No pairwise time offsets fall within recording bounds.');
    }
    final startEdge = minDiff - binS;
    final nBins = math.max(1, ((maxDiff + 2.0 * binS - startEdge) / binS).floor());
    final counts = Int32List(nBins);
    for (final d in diffs) {
      var b = ((d - startEdge) / binS).floor();
      if (b < 0) b = 0;
      if (b >= nBins) b = nBins - 1;
      counts[b]++;
    }
    var peakIdx = 0;
    var peakCnt = counts[0];
    for (var i = 1; i < nBins; i++) {
      if (counts[i] > peakCnt) {
        peakCnt = counts[i];
        peakIdx = i;
      }
    }
    final edgeLo = startEdge + peakIdx * binS;
    final edgeHi = edgeLo + binS;
    return 0.5 * (edgeLo + edgeHi);
  }

  /// Globally optimal one-to-one matching within `±gateS` via exact Hungarian
  /// assignment on the `(nPred, nHw + nPred)` cost matrix matching
  /// `scipy.optimize.linear_sum_assignment`.
  static ({List<int> matchedHwIdx, List<double> matchedErrS}) matchOneToOne(
    List<double> predEdfS,
    List<double> hwOnsetsS,
    double gateS,
  ) {
    final nPred = predEdfS.length;
    final nHw = hwOnsetsS.length;
    final matchedHwIdx = List<int>.filled(nPred, -1);
    final matchedErrS = List<double>.filled(nPred, double.nan);
    if (nPred == 0 || nHw == 0) {
      return (matchedHwIdx: matchedHwIdx, matchedErrS: matchedErrS);
    }

    // Build sparse candidate lists for hw indices within gateS (cost <= gateS)
    // and solve exact Hungarian assignment on the full (nPred x (nHw + nPred)) matrix.
    const double large = 1e6;
    final double unmatchedCost = gateS + 1e-9;
    final nCols = nHw + nPred;

    // 1-indexed potentials & matching arrays (size nPred+1, nCols+1)
    final u = Float64List(nPred + 1);
    final v = Float64List(nCols + 1);
    final p = Int32List(nCols + 1);
    final way = Int32List(nCols + 1);
    final minv = Float64List(nCols + 1);
    final used = Uint8List(nCols + 1);

    // Precompute sparse within-gate edges per 0-based pred row
    final rowEdges = List<List<int>>.generate(nPred, (r) {
      final list = <int>[];
      final pr = predEdfS[r];
      for (var c = 0; c < nHw; c++) {
        if ((hwOnsetsS[c] - pr).abs() <= gateS) {
          list.add(c);
        }
      }
      return list;
    });

    double cellCost(int r0, int c0) {
      if (c0 < nHw) {
        final d = (hwOnsetsS[c0] - predEdfS[r0]).abs();
        return d <= gateS ? d : large;
      }
      return (c0 - nHw == r0) ? unmatchedCost : large;
    }

    for (var i = 1; i <= nPred; i++) {
      p[0] = i;
      var j0 = 0;
      for (var j = 0; j <= nCols; j++) {
        minv[j] = double.infinity;
        used[j] = 0;
      }
      do {
        used[j0] = 1;
        final i0 = p[j0];
        final r0 = i0 - 1;
        var delta = double.infinity;
        var j1 = 0;

        // If row i0 has unmatched dummy column (nHw + r0) unused and its
        // reduced cost is small, we still must scan all unused columns to
        // preserve exact Hungarian optimality. We fast-path large costs cleanly.
        final pr = predEdfS[r0];
        final ui0 = u[i0];
        final diagCol = nHw + r0 + 1;

        for (var j = 1; j <= nCols; j++) {
          if (used[j] != 0) continue;
          final c0 = j - 1;
          double cVal;
          if (c0 < nHw) {
            final d = (hwOnsetsS[c0] - pr).abs();
            cVal = d <= gateS ? d : large;
          } else {
            cVal = (j == diagCol) ? unmatchedCost : large;
          }
          final cur = cVal - ui0 - v[j];
          if (cur < minv[j]) {
            minv[j] = cur;
            way[j] = j0;
          }
          if (minv[j] < delta) {
            delta = minv[j];
            j1 = j;
          }
        }
        // Check if any row had zero edges and minv was updated cleanly
        if (rowEdges[r0].isEmpty && used[diagCol] == 0 && minv[diagCol] == double.infinity) {
          // Unreachable, already covered in loop above
        }
        for (var j = 0; j <= nCols; j++) {
          if (used[j] != 0) {
            u[p[j]] += delta;
            v[j] -= delta;
          } else {
            minv[j] -= delta;
          }
        }
        j0 = j1;
      } while (p[j0] != 0);

      do {
        final j1 = way[j0];
        p[j0] = p[j1];
        j0 = j1;
      } while (j0 != 0);
    }

    // Recover assignment from p[1..nCols]
    for (var j = 1; j <= nCols; j++) {
      final i = p[j];
      if (i > 0 && j <= nHw) {
        final r0 = i - 1;
        final c0 = j - 1;
        final diff = hwOnsetsS[c0] - predEdfS[r0];
        if (diff.abs() <= gateS && cellCost(r0, c0) <= gateS) {
          matchedHwIdx[r0] = c0;
          matchedErrS[r0] = diff;
        }
      }
    }

    return (matchedHwIdx: matchedHwIdx, matchedErrS: matchedErrS);
  }

  static ({double a, double b}) _olsFit(List<double> x, List<double> y) {
    final n = x.length;
    if (n < 2) {
      return (a: 1.0, b: n == 1 ? y[0] - x[0] : 0.0);
    }
    var mx = 0.0;
    var my = 0.0;
    for (var i = 0; i < n; i++) {
      mx += x[i];
      my += y[i];
    }
    mx /= n;
    my /= n;
    var num = 0.0;
    var den = 0.0;
    for (var i = 0; i < n; i++) {
      final dx = x[i] - mx;
      num += dx * (y[i] - my);
      den += dx * dx;
    }
    final a = den > 1e-18 ? (num / den) : 1.0;
    final b = my - a * mx;
    return (a: a, b: b);
  }

  static double _median(List<double> vals) {
    if (vals.isEmpty) return 0.0;
    final s = List<double>.from(vals)..sort();
    final mid = s.length ~/ 2;
    return s.length.isOdd ? s[mid] : 0.5 * (s[mid - 1] + s[mid]);
  }

  static double _percentile(List<double> vals, double q) {
    if (vals.isEmpty) return 0.0;
    final s = List<double>.from(vals)..sort();
    final pos = (q / 100.0) * (s.length - 1);
    final lo = pos.floor().clamp(0, s.length - 1);
    final hi = pos.ceil().clamp(0, s.length - 1);
    final frac = pos - lo;
    return s[lo] * (1.0 - frac) + s[hi] * frac;
  }

  /// Fit `y = a * x + b` via OLS after rejecting `> madThresh * 1.4826 * MAD` outliers.
  static ({double a, double b, List<bool> inliers}) robustLinearFit(
    List<double> x,
    List<double> y, {
    double madThresh = 3.0,
  }) {
    var fit = _olsFit(x, y);
    final resid = [
      for (var i = 0; i < x.length; i++) y[i] - (fit.a * x[i] + fit.b),
    ];
    final med = _median(resid);
    final absDev = [for (final r in resid) (r - med).abs()];
    final mad = _median(absDev);
    double sigmaMad;
    if (mad > 0) {
      sigmaMad = 1.4826 * mad;
    } else {
      final meanR = resid.fold(0.0, (s, v) => s + v) / math.max(1, resid.length);
      var ss = 0.0;
      for (final r in resid) {
        final d = r - meanR;
        ss += d * d;
      }
      sigmaMad = resid.isNotEmpty ? math.sqrt(ss / resid.length) : 0.0;
    }
    final inliers = [
      for (final r in resid)
        sigmaMad > 0 ? (r - med).abs() <= madThresh * sigmaMad : true,
    ];
    final inlierX = <double>[];
    final inlierY = <double>[];
    for (var i = 0; i < x.length; i++) {
      if (inliers[i]) {
        inlierX.add(x[i]);
        inlierY.add(y[i]);
      }
    }
    if (inlierX.length >= 5) {
      fit = _olsFit(inlierX, inlierY);
    }
    return (a: fit.a, b: fit.b, inliers: inliers);
  }

  /// Expands ANGEL PsychoPy `*_markers.csv` rows into expected acoustic burst onsets.
  static List<BurstExpectation> buildAngelExpectedBursts(
    MarkerTableData markersTable,
  ) {
    final idxCol = markersTable.headers.indexOf('marker_index');
    final tsCol = markersTable.headers.indexOf('timestamp_s');
    final lblCol = markersTable.headers.indexOf('label');
    if (tsCol < 0 || lblCol < 0) {
      throw ArgumentError('Markers CSV must contain timestamp_s and label columns.');
    }
    final out = <BurstExpectation>[];
    for (var r = 0; r < markersTable.rows.length; r++) {
      final row = markersTable.rows[r];
      if (tsCol >= row.length || lblCol >= row.length) continue;
      final lbl = row[lblCol].trim();
      final t = double.tryParse(row[tsCol].trim());
      if (t == null || !t.isFinite) continue;
      final mIdx = (idxCol >= 0 && idxCol < row.length)
          ? (int.tryParse(row[idxCol].trim()) ?? (r + 1))
          : (r + 1);
      if (lbl == 'paired_standard' || lbl == 'paired_deviant') {
        out.add(
          BurstExpectation(
            markerIndex: mIdx,
            sourceLabel: lbl,
            burstKind: '${lbl}_S1',
            externalTimeS: t + angelPairedS1OffsetS,
          ),
        );
        out.add(
          BurstExpectation(
            markerIndex: mIdx,
            sourceLabel: lbl,
            burstKind: '${lbl}_S2',
            externalTimeS: t + angelPairedS2OffsetS,
          ),
        );
      } else if (lbl == 'cd_immediate' || lbl == 'cd_delayed') {
        out.add(
          BurstExpectation(
            markerIndex: mIdx,
            sourceLabel: lbl,
            burstKind: lbl,
            externalTimeS: t + angelCdBurstOffsetS,
          ),
        );
      }
    }
    out.sort((a, b) => a.externalTimeS.compareTo(b.externalTimeS));
    return out;
  }

  /// Generic expected bursts builder for PsychoPy / E-Prime / custom CSVs.
  static List<BurstExpectation> buildGenericExpectedBursts({
    required MarkerTableData table,
    required String timestampColumn,
    required MarkerTimeUnit timeUnit,
    required double sampleRate,
    required String labelColumn,
    required Set<String> triggerSourceLabels,
    List<double> burstOffsetsS = const [0.0],
  }) {
    final tsCol = table.headers.indexOf(timestampColumn);
    final lblCol = table.headers.indexOf(labelColumn);
    if (tsCol < 0 || lblCol < 0) {
      throw ArgumentError('Missing timestamp or label column.');
    }
    final out = <BurstExpectation>[];
    for (var r = 0; r < table.rows.length; r++) {
      final row = table.rows[r];
      if (tsCol >= row.length || lblCol >= row.length) continue;
      final lbl = row[lblCol].trim();
      if (triggerSourceLabels.isNotEmpty && !triggerSourceLabels.contains(lbl)) {
        continue;
      }
      final t = _parseTimeToSeconds(row[tsCol], timeUnit, sampleRate);
      if (!t.isFinite) continue;
      for (var bi = 0; bi < burstOffsetsS.length; bi++) {
        final kind = burstOffsetsS.length == 1 ? lbl : '${lbl}_B${bi + 1}';
        out.add(
          BurstExpectation(
            markerIndex: r + 1,
            sourceLabel: lbl,
            burstKind: kind,
            externalTimeS: t + burstOffsetsS[bi],
          ),
        );
      }
    }
    out.sort((a, b) => a.externalTimeS.compareTo(b.externalTimeS));
    return out;
  }

  /// Two-pass robust clock alignment (`t_edf = a * t_ext + b`) matching
  /// `align_angel_edf_markers.py`.
  static ({
    double coarseOffsetB0S,
    double slopeA,
    double interceptBS,
    int pass1AnchorMatched,
    int pass2AnchorMatched,
    int pass2AnchorInliers,
    List<BurstMatchQcRow> qcRows,
    List<double> unexplainedHwOnsetsS,
    double residualMedianMs,
    double residualMeanMs,
    double residualStdMs,
    double residualP5Ms,
    double residualP95Ms,
    double residualMaxAbsMs,
    Map<String, BurstKindStats> byBurstKind,
  })
  alignClocks({
    required List<double> hwOnsetsS,
    required List<BurstExpectation> bursts,
    required double recordingDurationS,
    required Set<String> anchorBurstKinds,
    double pass1GateS = 0.100,
    double pass2GateS = 0.120,
  }) {
    final sortedHw = List<double>.from(hwOnsetsS)..sort();
    final sortedBursts = List<BurstExpectation>.from(bursts)
      ..sort((a, b) => a.externalTimeS.compareTo(b.externalTimeS));
    final allExtT = [for (final b in sortedBursts) b.externalTimeS];

    final b0 = estimateCoarseOffset(sortedHw, allExtT, recordingDurationS);

    bool isAnchor(BurstExpectation b) => anchorBurstKinds.isEmpty || anchorBurstKinds.contains(b.burstKind);

    // Pass 1: align anchor bursts within [-0.5, duration + 0.5] using +/-100 ms gate
    final p1Bursts = <BurstExpectation>[];
    final predP1 = <double>[];
    for (final b in sortedBursts) {
      final est = b.externalTimeS + b0;
      if (isAnchor(b) && est >= -0.5 && est <= recordingDurationS + 0.5) {
        p1Bursts.add(b);
        predP1.add(est);
      }
    }
    final m1 = matchOneToOne(predP1, sortedHw, pass1GateS);
    final x1 = <double>[];
    final y1 = <double>[];
    for (var i = 0; i < p1Bursts.length; i++) {
      final hwIdx = m1.matchedHwIdx[i];
      if (hwIdx >= 0) {
        x1.add(p1Bursts[i].externalTimeS);
        y1.add(sortedHw[hwIdx]);
      }
    }
    if (x1.length < 5) {
      throw StateError(
        'Pass 1 matched only ${x1.length} anchor events; clock alignment failed.',
      );
    }
    final fit1 = robustLinearFit(x1, y1);

    // Pass 2: predict all bursts in [-0.2, duration + 0.2] and match (+/-120 ms gate)
    final winBursts = <BurstExpectation>[];
    final predWin = <double>[];
    for (final b in sortedBursts) {
      final pred = fit1.a * b.externalTimeS + fit1.b;
      if (pred >= -0.2 && pred <= recordingDurationS + 0.2) {
        winBursts.add(b);
        predWin.add(pred);
      }
    }
    final m2 = matchOneToOne(predWin, sortedHw, pass2GateS);

    // Re-fit (a, b) on matched anchor bursts
    final x2 = <double>[];
    final y2 = <double>[];
    for (var i = 0; i < winBursts.length; i++) {
      final hwIdx = m2.matchedHwIdx[i];
      if (hwIdx >= 0 && isAnchor(winBursts[i])) {
        x2.add(winBursts[i].externalTimeS);
        y2.add(sortedHw[hwIdx]);
      }
    }
    if (x2.length < 5) {
      throw StateError(
        'Pass 2 matched only ${x2.length} anchor events; clock alignment failed.',
      );
    }
    final fitFinal = robustLinearFit(x2, y2);
    final inlierCount = fitFinal.inliers.where((v) => v).length;

    // Final one-to-one matching under final fit
    final predFinal = [
      for (final b in winBursts) fitFinal.a * b.externalTimeS + fitFinal.b,
    ];
    final mFinal = matchOneToOne(predFinal, sortedHw, pass2GateS);

    final qcRows = <BurstMatchQcRow>[];
    final matchedHwSet = <int>{};
    final matchedResMs = <double>[];
    final byKindMap = <String, List<BurstMatchQcRow>>{};

    for (var i = 0; i < winBursts.length; i++) {
      final b = winBursts[i];
      final hwIdx = mFinal.matchedHwIdx[i];
      final errS = mFinal.matchedErrS[i];
      final row = BurstMatchQcRow(
        markerIndex: b.markerIndex,
        sourceLabel: b.sourceLabel,
        burstKind: b.burstKind,
        externalTimeS: b.externalTimeS,
        predEdfS: predFinal[i],
        matchedHwIdx: hwIdx,
        matchedHwS: hwIdx >= 0 ? sortedHw[hwIdx] : null,
        residualS: hwIdx >= 0 ? errS : null,
      );
      qcRows.add(row);
      byKindMap.putIfAbsent(b.burstKind, () => []).add(row);
      if (hwIdx >= 0) {
        matchedHwSet.add(hwIdx);
        matchedResMs.add(errS * 1000.0);
      }
    }

    final unexplained = <double>[
      for (var i = 0; i < sortedHw.length; i++)
        if (!matchedHwSet.contains(i)) sortedHw[i],
    ];

    final byKindStats = <String, BurstKindStats>{};
    for (final e in byKindMap.entries) {
      final rows = e.value;
      final resList = [
        for (final r in rows)
          if (r.residualMs != null) r.residualMs!,
      ];
      double? med, mean, std, maxAbs;
      if (resList.isNotEmpty) {
        med = _median(resList);
        mean = resList.fold(0.0, (s, v) => s + v) / resList.length;
        maxAbs = resList.fold<double>(0.0, (m, v) => math.max(m, v.abs()));
        if (resList.length > 1) {
          var ss = 0.0;
          for (final v in resList) {
            final d = v - mean;
            ss += d * d;
          }
          std = math.sqrt(ss / (resList.length - 1));
        }
      }
      byKindStats[e.key] = BurstKindStats(
        burstKind: e.key,
        expectedInWindow: rows.length,
        matched: resList.length,
        matchRate: rows.isNotEmpty ? resList.length / rows.length : 0.0,
        residualMedianMs: med,
        residualMeanMs: mean,
        residualStdMs: std,
        residualMaxAbsMs: maxAbs,
      );
    }

    var overallMean = 0.0;
    var overallStd = 0.0;
    var overallMaxAbs = 0.0;
    if (matchedResMs.isNotEmpty) {
      overallMean =
          matchedResMs.fold(0.0, (s, v) => s + v) / matchedResMs.length;
      overallMaxAbs = matchedResMs.fold<double>(
        0.0,
        (m, v) => math.max(m, v.abs()),
      );
      if (matchedResMs.length > 1) {
        var ss = 0.0;
        for (final v in matchedResMs) {
          final d = v - overallMean;
          ss += d * d;
        }
        overallStd = math.sqrt(ss / (matchedResMs.length - 1));
      }
    }

    return (
      coarseOffsetB0S: b0,
      slopeA: fitFinal.a,
      interceptBS: fitFinal.b,
      pass1AnchorMatched: x1.length,
      pass2AnchorMatched: x2.length,
      pass2AnchorInliers: inlierCount,
      qcRows: qcRows,
      unexplainedHwOnsetsS: unexplained,
      residualMedianMs: _median(matchedResMs),
      residualMeanMs: overallMean,
      residualStdMs: overallStd,
      residualP5Ms: _percentile(matchedResMs, 5),
      residualP95Ms: _percentile(matchedResMs, 95),
      residualMaxAbsMs: overallMaxAbs,
      byBurstKind: byKindStats,
    );
  }

  /// Full ANGEL PsychoPy alignment pipeline with exact parity to `align_angel_edf_markers.py`.
  static ClockAlignmentResult runAngelPsychopyAlignment({
    required List<EegMarker> recordingMarkers,
    required double recordingDurationS,
    required MarkerTableData markersTable,
    MarkerTableData? trialsTable,
    String hwOnLabel = 'MARK ON',
    String hwOffLabel = 'MARK OFF',
    double markerDelayS = angelDefaultMarkerDelayS,
  }) {
    final hwOn = [
      for (final m in recordingMarkers)
        if (m.description.trim() == hwOnLabel || m.label.trim() == hwOnLabel)
          m.startSeconds,
    ]..sort();
    final hwOff = [
      for (final m in recordingMarkers)
        if (m.description.trim() == hwOffLabel || m.label.trim() == hwOffLabel)
          m.startSeconds,
    ]..sort();

    final bursts = buildAngelExpectedBursts(markersTable);
    final align = alignClocks(
      hwOnsetsS: hwOn,
      bursts: bursts,
      recordingDurationS: recordingDurationS,
      anchorBurstKinds: const {'paired_standard_S1'},
    );

    final a = align.slopeA;
    final b = align.interceptBS;
    double mapT(double tPsy) => a * tPsy + b - markerDelayS;

    final events = <AlignedEventRecord>[];
    void addEvent(
      double onsetEdf,
      String trialType,
      double? psyT,
      int? trialIdx,
      String blockName,
      String source,
    ) {
      if (onsetEdf >= 0.0 && onsetEdf <= recordingDurationS) {
        events.add(
          AlignedEventRecord(
            onsetS: double.parse(onsetEdf.toStringAsFixed(6)),
            durationS: 0.0,
            trialType: trialType,
            externalTimestampS:
                psyT != null ? double.parse(psyT.toStringAsFixed(6)) : null,
            trialGlobalIndex: trialIdx,
            blockName: blockName,
            source: source,
          ),
        );
      }
    }

    final trialBounds = <({double ts, double te, int idx, String block})>[];
    if (trialsTable != null) {
      int col(String name) => trialsTable.headers.indexOf(name);
      final cIdx = col('trial_global_index');
      final cBlk = col('block_name');
      final cStart = col('trial_start_global_s');
      final cEnd = col('trial_end_global_s');
      final cVisOn = col('visual_onset_global_s');
      final cVisOff = col('visual_offset_global_s');
      final cFreq = col('frequency_class');
      final cCat = col('stimulus_category');
      final cSide = col('target_side');
      final cPairedOn = col('paired_tone_onset_global_s');
      final cAudCls = col('auditory_class');
      final cCdOn = col('cd_feedback_onset_global_s');
      final cCdCond = col('cd_condition');
      final cRespOn = col('response_onset_global_s');
      final cResp = col('response');
      final cAcc = col('accuracy');

      String cell(List<String> row, int ci) =>
          (ci >= 0 && ci < row.length) ? row[ci].trim() : '';
      double? numCell(List<String> row, int ci) {
        final s = cell(row, ci);
        if (s.isEmpty) return null;
        final v = double.tryParse(s);
        return (v != null && v.isFinite) ? v : null;
      }

      for (final row in trialsTable.rows) {
        final tIdx = int.tryParse(cell(row, cIdx));
        final bName = cell(row, cBlk);
        final tStart = numCell(row, cStart);
        final tEnd = numCell(row, cEnd);
        if (tIdx != null && tStart != null && tEnd != null) {
          trialBounds.add((ts: tStart, te: tEnd, idx: tIdx, block: bName));
        }

        final tVis = numCell(row, cVisOn);
        if (tVis != null) {
          final freq = cell(row, cFreq);
          final cat = cell(row, cCat);
          final side = cell(row, cSide);
          addEvent(
            mapT(tVis),
            'visual/$freq/$cat/$side',
            tVis,
            tIdx,
            bName,
            'trials_csv',
          );
        }
        final tVoff = numCell(row, cVisOff);
        if (tVoff != null) {
          addEvent(
            mapT(tVoff),
            'visual/offset',
            tVoff,
            tIdx,
            bName,
            'trials_csv',
          );
        }

        final tAud = numCell(row, cPairedOn);
        if (tAud != null) {
          final audCls = cell(row, cAudCls);
          if (audCls == 'standard' || audCls == 'deviant') {
            final tS1 = tAud + angelPairedS1OffsetS;
            addEvent(
              mapT(tS1),
              'auditory/paired_$audCls/S1',
              tS1,
              tIdx,
              bName,
              'trials_csv',
            );
            final tS2 = tAud + angelPairedS2OffsetS;
            addEvent(
              mapT(tS2),
              'auditory/paired_$audCls/S2',
              tS2,
              tIdx,
              bName,
              'trials_csv',
            );
          }
        }

        final tCd = numCell(row, cCdOn);
        if (tCd != null) {
          final cdCond = cell(row, cCdCond);
          addEvent(
            mapT(tCd),
            'auditory/$cdCond',
            tCd,
            tIdx,
            bName,
            'trials_csv',
          );
        }

        final tResp = numCell(row, cRespOn);
        final respSide = cell(row, cResp);
        if (tResp != null && respSide.isNotEmpty) {
          final acc = numCell(row, cAcc) ?? 0.0;
          final accLbl = acc == 1.0 ? 'correct' : 'error';
          addEvent(
            mapT(tResp),
            'response/$respSide/$accLbl',
            tResp,
            tIdx,
            bName,
            'trials_csv',
          );
        }
      }
    }

    ({int? idx, String block}) lookupTrialContext(double tPsy) {
      for (final tb in trialBounds) {
        if (tPsy >= tb.ts - 0.005 && tPsy <= tb.te + 0.005) {
          return (idx: tb.idx, block: tb.block);
        }
      }
      return (idx: null, block: '');
    }

    const markerOnlyMap = <String, String>{
      'response_miss': 'response/miss',
      'cd_none': 'cd_none',
      'block_start': 'block_start',
      'trial_start': 'trial_start',
      'baseline_start': 'baseline_start',
      'trial_end': 'trial_end',
    };

    final mTsCol = markersTable.headers.indexOf('timestamp_s');
    final mLblCol = markersTable.headers.indexOf('label');
    for (final row in markersTable.rows) {
      if (mTsCol >= row.length || mLblCol >= row.length) continue;
      final lbl = row[mLblCol].trim();
      final mappedLbl = trialsTable == null
          ? lbl
          : markerOnlyMap[lbl];
      if (mappedLbl == null || mappedLbl.isEmpty) continue;
      final tPsy = double.tryParse(row[mTsCol].trim());
      if (tPsy == null || !tPsy.isFinite) continue;
      final ctx = lookupTrialContext(tPsy);
      addEvent(
        mapT(tPsy),
        mappedLbl,
        tPsy,
        ctx.idx,
        ctx.block,
        'markers_csv',
      );
    }

    for (final tHw in hwOn) {
      addEvent(tHw, 'hw/MARK_ON', null, null, '', 'edf_original');
    }
    for (final tHw in hwOff) {
      addEvent(tHw, 'hw/MARK_OFF', null, null, '', 'edf_original');
    }

    events.sort((a, b) {
      final c = a.onsetS.compareTo(b.onsetS);
      return c != 0 ? c : a.trialType.compareTo(b.trialType);
    });

    final explained = align.totalHwCount(hwOn.length);
    return ClockAlignmentResult(
      coarseOffsetB0S: align.coarseOffsetB0S,
      slopeA: align.slopeA,
      interceptBS: align.interceptBS,
      clockDriftPpm: (align.slopeA - 1.0) * 1e6,
      markerDelayS: markerDelayS,
      pass1AnchorMatched: align.pass1AnchorMatched,
      pass2AnchorMatched: align.pass2AnchorMatched,
      pass2AnchorInliers: align.pass2AnchorInliers,
      totalHwTriggers: hwOn.length,
      hwTriggersExplained: explained,
      hwTriggersUnexplained: align.unexplainedHwOnsetsS.length,
      unexplainedHwOnsetsS: align.unexplainedHwOnsetsS,
      residualMedianMs: align.residualMedianMs,
      residualMeanMs: align.residualMeanMs,
      residualStdMs: align.residualStdMs,
      residualP5Ms: align.residualP5Ms,
      residualP95Ms: align.residualP95Ms,
      residualMaxAbsMs: align.residualMaxAbsMs,
      byBurstKind: align.byBurstKind,
      qcRows: align.qcRows,
      alignedEvents: events,
    );
  }

  /// Generic / E-Prime / Custom PsychoPy alignment pipeline.
  static ClockAlignmentResult runGenericAlignment({
    required List<EegMarker> recordingMarkers,
    required double recordingDurationS,
    required double sampleRate,
    required MarkerTableData table,
    required String timestampColumn,
    required MarkerTimeUnit timeUnit,
    required String labelColumn,
    required String hwTriggerLabel,
    required Set<String> anchorLabels,
    List<double> burstOffsetsS = const [0.0],
    double markerDelayS = 0.0,
    bool keepHardwareMarkers = true,
  }) {
    final hwOn = [
      for (final m in recordingMarkers)
        if (m.description.trim() == hwTriggerLabel ||
            m.label.trim() == hwTriggerLabel)
          m.startSeconds,
    ]..sort();

    final bursts = buildGenericExpectedBursts(
      table: table,
      timestampColumn: timestampColumn,
      timeUnit: timeUnit,
      sampleRate: sampleRate,
      labelColumn: labelColumn,
      triggerSourceLabels: anchorLabels,
      burstOffsetsS: burstOffsetsS,
    );
    final anchorKinds = <String>{
      for (final b in bursts)
        if (burstOffsetsS.length == 1 || b.burstKind.endsWith('_B1')) b.burstKind,
    };

    final align = alignClocks(
      hwOnsetsS: hwOn,
      bursts: bursts,
      recordingDurationS: recordingDurationS,
      anchorBurstKinds: anchorKinds,
    );

    final a = align.slopeA;
    final b = align.interceptBS;
    final tsCol = table.headers.indexOf(timestampColumn);
    final lblCol = table.headers.indexOf(labelColumn);
    final events = <AlignedEventRecord>[];

    for (var r = 0; r < table.rows.length; r++) {
      final row = table.rows[r];
      if (tsCol >= row.length || lblCol >= row.length) continue;
      final tExt = _parseTimeToSeconds(row[tsCol], timeUnit, sampleRate);
      final lbl = row[lblCol].trim();
      if (!tExt.isFinite || lbl.isEmpty) continue;
      final onsetEdf = a * tExt + b - markerDelayS;
      if (onsetEdf >= 0.0 && onsetEdf <= recordingDurationS) {
        events.add(
          AlignedEventRecord(
            onsetS: double.parse(onsetEdf.toStringAsFixed(6)),
            trialType: lbl,
            externalTimestampS: double.parse(tExt.toStringAsFixed(6)),
            trialGlobalIndex: r + 1,
            source: table.detectedFormat,
          ),
        );
      }
    }

    if (keepHardwareMarkers) {
      for (final m in recordingMarkers) {
        if (m.startSeconds >= 0 && m.startSeconds <= recordingDurationS) {
          events.add(
            AlignedEventRecord(
              onsetS: double.parse(m.startSeconds.toStringAsFixed(6)),
              durationS: m.durationSeconds,
              trialType: 'hw/${m.label.trim().replaceAll(' ', '_')}',
              source: 'recording_original',
            ),
          );
        }
      }
    }

    events.sort((a, b) {
      final c = a.onsetS.compareTo(b.onsetS);
      return c != 0 ? c : a.trialType.compareTo(b.trialType);
    });

    return ClockAlignmentResult(
      coarseOffsetB0S: align.coarseOffsetB0S,
      slopeA: align.slopeA,
      interceptBS: align.interceptBS,
      clockDriftPpm: (align.slopeA - 1.0) * 1e6,
      markerDelayS: markerDelayS,
      pass1AnchorMatched: align.pass1AnchorMatched,
      pass2AnchorMatched: align.pass2AnchorMatched,
      pass2AnchorInliers: align.pass2AnchorInliers,
      totalHwTriggers: hwOn.length,
      hwTriggersExplained: align.totalHwCount(hwOn.length),
      hwTriggersUnexplained: align.unexplainedHwOnsetsS.length,
      unexplainedHwOnsetsS: align.unexplainedHwOnsetsS,
      residualMedianMs: align.residualMedianMs,
      residualMeanMs: align.residualMeanMs,
      residualStdMs: align.residualStdMs,
      residualP5Ms: align.residualP5Ms,
      residualP95Ms: align.residualP95Ms,
      residualMaxAbsMs: align.residualMaxAbsMs,
      byBurstKind: align.byBurstKind,
      qcRows: align.qcRows,
      alignedEvents: events,
    );
  }

  /// Writes aligned events to CSV or BIDS TSV.
  static Future<void> exportAlignedEventsTable(
    String outPath,
    List<AlignedEventRecord> events, {
    bool tsv = false,
  }) async {
    final sep = tsv ? '\t' : ',';
    String esc(String s) => tsv ? s.replaceAll('\t', ' ') : '"${s.replaceAll('"', '""')}"';
    final buf = StringBuffer();
    buf.writeln(
      [
        'onset',
        'duration',
        'trial_type',
        'external_timestamp_s',
        'trial_global_index',
        'block_name',
        'source',
      ].join(sep),
    );
    for (final e in events) {
      buf.writeln(
        [
          e.onsetS.toStringAsFixed(6),
          e.durationS.toStringAsFixed(6),
          esc(e.trialType),
          e.externalTimestampS?.toStringAsFixed(6) ?? '',
          e.trialGlobalIndex?.toString() ?? '',
          esc(e.blockName),
          esc(e.source),
        ].join(sep),
      );
    }
    await File(outPath).writeAsString(buf.toString());
  }
}

extension on ({
  double coarseOffsetB0S,
  double slopeA,
  double interceptBS,
  int pass1AnchorMatched,
  int pass2AnchorMatched,
  int pass2AnchorInliers,
  List<BurstMatchQcRow> qcRows,
  List<double> unexplainedHwOnsetsS,
  double residualMedianMs,
  double residualMeanMs,
  double residualStdMs,
  double residualP5Ms,
  double residualP95Ms,
  double residualMaxAbsMs,
  Map<String, BurstKindStats> byBurstKind,
}) {
  int totalHwCount(int totalHw) => totalHw - unexplainedHwOnsetsS.length;
}

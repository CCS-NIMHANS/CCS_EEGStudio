import 'theme.dart';
// lib/src/plot_dialog.dart
//
// Full-screen dialog for configuring and running the Dart-native
// EEG feature plot generator (feature_plotter.dart).
//
// Capabilities:
//   • Reads channel/feature names from selected .features.csv files.
//   • User configures: N topoplot windows, epoch size, features to plot,
//     montage (auto 10-10 or custom file), output directory.
//   • Renders plots via generateFeaturePlots() and shows inline PNG gallery.

import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'filtered_file_picker.dart';
import 'topostats/topostats_engine.dart' show readCsvHeader;
import 'package:flutter/material.dart';

import 'feature_plotter.dart';
import 'ml_shap_workbench.dart';

// ── Design tokens (match app.dart) ────────────────────────────────────────
const _bg = Color(0xFFF8F9FB);
const _card = Color(0xFFFFFFFF);
const _border = Color(0xFFCBD5E1);
const _blue = Color(0xFF3B6EA5);
const _green = Color(0xFF16A34A);
const _amber = Color(0xFFD97706);
const _purple = Color(0xFF6D28D9);
const _muted = Color(0xFF64748B);

// ─────────────────────────────────────────────────────────────────────────────

class PlotDialog extends StatefulWidget {
  const PlotDialog({super.key, required this.initialCsvPaths});

  /// Pre-populated list of .features.csv files (from the batch pipeline).
  final List<String> initialCsvPaths;

  @override
  State<PlotDialog> createState() => _PlotDialogState();
}

class _PlotDialogState extends State<PlotDialog> {
  // ── File state ─────────────────────────────────────────────────────────
  final List<String> _csvPaths = [];
  String? _outputDir;
  String? _montagePath;

  // ── Configuration ───────────────────────────────────────────────────────
  final _nTopoCtrl = TextEditingController(text: '10');
  final _epochCtrl = TextEditingController(text: '2');
  final _smoothCtrl = TextEditingController(text: '25');
  bool _autoMontage = true;

  // ── Feature list discovered from CSVs ──────────────────────────────────
  List<String> _allFeatures = [];
  Set<String> _selectedFeatures = {};
  bool _featuresLoaded = false;

  // ── Progress / results ──────────────────────────────────────────────────
  bool _running = false;
  double _progress = 0;
  String _statusMsg = '';
  List<String> _savedPaths = [];

  @override
  void initState() {
    super.initState();
    _csvPaths.addAll(widget.initialCsvPaths);
    if (_csvPaths.isNotEmpty) {
      _outputDir = File(_csvPaths.first).parent.path;
      _discoverFeatures();
    }
  }

  @override
  void dispose() {
    _nTopoCtrl.dispose();
    _epochCtrl.dispose();
    _smoothCtrl.dispose();
    super.dispose();
  }

  // ── Feature discovery ────────────────────────────────────────────────────

  void _discoverFeatures() {
    final skipCols = {'Chan', 'Epoch', 'Segment', 'Time', 'File', 'Recording'};
    final found = <String>{};
    for (final path in _csvPaths) {
      try {
        final f = File(path);
        if (!f.existsSync()) continue;
        for (final col in readCsvHeader(path)) {
          final c = col.trim();
          if (!skipCols.contains(c) && c.isNotEmpty) {
            found.add(c);
          }
        }
      } catch (_) {}
    }
    setState(() {
      _allFeatures = found.toList()..sort();
      _selectedFeatures = Set.from(_allFeatures);
      _featuresLoaded = true;
    });
  }

  // ── File pickers ─────────────────────────────────────────────────────────

  Future<void> _pickCsvFiles() async {
    final pick = await pickFilteredFiles(
      context,
      allowMultiple: true,
      type: FileType.custom,
      allowedExtensions: ['csv'],
    );
    if (pick == null) return;
    setState(() {
      for (final f in pick.files) {
        if (f.path != null && !_csvPaths.contains(f.path)) {
          _csvPaths.add(f.path!);
        }
      }
      _outputDir ??= _csvPaths.isNotEmpty
          ? File(_csvPaths.first).parent.path
          : null;
      _featuresLoaded = false;
    });
    _discoverFeatures();
  }

  Future<void> _pickOutputDir() async {
    final dir = await FilePicker.getDirectoryPath(
      dialogTitle: 'Select output folder for plots',
    );
    if (dir != null) setState(() => _outputDir = dir);
  }

  Future<void> _pickMontageFile() async {
    final pick = await pickFilteredFiles(
      context,
      type: FileType.custom,
      allowedExtensions: ['loc', 'ced', 'xyz', 'csv'],
    );
    if (pick?.files.first.path != null) {
      setState(() => _montagePath = pick!.files.first.path!);
    }
  }

  // ── Generate ──────────────────────────────────────────────────────────────

  Future<void> _generate() async {
    if (_csvPaths.isEmpty) return;
    final outDir = _outputDir ?? File(_csvPaths.first).parent.path;
    final features = _selectedFeatures.toList();
    final nTopo = int.tryParse(_nTopoCtrl.text) ?? 10;
    final epoch = double.tryParse(_epochCtrl.text) ?? 2.0;
    final smooth = int.tryParse(_smoothCtrl.text) ?? 25;

    setState(() {
      _running = true;
      _progress = 0;
      _statusMsg = 'Starting…';
      _savedPaths = [];
    });

    try {
      final paths = await generateFeaturePlots(
        csvPaths: List.from(_csvPaths),
        outputDir: outDir,
        options: PlotOptions(
          nTopoWindows: nTopo,
          smoothingWindow: smooth,
          epochSizeSeconds: epoch,
          features: features,
          montagePath: _autoMontage ? null : _montagePath,
        ),
        onProgress: (p, msg) {
          if (mounted) {
            setState(() {
              _progress = p;
              _statusMsg = msg;
            });
          }
        },
      );

      if (mounted) {
        setState(() {
          _savedPaths = paths;
          _statusMsg = '✓ ${paths.length} plots saved';
        });
      }
    } catch (e) {
      if (mounted) setState(() => _statusMsg = '✗ Error: $e');
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: CcsTheme.resolve(_bg, background: true),
      appBar: AppBar(
        backgroundColor: CcsTheme.resolve(const Color(0xFFF0F4F8), background: true),
        foregroundColor: CcsTheme.resolve(const Color(0xFF1E293B)),
        elevation: 0,
        title:  Row(
          children: [
            Icon(Icons.stacked_line_chart, color: CcsTheme.resolve(_blue), size: 18),
            SizedBox(width: 8),
            Text(
              'Generate Feature Plots',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
          ],
        ),
        actions: [
          TextButton.icon(
            icon: const Icon(Icons.psychology_outlined, size: 14),
            label: const Text('ML & SHAP Analysis…'),
            onPressed: _running
                ? null
                : () => showMlShapWorkbench(context, initialCsvPaths: _csvPaths),
          ),
          if (_savedPaths.isNotEmpty)
            TextButton.icon(
              icon: const Icon(Icons.folder_open, size: 14),
              label: const Text('Open folder'),
              style: TextButton.styleFrom(foregroundColor: CcsTheme.resolve(_green)),
              onPressed: () => _openFolder(_outputDir ?? ''),
            ),
        ],
      ),
      body: _savedPaths.isNotEmpty && !_running
          ? _buildGallery()
          : _buildConfig(),
    );
  }

  // ── Configuration panel ────────────────────────────────────────────────────

  Widget _buildConfig() {
    return Row(
      children: [
        // ── Left panel: settings ───────────────────────────────────────────
        SizedBox(
          width: 300,
          child: Container(
            color: CcsTheme.resolve(const Color(0xFFF0F4F8), background: true),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                _sectionLabel('INPUT FILES'),
                const SizedBox(height: 6),
                ..._csvPaths.map(
                  (p) => _fileChip(File(p).uri.pathSegments.last, () {
                    setState(() => _csvPaths.remove(p));
                  }),
                ),
                const SizedBox(height: 6),
                _outlineBtn(
                  'Add CSV Files…',
                  Icons.add,
                  _running ? null : _pickCsvFiles,
                  _blue,
                ),
                const SizedBox(height: 18),

                _sectionLabel('OUTPUT FOLDER'),
                const SizedBox(height: 6),
                _pathDisplay(_outputDir ?? 'Same as first CSV'),
                const SizedBox(height: 4),
                _outlineBtn(
                  'Browse…',
                  Icons.folder_open,
                  _running ? null : _pickOutputDir,
                  _muted,
                ),
                const SizedBox(height: 18),

                _sectionLabel('PLOT SETTINGS'),
                const SizedBox(height: 8),
                _labelledField(
                  'Topoplot windows (N)',
                  _nTopoCtrl,
                  hint: 'e.g. 10',
                ),
                const SizedBox(height: 8),
                _labelledField('Epoch size (s)', _epochCtrl, hint: 'e.g. 2'),
                const SizedBox(height: 8),
                _labelledField(
                  'Smoothing window (epochs)',
                  _smoothCtrl,
                  hint: 'e.g. 25',
                ),
                const SizedBox(height: 18),

                _sectionLabel('ELECTRODE MONTAGE'),
                const SizedBox(height: 6),
                _radioRow(
                  label: 'Auto (standard 10-10)',
                  value: true,
                  groupValue: _autoMontage,
                  onChanged: (v) => setState(() => _autoMontage = true),
                ),
                _radioRow(
                  label: 'Custom montage file',
                  value: false,
                  groupValue: _autoMontage,
                  onChanged: (v) => setState(() => _autoMontage = false),
                ),
                if (!_autoMontage) ...[
                  const SizedBox(height: 4),
                  _pathDisplay(_montagePath ?? 'No file selected'),
                  const SizedBox(height: 4),
                  _outlineBtn(
                    'Load montage (.loc/.ced/.xyz/.csv)…',
                    Icons.file_open,
                    _running ? null : _pickMontageFile,
                    _amber,
                  ),
                ],
              ],
            ),
          ),
        ),

         VerticalDivider(width: 1, color: CcsTheme.resolve(_border, border: true)),

        // ── Right panel: feature selector + generate ───────────────────────
        Expanded(
          child: Column(
            children: [
              // Feature selector header.
              Container(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                color: CcsTheme.resolve(const Color(0xFFF0F4F8), background: true),
                child: Row(
                  children: [
                     Icon(Icons.analytics, size: 14, color: CcsTheme.resolve(_purple)),
                    const SizedBox(width: 6),
                    Text(
                      'FEATURES TO PLOT (${_selectedFeatures.length}/${_allFeatures.length})',
                      style:  TextStyle(
                        color: CcsTheme.resolve(_purple),
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 0.7,
                      ),
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: _running
                          ? null
                          : () => setState(
                              () => _selectedFeatures = Set.from(_allFeatures),
                            ),
                      child:  Text(
                        'All',
                        style: TextStyle(fontSize: 11, color: CcsTheme.resolve(_muted)),
                      ),
                    ),
                    TextButton(
                      onPressed: _running
                          ? null
                          : () => setState(() => _selectedFeatures = {}),
                      child:  Text(
                        'None',
                        style: TextStyle(fontSize: 11, color: CcsTheme.resolve(_muted)),
                      ),
                    ),
                  ],
                ),
              ),
               Divider(color: CcsTheme.resolve(_border, border: true), height: 1),

              // Feature checkboxes.
              Expanded(
                child: !_featuresLoaded
                    ? const Center(child: CircularProgressIndicator())
                    : _allFeatures.isEmpty
                    ?  Center(
                        child: Text(
                          'No features found. Add CSV files.',
                          style: TextStyle(color: CcsTheme.resolve(_muted), fontSize: 13),
                        ),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        itemCount: _allFeatures.length,
                        itemBuilder: (ctx, i) {
                          final feat = _allFeatures[i];
                          return CheckboxListTile(
                            dense: true,
                            visualDensity: VisualDensity.compact,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 4,
                            ),
                            value: _selectedFeatures.contains(feat),
                            onChanged: _running
                                ? null
                                : (v) => setState(
                                    () => v == true
                                        ? _selectedFeatures.add(feat)
                                        : _selectedFeatures.remove(feat),
                                  ),
                            title: Text(
                              feat,
                              style:  TextStyle(
                                color: CcsTheme.resolve(Color(0xFF1E293B)),
                                fontSize: 12,
                              ),
                            ),
                            activeColor: _blue,
                            side:  BorderSide(color: CcsTheme.resolve(_muted, border: true)),
                          );
                        },
                      ),
              ),

              // Progress + generate button.
              Container(
                padding: const EdgeInsets.all(16),
                decoration:  BoxDecoration(
                  color: CcsTheme.resolve(Color(0xFFF0F4F8), background: true),
                  border: Border(top: BorderSide(color: CcsTheme.resolve(_border, border: true))),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (_running || _statusMsg.isNotEmpty) ...[
                      Text(
                        _statusMsg,
                        style: TextStyle(
                          color: CcsTheme.resolve(_statusMsg.startsWith('✗')
                              ? const Color(0xFFDC2626)
                              : _statusMsg.startsWith('✓')
                              ? _green
                              : _muted),
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(height: 6),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: _running ? _progress : null,
                          backgroundColor: CcsTheme.resolve(const Color(0xFFF0F4F8), background: true),
                          color: CcsTheme.resolve(_green),
                          minHeight: 4,
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed:
                            (_running ||
                                _csvPaths.isEmpty ||
                                _selectedFeatures.isEmpty)
                            ? null
                            : _generate,
                        icon: _running
                            ?  SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: CcsTheme.resolve(Color(0xFF1E293B)),
                                ),
                              )
                            : const Icon(Icons.play_arrow, size: 16),
                        label: Text(
                          _running
                              ? 'Generating…'
                              : 'Generate ${_selectedFeatures.length} Plot${_selectedFeatures.length == 1 ? '' : 's'}',
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                          ),
                        ),
                        style: FilledButton.styleFrom(
                          backgroundColor:
                              CcsTheme.resolve((_csvPaths.isEmpty || _selectedFeatures.isEmpty)
                              ? const Color(0xFFF0F4F8)
                              : _green, background: true),
                          foregroundColor: CcsTheme.resolve(Colors.black),
                          padding: const EdgeInsets.symmetric(vertical: 14),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ── Gallery panel (after generation) ──────────────────────────────────────

  Widget _buildGallery() {
    return Column(
      children: [
        // Header bar.
        Container(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          color: CcsTheme.resolve(const Color(0xFFF0F4F8), background: true),
          child: Row(
            children: [
               Icon(Icons.check_circle, color: CcsTheme.resolve(_green), size: 15),
              const SizedBox(width: 6),
              Text(
                '${_savedPaths.length} plots saved',
                style:  TextStyle(
                  color: CcsTheme.resolve(_green),
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              TextButton.icon(
                icon: const Icon(Icons.arrow_back, size: 13),
                label: const Text(
                  'Configure again',
                  style: TextStyle(fontSize: 12),
                ),
                style: TextButton.styleFrom(foregroundColor: CcsTheme.resolve(_muted)),
                onPressed: () => setState(() {
                  _savedPaths = [];
                  _statusMsg = '';
                }),
              ),
            ],
          ),
        ),
         Divider(color: CcsTheme.resolve(_border, border: true), height: 1),

        // Thumbnail grid.
        Expanded(
          child: GridView.builder(
            padding: const EdgeInsets.all(16),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 460,
              childAspectRatio: 2.2,
              crossAxisSpacing: 12,
              mainAxisSpacing: 12,
            ),
            itemCount: _savedPaths.length,
            itemBuilder: (ctx, i) {
              final path = _savedPaths[i];
              final name = File(path).uri.pathSegments.last;
              return GestureDetector(
                onTap: () => _openFile(path),
                child: Container(
                  decoration: BoxDecoration(
                    color: CcsTheme.resolve(_card, background: true),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: _border),
                  ),
                  child: Column(
                    children: [
                      // PNG thumbnail.
                      Expanded(
                        child: ClipRRect(
                          borderRadius: const BorderRadius.vertical(
                            top: Radius.circular(8),
                          ),
                          child: _PngThumbnail(path: path),
                        ),
                      ),
                      // Name bar.
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        child: Row(
                          children: [
                             Icon(Icons.image, size: 12, color: CcsTheme.resolve(_muted)),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style:  TextStyle(
                                  color: CcsTheme.resolve(Color(0xFF1E293B)),
                                  fontSize: 11,
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                             Icon(
                              Icons.open_in_new,
                              size: 11,
                              color: CcsTheme.resolve(_muted),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  // ── Widget helpers ────────────────────────────────────────────────────────

  Widget _sectionLabel(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 2),
    child: Text(
      text,
      style:  TextStyle(
        color: CcsTheme.resolve(_muted),
        fontSize: 10,
        fontWeight: FontWeight.bold,
        letterSpacing: 0.7,
      ),
    ),
  );

  Widget _labelledField(
    String label,
    TextEditingController ctrl, {
    String hint = '',
  }) => TextField(
    controller: ctrl,
    enabled: !_running,
    style:  TextStyle(color: CcsTheme.resolve(Color(0xFF1E293B)), fontSize: 12),
    decoration: InputDecoration(
      labelText: label,
      hintText: hint,
      isDense: true,
      filled: true,
      fillColor: CcsTheme.resolve(_bg, background: true),
      border:  OutlineInputBorder(borderSide: BorderSide(color: CcsTheme.resolve(_border, border: true))),
      enabledBorder:  OutlineInputBorder(
        borderSide: BorderSide(color: CcsTheme.resolve(_border, border: true)),
      ),
      focusedBorder:  OutlineInputBorder(
        borderSide: BorderSide(color: CcsTheme.resolve(_blue, border: true)),
      ),
      labelStyle:  TextStyle(color: CcsTheme.resolve(_muted)),
    ),
  );

  Widget _pathDisplay(String text) => Container(
    width: double.infinity,
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
    decoration: BoxDecoration(
      color: CcsTheme.resolve(_bg, background: true),
      borderRadius: BorderRadius.circular(4),
      border: Border.all(color: _border),
    ),
    child: Text(
      text,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style:  TextStyle(color: CcsTheme.resolve(_muted), fontSize: 11),
    ),
  );

  Widget _outlineBtn(
    String label,
    IconData icon,
    VoidCallback? onPressed,
    Color color,
  ) => SizedBox(
    width: double.infinity,
    child: OutlinedButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 13, color: CcsTheme.resolve(color)),
      label: Text(label, style: TextStyle(color: CcsTheme.resolve(color), fontSize: 12)),
      style: OutlinedButton.styleFrom(
        side: BorderSide(color: CcsTheme.resolve(color.withOpacity(0.5), border: true)),
        padding: const EdgeInsets.symmetric(vertical: 9),
      ),
    ),
  );

  Widget _fileChip(String name, VoidCallback onRemove) => Container(
    margin: const EdgeInsets.only(bottom: 4),
    padding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
    decoration: BoxDecoration(
      color: CcsTheme.resolve(_card, background: true),
      borderRadius: BorderRadius.circular(4),
      border: Border.all(color: _border),
    ),
    child: Row(
      children: [
         Icon(Icons.description, size: 12, color: CcsTheme.resolve(_muted)),
        const SizedBox(width: 4),
        Expanded(
          child: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style:  TextStyle(color: CcsTheme.resolve(Color(0xFF1E293B)), fontSize: 11),
          ),
        ),
        IconButton(
          icon:  Icon(Icons.close, size: 12, color: CcsTheme.resolve(_muted)),
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 20, minHeight: 20),
          onPressed: onRemove,
        ),
      ],
    ),
  );

  Widget _radioRow<T>({
    required String label,
    required T value,
    required T groupValue,
    required ValueChanged<T?> onChanged,
  }) => RadioListTile<T>(
    dense: true,
    visualDensity: VisualDensity.compact,
    contentPadding: EdgeInsets.zero,
    title: Text(
      label,
      style:  TextStyle(color: CcsTheme.resolve(Color(0xFF1E293B)), fontSize: 12),
    ),
    value: value,
    groupValue: groupValue,
    onChanged: _running ? null : onChanged,
    activeColor: _blue,
  );

  // ── OS file openers ────────────────────────────────────────────────────────

  void _openFile(String path) {
    if (Platform.isMacOS) {
      Process.run('open', [path]);
    } else if (Platform.isLinux) {
      Process.run('xdg-open', [path]);
    } else if (Platform.isWindows) {
      Process.run('explorer', [path]);
    }
  }

  void _openFolder(String path) {
    if (Platform.isMacOS) {
      Process.run('open', [path]);
    } else if (Platform.isLinux) {
      Process.run('xdg-open', [path]);
    } else if (Platform.isWindows) {
      Process.run('explorer', [path]);
    }
  }
}

// ── PNG thumbnail widget (lazy-loaded from disk) ───────────────────────────

class _PngThumbnail extends StatefulWidget {
  const _PngThumbnail({required this.path});
  final String path;

  @override
  State<_PngThumbnail> createState() => _PngThumbnailState();
}

class _PngThumbnailState extends State<_PngThumbnail> {
  Uint8List? _bytes;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final bytes = await File(widget.path).readAsBytes();
      if (mounted) setState(() => _bytes = bytes);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    if (_bytes == null) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    return Image.memory(_bytes!, fit: BoxFit.cover);
  }
}

// In-app Licences viewer: displays THIRD_PARTY_NOTICES.md, bundled full
// licence texts under docs/licenses/, and opens Flutter's showLicensePage.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;

Future<void> showAppLicencesDialog(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => const _LicencesDialog(),
  );
}

class _LicencesDialog extends StatefulWidget {
  const _LicencesDialog();

  @override
  State<_LicencesDialog> createState() => _LicencesDialogState();
}

class _LicencesDialogState extends State<_LicencesDialog> {
  String _notices = 'Loading…';
  List<String> _licenceFiles = const [];
  String? _selectedFile;
  String _selectedText = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    String notices;
    try {
      notices = await rootBundle.loadString('THIRD_PARTY_NOTICES.md');
    } catch (e) {
      notices = 'Could not load THIRD_PARTY_NOTICES.md: $e';
    }
    List<String> files = const [];
    try {
      final manifestJson = await rootBundle.loadString('AssetManifest.json');
      final manifest = jsonDecode(manifestJson) as Map<String, dynamic>;
      files = manifest.keys
          .where((k) => k.startsWith('docs/licenses/'))
          .toList()
        ..sort();
    } catch (_) {
      files = const [];
    }
    if (!mounted) return;
    setState(() {
      _notices = notices;
      _licenceFiles = files;
    });
  }

  Future<void> _openFile(String assetPath) async {
    String text;
    try {
      text = await rootBundle.loadString(assetPath);
    } catch (e) {
      text = 'Could not read $assetPath: $e';
    }
    if (!mounted) return;
    setState(() {
      _selectedFile = assetPath;
      _selectedText = text;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 880, maxHeight: 680),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Licences & Third-Party Notices',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () => showLicensePage(
                      context: context,
                      applicationName: 'CCS EEG Studio',
                    ),
                    icon: const Icon(Icons.list_alt, size: 18),
                    label: const Text('Flutter & package licences'),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Expanded(
                child: DefaultTabController(
                  length: 2,
                  child: Column(
                    children: [
                      const TabBar(
                        tabs: [
                          Tab(text: 'Third-Party Notices'),
                          Tab(text: 'Full Licence Texts'),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Expanded(
                        child: TabBarView(
                          children: [
                            SingleChildScrollView(
                              child: SelectableText(
                                _notices,
                                style: const TextStyle(
                                  fontFamily: 'DejaVuSans',
                                  fontSize: 12,
                                ),
                              ),
                            ),
                            Row(
                              children: [
                                SizedBox(
                                  width: 240,
                                  child: _licenceFiles.isEmpty
                                      ? const Center(
                                          child: Text('No bundled texts found.'),
                                        )
                                      : ListView.builder(
                                          itemCount: _licenceFiles.length,
                                          itemBuilder: (_, i) {
                                            final f = _licenceFiles[i];
                                            final name = f.split('/').last;
                                            return ListTile(
                                              dense: true,
                                              selected: _selectedFile == f,
                                              title: Text(
                                                name,
                                                style: const TextStyle(fontSize: 12),
                                              ),
                                              onTap: () => _openFile(f),
                                            );
                                          },
                                        ),
                                ),
                                const VerticalDivider(width: 1),
                                Expanded(
                                  child: SingleChildScrollView(
                                    padding: const EdgeInsets.all(12),
                                    child: SelectableText(
                                      _selectedFile == null
                                          ? 'Select a licence file on the left to view its full text.'
                                          : _selectedText,
                                      style: const TextStyle(
                                        fontFamily: 'DejaVuSans',
                                        fontSize: 11.5,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

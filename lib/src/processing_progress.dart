import 'dart:async';
import 'package:flutter/material.dart';

import 'theme.dart';

class ProcessingProgress extends StatefulWidget {
  const ProcessingProgress({
    super.key,
    required this.progress,
    required this.message,
    required this.stopping,
    required this.onCancel,
    this.loading = false,
  });
  final double progress;
  final String message;
  final bool stopping, loading;
  final VoidCallback onCancel;
  @override
  State<ProcessingProgress> createState() => _ProcessingProgressState();
}

class _ProcessingProgressState extends State<ProcessingProgress> {
  final clock = Stopwatch()..start();
  String _icaStage = '';
  @override
  void didUpdateWidget(covariant ProcessingProgress oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.message.contains('ICA pass')) _icaStage = widget.message;
  }

  late final Timer timer;
  @override
  void initState() {
    super.initState();
    timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    timer.cancel();
    clock.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final iteration = RegExp(
      r'ICA iteration (\d+)/(\d+)',
    ).firstMatch(widget.message);
    final elapsed = clock.elapsed.inSeconds;
    final time =
        '${elapsed ~/ 60}m ${(elapsed % 60).toString().padLeft(2, '0')}s';
    return Material(
      color: CcsTheme.resolve(CcsTheme.panel, background: true),
      child: DecoratedBox(
        decoration:  BoxDecoration(
          border: Border(bottom: BorderSide(color: CcsTheme.resolve(CcsTheme.border, border: true))),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                   SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: CcsTheme.resolve(CcsTheme.accentBlue),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      widget.stopping
                          ? 'Stopping at a safe checkpoint…'
                          : widget.message,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style:  TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: CcsTheme.resolve(CcsTheme.text),
                      ),
                    ),
                  ),
                  Text(
                    'Elapsed $time',
                    style:  TextStyle(
                      fontSize: 11,
                      color: CcsTheme.resolve(CcsTheme.textSecondary),
                    ),
                  ),
                  const SizedBox(width: 12),
                  TextButton.icon(
                    onPressed: widget.stopping ? null : widget.onCancel,
                    style: TextButton.styleFrom(
                      foregroundColor: CcsTheme.resolve(CcsTheme.accentRed),
                    ),
                    icon: const Icon(Icons.stop_circle_outlined, size: 16),
                    label: Text(widget.loading ? 'Cancel loading' : 'Stop'),
                  ),
                ],
              ),
              LinearProgressIndicator(
                value: widget.progress > 0 ? widget.progress.clamp(0, 1) : null,
                color: CcsTheme.resolve(CcsTheme.accentBlue),
                backgroundColor: CcsTheme.resolve(CcsTheme.panelAlt, background: true),
              ),
              if (iteration != null)
                Padding(
                  padding: const EdgeInsets.only(top: 5),
                  child: Text(
                    '${_icaStage.isEmpty ? 'ICA' : _icaStage.split(':').first} · iteration ${iteration[1]} of at most ${iteration[2]} · remaining time depends on convergence',
                    style:  TextStyle(
                      fontSize: 11,
                      color: CcsTheme.resolve(CcsTheme.textSecondary),
                    ),
                  ),
                ),
              if (iteration == null && widget.progress > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 5),
                  child: Text(
                    'Workflow progress: ${(widget.progress * 100).round()}%',
                    style:  TextStyle(
                      fontSize: 11,
                      color: CcsTheme.resolve(CcsTheme.textSecondary),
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

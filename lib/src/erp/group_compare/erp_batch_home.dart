import 'package:flutter/material.dart';

import 'group_compare_view.dart';

/// Batch → ERP: the guided analysis. The earlier workbench stays reachable for its extra models.
class ErpBatchHome extends StatefulWidget {
  const ErpBatchHome({super.key, required this.workbench, this.startGuided = true});
  final Widget workbench;
  final bool startGuided;
  @override
  State<ErpBatchHome> createState() => _ErpBatchHomeState();
}

class _ErpBatchHomeState extends State<ErpBatchHome> {
  late bool guided = widget.startGuided;
  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
            child: Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                key: const ValueKey('erp-batch-mode'),
                onPressed: () => setState(() => guided = !guided),
                child: Text(guided ? 'Older workbench' : 'Back to the guided analysis'),
              ),
            ),
          ),
          Expanded(
            // Both stay alive, so switching never loses work.
            child: IndexedStack(
              index: guided ? 0 : 1,
              children: [const ErpGroupCompareView(), widget.workbench],
            ),
          ),
        ],
      );
}

/// Event-code normalization used by the native ERP workbench. This is separate
/// from saved epoch condition names, which remain exact labels.
String workbenchEventCode(String label) {
  final short = label.trim().split('/').last.trim();
  final tail = short.replaceFirst(RegExp(r'^[A-Za-z\s]*'), '');
  return int.tryParse(tail)?.toString() ?? short.toLowerCase();
}

/// Count each inventory entry once even when aliases occur in the selection.
/// Counts for continuous inputs describe candidate events, not accepted trials.
int workbenchConditionCount(
  Map<String, dynamic> inventory,
  Iterable<String> selected, {
  required bool savedEpochs,
}) {
  final keys = savedEpochs
      ? selected.toSet()
      : selected
            .where((v) => v.trim().isNotEmpty)
            .map(workbenchEventCode)
            .toSet();
  return inventory.entries.fold(0, (sum, entry) {
    final key = savedEpochs ? entry.key : workbenchEventCode(entry.key);
    return sum + (keys.contains(key) ? (entry.value as num? ?? 0).toInt() : 0);
  });
}

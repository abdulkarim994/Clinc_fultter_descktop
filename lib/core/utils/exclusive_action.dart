/// Scope the guard to a screen or a provider container, never to a clock.
/// Keep it while a confirmation, network step or database write is pending.
final _active = Expando<Set<String>>();

Future<void> runExclusive(
  Object scope,
  String key,
  Future<void> Function() action,
) async {
  final active = _active[scope] ??= <String>{};
  if (!active.add(key)) return;
  try {
    await action();
  } finally {
    active.remove(key);
  }
}

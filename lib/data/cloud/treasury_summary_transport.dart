/// Read-only, selected-month treasury totals in integer cents.
/// The caller validates owner scope, month and pending writes before use.
library;

abstract interface class TreasurySummaryFetchTransport {
  Future<Object?> fetchTreasuryMonthSummary(String month);
}

/// Explicit single-clinic permission-scoped receipt totals, never owner data.
abstract interface class ScopedTreasurySummaryFetchTransport {
  Future<Object?> fetchScopedTreasuryMonthSummary(String month, String clinic);
}

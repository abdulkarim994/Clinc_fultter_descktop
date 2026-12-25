/// Read-only, selected-month treasury totals in integer cents.
/// The caller validates owner scope, month and pending writes before use.
library;

abstract interface class TreasurySummaryFetchTransport {
  Future<Object?> fetchTreasuryMonthSummary(String month);
}

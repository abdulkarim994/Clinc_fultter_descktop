/// Narrow card projections, never suitable for editing or printing. Row count
/// still scales with selected history; only fields/bytes are bounded per row.
class PatientCardSources {
  const PatientCardSources(this.records, this.prosthetics, this.debts);
  final List<Map<String, Object?>> records, prosthetics, debts;
}

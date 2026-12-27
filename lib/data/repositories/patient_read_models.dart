/// Immutable local read results. No widgets, domain writes, or history payloads.
library;

class PatientReadScope {
  const PatientReadScope({
    required this.databaseIdentity,
    required this.ownerUid,
    required this.patientId,
    required this.name,
    required this.clinic,
    required this.identity,
    required this.revision,
    this.exactRegistry = false,
  });
  final Object databaseIdentity;
  final String ownerUid, patientId, name, clinic, identity;
  final Object revision;
  final bool exactRegistry;
}

class PatientReadTotals {
  const PatientReadTotals({
    this.total = 0,
    this.grossTotal = 0,
    this.debtTotal = 0,
    this.debtRemaining = 0,
    this.labTotal = 0,
    this.labPaid = 0,
  });
  final num total, grossTotal, debtTotal, debtRemaining, labTotal, labPaid;
}

class PatientCardRead {
  PatientCardRead({
    required this.name,
    required this.clinic,
    required this.identity,
    required this.phone,
    required this.totals,
    required this.visitCount,
    required this.lastDate,
    required this.lastMod,
    required this.lastActivity,
    required this.sawActivity,
    this.firstClinic,
    required this.anyPros,
    required this.anyReport,
    required Set<String> services,
    required Set<String> allPhones,
    required this.hasDebt,
    required this.phones,
    required this.archived,
  }) : services = Set.unmodifiable(services),
       allPhones = Set.unmodifiable(allPhones);
  final String name, clinic, identity, phone, lastDate, phones;
  final PatientReadTotals totals;
  final int visitCount;
  final num lastMod, lastActivity;
  final bool sawActivity, anyPros, anyReport, hasDebt, archived;
  final String? firstClinic;
  final Set<String> services, allPhones;
}

class PatientTreatmentSummary {
  const PatientTreatmentSummary({
    required this.service,
    required this.isPros,
    required this.paidTotal,
    required this.grossTotal,
    required this.count,
    required this.colorIdx,
  });
  final String service;
  final bool isPros;
  final num paidTotal, grossTotal;
  final int count, colorIdx;
}

class PatientProfileSummary {
  PatientProfileSummary({
    required this.totals,
    required this.analysisTotal,
    required this.visitCount,
    required this.visibleVisitCount,
    required this.headerPhone,
    required this.effectiveIdentity,
    required List<PatientTreatmentSummary> treatments,
  }) : treatments = List.unmodifiable(treatments);
  final PatientReadTotals totals;
  final num analysisTotal;
  final int visitCount, visibleVisitCount;
  final String headerPhone, effectiveIdentity;
  final List<PatientTreatmentSummary> treatments;
}

/// Stable identity for a displayed visit. Record and prosthetic IDs are
/// separate namespaces, so kind participates in equality and hashing.
class PatientVisitKey {
  const PatientVisitKey({required this.kind, required this.id});

  final String kind;
  final String id;

  @override
  bool operator ==(Object other) =>
      other is PatientVisitKey && other.kind == kind && other.id == id;

  @override
  int get hashCode => Object.hash(kind, id);

  @override
  String toString() => 'PatientVisitKey($kind, $id)';
}

/// Keyset position tied to the complete read scope and its snapshot revision.
class PatientVisitCursor {
  const PatientVisitCursor({
    required this.dateKey,
    required this.activityKey,
    required this.id,
    required this.kind,
    required this.scope,
  });

  final num dateKey;
  final num activityKey;
  final String id, kind;
  final PatientReadScope scope;

  Object get scopeRevision => scope.revision;
}

/// One bounded result page. Rows are defensive immutable copies and include
/// `_kind` (`r` or `p`) for the record source namespace.
class PatientVisitPage {
  PatientVisitPage({
    required List<Map<String, Object?>> items,
    required this.cursor,
    required this.hasMore,
  }) : items = List.unmodifiable([
         for (final row in items) Map<String, Object?>.unmodifiable(row),
       ]);

  final List<Map<String, Object?>> items;
  final PatientVisitCursor? cursor;
  final bool hasMore;
}

/// Related context required to render a visit without loading full history.
class PatientVisitContext {
  PatientVisitContext({
    Map<String, Object?>? linkedDebt,
    Map<String, Object?>? paymentDebt,
    required this.installmentLabel,
  }) : linkedDebt = linkedDebt == null
           ? null
           : Map<String, Object?>.unmodifiable(linkedDebt),
       paymentDebt = paymentDebt == null
           ? null
           : Map<String, Object?>.unmodifiable(paymentDebt);

  final Map<String, Object?>? linkedDebt, paymentDebt;
  final String installmentLabel;
}

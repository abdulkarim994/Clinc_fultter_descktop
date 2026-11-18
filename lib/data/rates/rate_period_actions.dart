/// نطاقات تطبيق نسب الطبيب وإعادة حساب اللقطات الموجودة ضمنها.
library;

import '../../core/money.dart' show fromCents, shareCents, toCents;
import '../../core/utils/js_compat.dart' show jsNumOr0, jsIsoNow, jsTruthy;
import '../repositories/repositories.dart' show Repositories;
import 'rate_snapshot.dart' show rateSnapshotVersion;

String ratePeriodYmd(DateTime value) =>
    '${value.year.toString().padLeft(4, '0')}-'
    '${value.month.toString().padLeft(2, '0')}-'
    '${value.day.toString().padLeft(2, '0')}';

String _shiftDay(String date, int days) {
  final parsed = DateTime.tryParse(date);
  return parsed == null
      ? date
      : ratePeriodYmd(parsed.add(Duration(days: days)));
}

bool _sameTarget(Map<String, Object?> old, Map<String, Object?> next) =>
    '${old['clinic'] ?? ''}' == '${next['clinic'] ?? ''}' &&
    '${old['treatmentId'] ?? ''}' == '${next['treatmentId'] ?? ''}' &&
    (old['isPros'] == true) == (next['isPros'] == true);

/// Replace only the overlapping dates for one clinic/treatment, retaining
/// left/right fragments of older rules. Ranges are inclusive; empty through
/// means no end date.
List<Map<String, Object?>> replaceRatePeriodRule(
  List<Map<String, Object?>> existing,
  Map<String, Object?> next,
) {
  final from = '${next['from'] ?? ''}';
  final through = '${next['through'] ?? ''}';
  if (from.isEmpty ||
      DateTime.tryParse(from) == null ||
      (through.isNotEmpty && DateTime.tryParse(through) == null)) {
    throw ArgumentError('نطاق تاريخ النسبة غير صالح');
  }
  final kept = <Map<String, Object?>>[];
  for (final old in existing) {
    if (!_sameTarget(old, next)) {
      kept.add(Map<String, Object?>.from(old));
      continue;
    }
    final oldFrom = '${old['from'] ?? ''}';
    final oldThrough = '${old['through'] ?? ''}';
    if (oldFrom.isEmpty || DateTime.tryParse(oldFrom) == null) {
      kept.add(Map<String, Object?>.from(old));
      continue;
    }
    final overlap =
        (oldThrough.isEmpty || oldThrough.compareTo(from) >= 0) &&
        (through.isEmpty || oldFrom.compareTo(through) <= 0);
    if (!overlap) {
      kept.add(Map<String, Object?>.from(old));
      continue;
    }
    if (oldFrom.compareTo(from) < 0) {
      kept.add({
        ...old,
        'id': '${old['id'] ?? 'rate'}:before:$from',
        'through': _shiftDay(from, -1),
      });
    }
    if (through.isNotEmpty &&
        (oldThrough.isEmpty || oldThrough.compareTo(through) > 0)) {
      kept.add({
        ...old,
        'id': '${old['id'] ?? 'rate'}:after:$through',
        'from': _shiftDay(through, 1),
      });
    }
  }
  kept.add(Map<String, Object?>.from(next));
  return kept;
}

Map<String, Object?> _snapshot(Map<String, Object?> rule, String date) => {
  'v': rateSnapshotVersion,
  'clinicId': rule['clinic'],
  'treatmentId': rule['treatmentId'],
  'isPros': rule['isPros'] == true,
  'doctorPct': jsNumOr0(rule['doctorPct']).clamp(0, 100),
  'clinicPct': (100 - jsNumOr0(rule['doctorPct'])).clamp(0, 100),
  'effectiveDate': date,
  'at': jsIsoNow(),
};

bool _inRange(String date, Map<String, Object?> rule) {
  final from = '${rule['from'] ?? ''}';
  final through = '${rule['through'] ?? ''}';
  return from.isNotEmpty &&
      date.compareTo(from) >= 0 &&
      (through.isEmpty || date.compareTo(through) <= 0);
}

String _recordTreatment(
  Map<String, Object?> row,
  Map<String, Map<String, Object?>> debtCache,
  Repositories repos,
) {
  if (jsTruthy(row['isPros'])) return '__prosthetics__';
  final debtId = '${row['debtId'] ?? ''}';
  if (jsTruthy(row['isDebtPayment']) && debtId.isNotEmpty) {
    final debt = debtCache.putIfAbsent(
      debtId,
      () => Map<String, Object?>.from(repos.debts.getById(debtId) ?? const {}),
    );
    if (debt['type'] == 'prosthetic') return '__prosthetics__';
    final service = '${debt['service'] ?? ''}'.trim();
    if (service.isNotEmpty) return service;
  }
  return '${row['service'] ?? ''}'.trim();
}

/// Re-stamp existing records inside the selected periods and update derived
/// prosthetic/debt shares. Returns how many rows were updated.
int applyRateRulesToSavedRows(
  Repositories repos,
  List<Map<String, Object?>> rules,
) {
  if (rules.isEmpty) return 0;
  final debtCache = <String, Map<String, Object?>>{};
  final affectedProsDebts = <String>{};
  var changed = 0;

  repos.db.transaction(() {
    for (final rule in rules) {
      final clinic = '${rule['clinic'] ?? ''}';
      final treatmentId = '${rule['treatmentId'] ?? ''}';
      final isPros = rule['isPros'] == true;
      final from = '${rule['from'] ?? ''}';
      final through = '${rule['through'] ?? ''}';
      if (clinic.isEmpty || treatmentId.isEmpty || from.isEmpty) continue;

      for (final row in repos.records.getByDateRange(from, through)) {
        if (jsTruthy(row['isAnalysis'])) continue;
        final rowClinicId = '${row['clinic_id'] ?? ''}'.trim();
        final rowClinic = rowClinicId.isNotEmpty
            ? rowClinicId
            : '${row['clinic'] ?? ''}'.trim();
        final date = '${row['date'] ?? ''}';
        if (rowClinic != clinic || !_inRange(date, rule)) continue;
        if (_recordTreatment(row, debtCache, repos) != treatmentId) continue;
        final rate = jsNumOr0(rule['doctorPct']).clamp(0, 100);
        final oldSnap = row['_rateSnapshot'];
        final oldPct = oldSnap is Map && oldSnap['doctorPct'] != null
            ? jsNumOr0(oldSnap['doctorPct'])
            : -1;
        final changes = <String, Object?>{
          '_rateSnapshot': _snapshot(rule, date),
        };
        var needsWrite = oldPct != rate;
        if (jsTruthy(row['isDebtPayment'])) {
          final debtId = '${row['debtId'] ?? ''}';
          final debt = debtId.isEmpty
              ? null
              : (debtCache[debtId] ?? repos.debts.getById(debtId));
          if (debt?['type'] == 'prosthetic') {
            final grossC = toCents(row['_fullAmount'] ?? row['amount']);
            final labC = toCents(row['_labAmount']);
            final profitC = grossC > labC ? grossC - labC : 0;
            final docAmount = fromCents(shareCents(profitC, rate));
            if (oldPct != rate || jsNumOr0(row['_docAmount']) != docAmount) {
              changes['_docAmount'] = docAmount;
              needsWrite = true;
              if (debtId.isNotEmpty) affectedProsDebts.add(debtId);
            }
          }
        }
        if (!needsWrite) continue;
        repos.records.upsertLocal({...row, ...changes}, base: row);
        changed++;
      }

      if (isPros) {
        for (final row in repos.prosthetics.getByDateRange(from, through)) {
          final rowClinicId = '${row['clinic_id'] ?? ''}'.trim();
          final rowClinic = rowClinicId.isNotEmpty
              ? rowClinicId
              : '${row['clinic'] ?? ''}'.trim();
          final date = '${row['date'] ?? ''}';
          if (rowClinic != clinic || !_inRange(date, rule)) continue;
          final rate = jsNumOr0(rule['doctorPct']).clamp(0, 100);
          final totalC = toCents(row['total'] ?? row['amount']);
          final labC = toCents(row['labValue']);
          final netC = totalC > labC ? totalC - labC : 0;
          final docC = shareCents(netC, rate);
          repos.prosthetics.upsertLocal({
            ...row,
            '_rateSnapshot': _snapshot(rule, date),
            'doctorShare': fromCents(docC),
            'clinicShare': fromCents(netC - docC),
          }, base: row);
          changed++;
        }
      }
    }

    for (final debtId in affectedProsDebts) {
      final debt = repos.debts.getById(debtId);
      if (debt == null) continue;
      final recDocById = <String, num>{};
      var earnedC = 0;
      for (final row in repos.records.getByDebtId(debtId)) {
        if (!jsTruthy(row['isDebtPayment'])) continue;
        final int rowDocC;
        if (row.containsKey('_docAmount')) {
          rowDocC = toCents(row['_docAmount']);
        } else {
          final snap = row['_rateSnapshot'];
          final pct = snap is Map ? jsNumOr0(snap['doctorPct']) : 0;
          final grossC = toCents(row['_fullAmount'] ?? row['amount']);
          final labC = toCents(row['_labAmount']);
          final profitC = grossC > labC ? grossC - labC : 0;
          rowDocC = shareCents(profitC, pct);
        }
        earnedC += rowDocC;
        final rid = '${row['id'] ?? ''}';
        if (rid.isNotEmpty) recDocById[rid] = fromCents(rowDocC);
      }
      final rawInsts = debt['installments'];
      List<Object?>? nextInsts;
      if (rawInsts is List) {
        nextInsts = [
          for (final el in rawInsts)
            if (el is Map && recDocById.containsKey('${el['recordId'] ?? ''}'))
              {...el, 'docAmount': recDocById['${el['recordId']}']}
            else
              el,
        ];
      }
      repos.debts.upsertLocal({
        ...debt,
        'installments': ?nextInsts,
        'doctorEarned': fromCents(earnedC),
      }, base: debt);
    }
  });
  return changed;
}

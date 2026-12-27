import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../data/cloud/money_close_transport.dart';
import '../../data/db/local_db.dart' show parseRowDataInPlace;
import '../../widgets/app_skeleton.dart';
import '../patients/patients_tab.dart' show patientsRevProvider;
import 'treasury_overview.dart' show treasurySessionProvider;
import 'finance_screen.dart' show financeRevProvider;
import 'money_tables.dart' show MoneyTables, monthRange;

typedef _Row = Map<String, Object?>;

/// Reading the cash ledger does not register a range for the sync engine.
/// Current month data is part of the core window. Only referenced debts
/// are needed to distinguish regular payments from prosthetic payments.
final treasuryLocalTablesProvider = Provider.autoDispose.family<MoneyTables, String>((
  ref,
  month,
) {
  ref.watch(accountEpochProvider);
  ref.watch(patientsRevProvider);
  ref.watch(financeRevProvider);
  final repos = ref.watch(reposProvider);
  final range = monthRange(month);
  final records = repos.records.getForRange(month, range.toExcl).cast<_Row>();
  final owner = repos.db.ownerClause();
  // Tests billed in a different month belong to their income month.
  final carried = repos.db.query(
    "SELECT id, patient_name, date, service, amount, clinic, data FROM records WHERE _deleted=0 AND json_valid(data) AND json_extract(data,'\$.incomeDate')>=? "
    "AND json_extract(data,'\$.incomeDate')<? AND (date IS NULL OR date<? OR date>=?) ${owner.sql}",
    [month, range.toExcl, month, range.toExcl, ...owner.params],
  );
  final debtIds = {
    for (final r in records)
      if (r['debtId'] != null) '${r['debtId']}',
  };
  return (
    records: [...records, for (final r in carried) parseRowDataInPlace(r)],
    prosthetics: repos.prosthetics
        .getForRange(month, range.toExcl)
        .cast<_Row>(),
    debts: repos.debts.getByIds(debtIds.toList()).cast<_Row>(),
  );
});

typedef TreasuryDetail = ({
  MoneyTables tables,
  List<_Row> expenses,
  List<_Row> origins,
});
typedef TreasuryKey = ({String month, String section});

/// No database handle, pull, merge or coverage marker on this path. The
/// response is only available while the selected detail pane is mounted.
Future<TreasuryDetail> readTreasuryDetail(
  MoneyCloseTransport client,
  String owner,
  TreasuryKey key,
  bool Function() current,
) async {
  final records = <_Row>[], pros = <_Row>[], expenses = <_Row>[];
  final debts = <String, _Row>{}, origins = <String, _Row>{};
  final seen = <(String, String)>{};
  String? entity, id;
  const limit = 200;
  while (true) {
    if (!current()) throw StateError('Treasury selection changed');
    final result = await client.treasuryPage(
      key.month,
      key.section,
      entity,
      id,
      limit,
    );
    if (!current()) throw StateError('Treasury selection changed');
    if (result is! Map ||
        result['actor'] != owner ||
        result['month'] != key.month ||
        result['section'] != key.section ||
        result['rows'] is! List ||
        result['debts'] is! List ||
        result['origins'] is! List) {
      throw const FormatException('Invalid treasury response');
    }
    final rows = result['rows'] as List;
    if (rows.length > limit) {
      throw const FormatException('Oversized treasury page');
    }
    for (final item in rows) {
      if (item is! Map ||
          item['entity'] is! String ||
          item['id'] is! String ||
          item['data'] is! Map) {
        throw const FormatException('Invalid treasury entry');
      }
      entity = item['entity'] as String;
      id = item['id'] as String;
      if (id.isEmpty || !seen.add((entity, id))) {
        throw const FormatException('Duplicate treasury entry');
      }
      final row = <String, Object?>{
        ...Map<String, Object?>.from(item['data'] as Map),
        'id': id,
      };
      final income = '${row['incomeDate'] ?? ''}';
      final date =
          key.section == 'anal' && income.trim().isNotEmpty && income != 'null'
          ? income
          : '${row['date'] ?? ''}';
      if (!date.startsWith(key.month) ||
          !(switch (key.section) {
            'exp' => entity == 'expenses',
            'anal' =>
              entity == 'records' &&
                  const [true, 1, '1', 'true'].contains(row['isAnalysis']),
            _ =>
              (entity == 'records' || entity == 'prosthetics') &&
                  'c:${row['clinic']}' == key.section,
          })) {
        throw const FormatException('Out-of-scope treasury entry');
      }
      (entity == 'records'
              ? records
              : entity == 'expenses'
              ? expenses
              : pros)
          .add(row);
    }
    void mergeLinks(String field, Map<String, _Row> target) {
      for (final value in result[field] as List) {
        if (value is! _Row ||
            value['id'] is! String ||
            !key.section.startsWith('c:')) {
          throw const FormatException('Invalid treasury reference');
        }
        target[value['id'] as String] = value;
      }
    }

    mergeLinks('debts', debts);
    mergeLinks('origins', origins);
    if (rows.length < limit) break;
  }
  expenses.sort((a, b) => '${b['date']}'.compareTo('${a['date']}'));
  return (
    tables: (records: records, prosthetics: pros, debts: debts.values.toList()),
    expenses: expenses,
    origins: [...pros, ...origins.values],
  );
}

final treasuryDetailProvider = FutureProvider.autoDispose
    .family<TreasuryDetail, TreasuryKey>((ref, key) async {
      final session = ref.watch(treasurySessionProvider(key.month));
      final uid = session.uid;
      if (uid == null) throw StateError('Treasury access unavailable');
      final revision = ref.watch(financeRevProvider);
      final previous = session.details[key.section] as TreasuryDetail?;
      if (!ref.watch(onlineProvider)) {
        return previous ?? (throw const MoneyCloseException('offline'));
      }
      if (previous != null && session.revisions[key.section] == revision) {
        return previous;
      }
      var active = true;
      ref.onCancel(() => active = false);
      ref.onResume(() => active = true);
      try {
        final result = await readTreasuryDetail(
          ref.watch(moneyCloseTransportProvider)!,
          uid,
          key,
          () => ref.mounted && active,
        );
        if (ref.mounted && active) {
          session.details[key.section] = result;
          session.revisions[key.section] = revision;
        }
        return result;
      } catch (e) {
        if (ref.mounted && active && session.canKeep(e) && previous != null) {
          return previous;
        }
        rethrow;
      }
    }, retry: (_, _) => null);

AsyncValue<TreasuryDetail> treasuryDetail(WidgetRef ref, TreasuryKey key) {
  final session = ref.watch(treasurySessionProvider(key.month));
  final load = ref.watch(treasuryDetailProvider(key));
  final last = session.details[key.section] as TreasuryDetail?;
  return last == null ? load : AsyncData(last);
}

Widget treasuryDetailPending(WidgetRef ref, TreasuryKey key, bool failed) =>
    Center(
      child: failed
          ? TextButton.icon(
              onPressed: () => ref.invalidate(treasuryDetailProvider(key)),
              icon: const Icon(Icons.refresh),
              label: const Text('إعادة تحميل الحركات'),
            )
          : const AppSkeleton(
              variant: AppSkeletonVariant.tableRow,
              itemCount: 5,
            ),
    );

/// م478-ب — الاختبارُ الذهبيُّ المالي: مرجعُ «لا قرشَ يتغيّر».
///
/// مولّدٌ حتميٌّ (البذرةُ الثابتة 478) يغطي 24 شهراً (2024-11 → 2026-10):
/// سجلات، تركيبات، تحاليل، مصروفات، دفعات كاش وغير كاش، نسب أطباء مختلفة
/// (30/40/50/60)، دينٌ قديمٌ يُسدَّد في الشهر الأخير، وتعديلٌ رجعيّ.
///
/// يحسب `getMonthlyReport` و`monthlyClinicRows` و`yearTotals` و`yearReport`
/// و`yearlyClinicRows` لكل شهر وسنة، ويقارنها بـ
/// `test/finance/golden/profits_v1.json`.
///
/// **التحديثُ مقصودٌ لا تلقائي:** `GOLDENS=1 flutter test
/// test/finance/profits_golden_test.dart` يكتب الملفَ، ثم يُراجَع الفرقُ
/// يدوياً قبل الاعتماد — أيُّ تغييرٍ في المرجعِ قرارٌ واعٍ.
///
/// **الشاهدُ السالب:** غيّر قرشاً واحداً في `recordDoctorShare`
/// (profits_logic.dart)، فيجب أن يسقط هذا الاختبار، ثم أعِده.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/finance/profits_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'money_db_fixture.dart' show seedRawRows;

typedef JMap = Map<String, Object?>;

// ─── المولّدُ الحتمي ─────────────────────────────────────────────────────

const _seed = 478;
const _firstMonth = '2024-11';
const _monthsCount = 24;

const _clinics = ['عيادة المركز', 'عيادة الفرع'];
const _services = ['حشو', 'تنظيف', 'خلع', 'تقويم', 'علاج عصب'];
const _cash = 'كاش';
const _xfer = 'تحويل';
const _pctCycle = [30, 40, 50, 60];

final _goldenPath =
    'test${Platform.pathSeparator}finance${Platform.pathSeparator}golden'
    '${Platform.pathSeparator}profits_v1.json';

/// أشهرُ الـ24 بصيغة `YYYY-MM`.
List<String> _months() {
  final out = <String>[];
  var y = 2024;
  var m = 11;
  for (var i = 0; i < _monthsCount; i++) {
    out.add('${y.toString().padLeft(4, '0')}-${m.toString().padLeft(2, '0')}');
    if (++m > 12) {
      m = 1;
      y++;
    }
  }
  return out;
}

class _Gen {
  _Gen() : _r = Random(_seed);
  final Random _r;
  var _n = 0;

  String _id(String k) => 'gold478-$k-${_n++}';
  int _amt(int lo, int hi) => lo + _r.nextInt(hi - lo + 1);
  String _day(String ym) =>
      '$ym-${(_r.nextInt(28) + 1).toString().padLeft(2, '0')}';
  String _clinic() => _clinics[_r.nextInt(_clinics.length)];
  String _name(int i) => 'مريض ذهبي ${i % 60}';

  JMap _sync(JMap row, int i) => {
        ...row,
        '_mod': 1700000000000 + i * 991,
        '_deleted': 0,
        '_dirty': 0,
      };

  JMap rec({
    required String id,
    required String name,
    required String date,
    required String clinic,
    required num amount,
    required String payment,
    required String service,
    required int i,
    int doctorPct = 50,
    Map<String, Object?> cols = const {},
    Map<String, Object?> extra = const {},
  }) {
    final blob = <String, Object?>{
      'name': name,
      'clinic': clinic,
      '_t': 'r',
      '_activityAt': 1700000000000 + i * 991,
      'createdBy': 'د. عبدالكريم',
      '_rateSnapshot': {'doctorPct': doctorPct},
      ...extra,
    };
    return _sync({
      'id': id,
      'patient_name': name,
      'patient_id': name,
      'date': date,
      'service': service,
      'amount': amount,
      'clinic': clinic,
      'clinic_id': clinic,
      'payment': payment,
      'isDebt': 0,
      'isPros': 0,
      'isDebtPayment': 0,
      'created_at': '${date}T10:00:00.000Z',
      'updated_at': '${date}T10:00:00.000Z',
      ...cols,
      'data': jsonEncode(blob),
    }, i);
  }

  JMap debt({
    required String id,
    required String name,
    required String date,
    required String clinic,
    required num total,
    required int i,
  }) {
    final blob = <String, Object?>{
      'name': name,
      'clinic': clinic,
      'date': date,
      'type': 'regular',
      '_t': 'd',
    };
    return _sync({
      'id': id,
      'patient_name': name,
      'total_amount': total,
      'paid_amount': 0,
      'remaining': total,
      'status': 'unpaid',
      'created_at': '${date}T10:00:00.000Z',
      'updated_at': '${date}T10:00:00.000Z',
      'data': jsonEncode(blob),
    }, i);
  }

  JMap _prosRow({
    required String id,
    required String name,
    required String date,
    required String clinic,
    required num total,
    required num lab,
    required String payment,
    required int i,
    int isDebt = 0,
    int doctorPct = 50,
  }) {
    final docShare = ((total - lab) * doctorPct / 100).round();
    final blob = <String, Object?>{
      'name': name,
      'clinic': clinic,
      'total': total,
      'labValue': lab,
      'doctorShare': docShare,
      'clinicShare': total - lab - docShare,
      'payment': payment,
      'isDebt': isDebt,
      'prosType': 'زيركون',
      'labName': 'مختبر النور',
      '_rateSnapshot': {'doctorPct': doctorPct},
      '_t': 'p',
      '_activityAt': 1700000000000 + i * 991,
    };
    return _sync({
      'id': id,
      'patient_name': name,
      'patient_id': name,
      'date': date,
      'clinic_id': clinic,
      'amount': 0,
      'created_at': '${date}T09:00:00.000Z',
      'updated_at': '${date}T09:00:00.000Z',
      'data': jsonEncode(blob),
    }, i);
  }

  JMap expense({
    required String id,
    required String date,
    required String clinic,
    required num amount,
    required int i,
  }) {
    return _sync({
      'id': id,
      'clinic_id': clinic,
      'category': ['salary_withdrawal', 'cleaning', 'dental', 'other'][i % 4],
      'title': 'مصروف ذهبي $i',
      'amount': amount,
      'date': date,
      'payment': i.isEven ? _cash : _xfer,
      'created_at': '${date}T08:00:00.000Z',
      'updated_at': '${date}T08:00:00.000Z',
      'data': jsonEncode({'_t': 'e'}),
    }, i);
  }

  /// يبني الصفوفَ الأربعةَ للشهورِ الـ24.
  Map<String, List<JMap>> build() {
    final records = <JMap>[];
    final debts = <JMap>[];
    final pros = <JMap>[];
    final expenses = <JMap>[];
    final months = _months();
    var i = 0;

    // دينٌ قديمٌ من الشهرِ الأولِ يُسدَّد كاملاً في الشهرِ الأخير.
    final oldDebtId = _id('debt');
    const oldDebtTotal = 5000;
    debts.add(debt(
        id: oldDebtId,
        name: 'مريض الدين القديم',
        date: '${months.first}-05',
        clinic: _clinics[0],
        total: oldDebtTotal,
        i: i++));
    var oldDebtPaid = 0;

    for (var mi = 0; mi < months.length; mi++) {
      final ym = months[mi];
      final isLast = mi == months.length - 1;

      // ١) زياراتٌ مدفوعة — نسبُ أطباءَ مختلفةٌ بالتناوب.
      for (var k = 0; k < 30; k++) {
        final pct = _pctCycle[(mi + k) % _pctCycle.length];
        records.add(rec(
          id: _id('rec'),
          name: _name(i),
          date: _day(ym),
          clinic: _clinic(),
          amount: _amt(40, 900),
          payment: _r.nextDouble() < 0.74 ? _cash : _xfer,
          service: _services[_r.nextInt(_services.length)],
          doctorPct: pct,
          i: i++,
        ));
      }

      // ٢) زياراتٌ بدينٍ + صفوفُ دين.
      for (var k = 0; k < 8; k++) {
        final amount = _amt(150, 2200);
        final rid = _id('rec');
        final did = _id('debt');
        debts.add(debt(
            id: did,
            name: _name(i),
            date: _day(ym),
            clinic: _clinic(),
            total: amount,
            i: i++));
        records.add(rec(
          id: rid,
          name: _name(i),
          date: _day(ym),
          clinic: _clinic(),
          amount: amount,
          payment: 'دين',
          service: 'دفعة أولى (دين)',
          cols: {'isDebt': 1, 'debtId': did},
          i: i++,
        ));
      }

      // ٣) دفعاتُ أقساطٍ على ديونٍ قائمة (منها الدينُ القديم).
      for (var k = 0; k < 6; k++) {
        final open = debts
            .where((d) => '${d['status']}' != 'paid' && d['id'] != oldDebtId)
            .toList();
        final target = (isLast && k == 0)
            ? debts.firstWhere((d) => d['id'] == oldDebtId)
            : (open.isEmpty ? null : open[_r.nextInt(open.length)]);
        if (target == null) continue;
        final remaining =
            (target['total_amount'] as num) - (target['paid_amount'] as num);
        if (remaining <= 0) continue;
        final payAmt =
            (isLast && target['id'] == oldDebtId) ? remaining : _amt(50, 400);
        final amt = payAmt > remaining ? remaining : payAmt;
        target['paid_amount'] = (target['paid_amount'] as num) + amt;
        target['remaining'] = (target['total_amount'] as num) -
            (target['paid_amount'] as num);
        if ((target['remaining'] as num) <= 0) target['status'] = 'paid';
        if (target['id'] == oldDebtId) oldDebtPaid += amt as int;
        records.add(rec(
          id: _id('rec'),
          name: '${target['patient_name']}',
          date: _day(ym),
          clinic: _clinic(),
          amount: amt,
          payment: _r.nextDouble() < 0.7 ? _cash : _xfer,
          service: 'قسط دين',
          cols: {'isDebtPayment': 1, 'debtId': '${target['id']}'},
          i: i++,
        ));
      }

      // ٤) تحاليل.
      for (var k = 0; k < 5; k++) {
        records.add(rec(
          id: _id('rec'),
          name: _name(i),
          date: _day(ym),
          clinic: _clinic(),
          amount: _amt(20, 260),
          payment: _r.nextDouble() < 0.8 ? _cash : _xfer,
          service: 'تحاليل',
          extra: {
            'isAnalysis': 1,
            'analysisName': 'CBC',
          },
          i: i++,
        ));
      }

      // ٥) تركيبات.
      for (var k = 0; k < 6; k++) {
        final total = _amt(300, 4500);
        final lab = (total * (0.20 + _r.nextDouble() * 0.25)).round();
        final isDebt = _r.nextDouble() < 0.3 ? 1 : 0;
        pros.add(_prosRow(
          id: _id('pros'),
          name: _name(i),
          date: _day(ym),
          clinic: _clinic(),
          total: total,
          lab: lab,
          payment: isDebt == 1 ? 'دين' : (_r.nextDouble() < 0.7 ? _cash : _xfer),
          isDebt: isDebt,
          doctorPct: _pctCycle[(mi + k) % _pctCycle.length],
          i: i++,
        ));
      }

      // ٦) مصروفات.
      for (var k = 0; k < 4; k++) {
        expenses.add(expense(
            id: _id('exp'),
            date: _day(ym),
            clinic: _clinic(),
            amount: _amt(100, 3000),
            i: i++));
      }
    }

    // تعديلٌ رجعيّ: سجلٌّ من 2025-03 عُدِّل مبلغُه لاحقاً (updated_at أحدث).
    final retro = rec(
      id: _id('rec'),
      name: 'مريض التعديل الرجعي',
      date: '2025-03-15',
      clinic: _clinics[0],
      amount: 750,
      payment: _cash,
      service: 'حشو',
      i: i++,
    );
    retro['updated_at'] = '2026-01-20T10:00:00.000Z';
    records.add(retro);

    return {
      'records': records,
      'debts': debts,
      'prosthetics': pros,
      'expenses': expenses,
    };
  }
}

// ─── التسلسلُ القانوني ──────────────────────────────────────────────────

/// يطبّع `num`: صحيحٌ إن كان صحيحاً، وإلا كما هو (لالتقاطِ أيِّ غبارٍ عشري).
Object _num(num v) => v == v.roundToDouble() ? v.round() : v;

Map<String, Object?> _monthly(MonthlyReport r) => {
      'recCount': r.recCount,
      'recCash': _num(r.recCash),
      'recXfer': _num(r.recXfer),
      'recTotal': _num(r.recTotal),
      'recDoctor': _num(r.recDoctor),
      'recClinic': _num(r.recClinic),
      'prosCount': r.prosCount,
      'prosRevenue': _num(r.prosRevenue),
      'prosLabCost': _num(r.prosLabCost),
      'prosProfit': _num(r.prosProfit),
      'prosDoctor': _num(r.prosDoctor),
      'prosClinic': _num(r.prosClinic),
      'doctorTotal': _num(r.doctorTotal),
      'clinicTotal': _num(r.clinicTotal),
      'grandTotal': _num(r.grandTotal),
    };

Map<String, Object?> _clinicRow(ClinicProfitRow r) => {
      'name': r.name,
      'revenue': _num(r.revenue),
      'doctor': _num(r.doctor),
      'clinicShare': _num(r.clinicShare),
      'lab': _num(r.lab),
    };

Map<String, Object?> _yearTotals(YearTotals t) => {
      'cash': _num(t.cash),
      'xfer': _num(t.xfer),
      'prosDoc': _num(t.prosDoc),
      'prosCash': _num(t.prosCash),
      'prosXfer': _num(t.prosXfer),
      'prosPaid': _num(t.prosPaid),
      'grand': _num(t.grand),
    };

Map<String, Object?> _monthRow(MonthProfitRow r) => {
      'month': r.month,
      'idx': r.idx,
      'revenue': _num(r.revenue),
      'doctor': _num(r.doctor),
      'clinic': _num(r.clinic),
      'expenses': _num(r.expenses),
      'lab': _num(r.lab),
      'analyses': _num(r.analyses),
      'net': _num(r.net),
      'netOff': _num(r.netOff),
    };

Map<String, Object?> _yearReport(YearReport r) => {
      'year': r.year,
      'revenue': _num(r.revenue),
      'doctor': _num(r.doctor),
      'clinic': _num(r.clinic),
      'expenses': _num(r.expenses),
      'lab': _num(r.lab),
      'analyses': _num(r.analyses),
      'complete': r.complete,
      'months': [for (final m in r.months) _monthRow(m)],
    };

// ─── الاختبار ───────────────────────────────────────────────────────────

void main() {
  test('م478-ب — المرجعُ الذهبيُّ المالي v1 (لا قرشَ يتغيّر)', () async {
    final tmp = Directory.systemTemp.createTempSync('gold478_');
    try {
      final db = LocalDb.open(p.join(tmp.path, 'golden.db'),
          encryptionKey: 'a' * 64);
      db.setOwnerUid('golden-478-owner');
      final repos = Repositories(db);
      try {
        final gen = _Gen().build();
        for (final e in gen.entries) {
          for (final r in e.value) {
            r['owner_uid'] = 'golden-478-owner';
          }
          seedRawRows(db, e.key, e.value);
        }
        db.db.execute('ANALYZE');

        // القراءةُ بنفسِ مسارِ الشاشات (فكُّ كتلة JSON).
        final records = repos.records.getAll().cast<JMap>();
        final prosthetics = repos.prosthetics.getAll().cast<JMap>();
        final debts = repos.debts.getAll().cast<JMap>();
        num expensesOf(String m) =>
            repos.expenses.monthExpenseTotals(m).total;

        final months = _months();
        final years = <String>{
          for (final m in months) m.substring(0, 4),
        }.toList()
          ..sort();

        final golden = <String, Object?>{
          'v': 1,
          'seed': _seed,
          'doctorPct': 50,
          'months': {
            for (final m in months)
              m: {
                'report': _monthly(
                    getMonthlyReport(records, prosthetics, debts, m, 50)),
                'clinicRows': [
                  for (final r in monthlyClinicRows(m,
                      records: records,
                      prosthetics: prosthetics,
                      debts: debts,
                      clinics: _clinics,
                      doctorPct: 50))
                    _clinicRow(r),
                ],
              },
          },
          'years': {
            for (final y in years)
              y: {
                'totals': _yearTotals(yearTotals(y,
                    records: records,
                    prosthetics: prosthetics,
                    debts: debts)),
                'report': _yearReport(yearReport(y,
                    records: records,
                    prosthetics: prosthetics,
                    debts: debts,
                    doctorPct: 50,
                    expensesOf: expensesOf)),
                'clinicRows': [
                  for (final r in yearlyClinicRows(y,
                      records: records,
                      prosthetics: prosthetics,
                      debts: debts,
                      clinics: _clinics,
                      doctorPct: 50))
                    _clinicRow(r),
                ],
              },
          },
        };

        final file = File(_goldenPath);
        if (Platform.environment.containsKey('GOLDENS')) {
          file.parent.createSync(recursive: true);
          const enc = JsonEncoder.withIndent('  ');
          file.writeAsStringSync(enc.convert(golden));
          // ignore: avoid_print
          print('GOLDENS=1 — كُتب المرجعُ الذهبيُّ (${file.path})');
          return;
        }

        expect(file.existsSync(), isTrue,
            reason: 'المرجعُ الذهبيُّ مفقود: ${file.path} — '
                'ولّده أولاً بـ GOLDENS=1');
        final expected =
            jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
        expect(golden, expected,
            reason: 'تغيّر قرشٌ في المرجعِ الذهبيِّ المالي v1 — '
                'راجع الفرقَ قبل أيِّ اعتماد');
      } finally {
        db.close();
      }
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });
}

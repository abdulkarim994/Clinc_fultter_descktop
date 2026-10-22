/// S4 — أدواتُ اختبارِ لقطات المال: مولّدٌ عشوائيٌّ متعدّدُ السنوات يكتب عبر
/// المستودعات (فتعمل المحفّزات)، والشاهدُ `moneyFingerprint` على صفوفِ
/// القاعدة كاملةً، وبصمةٌ «مخدومة» من الخدمة بنفس المفاتيح.
library;

import 'dart:io';
import 'dart:math';

import 'package:dental_clinic_flutter/core/money.dart' show toCents;
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/finance/money_snapshots.dart';
import 'package:path/path.dart' as p;

import 'money_fingerprint.dart';

const kGenClinics = ['الصفوة', 'النور', 'ع6'];

/// الزمنُ الثابتُ للاختبارات: كلُّ شهرٍ في 2023–2025 «قديم».
DateTime kTestNow = DateTime(2031, 1, 15);

class GenDb {
  GenDb._(this.tmp, this.db, this.repos);
  final Directory tmp;
  final LocalDb db;
  final Repositories repos;

  static GenDb open({String? encryptionKey}) {
    final tmp = Directory.systemTemp.createTempSync('s4_gen_');
    final db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
        encryptionKey: encryptionKey);
    return GenDb._(tmp, db, Repositories(db));
  }

  void dispose() {
    db.close();
    tmp.deleteSync(recursive: true);
  }
}

double _q(double v) => (v * 100).round() / 100;

/// صفوفٌ عشوائيةٌ (بذرةٌ ثابتة) بكلِّ أنواعِ الحالات التي يميّزها المنطقُ المالي.
class RowGen {
  RowGen(int seed) : r = Random(seed);
  final Random r;
  int _n = 0;
  String id(String p) => '$p-${_n++}';

  String day(String ym) =>
      '$ym-${(r.nextInt(28) + 1).toString().padLeft(2, '0')}';
  String clinic() => kGenClinics[r.nextInt(kGenClinics.length)];
  double amt([double lo = 20, double hi = 900]) =>
      _q(lo + r.nextDouble() * (hi - lo));
  String payment() => ['كاش', 'تحويل', 'نقد', 'نقدي'][r.nextInt(4)];
  Map<String, Object?>? snap() =>
      r.nextDouble() < 0.7 ? {'doctorPct': [30, 40, 50, 60][r.nextInt(4)]} : null;

  Map<String, Object?> visit(String date, {String? service}) {
    final s = snap();
    return {
      'id': id('rec'),
      'name': 'مريض${r.nextInt(40)}',
      'patient_name': 'مريض${r.nextInt(40)}',
      'date': date,
      'service': service ?? ['كشف', 'حشو', 'تنظيف', 'مراجعة'][r.nextInt(4)],
      'amount': amt(),
      'clinic': clinic(),
      'payment': payment(),
      'isDebt': 0,
      'isPros': 0,
      'isDebtPayment': 0,
      '_rateSnapshot': ?s,
    };
  }

  Map<String, Object?> analysis(String date, {String? incomeDate}) => {
        ...visit(date, service: 'تحليل'),
        'isAnalysis': 1,
        'incomeDate': ?incomeDate,
      };

  Map<String, Object?> pros(String date, {bool debt = false}) {
    final total = amt(300, 3000);
    final lab = _q(total * (0.2 + r.nextDouble() * 0.2));
    final doc = _q((total - lab) * 0.5);
    final s = snap();
    return {
      'id': id('pro'),
      'name': 'مريض${r.nextInt(40)}',
      'date': date,
      'clinic': clinic(),
      'amount': 0,
      'total': total,
      'labValue': lab,
      'doctorShare': doc,
      'clinicShare': _q(total - lab - doc),
      'payment': debt ? 'دين' : payment(),
      'isDebt': debt ? 1 : 0,
      '_rateSnapshot': ?s,
    };
  }

  Map<String, Object?> debt(String date, {required String type}) {
    final total = amt(200, 2500);
    return {
      'id': id('debt'),
      'name': 'مريض${r.nextInt(40)}',
      'patient_name': 'مريض${r.nextInt(40)}',
      'date': date,
      'clinic': clinic(),
      'type': type,
      'total': total,
      'totalAmount': total,
      'total_amount': total,
      'remaining': total,
      'paid_amount': 0,
      'status': 'unpaid',
      'installments': <Object?>[],
    };
  }

  Map<String, Object?> debtPayment(Map<String, Object?> debt, String date,
      double pay) {
    final isPros = debt['type'] == 'prosthetic';
    final s = snap();
    return {
      'id': id('rec'),
      'name': debt['name'],
      'date': date,
      'service': isPros ? 'تركيبات (دفعة دين)' : 'دفعة دين',
      'amount': pay,
      'clinic': debt['clinic'],
      'payment': payment(),
      'isDebt': 0,
      'isPros': 0,
      'isDebtPayment': 1,
      'debtId': debt['id'],
      '_docAmount': isPros ? _q(pay * 0.5) : pay,
      '_rateSnapshot': ?s,
    };
  }

  Map<String, Object?> expense(String date) => {
        'id': id('exp'),
        'category': ['cleaning', 'dental', 'other'][r.nextInt(3)],
        'title': 'مصروف',
        'amount': amt(10, 400),
        'date': date,
        'payment': payment(),
      };
}

/// يزرع [perMonth] نشاطاً لكلِّ شهرٍ من [months] عبر المستودعات.
void seedGenerated(Repositories repos, RowGen g, List<String> months,
    {int perMonth = 12}) {
  final debts = <Map<String, Object?>>[];
  for (var mi = 0; mi < months.length; mi++) {
    final m = months[mi];
    for (var i = 0; i < perMonth; i++) {
      repos.records.upsert(g.visit(g.day(m)));
    }
    final nextM = mi + 1 < months.length ? months[mi + 1] : m;
    for (var i = 0; i < 2; i++) {
      // تحليلٌ، وبعضُها يومُ دخلِه في الشهر التالي.
      repos.records.upsert(g.analysis(g.day(m),
          incomeDate: i == 0 ? g.day(nextM) : null));
    }
    for (var i = 0; i < 3; i++) {
      repos.prosthetics.upsert(g.pros(g.day(m), debt: i == 2));
    }
    repos.expenses.upsert(g.expense(g.day(m)));
    // ديونٌ (عاديةٌ ومن نوع تركيبات) تُدفع بعضُها في أشهرٍ لاحقة.
    for (final t in const ['regular', 'prosthetic']) {
      final d = g.debt(g.day(m), type: t);
      debts.add(d);
      repos.debts.upsert(d);
    }
    // دفعاتٌ على ديونٍ سابقة (شهرٌ مختلفٌ عن شهر الدَّين).
    for (final d in debts.take(max(0, debts.length - 2)).toList().reversed.take(3)) {
      final rem = (d['remaining'] as num).toDouble();
      if (rem < 5) continue;
      final pay = _q(rem * (0.2 + g.r.nextDouble() * 0.5));
      repos.records.upsert(g.debtPayment(d, g.day(m), pay));
      final nrem = _q(rem - pay);
      d['remaining'] = nrem;
      d['paid_amount'] = _q((d['total'] as num).toDouble() - nrem);
      d['status'] = nrem <= 0.01 ? 'paid' : 'partial';
      repos.debts.upsert(d);
    }
  }
}

/// البصمةُ الكاملةُ (الشاهد) على كلِّ صفوف القاعدة.
Map<String, int> oracleFingerprint(Repositories repos, List<String> months,
    num doctorPct) {
  final f = moneyFingerprint(
    records: repos.records.getAll().cast<JMap>(),
    prosthetics: repos.prosthetics.getAll().cast<JMap>(),
    debts: repos.debts.getAll().cast<JMap>(),
    months: months,
    clinics: kGenClinics,
    doctorPct: doctorPct,
  );
  // مصروفاتُ الشهر (خارجُ البصمة) تُضاف بنفس مفتاحِ اللقطة.
  for (final m in months) {
    f['$m/exp/total'] = toCents(repos.expenses.monthExpenseTotals(m).total);
  }
  return f;
}

/// بصمةٌ «مخدومة»: نفسُ مفاتيحِ الشاهد للأشهر (بلا year/ ولا today/)،
/// و`treasury/debtRem` **حيٌّ** من الديون. تُرجع null لشهرٍ يلزمه جلب.
Map<String, int> servedFingerprint(
    MoneySnapshotService s, List<String> months, num doctorPct) {
  final f = <String, int>{};
  for (final m in months) {
    final ms = s.serveMonth(m, doctorPct);
    if (ms.needsFetch) throw StateError('needsFetch $m');
    for (final e in ms.money!.main.entries) {
      final k = e.key;
      if (k.startsWith('yt/') || k.startsWith('yr/')) continue;
      f['$m/$k'] = e.value;
    }
    for (final c in ms.money!.clinics) {
      f['$m/clinic/${c.name}/revenue'] = c.revenue;
      f['$m/clinic/${c.name}/doctor'] = c.doctor;
      f['$m/clinic/${c.name}/clinicShare'] = c.clinicShare;
      f['$m/clinic/${c.name}/lab'] = c.lab;
    }
    f['$m/treasury/debtRem'] = s.liveDebtRemainingCents(m);
  }
  return f;
}

/// حقولُ الأشهر فقط من الشاهد (بلا year/ ولا today/).
Map<String, int> monthKeysOnly(Map<String, int> f, List<String> months) => {
      for (final e in f.entries)
        if (months.any((m) => e.key.startsWith('$m/'))) e.key: e.value,
    };

List<String> monthsOfYears(Iterable<int> years) => [
      for (final y in years)
        for (var m = 1; m <= 12; m++) '$y-${m.toString().padLeft(2, '0')}',
    ];

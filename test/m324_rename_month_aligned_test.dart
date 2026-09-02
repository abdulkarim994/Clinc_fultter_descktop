/// م324 — 🔴 **محاذاةُ الشهر عند إعادة التسمية · واكتساحٌ كان ناقصاً**
///
/// ## بلاغُ المالك
///
/// «عند إعادة التسمية يعطي تنبيه أنه **من هذا الشهر** سيتم تغييرُ الاسم،
/// والسجلاتُ للأشهر السابقة تبقى بنفس الاسم … وخيارُ العيادات المؤرشفة
/// أحسّه تعقيداً زائداً.»
///
/// ## ما كان يحدث فعلاً (قبل هذا الملف)
///
/// `renameClinicNewOnly` **لا يلمس صفاً واحداً** — أربعُ خطواتٍ كلُّها في
/// الإعدادات. فالفاصلُ **لحظةُ التعديل** لا **حدُّ الشهر** ⇒ تسميةٌ في
/// منتصف الشهر تُبقي أوّلَه على الاسم القديم وآخرَه على الجديد، فيظهر في
/// **تقرير الشهر الواحد عيادتان لعيادةٍ واحدة**.
///
/// وعلّتان كشفهما الفحصُ وهما أخطرُ من العرض:
///
///   🔴 **موعدٌ مستقبليٌّ يُتَيَّم**: منتقياتُ المواعيد وفلاترُها كلُّها تقرأ
///      `clinicsOf(cfg)` = النشطةَ وحدَها ⇒ موعدُ الأسبوع القادم على اسمٍ
///      مؤرشفٍ **يبقى في القاعدة ويغيب عن كلِّ شاشة**.
///   🔴 **و«كامل السجل» كان ناقصاً**: يكنس أربعةَ كياناتٍ من ستّةٍ تحمل
///      عيادةً — تفوته **الأشعةُ والدور**. فصورُ مريضٍ تبقى على اسمٍ ميّتٍ
///      لا يظهر في أيِّ منتقٍ.
///
/// ## القاعدةُ التي تحرسها هذه الشواهد
///
///     التاريخُ يبقى · والحاضرُ والمستقبلُ ينتقلان.
///
/// 💰 **والثابتُ الحاكم**: مجموعُ الشهر **لا يتغيّر بقرش** — الذي يتغيّر
/// توزيعُه بين اسمين. والفحصُ الأوّلُ يُثبت ذلك صراحةً، فلا يمرّ تعديلٌ
/// يُحرّك رقماً بحجّة أنه «حرّك اسماً».
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/settings/clinic_admin.dart'
    show renameClinicNewOnly, renameMonthAlignedEnabled, archivedClinicsOf;
import 'package:dental_clinic_flutter/features/settings/settings_actions.dart'
    show renameClinicCascade;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

typedef JMap = Map<String, Object?>;

const _old = 'عيادةُ الصفوة';
const _new = 'عيادةُ النور';

/// ساعةٌ محقونةٌ لا مثبَّتة: الاختبارُ يبني تواريخَه منها، فلا ينفجر عند
/// حدِّ شهرٍ (درسُ `desktop_labs_expenses_test`).
final _now = DateTime(2026, 6, 15);
String _p2(int v) => v.toString().padLeft(2, '0');
String _d(DateTime t) => '${t.year}-${_p2(t.month)}-${_p2(t.day)}';

String get _thisMonthEarly => _d(DateTime(_now.year, _now.month, 3));
String get _thisMonthLate => _d(DateTime(_now.year, _now.month, 27));
String get _lastMonth => _d(DateTime(_now.year, _now.month - 1, 20));
String get _twoMonthsAgo => _d(DateTime(_now.year, _now.month - 2, 8));
String get _nextMonth => _d(DateTime(_now.year, _now.month + 1, 5));
String get _tomorrow => _d(_now.add(const Duration(days: 1)));

class _Fx {
  _Fx({required bool monthAligned})
      : tmp = Directory.systemTemp.createTempSync('m324_') {
    db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
    repos = Repositories(db);
    repos.settings.set('app.config', <String, Object?>{
      'centerName': 'مركزُ الاختبار',
      'clinics': [_old, 'عيادةٌ أخرى'],
      if (monthAligned) 'renameMonthAligned': true,
    });
    _seed();
  }

  final Directory tmp;
  late final LocalDb db;
  late final Repositories repos;

  void _seed() {
    // سجلاتٌ ماليةٌ موزَّعةٌ على ثلاثة أشهر — مبالغُ متمايزةٌ فيُقرأ الفرق.
    var i = 0;
    void rec(String date, num amount) {
      repos.records.upsertLocal({
        'id': 'r${i++}', 'name': 'مريض ${i}', 'clinic': _old,
        'date': date, 'amount': amount, '_fullAmount': amount,
        'isDebt': 0, 'isPros': 0, 'isDebtPayment': 0, '_t': 'r',
      });
    }

    rec(_thisMonthEarly, 100); // ينتقل
    rec(_thisMonthLate, 250); // ينتقل
    rec(_lastMonth, 400); // يبقى
    rec(_twoMonthsAgo, 700); // يبقى

    // دَينٌ من الشهر الجاري (ينتقل) وآخرُ من شهرٍ سابق (يبقى).
    repos.debts.upsertLocal({
      'id': 'd-now', 'name': 'مريض دَينٍ حاليّ', 'clinic': _old,
      'date': _thisMonthEarly, 'totalAmount': 500, 'remaining': 500,
      'status': 'open',
    });
    repos.debts.upsertLocal({
      'id': 'd-old', 'name': 'مريض دَينٍ قديم', 'clinic': _old,
      'date': _lastMonth, 'totalAmount': 300, 'remaining': 300,
      'status': 'open',
    });

    // 🔴 مواعيدُ المستقبل: واحدٌ غداً وواحدٌ الشهرَ القادم — وكلاهما يجب
    // أن ينتقل، وإلا غاب عن كلِّ منتقٍ. وموعدٌ ماضٍ يبقى.
    repos.appointments.upsertLocal(
        {'id': 'a-tom', 'name': 'غداً', 'clinic': _old, 'date': _tomorrow});
    repos.appointments.upsertLocal({
      'id': 'a-next', 'name': 'الشهرَ القادم', 'clinic': _old,
      'date': _nextMonth,
    });
    repos.appointments.upsertLocal(
        {'id': 'a-past', 'name': 'ماضٍ', 'clinic': _old, 'date': _lastMonth});

    // الدورُ والأشعة — الكيانان الذي كان الاكتساحُ الكاملُ يفوتهما.
    repos.queue.upsertLocal({
      'id': 'q1', 'name': 'دورٌ حاليّ', 'clinic': _old,
      'date': _d(_now), 'state': 'waiting',
    });
    repos.xrays.upsertLocal({
      'id': 'x-now', 'name': 'أشعةُ الشهر', 'clinic': _old,
      'date': _thisMonthEarly,
    });
    repos.xrays.upsertLocal({
      'id': 'x-old', 'name': 'أشعةٌ قديمة', 'clinic': _old,
      'date': _lastMonth,
    });
  }

  /// مجموعُ مبالغِ شهرٍ **على كلِّ العيادات** — الثابتُ الماليّ.
  num monthTotal(String yyyymm) {
    num t = 0;
    for (final r in repos.records.getAll()) {
      if ('${r['date'] ?? ''}'.startsWith(yyyymm)) {
        t += (r['amount'] as num?) ?? 0;
      }
    }
    return t;
  }

  String? clinicOf(String table, String id) {
    final rows = switch (table) {
      'records' => repos.records.getAll(),
      'debts' => repos.debts.getAll(),
      'appointments' => repos.appointments.getAll(),
      'queue' => repos.queue.getAll(),
      'xrays' => repos.xrays.getAll(),
      _ => const <JMap>[],
    };
    for (final r in rows) {
      if (r['id'] == id) return '${r['clinic'] ?? ''}';
    }
    return null;
  }

  JMap config() {
    final v = repos.settings.get('app.config');
    return v is Map ? Map<String, Object?>.from(v) : <String, Object?>{};
  }

  void dispose() {
    db.close();
    tmp.deleteSync(recursive: true);
  }
}

void main() {
  final month = '${_now.year}-${_p2(_now.month)}';
  final prev = '${_now.year}-${_p2(_now.month - 1)}';

  group('م324/أ — المفتاحُ مطفأٌ بالغياب (القاعدةُ السابعة)', () {
    test('الغيابُ إطفاءٌ — خلافاً لأخوته في م288/م314', () {
      expect(renameMonthAlignedEnabled(const {}), isFalse,
          reason: 'ميزةٌ تمسّ توزيعَ رقمٍ ماليّ لا تُشحن مُشغَّلةً بلا إذن');
      expect(renameMonthAlignedEnabled(const {'renameMonthAligned': true}),
          isTrue);
      expect(renameMonthAlignedEnabled(const {'renameMonthAligned': false}),
          isFalse);
      expect(renameMonthAlignedEnabled(const {'renameMonthAligned': 'true'}),
          isFalse,
          reason: 'نوعٌ لا نثق به ⇒ السلوكُ القديم');
    });

    test('ومطفأً: لا صفَّ يتحرّك (السلوكُ القديم حرفياً)', () {
      final fx = _Fx(monthAligned: false);
      addTearDown(fx.dispose);
      expect(renameClinicNewOnly(fx.repos, _old, _new, now: _now), isTrue);
      expect(fx.clinicOf('records', 'r0'), _old);
      expect(fx.clinicOf('appointments', 'a-tom'), _old);
      expect(fx.clinicOf('queue', 'q1'), _old);
    });
  });

  group('م324/ب — 🔴 التاريخُ يبقى والحاضرُ والمستقبلُ ينتقلان', () {
    late _Fx fx;
    late num beforeThis;
    late num beforePrev;

    setUp(() {
      fx = _Fx(monthAligned: true);
      beforeThis = fx.monthTotal(month);
      beforePrev = fx.monthTotal(prev);
      expect(renameClinicNewOnly(fx.repos, _old, _new, now: _now), isTrue);
    });
    tearDown(() => fx.dispose());

    test('💰 ١ — مجموعُ الشهر لا يتغيّر بقرش', () {
      expect(fx.monthTotal(month), beforeThis,
          reason: '🔴 التعديلُ ينقل **اسماً** لا **مبلغاً**. أيُّ فرقٍ هنا '
              'نقضٌ لقاعدة «لا يتغيّر رقمٌ ماليٌّ بقرش».');
      expect(fx.monthTotal(prev), beforePrev,
          reason: 'وشهرٌ سابقٌ لا يُمسّ أصلاً');
      expect(beforeThis, 350, reason: 'العيّنةُ غيرُ تافهة (100 + 250)');
    });

    test('🔴 ٢ — سجلاتُ الشهر الجاري تنتقل، والأشهرُ السابقة تبقى', () {
      expect(fx.clinicOf('records', 'r0'), _new, reason: 'أوّلُ الشهر');
      expect(fx.clinicOf('records', 'r1'), _new, reason: 'آخرُ الشهر');
      expect(fx.clinicOf('records', 'r2'), _old, reason: 'الشهرُ السابق يبقى');
      expect(fx.clinicOf('records', 'r3'), _old, reason: 'وقبلَه يبقى');
    });

    test('🔴 ٣ — لا موعدَ يُتَيَّم: كلُّ ما تاريخُه ≥ اليوم ينتقل', () {
      expect(fx.clinicOf('appointments', 'a-tom'), _new, reason: 'موعدُ الغد');
      expect(fx.clinicOf('appointments', 'a-next'), _new,
          reason: '🔴 موعدُ الشهر القادم — لو بقي على الاسم القديم غاب عن '
              'كلِّ منتقٍ وفلتر (كلُّها تقرأ clinicsOf النشطة)');
      expect(fx.clinicOf('appointments', 'a-past'), _old,
          reason: 'وموعدٌ ماضٍ تاريخٌ يُحفظ');
    });

    test('٤ — الدورُ حاضرٌ فينتقل كلُّه · والأشعةُ بشهرها', () {
      expect(fx.clinicOf('queue', 'q1'), _new);
      expect(fx.clinicOf('xrays', 'x-now'), _new);
      expect(fx.clinicOf('xrays', 'x-old'), _old);
    });

    test('٥ — والدَّينُ: الجاريُّ ينتقل والقديمُ يبقى قابلاً للتحصيل', () {
      expect(fx.clinicOf('debts', 'd-now'), _new);
      expect(fx.clinicOf('debts', 'd-old'), _old,
          reason: 'ودفعتُه ترث عيادتَه (debt_actions) فيُقفل صحيحاً');
    });

    test('٦ — والاسمُ القديم مؤرشفٌ لا محذوف (بابُ الرجوع)', () {
      expect(archivedClinicsOf(fx.config()), contains(_old),
          reason: 'حذفُه يجعل تعديلاً خاطئاً بلا رجعة');
      expect((fx.config()['clinics'] as List).map((e) => '$e'),
          contains(_new));
    });
  });

  group('م324/ج — 🔴 «كامل السجل» كان يفوته كيانان', () {
    test('الأشعةُ والدورُ يُكتسحان مع الباقي', () {
      final fx = _Fx(monthAligned: false);
      addTearDown(fx.dispose);
      final n = renameClinicCascade(fx.repos, _old, _new);
      expect(n, greaterThan(0));

      for (final e in const [
        ('records', 'r2'),
        ('debts', 'd-old'),
        ('appointments', 'a-past'),
        ('xrays', 'x-old'),
        ('queue', 'q1'),
      ]) {
        expect(fx.clinicOf(e.$1, e.$2), _new,
            reason: '🔴 «كامل السجل» يعني كلَّ السجل — و${e.$1} كان '
                'يبقى على اسمٍ ميّتٍ يغيب عن كلِّ منتقٍ');
      }
    });
  });
}

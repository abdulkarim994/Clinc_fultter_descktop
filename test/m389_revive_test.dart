/// ============================================================================
///  اختبارات م389/أ — 🔴 إحياءُ صفٍّ محذوفٍ يُعاد إدخالُه محلياً
/// ============================================================================
///
///  العطبُ الذي بلّغتُ عنه في م388 وأمر المالكُ بحلِّه مع المرحلة ٣:
///  مريضٌ حُذف ملفُّه ثمّ أُعيد بالاسم نفسِه كان صفُّه يبقى **غيرَ مقروء** —
///  فلا هاتفُه ولا رقمُ ملفِّه ولا آخرُ زيارته، ولا يظهر في البحث بالاسم.
///
///  🔴 والإصلاحُ في **منفذ الكتابة الوحيد** ⇒ يشمل كلَّ الجداول، فالحرّاسُ
///  هنا على أكثرَ من جدولٍ عمداً: عطبٌ في هذا الموضع يمسّ المالَ أيضاً
///  (سجلٌّ محذوفٌ يُعاد إدخالُه بمعرّفه فلا يُقرأ ⇒ مبلغٌ يختفي).
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m389a_');
    db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
    repos = Repositories(db);
    syncFlags.resetForTest();
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
    syncFlags.resetForTest();
  });

  group('م389/أ — الصفُّ المحذوفُ يُحيا بإعادة إدخاله', () {
    test('🔴 مريضٌ: يُقرأ ويُبحث عنه ويحمل رقمَه من جديد', () {
      repos.patients.upsertLocal(
          {'id': 'سالم', 'name': 'سالم', 'phone': '0911', 'file_code': '150AB'});
      repos.patients.delete('سالم');
      expect(repos.patients.getById('سالم'), isNull, reason: 'تهيئة');

      // إعادةُ الإدخالِ بالاسم نفسِه — نيّةُ المستخدم صريحة.
      repos.patients.upsertLocal({'id': 'سالم', 'name': 'سالم', 'phone': '0922'});

      final row = repos.patients.getById('سالم');
      expect(row, isNotNull,
          reason: '🔴 الصفُّ ما زال شبحاً ⇒ لا هاتفَ ولا رقمَ ولا آخرَ زيارة');
      expect(row?['phone'], '0922');
      expect(repos.patients.getAll().length, 1);
      expect(repos.patients.searchByName('سالم').length, 1,
          reason: '🔴 لا يظهر في البحث بالاسم');
    });

    test('ورقمُ ملفِّه القديمُ يبقى مقروءاً فتفتحه بطاقتُه المطبوعة', () {
      repos.patients.upsertLocal(
          {'id': 'هدى', 'name': 'هدى', 'file_code': '151CD'});
      repos.patients.delete('هدى');
      repos.patients.upsertLocal({'id': 'هدى', 'name': 'هدى'});
      expect(repos.patients.byFileCode('151CD').map((r) => r['name']).toList(),
          ['هدى'],
          reason: '🔴 بطاقةٌ مطبوعةٌ لا تفتح ملفاً أُعيد إدخالُه');
    });

    test('🔴 وسجلٌّ ماليٌّ أيضاً — مبلغٌ لا يجوز أن يختفي', () {
      repos.records.upsertLocal({
        'id': 'r1', 'name': 'سالم', 'clinic': 'ع1',
        'date': '2026-01-01', 'amount': 137.25, 'paid': 40.75,
      });
      repos.records.delete('r1');
      expect(repos.records.getAll(), isEmpty, reason: 'تهيئة');

      repos.records.upsertLocal({
        'id': 'r1', 'name': 'سالم', 'clinic': 'ع1',
        'date': '2026-01-01', 'amount': 137.25, 'paid': 40.75,
      });
      final all = repos.records.getAll();
      expect(all.length, 1, reason: '🔴 سجلٌّ أُعيد إدخالُه ولا يُقرأ');
      expect(all.first['amount'], 137.25, reason: 'ولا قرشٌ تغيّر');
    });

    test('والدينُ كذلك', () {
      repos.debts.upsertLocal({
        'id': 'd1', 'name': 'سالم', 'clinic': 'ع1',
        'total_amount': 500.50, 'paid_amount': 100.25, 'remaining': 400.25,
      });
      repos.debts.delete('d1');
      repos.debts.upsertLocal({
        'id': 'd1', 'name': 'سالم', 'clinic': 'ع1',
        'total_amount': 500.50, 'paid_amount': 100.25, 'remaining': 400.25,
      });
      expect(repos.debts.getAll().length, 1);
      expect(repos.debts.getAll().first['remaining'], 400.25);
    });

    test('🔴 الإحياءُ يُوسَم للمزامنةِ بطابعٍ أحدثَ من شاهدِ القبر', () {
      // بلا ذلك يُحيا محلياً ويعود مقبوراً من أوّل مزامنة.
      repos.patients.upsertLocal({'id': 'سالم', 'name': 'سالم'});
      repos.patients.delete('سالم');
      final tombHlc = '${db.queryFirst(
          'SELECT _hlc FROM patients WHERE id = ?', ['سالم'])?['_hlc']}';
      repos.patients.upsertLocal({'id': 'سالم', 'name': 'سالم'});
      final row = db.queryFirst(
          'SELECT _deleted, _dirty, _hlc FROM patients WHERE id = ?', ['سالم']);
      expect('${row?['_deleted']}', '0');
      expect('${row?['_dirty']}', '1', reason: '🔴 الإحياءُ لا يُرفع للسحابة');
      // مقارنةُ HLC معجميّةٌ على «ملي:عدّاد» — والأحدثُ يفوز.
      expect('${row?['_hlc']}'.compareTo(tombHlc), greaterThan(0),
          reason: '🔴 طابعُ الإحياءِ أقدمُ ⇒ شاهدُ القبرِ يفوز فيعود الحذف');
    });

    test('🔴 وكتابةٌ تطلب الحذفَ صريحاً **لا تُدهس**', () {
      // ══════════════════════════════════════════════════════════════════
      //  كشفه شاهدٌ سالبٌ لم يسقط: أسقطتُ الشرطَ إلى `if (true)` ولم يسقط
      //  اختبارٌ — لأنّ وضعَ `_deleted = 0` على صفٍّ **حيٍّ** لا أثرَ له.
      //  فالحالةُ التي فيها أثرٌ حقيقيٌّ هي هذه: حمولةٌ تطلب الحذفَ
      //  صريحاً (كاستعادةِ نسخةٍ احتياطيّةٍ تحمل شاهدَ قبر). ولولا الشرطُ
      //  الثاني لدُهس طلبُ الحذفِ فلا يثبت حذفٌ أبداً.
      // ══════════════════════════════════════════════════════════════════
      // 🔴 **والترتيبُ هو المهمّ — تصحيحٌ ثانٍ منّي.** كتبتُ الحالةَ أوّلاً
      //  على صفٍّ **حيٍّ** فلم يسقط الشاهدُ السالبُ أيضاً: على الحيِّ لا
      //  أثرَ للشرطِ إطلاقاً. والحالةُ الوحيدةُ المُلاحَظةُ هي: **شاهدُ قبرٍ
      //  قائمٌ + حمولةٌ تطلب الحذفَ**. فلولا الشرطُ الثاني لأحيا الإصلاحُ
      //  صفّاً طُلب حذفُه صراحةً.
      repos.patients.upsertLocal({'id': 'سالم', 'name': 'سالم'});
      repos.patients.delete('سالم');
      repos.patients.upsertLocal(
          {'id': 'سالم', 'name': 'سالم', '_deleted': 1});
      expect(repos.patients.getById('سالم'), isNull,
          reason: '🔴 طلبُ حذفٍ صريحٌ دُهس بالإحياء ⇒ لا يثبت حذفٌ أبداً');

      // ⚠️ **وحدُّ هذا الحارسِ مصرَّحٌ به**: قِيس أنّ لا مُنادياً في `lib/`
      //  يمرّر `_deleted` إلى `upsertLocal` اليوم (والنسخُ الاحتياطيّةُ
      //  تُبنى من `getAll()` التي تُخفي المحذوفين) ⇒ الفرعُ **غيرُ قابلٍ
      //  للبلوغ من التطبيق الآن، ويُحرَس عمداً**: أوّلُ مُنادٍ يمرّر شاهدَ
      //  قبرٍ يجده محمياً بلا أن يعرف أنّ الحمايةَ لزمت.
    });

    test('🔴 ولا يُحيا صفٌّ لم يُحذف أصلاً (لا مساسَ بالسلوك القائم)', () {
      repos.patients.upsertLocal({'id': 'سالم', 'name': 'سالم'});
      final before = jsonEncode(db.queryFirst(
          'SELECT _deleted FROM patients WHERE id = ?', ['سالم']));
      repos.patients.upsertLocal({'id': 'سالم', 'name': 'سالم', 'phone': '09'});
      expect(
          jsonEncode(db.queryFirst(
              'SELECT _deleted FROM patients WHERE id = ?', ['سالم'])),
          before);
    });

    test('والحذفُ ما زال يعمل بعد الإحياء — لا حلقةٌ تمنع الحذف', () {
      repos.patients.upsertLocal({'id': 'سالم', 'name': 'سالم'});
      repos.patients.delete('سالم');
      repos.patients.upsertLocal({'id': 'سالم', 'name': 'سالم'});
      repos.patients.delete('سالم');
      expect(repos.patients.getById('سالم'), isNull);
    });

    test('🔴 والوارِدُ من الخادمِ لا يُحيا بهذا المسلك', () {
      // [upsert] منفذُ الخادم لا نيّةِ المستخدم: لو أحيا هو أيضاً لعاد كلُّ
      // صفٍّ حذفتَه من جهازٍ آخرَ لمجرّد أنّ نسخةً قديمةً منه وصلت.
      repos.patients.upsertLocal({'id': 'سالم', 'name': 'سالم'});
      repos.patients.delete('سالم');
      repos.patients.upsert({'id': 'سالم', 'name': 'سالم'});
      expect(repos.patients.getById('سالم'), isNull,
          reason: '🔴 وارِدُ الخادمِ يبعث المحذوفَ ⇒ حذفٌ لا يثبت أبداً');
    });
  });
}

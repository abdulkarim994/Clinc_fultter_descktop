/// اختبارات م372 — وضعُ القراءة بعد انتهاء الاشتراك.
///
///  تحرس أربعةَ قراراتٍ للمالك، وأثقلُها الأوّل:
///   ١) **المنتهي يدخل التطبيقَ** في وضع القراءة ولا يُحجز على جدار التفعيل
///      — فيرى سجلاتِ مرضاه ويُصدّرها. والحظرُ والتجميدُ يبقيان جداراً.
///   ٢) حكمُ الانتهاء **مطابقٌ حرفياً** لحارس الخادم `license_allows_sync`:
///      فأشدُّ منه يمنع مشتركاً دافعاً، وأرخى منه يُنتج تبايناً صامتاً.
///   ٣) الكتابةُ مصدودةٌ في **منفذ الكتابة** لا بإخفاء أزرار — وتشمل
///      `settings` والصفوفَ التي لا عيادةَ لها.
///   ٤) كتاباتُ المزامنة الواردة (`upsert` الخام) **تهبط دائماً**؛ المصدودُ
///      ما يصعد لا ما ينزل.
library;

import 'dart:convert';

import 'package:dental_clinic_flutter/core/license/license_contract.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/license/clinic_access.dart';
import 'package:dental_clinic_flutter/data/repositories/records_repository.dart';
import 'package:dental_clinic_flutter/data/repositories/settings_repository.dart';
import 'package:flutter_test/flutter_test.dart';

/// يزرع تخبئةَ ترخيصٍ بحالةٍ وتاريخِ انتهاءٍ صريحَين + قائمةَ عيادات.
///
/// 🔴 **التواريخُ مشتقّةٌ من `DateTime.now()`** في كلِّ نداء — لا يومَ
/// مثبَّتاً واحداً في هذه الملفّة (قنابلُ التاريخ أسقطت ملفاتٍ في هذا
/// المشروع فعلاً بلا تغييرِ كودٍ إطلاقاً).
void _seed(
  LocalDb db, {
  required String status,
  Duration? expiresIn,
  bool enforce = true,
  int maxClinics = 0,
  List<String> clinics = const ['أ', 'ب'],
}) {
  final cache = <String, Object?>{
    'enforce': enforce,
    'status': status,
    if (expiresIn != null)
      'expires_at': DateTime.now().add(expiresIn).toIso8601String(),
    'features': {if (maxClinics > 0) 'max_clinics': maxClinics},
  };
  db.execute(
    "INSERT OR REPLACE INTO metadata(key, value, updated_at) "
    "VALUES ('license.cache', ?, datetime('now'))",
    [jsonEncode(cache)],
  );
  db.execute(
    "INSERT OR REPLACE INTO settings(id, value, _deleted, _dirty) "
    "VALUES ('app.config', ?, 0, 0)",
    [jsonEncode({'clinics': clinics})],
  );
}

LicenseSnapshot _snap(LicenseGateResult r) => LicenseSnapshot(
      result: r,
      status: 'x',
      planCode: 'p',
      enforce: true,
      expiresAt: null,
      fromCache: false,
    );

void main() {
  late LocalDb db;
  setUp(() => db = LocalDb.open(':memory:'));
  tearDown(() => db.db.close());

  // ══════════════════════════════════════════════════════════════════════
  group('م372/أ — بابُ الدخول: للمنتهي وحدَه، والجُدُرُ الأمنيةُ تبقى', () {
    test('🔴 المنتهي/بلا اشتراك ⇒ يدخل في وضع القراءة', () {
      expect(_snap(LicenseGateResult.needsActivation).readOnlyEntry, isTrue,
          reason: 'قرارُ المالك: يبقى العرضُ والتصديرُ — ووعدُ الخادم كذلك');
    });

    test('🔴 الحظرُ والتجميدُ **لا** يُمنحان بابَ قراءةٍ خلفياً', () {
      // قرارُ المالك: تعليقٌ أمنيٌّ لا يزيله دفعٌ ولا كودٌ صالح. فلو منحناه
      // قراءةً لصار الحظرُ أخفَّ من انتهاء الاشتراك — وهو نقضُ القرار.
      expect(_snap(LicenseGateResult.banned).readOnlyEntry, isFalse);
      expect(_snap(LicenseGateResult.frozen).readOnlyEntry, isFalse);
    });

    test('بقيةُ الجُدُر تبقى جُدُراً — لكلٍّ مخرجُه الخاصّ', () {
      for (final r in [
        LicenseGateResult.clockTampered,
        LicenseGateResult.deviceLimit,
        LicenseGateResult.sessionRevoked,
        LicenseGateResult.offlineExpired,
      ]) {
        expect(_snap(r).readOnlyEntry, isFalse, reason: '$r');
      }
    });

    test('المسموحُ ليس «وضعَ قراءة» — وإلا صُدَّت كتابةُ الدافعين', () {
      final ok = _snap(LicenseGateResult.allowed);
      expect(ok.allowed, isTrue);
      expect(ok.readOnlyEntry, isFalse);
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م372/ب — الحكمُ مطابقٌ لحارس الخادم license_allows_sync', () {
    test('الإجبارُ مطفأٌ ⇒ اسمح دائماً (ولو كان منتهياً)', () {
      _seed(db, status: 'none', enforce: false, expiresIn: -const Duration(days: 9));
      expect(subscriptionReadOnly(db), isFalse,
          reason: 'الدالّةُ الخادميةُ تعيد true فوراً حين gate.enforce=false');
    });

    test('حالةٌ غيرُ active/trial ⇒ قراءةٌ فقط', () {
      for (final s in ['none', 'expired', 'banned', 'frozen']) {
        _seed(db, status: s);
        expect(subscriptionReadOnly(db), isTrue, reason: 'status=$s');
      }
    });

    test('active بانتهاءٍ في المستقبل ⇒ كتابةٌ مسموحة', () {
      _seed(db, status: 'active', expiresIn: const Duration(days: 5));
      expect(subscriptionReadOnly(db), isFalse);
    });

    test('🔴 active بانتهاءٍ مضى ⇒ قراءةٌ فقط (الحالةُ لا تكفي وحدَها)', () {
      // الخادمُ يفحص الشرطَين معاً؛ فلو اكتفى العميلُ بالحالة لبقي يكتب
      // بعد الانتهاء فترفضه السحابةُ ⇒ تباينٌ صامت.
      _seed(db, status: 'active', expiresIn: -const Duration(days: 1));
      expect(subscriptionReadOnly(db), isTrue);
    });

    test('trial حيٌّ يكتب، وtrial منتهٍ لا', () {
      _seed(db, status: 'trial', expiresIn: const Duration(days: 2));
      expect(subscriptionReadOnly(db), isFalse);
      _seed(db, status: 'trial', expiresIn: -const Duration(hours: 2));
      expect(subscriptionReadOnly(db), isTrue);
    });

    test('بلا تاريخِ انتهاءٍ ⇒ سارٍ (خطةٌ بلا حدّ)', () {
      _seed(db, status: 'active');
      expect(subscriptionReadOnly(db), isFalse);
    });

    test('بلا تخبئةٍ أو بتخبئةٍ تالفة ⇒ لا حكمَ (البوابةُ تحسم)', () {
      expect(subscriptionReadOnly(db), isFalse, reason: 'قاعدةٌ فارغة');
      db.execute(
        "INSERT OR REPLACE INTO metadata(key, value, updated_at) "
        "VALUES ('license.cache', 'ليست JSON', datetime('now'))",
      );
      expect(subscriptionReadOnly(db), isFalse, reason: 'تخبئةٌ تالفة');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م372/ج — الانتهاءُ يعني كلَّ العيادات قراءةً فقط', () {
    test('🔴 كلُّ العيادات مصدودةٌ — ولو بلا max_clinics إطلاقاً', () {
      // هذا جوهرُ التوحيد: أربعةَ عشرَ موضعاً في الواجهة يسألون
      // `isReadonly(clinic)`. ولو عادت المجموعةُ فارغةً لَما نُفِّذ وضعُ
      // القراءة في أيٍّ منها — والخطةُ المنتهيةُ تأتي عادةً بلا حدود.
      _seed(db, status: 'none', clinics: ['أ', 'ب', 'ج']);
      final a = clinicAccessOf(db);
      expect(a.subscriptionExpired, isTrue);
      expect(a.readonlyClinics, {'أ', 'ب', 'ج'});
      expect(a.isReadonly('ب'), isTrue);
    });

    test('🔴 لا نافذةَ اختيارٍ إلزامية — وإلا حجبٌ بلا مخرج', () {
      // الاختيارُ كتابةٌ (`set_active_clinics`) يرفضها الخادمُ للمنتهي ⇒
      // نافذةٌ لا تُتجاوز = بابٌ مسدود.
      _seed(db, status: 'none', maxClinics: 1, clinics: ['أ', 'ب', 'ج']);
      final a = clinicAccessOf(db);
      expect(a.needsPick, isFalse);
      expect(a.canAddClinic, isFalse);
    });

    test('اشتراكٌ حيٌّ ⇒ السلوكُ القديمُ حرفياً (صفرُ انحدار)', () {
      _seed(db,
          status: 'active',
          expiresIn: const Duration(days: 30),
          maxClinics: 5,
          clinics: ['أ', 'ب', 'ج']);
      final a = clinicAccessOf(db);
      expect(a.subscriptionExpired, isFalse);
      expect(a.readonlyClinics, isEmpty);
      expect(a.needsPick, isFalse);
      expect(a.canAddClinic, isTrue);
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م372/د — الصدُّ في منفذ الكتابة لا في الأزرار', () {
    test('🔴 الإنشاءُ والتعديلُ يُصدَّان', () {
      _seed(db, status: 'none');
      final repo = RecordsRepository(db);
      expect(
        () => repo.upsertLocal({'id': 'r1', 'clinic': 'أ', 'value': 1}),
        throwsA(isA<SubscriptionReadOnlyException>()),
      );
    });

    test('🔴 الإعداداتُ مصدودةٌ أيضاً — وحارسُ العيادة يُعفيها', () {
      // قرارُ المالك: «كلُّ الإعدادات بوضع القراءة». وحارسُ العيادة
      // يُرجع فوراً حين `tableName == 'settings'` ⇒ لولا حارسُ الحساب
      // لبقيت الإعداداتُ قابلةً للكتابة.
      _seed(db, status: 'none');
      expect(
        () => SettingsRepository(db).set('app.config', {'clinics': ['ز']}),
        throwsA(isA<SubscriptionReadOnlyException>()),
      );
    });

    test('🔴 صفٌّ بلا عيادةٍ مصدودٌ أيضاً', () {
      _seed(db, status: 'none');
      expect(
        () => RecordsRepository(db).upsertLocal({'id': 'r2', 'value': 2}),
        throwsA(isA<SubscriptionReadOnlyException>()),
      );
    });

    test('اشتراكٌ حيٌّ ⇒ الكتابةُ تمرّ (شاهدُ قبول)', () {
      _seed(db, status: 'active', expiresIn: const Duration(days: 10));
      final repo = RecordsRepository(db);
      repo.upsertLocal({'id': 'ok1', 'clinic': 'أ', 'value': 3});
      expect(repo.getById('ok1'), isNotNull,
          reason: 'لا نمنع عيادةً دافعةً — وهذا أخطرُ من عدم المنع');
    });

    test('🔴 كتاباتُ المزامنة الواردة تهبط دائماً (upsert الخام)', () {
      // بياناتُ الأجهزة الأخرى تنزل ولو كان الاشتراكُ منتهياً — ومنعُها
      // يعني عيادةً لا ترى ما دفعت لأجله.
      _seed(db, status: 'none');
      final repo = RecordsRepository(db);
      repo.upsert({'id': 'in1', 'clinic': 'أ', 'value': 9, '_hlc': '1:0'});
      expect(repo.getById('in1'), isNotNull);
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م372/هـ — الحذف: مصدودٌ للمتزامن، ومسموحٌ لما لم يغادر الجهاز', () {
    test('🔴 صفٌّ وصل الخادمَ ⇒ الحذفُ مصدود', () {
      _seed(db, status: 'active', expiresIn: const Duration(days: 10));
      final repo = RecordsRepository(db);
      repo.upsertLocal({'id': 'd1', 'clinic': 'أ', 'value': 1});
      db.execute("UPDATE records SET server_seq = 5 WHERE id = 'd1'");
      _seed(db, status: 'none'); // انتهى الآن
      expect(() => repo.delete('d1'),
          throwsA(isA<SubscriptionReadOnlyException>()));
      expect(repo.getById('d1'), isNotNull, reason: 'لم يُمسّ');
    });

    test('صفٌّ لم يصله الخادمُ قط ⇒ تطهيرٌ محليٌّ مسموح', () {
      // استثناءٌ مقصودٌ لا ثغرة: حذفٌ محليٌّ خالصٌ لا يمسّ السحابة، ومنعُه
      // يُعيد عقدةَ «صورٌ معلّقةٌ لا تُحذف ولا خروج» التي حسمها المالك.
      _seed(db, status: 'active', expiresIn: const Duration(days: 10));
      final repo = RecordsRepository(db);
      repo.upsertLocal({'id': 'd2', 'clinic': 'أ', 'value': 1});
      db.execute("UPDATE records SET server_seq = NULL WHERE id = 'd2'");
      _seed(db, status: 'none');
      repo.delete('d2');
      expect(repo.getById('d2'), isNull, reason: 'طُهِّر محلياً');
    });
  });
}

/// م199 — بلاغ المالك: «حسابٌ مهيَّأ على الهاتف (اسم المركز، العيادات،
/// المعالجات ونسبها، المخابر وتركيباتها، الإعدادات والسجلات) — عند تسجيل
/// الدخول لأول مرة من الكمبيوتر يتعامل معه كأنه حساب جديد ويطلب الإعداد من
/// الصفر، ثم تختلف إعدادات الكمبيوتر عن الهاتف».
///
///  **الجذر مقيس، وليس في ويندوز.** لا فرعَ منصّةٍ في مسار الدخول كله،
///  وويندوز ليس إلا أولَ جهازٍ **ثانٍ**؛ إعادةُ تنصيبٍ على الأندرويد تُنتج
///  العطل حرفياً. ثلاثةُ أسبابٍ متراكبة:
///
///   (أ) الحكم `isSetupComplete` **محليٌّ بحت**: علمٌ في `metadata` لا
///       يُزامن + `app.config` المحلي. وعلى جهازٍ نظيف كلاهما فارغ ⇒ «جديد».
///       و«لا أعرف» ليست «جديد».
///
///   (ب) القراءة كانت من `appConfigProvider` **المذكَّر**، ولا يُبطَل إلا
///       برفع `configRevProvider`، والمزامنة لا ترفعه إلا عند دورةٍ **ناجحة
///       تماماً**. فحتى لو نزلت صفوفُ الحساب إلى SQLite، تُقرأ الخريطة
///       الفارغة المخبَّأة.
///
///   (ج) `merged > 0` مع فشلِ الدفع بعده كان يُسقط تبليغَ الواجهة كلَّه
///       (`ok && merged > 0`) — فدمجٌ حقيقيٌّ لا يُرى.
///
///  وما يجعل العطل خطيراً لا مزعجاً فقط: ما يكتبه المستخدم في المعالج
///  **يستبدل** قوائم الحساب (العيادات والمعالجات والمخابر) ويُدفَع للخادم،
///  فتُمحى من الهاتف أيضاً.
library;

import 'dart:convert';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/settings/config_rows.dart';
import 'package:dental_clinic_flutter/data/repositories/settings_repository.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart'
    show getMetaValue, setMetaValue;
import 'package:dental_clinic_flutter/features/auth/onboarding_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// يزرع صفوف إعداداتٍ كما تصل من المزامنة (أوراقٌ وعناصرُ قوائم) — أي بلا
/// المرور بـ`set('app.config')`، تماماً كما يفعل الدمج على جهازٍ ثانٍ.
void _seedCfgRow(LocalDb db, String id, Object? value, {bool dead = false}) {
  db.execute(
    'INSERT OR REPLACE INTO settings'
    '(id, value, updated_at, _mod, _hlc, _dirty, _deleted) '
    "VALUES (?, ?, datetime('now'), ?, ?, 0, ?)",
    [
      id,
      jsonEncode({'v': value}),
      DateTime.now().millisecondsSinceEpoch,
      db.hlc.tick(db.deviceId),
      dead ? 1 : 0,
    ],
  );
}

/// حسابٌ مهيَّأ كما يبدو على الهاتف: مركزٌ وخمسُ عيادات ومعالجاتٌ بنسبها
/// ومخابرُ بتركيباتها.
void _seedConfiguredAccount(LocalDb db) {
  _seedCfgRow(db, 'cfg:s:centerName', 'مركز الدكتور عبدالكريم');
  const clinics = ['المركزية', 'الفرع الثاني', 'الميدان', 'الزهراء', 'النور'];
  for (final c in clinics) {
    _seedCfgRow(db, '${kCfgItemPrefix}clinics:${encSeg(c)}', c);
  }
  for (final sv in ['حشو عصب أمامي', 'حشو عصب خلفي', 'تنظيف']) {
    _seedCfgRow(db, '${kCfgItemPrefix}services:${encSeg(sv)}', sv);
  }
  _seedCfgRow(db, 'cfg:s:servicePrices.تنظيف', 15000);
  for (final lab in ['مختبر الشام', 'مختبر النور']) {
    _seedCfgRow(db, '${kCfgItemPrefix}labs:${encSeg(lab)}', lab);
  }
  _seedCfgRow(db, 'cfg:s:labTypesByLab.مختبر الشام.زيركون', 40000);
}

void main() {
  late LocalDb db;
  setUp(() => db = LocalDb.open(':memory:'));
  tearDown(() => db.close());

  group('م199/١ — الجهاز الثاني: الحقيقة تُقرأ طازجةً من القاعدة', () {
    test('صفوفٌ وصلت من المزامنة ⇒ التركيب يرى الحساب مهيَّأً', () {
      _seedConfiguredAccount(db);
      final settings = SettingsRepository(db);
      final cfg = settings.get('app.config') as Map<String, Object?>;

      expect(cfg['centerName'], 'مركز الدكتور عبدالكريم');
      expect((cfg['clinics'] as List).length, 5,
          reason: 'الخمسُ كلُّها — لا واحدةَ يكتبها المستخدم من جديد');
      expect((cfg['services'] as List).length, 3);
      expect((cfg['labs'] as List).length, 2);
      expect(isAccountConfigured(cfg), isTrue);
      // ولا علمَ محليّ على هذا الجهاز — وهذا هو بيتُ القصيد:
      expect(isSetupFlagSet(db, 'uid-1'), isFalse);
      // ومع ذلك الحكم «مكتمل» لأن البيانات نفسها تشهد.
      expect(isSetupComplete(db, 'uid-1', cfg), isTrue,
          reason: 'الحكم على الحقيقة لا على علمٍ محليٍّ لا يُزامن');
    });

    test('العطل حرفياً: حسابٌ فارغ محلياً بلا صفوف ⇒ «جديد» بحق', () {
      final settings = SettingsRepository(db);
      expect(settings.get('app.config'), isNull);
      expect(isSetupComplete(db, 'uid-1', null), isFalse);
    });

    test('اسمٌ افتراضي أو بلا عيادات ⇒ ليس مهيَّأً', () {
      expect(
        isAccountConfigured({'centerName': 'DENTSHINE', 'clinics': ['أ']}),
        isFalse,
        reason: 'الافتراضي ليس تهيئة',
      );
      expect(
        isAccountConfigured(
            {'centerName': 'طب الأسنان الرقمي', 'clinics': ['أ']}),
        isFalse,
      );
      expect(
        isAccountConfigured({'centerName': 'مركزي', 'clinics': <String>[]}),
        isFalse,
        reason: 'مركزٌ بلا عيادةٍ ليس حساباً صالحاً للعمل',
      );
      expect(
        isAccountConfigured({'centerName': 'مركزي', 'clinics': ['أ']}),
        isTrue,
      );
    });

    test('معالجٌ انقطع (setupStep=1) ⇒ يُستأنف ولا يُعدّ مكتملاً', () {
      _seedConfiguredAccount(db);
      _seedCfgRow(db, 'cfg:s:$kSetupStepKey', 1);
      final cfg =
          SettingsRepository(db).get('app.config') as Map<String, Object?>;
      expect(setupInProgress(cfg), isTrue);
      expect(isSetupComplete(db, 'uid-1', cfg), isFalse);
      expect(setupResumeStep(cfg), 1);
    });

    test('معالجٌ خُتم (setupStep=3) ⇒ مكتمل', () {
      _seedConfiguredAccount(db);
      _seedCfgRow(db, 'cfg:s:$kSetupStepKey', 3);
      final cfg =
          SettingsRepository(db).get('app.config') as Map<String, Object?>;
      expect(setupInProgress(cfg), isFalse);
      expect(isSetupComplete(db, 'uid-1', cfg), isTrue);
    });
  });

  group('م199/٢ — الاتجاه المعاكس والتعديل من الجهاز الآخر', () {
    test('حسابٌ أُنشئ على الكمبيوتر يُقرأ كاملاً على الهاتف', () {
      // نفس البذر (المزامنة لا تفرّق بين المنصّتين) — والتماثل هو المطلوب.
      _seedConfiguredAccount(db);
      final a =
          SettingsRepository(db).get('app.config') as Map<String, Object?>;
      // جهازٌ ثانٍ بقاعدةٍ أخرى ونفس الصفوف يجب أن يرى الشيءَ نفسه.
      final db2 = LocalDb.open(':memory:');
      addTearDown(db2.close);
      _seedConfiguredAccount(db2);
      final b =
          SettingsRepository(db2).get('app.config') as Map<String, Object?>;
      expect(b['centerName'], a['centerName']);
      expect((b['clinics'] as List).length, (a['clinics'] as List).length);
      expect((b['labs'] as List).length, (a['labs'] as List).length);
    });

    test('حذفُ عيادةٍ من جهازٍ (شاهدةُ قبر) يسري على الآخر', () {
      _seedConfiguredAccount(db);
      final settings = SettingsRepository(db);
      expect(
        ((settings.get('app.config') as Map)['clinics'] as List).length,
        5,
      );
      // شاهدةُ قبرٍ وصلت من الجهاز الآخر.
      _seedCfgRow(db, '${kCfgItemPrefix}clinics:${encSeg('النور')}', 'النور',
          dead: true);
      final after = settings.get('app.config') as Map<String, Object?>;
      expect((after['clinics'] as List).length, 4);
      expect((after['clinics'] as List).contains('النور'), isFalse);
      // ويبقى الحساب مهيَّأً — الحذفُ الجزئي لا يُرجعه «جديداً».
      expect(isAccountConfigured(after), isTrue);
    });

    test('إضافةُ معالجةٍ ونسبةٍ من جهازٍ آخر تظهر بلا لمس الباقي', () {
      _seedConfiguredAccount(db);
      final settings = SettingsRepository(db);
      _seedCfgRow(
          db, '${kCfgItemPrefix}services:${encSeg('تبييض')}', 'تبييض');
      _seedCfgRow(db, 'cfg:s:servicePrices.تبييض', 30000);
      final cfg = settings.get('app.config') as Map<String, Object?>;
      expect((cfg['services'] as List).contains('تبييض'), isTrue);
      expect((cfg['servicePrices'] as Map)['تبييض'], 30000);
      expect((cfg['servicePrices'] as Map)['تنظيف'], 15000,
          reason: 'ما لم يُلمس لا يتغيّر');
      expect((cfg['clinics'] as List).length, 5);
    });
  });

  group('م199/٣ — تصفير مؤشر السحب كان يستهدف الجدول الخطأ', () {
    test('المؤشر يسكن sync_meta لا metadata', () {
      setMetaValue(db, 'sync.cursor.txid', '4321');
      expect('${getMetaValue(db, 'sync.cursor.txid')}', '4321');
      // الجدول الآخر لا يعرفه إطلاقاً — وهو ما كان الحذفُ يستهدفه.
      final inMetadata = db.queryFirst(
        "SELECT value FROM metadata WHERE key = 'sync.cursor.txid'",
      );
      expect(inMetadata, isNull);
    });

    test('healOwnershipAtBoot يصفّر المؤشر فعلاً (كان لا يفعل شيئاً)', () {
      setMetaValue(db, 'sync.cursor.txid', '99999');
      db.setOwnerUid('uid-1');
      healOwnershipAtBoot(db, 'uid-1', cloud: true);
      expect(getMetaValue(db, 'sync.cursor.txid'), isNull,
          reason: 'بلا هذا التصفير لا يُسحب تاريخُ الحساب أبداً');
    });

    test('بلا سحابة لا يُمَس المؤشر', () {
      setMetaValue(db, 'sync.cursor.txid', '77');
      healOwnershipAtBoot(db, 'uid-1', cloud: false);
      expect('${getMetaValue(db, 'sync.cursor.txid')}', '77');
    });
  });
}

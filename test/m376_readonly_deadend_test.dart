/// اختبارات م376 — إغلاقُ الطريق المسدود في وضع القراءة.
///
///  ## البلاغُ وجذرُه (مقيسٌ لا مُستنتَج)
///
///  م372 جعلت [ClinicAccess.readonlyClinics] تعيد **كلَّ** العيادات عند
///  انتهاء الاشتراك — وهي الحيلةُ التي استنفرت حرّاسَ م212 كلَّها آلياً على
///  المنصّتين بلا سطرٍ جديدٍ في كلِّ شاشة. لكنّها **خلقت حالةً لم تكن ممكنةً
///  قبلها**: شاشتا المواعيد تبنيان قائمةَ عيادات النموذج بترشيح المحميّةِ
///  من الكلّ ⇒ عند الانتهاء تصير القائمةُ **فارغة**. وقبل م372 كان الحدُّ
///  يُبقي عيادةً قابلةً للكتابة دائماً، فالحالةُ الفارغةُ لم تُختبر قطّ.
///
///  والنتيجةُ المقيسة:
///   • **المكتب** — حقلُ العيادة يُرسم في فرعَي `length > 1` و`length == 1`
///     فقط ⇒ عند الصفر **لا يُرسم حقلٌ إطلاقاً**، ثمّ يرفض التحقّقُ الحفظَ
///     بـ«⚠ اختر العيادة أولاً — لا حجز بدون عيادة».
///   • **الهاتف** — يعرض شرطةً `—` ثمّ يرفض الحفظَ كذلك.
///  في الحالتين: نموذجٌ يُفتح ولا يُغلق بنتيجة، **بلا أن يُقال للطبيب لماذا
///  ولا ما العمل**. وهذا «حجبٌ بلا مخرج» — وقاعدةُ المالك تمنعه.
///
///  ## ما تحرسه هذه الملفّة
///   أ) **الجذرَ نفسَه** سلوكياً: انتهاءٌ ⇒ قائمةُ الكتابة فارغةٌ فعلاً.
///   ب) أنّ الفحصَ الاستباقيَّ يسبق حارسَ م212 في **الشاشتين معاً** (م240).
///   ج) مداخلَ رئيسية المكتب الأربعة التي كانت تُصدّ **بصمت**.
///   د) شاهدَ قبول: اشتراكٌ حيٌّ ⇒ لا شيءَ من هذا يقع.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/license/clinic_access.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:flutter_test/flutter_test.dart';

/// 🔴 تواريخُ **مشتقّةٌ من الساعة** لا مثبَّتة (قنابلُ التاريخ).
void _seedLicense(
  LocalDb db, {
  required String status,
  Duration? expiresIn,
  int? maxClinics,
}) {
  db.execute(
    "INSERT OR REPLACE INTO metadata(key, value, updated_at) "
    "VALUES ('license.cache', ?, datetime('now'))",
    [
      jsonEncode({
        'enforce': true,
        'status': status,
        if (expiresIn != null)
          'expires_at': DateTime.now().add(expiresIn).toIso8601String(),
        'features': <String, Object?>{'max_clinics': ?maxClinics},
      })
    ],
  );
}

/// عيادتان — أبسطُ حالةٍ يظهر فيها الفرقُ بين «الحدّ» و«الانتهاء».
const kClinics = ['عيادة المركز', 'عيادة الفرع'];

void main() {
  late LocalDb db;
  late Repositories repos;

  setUp(() {
    db = LocalDb.open(':memory:');
    repos = Repositories(db);
  });
  tearDown(() => db.db.close());

  /// يزرع عيادتَين **قبل** الانتهاء (فالكتابةُ بعده مصدودةٌ بحقّ).
  void seedTwoClinics() {
    _seedLicense(db, status: 'active', expiresIn: const Duration(days: 30));
    repos.settings.set('app.config', const {'clinics': kClinics});
  }

  /// القائمةُ التي تبنيها الشاشتان **حرفياً**:
  /// ```dart
  /// final roSet = ref.read(readonlyClinicsProvider);
  /// [for (final c in clinicsOf(cfg)) if (!roSet.contains(c.trim())) c]
  /// ```
  ///
  /// 🔴 والمصدرُ **قائمةُ الإعدادات** لا [ClinicAccess.allClinics]: فحسابٌ
  /// سليمٌ بلا حدٍّ يرتدّ من `clinicAccessOf` مبكّراً بـ`allClinics: []`
  /// (تحسينٌ مقصود — لا حاجةَ لقراءة الإعدادات حين لا حدَّ ولا انتهاء).
  /// وقد بنيتُ أوّلَ نسختي على `allClinics` فسقط شاهدُ القبول — وكان
  /// **ادّعائي** الخطأَ لا الكود.
  List<String> formClinicsOf(List<String> configClinics, ClinicAccess a) {
    final ro = a.readonlyClinics;
    return [
      for (final c in configClinics)
        if (!ro.contains(c.trim())) c,
    ];
  }

  // ══════════════════════════════════════════════════════════════════════
  group('م376/أ — الجذر: الانتهاءُ يُفرغ قائمةَ عيادات النموذج', () {
    test('🔴 منتهٍ ⇒ كلُّ العيادات محميّةٌ ⇒ قائمةُ النموذج **فارغة**', () {
      seedTwoClinics();
      _seedLicense(db, status: 'none'); // انتهى الآن

      final a = clinicAccessOf(db);
      expect(a.allClinics, hasLength(2), reason: 'العيادتان ما زالتا معروفتَين');
      expect(a.readonlyClinics, hasLength(2),
          reason: 'م372: الانتهاءُ يحمي الكلَّ — وهذا مقصود');
      expect(formClinicsOf(kClinics, a), isEmpty,
          reason: '🔴 هذه بعينها هي الحالةُ التي تفتح نموذجاً بلا حقلِ '
              'عيادةٍ ثم ترفض حفظَه: مسدودٌ بلا مخرج');
    });

    test('اشتراكٌ حيٌّ ⇒ القائمةُ كاملة (شاهدُ قبول)', () {
      seedTwoClinics();
      final a = clinicAccessOf(db);
      expect(a.readonlyClinics, isEmpty);
      expect(formClinicsOf(kClinics, a), hasLength(2),
          reason: 'لا نمنع عيادةً دافعةً — وهذا أخطرُ من عدم المنع');
    });

    test('فوق حدِّ الخطة (لا انتهاء) ⇒ تبقى واحدةٌ قابلةً للكتابة', () {
      // الفرقُ الجوهريُّ الذي جعل الحالةَ الفارغةَ جديدةً: الحدُّ يُبقي
      // دائماً هدفاً واحداً على الأقل، فلم يُصادَف المسدودُ قبل م372.
      _seedLicense(db, status: 'active',
          expiresIn: const Duration(days: 30), maxClinics: 1);
      repos.settings.set('app.config', const {'clinics': kClinics});
      final a = clinicAccessOf(db);
      expect(a.overLimit, isTrue);
      expect(formClinicsOf(kClinics, a), isNotEmpty,
          reason: 'الحدُّ يُبقي هدفاً — والانتهاءُ لا يُبقي شيئاً');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م376/ب — 🔴 م240: الفحصُ الاستباقيُّ في الشاشتين معاً', () {
    // 🔴 التعليقاتُ تُنزع قبل الفحص — التعليقُ العربيُّ يذكر المعرّفَ حرفياً،
    // فبقاؤه يجعل الحارسَ ينجح على ملفٍّ نُزع منه الفحصُ فعلاً (درسُ المشروع).
    String liveSource(String path) => File(path)
        .readAsLinesSync()
        .where((l) {
          final t = l.trimLeft();
          return !t.startsWith('//') && !t.startsWith('///');
        })
        .join('\n');

    /// جسمُ الدالّة [fn] بدءاً من **تعريفها** لا من أوّل ظهورٍ لاسمها.
    ///
    /// 🔴 أوّلُ ظهورٍ هو غالباً **موضعُ النداء** (`onPressed: () => _x()`)،
    /// وفحصُه يجعل الحارسَ يسقط دائماً — وقع ذلك حرفياً في م373.
    String bodyOf(String src, String fn, String file) {
      final i = src.indexOf(fn);
      expect(i, isNot(-1), reason: '$file: لم أجد تعريفَ $fn');
      return src.substring(i, (i + 1400).clamp(0, src.length));
    }

    test('🔴 المكتب: _openForm يفحص وضعَ القراءة قبل حارسِ العيادات', () {
      const f = 'lib/features/desktop/screens/appointments_desktop.dart';
      final body = bodyOf(liveSource(f), 'Future<void> _openForm(', f);
      final iSubs = body.indexOf('blockedByReadOnly');
      final iClinic = body.indexOf('readonlyClinicsProvider');
      expect(iSubs, isNot(-1),
          reason: '🔴 بلا فحصٍ استباقيّ: يُفتح النموذجُ بلا حقلِ عيادةٍ ثم '
              'يُرفض الحفظُ — مسدودٌ بلا مخرج');
      expect(iClinic, isNot(-1), reason: 'حارسُ م212 يجب أن يبقى');
      expect(iSubs, lessThan(iClinic),
          reason: '🔴 الترتيبُ حكمٌ لا زينة: انتهاءُ الاشتراك يشمل الحسابَ '
              'كلَّه، فإخبارُ الطبيب عن «عيادةٍ محميّة» وكلُّها مصدودةٌ '
              'يعطيه مخرجاً خاطئاً («راجع المزوّد») بدل الصحيح («جدِّد»).');
    });

    test('🔴 الهاتف: _openWizard يفحصه كذلك وبالترتيب نفسِه (توأم)', () {
      const f = 'lib/features/appointments/appointments_tab.dart';
      final body = bodyOf(liveSource(f), 'void _openWizard(', f);
      final iSubs = body.indexOf('blockedByReadOnly');
      final iClinic = body.indexOf('readonlyClinicsProvider');
      expect(iSubs, isNot(-1),
          reason: '🔴 قاعدةُ المنصّتين: إصلاحُ المكتب وحدَه يترك نصفَ '
              'المستخدمين في المسدود');
      expect(iSubs, lessThan(iClinic));
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م376/ج — رئيسيةُ المكتب: ما كان يُصدّ بصمتٍ صار يشرح', () {
    String liveSource(String path) => File(path)
        .readAsLinesSync()
        .where((l) {
          final t = l.trimLeft();
          return !t.startsWith('//') && !t.startsWith('///');
        })
        .join('\n');

    test('🔴 حذفُ صفٍّ وحذفُ التحاليل محروسان قبل أيِّ تأكيد', () {
      const f = 'lib/features/desktop/screens/home_desktop.dart';
      final src = liveSource(f);
      for (final fn in [
        'Future<void> _deleteRow(',
        'Future<void> _deleteRowAnalyses(',
      ]) {
        final i = src.indexOf(fn);
        expect(i, isNot(-1), reason: '$f: لم أجد $fn');
        expect(src.substring(i, (i + 700).clamp(0, src.length)),
            contains('blockedByReadOnly'),
            reason: '🔴 $fn بلا فحص: يُطلب من الطبيب تأكيدُ حذفٍ (وتوقيعُ '
                'مسؤولٍ أحياناً) ثمّ لا يحدث شيءٌ ولا يُقال لماذا.');
      }
    });

    test('🔴 وسمُ الصفوف محروسٌ في موضعَيه — فهو كتابةٌ تُزامَن', () {
      // الوسمُ يكتب `app.config` **كاملاً** عبر مستودع الإعدادات: ليس
      // تفضيلَ عرضٍ محلياً، فلا يجوز استثناؤه من المنع — بل يُشرح.
      const f = 'lib/features/desktop/screens/home_desktop.dart';
      final src = liveSource(f);
      for (final call in ['setRowTags(ref', 'setRowTag(ref']) {
        final i = src.indexOf(call);
        expect(i, isNot(-1), reason: '$f: لم أجد نداءَ $call');
        expect(src.substring((i - 260).clamp(0, src.length), i),
            contains('blockedByReadOnly'),
            reason: '🔴 $call بلا فحص: يُختار اللونُ فلا يتلوّن الصفُّ '
                'ولا يُقال لماذا.');
      }
    });
  });
}

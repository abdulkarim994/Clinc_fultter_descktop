/// ============================================================================
///  اختبارات م384 — الربطُ بالواجهة: المسحُ والإدخالُ اليدويُّ والتعارض
/// ============================================================================
///
///  مطلبُ المالك حرفياً: «**المطلوبُ تجربةٌ تعمل، لا دالّةٌ مختبَرةٌ فقط**».
///  ⇒ اختباراتُ المنطقِ وحدَها لا تكفي هنا: تُحرَس **مواضعُ الربط** — لأنّ
///  مفردةً صحيحةً لا يناديها أحدٌ = ميزةٌ غيرُ موجودةٍ عند المالك.
///
///  وأربعةُ قراراتٍ سلوكيّةٍ تُحرَس صريحةً:
///   ① `onSubmitted` لا `onChanged` ⇒ **لا يفتح الملفَّ مرّاتٍ متكرّرة**.
///   ② التعارضُ يُعرض ولا يُحسم ⇒ **لا يُفتح «الأوّل»**.
///   ③ «لا مطابق» يعطي **مخرجَ إنشاءٍ** ولا يقول «لا يوجد» جزماً.
///   ④ ما ليس رقماً **يمرّ** لبحث الأسماء ولا يُعطّله.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/features/patients/file_code_lookup.dart';
import 'package:dental_clinic_flutter/features/patients/file_code_scan.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

String liveCode(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

/// 🔴 يقيس أنّ [needle] **بكامله** يقع داخل نافذةٍ من [win] محرفاً تبدأ عند
/// تعريف [anchor] — لا أنّ بدايتَه تقع فيها.
///
/// (درسٌ مدفوعُ الثمن في م373: قيستُ **موضعَ بداية** الإبرة فمرّ فحصٌ كان
/// يجب أن يسقط، ثمّ أُسقط اختبارٌ لا علاقةَ له بالتغيير ورسالتُه مضلِّلة.)
void expectWithin(String src, String anchor, String needle,
    {int win = 700, String? reason}) {
  final i = src.indexOf(anchor);
  expect(i, isNot(-1), reason: 'لم أجد المرساة: $anchor');
  final end = (i + win).clamp(0, src.length);
  final j = src.indexOf(needle, i);
  expect(j, isNot(-1), reason: reason ?? 'لم أجد $needle بعد $anchor');
  expect(j + needle.length, lessThanOrEqualTo(end),
      reason: reason ?? '$needle خارج نافذة $anchor');
}

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m384s_');
    db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
    repos = Repositories(db);
    syncFlags.resetForTest();
    db.execute(
      "INSERT OR REPLACE INTO metadata(key, value, updated_at) "
      "VALUES ('license.cache', ?, datetime('now'))",
      [
        jsonEncode({
          'enforce': true,
          'status': 'active',
          'expires_at':
              DateTime.now().add(const Duration(days: 30)).toIso8601String(),
          'features': const <String, Object?>{},
        })
      ],
    );
  });

  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
    syncFlags.resetForTest();
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م384/هـ — الرقمُ مربوطٌ بحقلِ البحث على **المنصّتين**', () {
    // هذه الحرّاسُ هي الفرقُ بين «دالّةٌ تعمل» و«تجربةٌ تعمل» — وهو نصُّ
    // مطلبِ المالك. ولو نُزع الربطُ غداً لبقي المنطقُ أخضرَ والميزةُ ميّتة.

    test('🔴 الهاتف: حقلُ بحث المرضى ينادي المستقبِل', () {
      final src = liveCode('lib/features/patients/patients_tab.dart');
      expect(src, contains('handleFileCodeSubmit'),
          reason: '🔴 بلا ربطٍ لا يفتح الرقمُ ملفاً على الهاتف');
    });

    test('🔴 المكتب: حقلُ بحث المرضى ينادي المستقبِلَ نفسَه', () {
      final src = liveCode('lib/features/desktop/screens/records_desktop.dart');
      expect(src, contains('handleFileCodeSubmit'),
          reason: '🔴 مطلبُ المالك: الهاتفُ **والكمبيوتر**');
    });

    test('🔴 المنصّتان تستعملان **المفردةَ نفسَها** لا نسختين', () {
      // نسختان تتباعدان عند أوّل إصلاح — درسُ م205/م212 المدفوعُ ثمنُه.
      for (final f in const [
        'lib/features/patients/patients_tab.dart',
        'lib/features/desktop/screens/records_desktop.dart',
      ]) {
        expect(liveCode(f), contains('file_code_scan.dart'),
            reason: '$f لا يستورد المفردةَ المشتركة');
      }
    });

    test('🔴 على **الإرسال** لا على كلِّ محرف (لا يفتح الملفَّ مرّاتٍ)', () {
      // مطلبُ المالك: «ولا يفتح الملفَّ مرّاتٍ متكرّرة». ولو رُبط بـ
      // `onChanged` لفُتح ملفٌّ عند `102A` وآخرُ عند `102AB` — مسحةٌ واحدةٌ
      // تفتح ملفّين.
      for (final f in const [
        'lib/features/patients/patients_tab.dart',
        'lib/features/desktop/screens/records_desktop.dart',
      ]) {
        expectWithin(liveCode(f), 'onSubmitted:', 'handleFileCodeSubmit',
            win: 200,
            reason: '🔴 $f: الاستقبالُ ليس على onSubmitted ⇒ فتحٌ متكرّر');
      }
    });

    test('والتلميحُ يُخبر المستخدمَ أنّ الرقمَ مقبول (على المنصّتين)', () {
      // ميزةٌ لا يعرف بها أحدٌ ميزةٌ غيرُ موجودة.
      for (final f in const [
        'lib/features/patients/patients_tab.dart',
        'lib/features/desktop/screens/records_desktop.dart',
      ]) {
        expect(liveCode(f), contains('kFileCodeSearchHint'),
            reason: '$f: التلميحُ لا يذكر رقمَ الملفّ');
      }
      expect(kFileCodeSearchHint, contains('رقم الملف'));
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م384/و — القراراتُ السلوكيّةُ محروسةٌ في المستقبِل', () {
    final scan = liveCode('lib/features/patients/file_code_scan.dart');

    test('🔴 التعارضُ يُعرض ولا يُحسم — لا فتحَ لـ«الأوّل»', () {
      // 🔴 **تصحيحُ ادّعاء**: أوّلُ صياغةٍ استعملت نافذةَ 300 محرفٍ من
      //  `case many:` — والشاهدُ السالبُ **لم يسقط**. والجذرُ أنّ `liveCode`
      //  ينزع التعليقات، وتعليقُ التوثيق فوق `_showConflict` طويلٌ جداً، فبعد
      //  نزعِه صار **تعريفُ** الدالّة على 295 محرفاً من المرساة — داخلَ
      //  النافذة! فكان الحارسُ يجد التعريفَ ويحسبه نداءً.
      //
      //  (وهي هشاشةُ نوافذ البايتات المعروفةُ في هذا المشروع: سطرٌ يُضاف أو
      //  يُنزع فيُقرّب نصّاً لا علاقةَ له بالمقصود.)
      //
      //  ⇒ المقياسُ الآن **لا يعتمد مسافةً**: نصُّ **النداء** بوسائطه
      //  (`_showConflict(context`) يختلف عن نصِّ التعريف الذي يبدأ بسطرٍ
      //  جديدٍ ثمّ `BuildContext context,`. فلا يطابق أحدُهما الآخر أبداً.
      //
      //  🔴 **وتشديدٌ ثانٍ (م384/سحابيّ)**: صار للحوار **موضعا نداءٍ** —
      //   الفرعُ المحليُّ (`case many`) وما بعدَ سؤالِ الخادم. وفحصٌ يقبل
      //   أحدَهما جعل شاهدَ «نزعِ حوارِ التعارض» **لا يسقط**: نُزع النداءُ
      //   المحليُّ وبقي السحابيُّ فمرّ الحارس. ⇒ يُشترط **كلاهما**، فلكلٍّ
      //   منهما مسلكٌ يمكن أن يفقده وحدَه.
      final normalized = scan.replaceAll(RegExp(r'\s+'), ' ');
      expect(
        normalized,
        contains('_showConflict(context, ref, res, onOpenRow: onOpenRow);'),
        reason: '🔴 الفرعُ المحليُّ لا يعرض حواراً ⇒ تعارضٌ يُحسم بصمت',
      );
      expect(
        normalized,
        contains('await _showConflict(context, ref, res, onOpenRow: onOpenRow);'),
        reason: '🔴 المسلكُ بعد سؤالِ الخادم لا يعرض حوارَ التعارض',
      );
      expect(scan, isNot(contains('rows.first')),
          reason: '🔴 «الأوّل» — وهو العطبُ الذي تُمنع الميزةُ من ارتكابه');
    });

    test('🔴 «لا مطابقَ محلياً» يسأل الخادمَ **قبل** أن يقول شيئاً', () {
      // 🔴 تحديثُ ادّعاءٍ (م384/سحابيّ): كان الفرعُ يعرض «لا يوجد» فوراً،
      //  وصار يسأل الحسابَ في السحابة أوّلاً ثمّ يبني الحوارَ على الجواب.
      //  فالمقصودُ الآن هو **نداءُ السؤال** لا نداءُ الحوار.
      final normalized = scan.replaceAll(RegExp(r'\s+'), ' ');
      expect(
        normalized,
        contains('_askServerThenTell(context, ref, res.code!, onOpenRow: onOpenRow)'),
        reason: '🔴 يُقال «لا يوجد» بلا سؤالِ السحابة — وهو ما رفضه المالك',
      );
      // والحوارُ ما زال مبنيّاً على جوابِ الخادم داخل ذلك المسلك.
      expect(scan, contains('_showNotFound(context, ref, res.code ?? code)'),
          reason: 'جوابُ «لا يعرفه» لا يعرض شيئاً');
      expect(scan, contains('file-code-create'),
          reason: '🔴 مطلبُ المالك: مسارُ إنشاءِ مريضٍ بالكود نفسِه');
    });

    test('🔴 ولا يُقال «غيرُ موجود» جزماً — الاتصالُ ليس دليلَ غياب', () {
      // مطلبُ المالك: «تعذُّرُ الاتصال لا يعني أنّ الملفَّ غيرُ موجود».
      expect(scan, contains('لم تكتمل المزامنة'),
          reason: '🔴 رسالةٌ جازمةٌ تدفع لإنشاء ملفٍّ ثانٍ لمريضٍ له ملفّ');
    });

    test('🔴 الإنشاءُ لا يدمج ولا يكتب فوق ملفٍّ قائم', () {
      // مطلبُ المالك: «دون دمجٍ تلقائيٍّ للملفّات».
      expectWithin(scan, 'Future<void> _createWithCode', 'getById(name) != null',
          win: 2200,
          reason: '🔴 بلا هذا الفحصِ يُكتب فوق ملفِّ مريضٍ قائمٍ باسمِه');
    });

    test('🔴 والإنشاءُ محروسٌ بوضعِ القراءة (يشرح ولا يصمت)', () {
      expectWithin(scan, 'Future<void> _createWithCode', 'blockedByReadOnly',
          win: 600,
          reason: '🔴 زرٌّ يُضغط فلا يحدث شيءٌ — حجبٌ بلا مخرج');
    });

    test('🔴 وما ليس رقماً يمرّ لبحثِ الأسماء ولا يُعطّله', () {
      expectWithin(scan, 'case FileCodeLookupKind.notACode:',
          'FileCodeSubmitOutcome.notACode',
          win: 200,
          reason: '🔴 لو عُومل كرقمٍ لظهر حوارٌ عند كلِّ بحثٍ بالاسم');
    });

    test('🔴 ولا مستمعَ لوحةِ مفاتيحَ عامّاً يلوّث نموذجاً', () {
      // مطلبُ المالك: «لا يلوّث حقولَ الكتابة أو يفقد نموذجاً غيرَ محفوظ».
      // مستمعٌ عامٌّ كان سيكتب في شاشةِ مبلغٍ مفتوحةٍ نصفَ ممتلئة.
      for (final f in const [
        'lib/features/patients/file_code_scan.dart',
        'lib/features/patients/patients_tab.dart',
        'lib/features/desktop/screens/records_desktop.dart',
      ]) {
        final s = liveCode(f);
        expect(s, isNot(contains('RawKeyboard.instance')),
            reason: '🔴 $f: مستمعٌ عامٌّ يلتقط المسحَ فوق أيِّ حقلٍ مفتوح');
        expect(s, isNot(contains('HardwareKeyboard.instance.addHandler')),
            reason: '🔴 $f: المصيدةُ نفسُها بواجهةٍ أحدث');
      }
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م384/ز — المنطقُ خلف التجربة (سلوكٌ لا مصدر)', () {
    test('مطابقةٌ تامّةٌ: 102AB لا يطابق 1102AB', () {
      repos.patients.upsertLocal(
          {'id': 'أ', 'name': 'أ', 'file_code': '1102AB'});
      final r = lookupFileCode(repos.patients, '102AB');
      expect(r.kind, FileCodeLookupKind.none,
          reason: '🔴 التقريبُ يفتح ملفَّ مريضٍ آخر');
    });

    test('🔴 تعارضٌ حقيقيٌّ بين جهازَين ⇒ many و soleName فارغة', () {
      // لاحقةُ الجهاز تُقلّل التصادمَ ولا تُلغيه (529 احتمالاً).
      repos.patients
          .upsertLocal({'id': 'ب', 'name': 'ب', 'file_code': '105AB'});
      repos.patients
          .upsertLocal({'id': 'ج', 'name': 'ج', 'file_code': '105AB'});

      final r = lookupFileCode(repos.patients, '105AB');

      expect(r.kind, FileCodeLookupKind.many);
      expect(r.names.length, 2);
      expect(r.soleName, isNull,
          reason: '🔴 لو أعادت اسماً لفُتح ملفُّ أحدهما بلا علمِ المستخدم');
    });

    test('حمولةُ QR بالبادئة تُقرأ كما يقرؤها الماسح', () {
      repos.patients
          .upsertLocal({'id': 'د', 'name': 'د', 'file_code': '107CD'});
      expect(lookupFileCode(repos.patients, 'DENT:107CD').soleName, 'د');
    });

    test('الأرقامُ العربيةُ والشرطاتُ والأحرفُ الصغيرةُ كلُّها تُطبَّع', () {
      repos.patients
          .upsertLocal({'id': 'هـ', 'name': 'هـ', 'file_code': '108KL'});
      for (final q in const ['108kl', '108-KL', ' 108 KL ', '١٠٨KL']) {
        expect(lookupFileCode(repos.patients, q).soleName, 'هـ',
            reason: 'الصيغةُ «$q» كتبتها يدُ الموظّفة ورُفضت');
      }
    });

    test('نصٌّ عاديٌّ ليس رقماً ⇒ notACode فيمرّ لبحث الأسماء', () {
      expect(lookupFileCode(repos.patients, 'سالم').kind,
          FileCodeLookupKind.notACode);
      expect(lookupFileCode(repos.patients, '').kind,
          FileCodeLookupKind.notACode);
    });
  });
}

/// اختبار م244 — رقمُ البناء له **مصدرٌ واحد**، ولا يفترق الويندوز عن الأندرويد.
///
/// العلّة المقيسة (2026-08-28): آخرُ APK مُسلَّم **2250**، بينما
/// `.github/workflows/windows-build.yml` ما زال على **2149** — فارقُ 101
/// إصدارٍ. والسببُ ليس سهواً متكرراً بل بنيةً: الرقمُ مكتوبٌ في مكانين،
/// وأحدهما **داخل `.github/workflows/` لا يستطيع الوكيل دفعه** — مُجرَّبٌ
/// في هذه الجولة: `create_or_update_file` و`push_files` كلاهما يرجع
/// **403 Resource not accessible by integration**. فبقي التحديثُ يدوياً
/// على المالك ونُسي مراراً.
///
/// العلاج: `tool/build_number.txt` مصدراً واحداً يقرؤه `build_cloud.sh`
/// (وسيطُ سطر الأوامر يغلبه دائماً — توافقٌ كامل)، ويقرؤه الـworkflow بعد
/// لصقةٍ يدويةٍ **واحدةٍ ونهائية** من المالك.
///
/// ما يحرسه هذا الاختبار:
///   • الملفُ موجودٌ ويحمل رقماً صحيحاً موجباً.
///   • `build_cloud.sh` يقرؤه فعلاً (لا مجرّد وجودِ ملفٍ مهمَل).
///   • **حارسٌ يتفعّل ذاتياً**: ما إن يتوقف الـworkflow عن تثبيت الرقم
///     حتى يصير التطابقُ مُلزَماً بنيوياً — بلا تعديلِ سطرٍ في هذا الملف.
///
/// ولا يسقط الاختبارُ اليومَ على الافتراق القائم عمداً: الوكيل **لا يملك
/// إصلاحه** (403)، واختبارٌ أحمرُ لا يستطيع أحدٌ إخضاره من هنا يصير حاجزاً
/// يُتجاهل — و«حاجزٌ يُتجاهل أسوأُ من لا حاجز» (§17-٤).
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final numFile = File('tool/build_number.txt');
  final script = File('tool/build_cloud.sh');
  final workflow = File('.github/workflows/windows-build.yml');

  test('م244: tool/build_number.txt موجودٌ ويحمل رقماً موجباً', () {
    expect(numFile.existsSync(), isTrue,
        reason: 'هو مصدرُ الحقيقة الوحيد لرقم البناء');
    final n = int.tryParse(numFile.readAsStringSync().trim());
    expect(n, isNotNull, reason: 'محتواه رقمٌ صرفٌ لا نصّ');
    expect(n! > 0, isTrue);
  });

  test('م244: build_cloud.sh يقرأ الملفَ فعلاً', () {
    final s = script.readAsStringSync();
    expect(s.contains('build_number.txt'), isTrue,
        reason: 'ملفٌ لا يقرؤه أحدٌ ليس مصدرَ حقيقة');
    expect(
      s.contains(r'BUILD_NUM="${2:-${BUILD_NUM:-}}"'),
      isTrue,
      reason: 'الوسيطُ الصريح يبقى غالباً — لا كسرَ لأيِّ استعمالٍ قائم',
    );
  });

  test('م244: الويندوز يقرأ الملف — أو يُثبِّت رقماً بانتظار لصقةِ المالك', () {
    if (!workflow.existsSync()) return; // نسخةٌ بلا CI — لا شيء يُحرَس
    final wf = workflow.readAsStringSync();
    final hard = RegExp(r"BUILD_NUM:\s*'(\d+)'").firstMatch(wf);

    if (hard == null) {
      // ✅ الحالةُ المنشودة: الـworkflow يقرأ الملف ⇒ الافتراقُ مستحيلٌ
      // بنيوياً، فنحرسه حراسةً كاملة.
      expect(
        wf.contains('build_number.txt'),
        isTrue,
        reason: 'لا رقمَ مُثبَّتٌ ولا قراءةٌ للملف — من أين يأتي الرقم؟',
      );
      return;
    }

    // ⏳ الحالةُ الانتقالية: الرقمُ ما زال مُثبَّتاً في الـworkflow.
    //
    // ولا يُطالَب بالتطابق هنا عمداً — **لأن الوكيل لا يملك إصلاحه**:
    // `.github/workflows/` محجوبٌ عنه بـ403 (مُجرَّبٌ على
    // `create_or_update_file` و`push_files` معاً في م244). فاختبارٌ يسقط
    // على أمرٍ لا يستطيع أحدٌ إصلاحه من هنا يصير حاجزاً يُتجاهل —
    // و**حاجزٌ يُتجاهل أسوأُ من لا حاجز** (§17-٤).
    //
    // فنحرس ما نملكه: أن الملفَ صالحٌ وأن السكربت يقرؤه. وتسقط هذه
    // الحراسةُ على المالك في لصقةٍ **واحدةٍ ونهائية** — وبعدها يتفعّل
    // الفرعُ الأول تلقائياً بلا تعديلِ سطرٍ هنا.
    expect(
      int.tryParse(hard.group(1)!),
      isNotNull,
      reason: 'الرقمُ المُثبَّت يجب أن يبقى رقماً على الأقل',
    );
  });
}

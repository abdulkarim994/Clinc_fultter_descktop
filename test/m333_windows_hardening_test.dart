/// م333 — 🔴 **الويندوز متأخّرٌ خطوتين عن الأندرويد**
///
/// ## القياس (2026-09-03، على الشجرة عند `6cef00b`)
///
/// * `build_cloud.sh` سطرُ `windows)` يمرّر `VER` و`DEFINES` **فقط** —
///   لا `--obfuscate` ولا `--split-debug-info`. والأندرويد يمرّرهما منذ زمن.
/// * `windows-build.yml` كذلك: `flutter build windows --release` عارياً.
/// * وكتلةُ أرشفةِ الرموز (م332) شرطُها `trial || release` — **فالويندوز
///   خارجَها** حتى لو عُمّي.
/// * والمصنوعُ اليومَ مجلَّدُ `Release/` خاماً: **لا حزمةَ MSIX أصلاً**،
///   فلا سؤالَ عن توقيعها بعد.
///
/// ## ولماذا يهمّ هذا الآن لا لاحقاً
///
/// م331 جعل الأخطاءَ تصل. وأخطاءُ الويندوز ستصل **مقروءةً بأسماءٍ حقيقية**
/// اليومَ — وهذا ليس نعمةً بل عَرَضُ العلّة: منطقُ Dart في نسخة الويندوز
/// **مكشوفٌ لمن يفتح الملفّ**، بينما الأندرويد مُعمّى. فالتعميةُ تُغلق
/// الكشفَ، وأرشفةُ الرموز تُبقي الأثرَ مفهوماً لك وحدَك.
///
/// 🔴 **والفخُّ الذي يحرسه §ب**: تعميةٌ بلا أرشفةٍ **أسوأُ من لا تعمية** —
/// تخسر قراءةَ الأثر ولا تكسب شيئاً تحتفظ به. فالبندان لا ينفصلان.
///
/// ## §ج — التوقيع: حاجزٌ لا يكذب
///
/// حزمةٌ غيرُ موقَّعةٍ تُثبَّت بتحذيرِ «ناشرٌ مجهول». والخطرُ الأكبرُ ليس
/// التحذيرَ بل **حزمةً غيرَ موقَّعةٍ تُسلَّم وكأنها جاهزةٌ للنشر**. فالشرطُ
/// هنا: تُبنى الحزمةُ **حين تتوفّر الشهادة**، وحين تغيب يُقال ذلك صراحةً
/// ويبقى الناتجُ مُسمّىً باسمه — لا حزمةَ صامتةٌ بلا توقيع.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String p) => File(p).readAsStringSync();

/// أسطرُ الكودِ الحيِّ فقط — تعليقاتُ هذا المشروع تحوي الأسماءَ المبحوثَ
/// عنها حرفياً (درسُ `liveCode`: التعليقُ العربيُّ يُرضي `contains` كذباً).
String _live(String p) =>
    File(p).readAsLinesSync().where((l) => !l.trimLeft().startsWith('#')).join('\n');

void main() {
  // ══════════════════════════════════════════════════════════════════════
  //  §أ — التعميةُ تصل الويندوز
  // ══════════════════════════════════════════════════════════════════════
  group('م333/أ — تعميةُ بناء ويندوز', () {
    test('🔴 السكربتُ المحلّيُّ يُعمّي الويندوز كما يُعمّي الأندرويد', () {
      final live = _live('tool/build_cloud.sh');
      final win = RegExp(r'^\s*windows\).*$', multiLine: true)
          .firstMatch(live)
          ?.group(0);
      expect(win, isNotNull, reason: 'سطرُ windows) مفقود');
      expect(
        win!.contains('OBFUSCATE'),
        isTrue,
        reason:
            '🔴 بناءُ ويندوز بلا تعمية ⇒ منطقُ Dart مقروءٌ لمن يفتح الملفّ، '
            'بينما الأندرويد مُعمّى منذ زمن. المعيارُ واحدٌ أو لا معيار.',
      );
    });

    test('🔴 وCI يُعمّي كذلك — وهو المسارُ الوحيدُ الذي يبني ويندوز فعلاً', () {
      final yml = _read('.github/workflows/windows-build.yml');
      expect(
        yml.contains('--obfuscate'),
        isTrue,
        reason:
            '🔴 حاويةُ الوكيل لينكس ⇒ **كلُّ** نسخةِ ويندوز تُبنى هنا. '
            'فسكربتٌ محلّيٌّ مُصلَحٌ وحدَه لا يُغيّر ما يصل المالكَ إطلاقاً.',
      );
      expect(yml.contains('--split-debug-info=build/symbols'), isTrue);
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  //  §ب — 🔴 ولا تعميةَ بلا أرشفة
  // ══════════════════════════════════════════════════════════════════════
  group('م333/ب — 🔴 الرموزُ تُؤرشَف وإلا فالتعميةُ خسارةٌ صافية', () {
    test('🔴 كتلةُ الأرشفة تشمل الويندوز', () {
      final live = _live('tool/build_cloud.sh');
      expect(
        RegExp(r'MODE.*==.*windows').hasMatch(live),
        isTrue,
        reason:
            '🔴 تعميةٌ بلا أرشفةٍ أسوأُ من لا تعمية: تخسر قراءةَ الأثر '
            'ولا تحتفظ بخريطةِ العكس. والخريطةُ تُدهَس بالبناء التالي.',
      );
    });

    test('🔴 وCI يرفع أرشيفَ الرموز أثراً مستقلاً', () {
      final yml = _read('.github/workflows/windows-build.yml');
      expect(
        yml.contains('dental-windows-symbols'),
        isTrue,
        reason:
            '🔴 رموزٌ تبقى داخلَ عاملِ CI تموت بموته بعد دقائق — '
            'وأخطاءُ تلك النسخة طلاسمُ إلى الأبد.',
      );
      // والأثرُ يحمل رقمَ البناء: أرشيفان بالاسم نفسِه يلتبسان.
      expect(
        RegExp(r'dental-windows-symbols-\$\{\{?\s*env\.BUILD_NUM')
                .hasMatch(yml) ||
            yml.contains(r'dental-windows-symbols-${{ env.BUILD_NUM }}'),
        isTrue,
        reason: '🔴 اسمٌ بلا رقمِ بناءٍ يجعل الخريطتين لا تُميَّزان',
      );
    });

    test('فحصٌ مضادّ: الأندرويد لم يفقد تعميتَه ولا أرشفتَه أثناء التعديل', () {
      final live = _live('tool/build_cloud.sh');
      expect(live.contains('--obfuscate'), isTrue);
      expect(live.contains('--split-debug-info=build/symbols'), isTrue);
      expect(live.contains(r'build/symbols_$BUILD_NUM.tar.gz'), isTrue);
      expect(
        RegExp(r'MODE.*==.*trial').hasMatch(live),
        isTrue,
        reason: '🔴 توسيعُ الشرط للويندوز يجب ألّا يُسقط trial',
      );
    });

    test('والسكربتُ سليمُ الصياغة (bash -n) — تشغيلٌ لا قراءةُ نصّ', () {
      final bash = Platform.isWindows &&
              File(r'C:\Program Files\Git\bin\bash.exe').existsSync()
          ? r'C:\Program Files\Git\bin\bash.exe'
          : 'bash';
      final r = Process.runSync(bash, ['-n', 'tool/build_cloud.sh']);
      expect(r.exitCode, 0, reason: 'stderr: ${r.stderr}');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  //  §ج — 🔴 التوقيع: إمّا موقَّعةٌ أو مُسمّاةٌ بلا توقيع — لا ثالثَ
  // ══════════════════════════════════════════════════════════════════════
  group('م333/ج — 🔴 حزمةُ MSIX لا تُسلَّم غيرَ موقَّعةٍ بصمت', () {
    test('🔴 CI يُنتج حزمةَ MSIX أصلاً (اليومَ مجلَّدُ Release خامٌ فقط)', () {
      final yml = _read('.github/workflows/windows-build.yml');
      expect(
        yml.contains('msix:create'),
        isTrue,
        reason:
            '🔴 لا حزمةَ تُنتَج اليوم ⇒ لا سؤالَ عن توقيعها. '
            'والمجلَّدُ الخامُ يُنسَخ يدوياً بلا مُثبِّتٍ ولا تحديث.',
      );
    });

    test('🔴 والشهادةُ من الأسرار لا من المستودع', () {
      final yml = _read('.github/workflows/windows-build.yml');
      expect(
        yml.contains('WINDOWS_CERT_BASE64'),
        isTrue,
        reason: '🔴 شهادةٌ في المستودع = من يستنسخه يوقّع باسمك',
      );
      expect(yml.contains('WINDOWS_CERT_PASSWORD'), isTrue);

      // ولا تُطبع قيمةٌ ولا جزءٌ منها — درسُ حارسِ الأسرار في الملفّ نفسِه.
      expect(
        RegExp(r'echo.*\$\{\{\s*secrets\.WINDOWS_CERT').hasMatch(yml),
        isFalse,
        reason: '🔴 طبعُ سرٍّ في سجلِّ CI يجعله عاماً إلى الأبد',
      );
    });

    test('🔴 وغيابُ الشهادة يُعلَن صراحةً — لا حزمةٌ صامتةٌ بلا توقيع', () {
      final yml = _read('.github/workflows/windows-build.yml');
      expect(
        yml.contains('UNSIGNED'),
        isTrue,
        reason:
            '🔴 أخطرُ من التحذير أن تصل حزمةٌ غيرُ موقَّعةٍ وكأنها جاهزةٌ '
            'للنشر. فالاسمُ يقول الحقيقةَ حين تغيب الشهادة.',
      );
    });

    test('ولا شهادةَ متتبَّعةٌ في الشجرة (قياسٌ لا ثقة)', () {
      final r = Process.runSync('git', ['ls-files']);
      final bad = '${r.stdout}'
          .split('\n')
          .where((f) => f.endsWith('.pfx') || f.endsWith('.p12'))
          .toList();
      expect(bad, isEmpty, reason: '🔴 متتبَّعٌ: ${bad.join(", ")}');
    });

    test('و`.gitignore` يستبق: صيغتا الشهادة مستثناتان', () {
      final ig = _read('.gitignore');
      expect(ig.contains('*.pfx'), isTrue);
      expect(ig.contains('*.p12'), isTrue);
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  //  §د — 🔴 موضوعُ الشهادة و`publisher`: تطابقٌ أو رفضُ تثبيت
  // ══════════════════════════════════════════════════════════════════════
  group('م333/د — 🔴 تطابقُ الناشر', () {
    /// موضوعُ الشهادة المُسلَّمة للمالك (2026-09-03). **ليس سرّاً** — هو
    /// نصفُ العقد بين الحزمة والشهادة، والسرُّ هو المفتاحُ الخاصُّ وكلمتُه.
    const certSubject = 'CN=DENTSHINE, O=Dental Clinic, C=LY';

    test('🔴 `publisher` يطابق موضوعَ الشهادة حرفاً', () {
      final line = _read('pubspec.yaml')
          .split('\n')
          .firstWhere((l) => l.trimLeft().startsWith('publisher:'));
      final value = line.split('publisher:').last.trim();
      expect(
        value,
        certSubject,
        reason:
            '🔴 اختلافُ مسافةٍ أو ترتيبِ حقلٍ ⇒ **ويندوز يرفض التثبيتَ** '
            'برسالةٍ عامّةٍ مضلِّلة. والقيمةُ النائبةُ القديمة '
            '«CN=Dental Clinic» كانت تضمن الرفض.',
      );
    });

    test('🔴 وحارسٌ في CI يقارنهما قبل البناء — لا ثقةَ بالتزامن اليدويّ', () {
      final yml = _read('.github/workflows/windows-build.yml');
      expect(
        yml.contains('-noout -subject'),
        isTrue,
        reason:
            '🔴 الوكيلُ يبني على لينكس ولا جهازَ ويندوز يجرّب عليه ⇒ '
            'الحاجزُ في CI هو بديلُ التجربة الوحيد.',
      );
      expect(
        yml.contains(r"grep -E '^\s*publisher:' pubspec.yaml"),
        isTrue,
        reason: '🔴 الحارسُ يقرأ pubspec نفسَه — لا قيمةً منسوخةً تتقادم',
      );
      // ولا تُطبع الكلمةُ في رسالة الفشل — الموضوعُ فقط.
      expect(
        RegExp(r'echo.*CERT_PASS|echo.*WINDOWS_CERT_PASSWORD').hasMatch(yml),
        isFalse,
        reason: '🔴 كلمةُ الشهادة في سجلِّ CI = سرٌّ عامٌّ إلى الأبد',
      );
    });
  });
}

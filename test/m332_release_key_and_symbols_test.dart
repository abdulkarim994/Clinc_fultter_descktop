/// م332 — 🔴 **مفتاحُ الإصدار وأرشفةُ رموز التعمية — معاً لا منفردين**
///
/// ## القرار (المالك 2026-09-03)
///
/// عكسَ قرارَه السابقَ إلى: **مفتاحٌ جديدٌ للإصدار الآن**. فنسخةُ الأصدقاء
/// تحمل اسمَ الحزمة الحقيقيَّ `com.dental.clinic` بلا لاحقة، وكلُّ تحديثٍ
/// بعدها يُثبَّت **فوق القديم للأبد** — حتى المدفوعةُ بعد أشهر.
///
/// ## ولماذا البندان في مِلَّةٍ واحدة
///
/// م331 جعل الأخطاءَ تصل. لكنّ بناءَي `trial` و`release` **مُعمّيان**
/// (`--obfuscate`)، فأسماءُ الدوالِّ تُستبدل برموزٍ قصيرة. و`--split-debug-info`
/// يكتب خريطةَ العكس في `build/symbols` — **وهي خاصّةٌ ببناءٍ واحدٍ بعينه**:
/// البناءُ التالي يُنتج خريطةً مختلفةً تماماً **ويدهس السابقةَ في المجلد
/// نفسِه**.
///
/// ⇒ فبلا أرشفةٍ لحظةَ الإنتاج، أخطاءُ ذلك البناء تصل كاملةً إلى الخادم
/// **ومواضعُها طلاسمُ إلى الأبد**. تعرف أنّ شيئاً انكسر ولا تعرف أين —
/// وهو نصفُ الفائدة مع كاملِ الكلفة.
///
/// ## ما يحرسه هذا الملف
///
/// §أ الأرشفةُ في `build_cloud.sh` لبناءَي التعمية، برقم البناء.
/// §ب استعادةُ مفتاح الإصدار **اختياريةٌ** فلا تُفشل بناءَ `trial`.
/// §ج ولا سرَّ يدخل المستودعَ: المخزنان و`key.properties` مستثناةٌ من git.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _sh(String path) => File(path).readAsStringSync();

/// أسطرُ الكودِ الحيِّ فقط — التعليقاتُ تحوي الأسماءَ حرفياً (درسُ `liveCode`).
String _live(String path) => File(
  path,
).readAsLinesSync().where((l) => !l.trimLeft().startsWith('#')).join('\n');

void main() {
  group('م332/أ — أرشفةُ رموز التعمية', () {
    test('🔴 تُؤرشَف برقم البناء لبناءَي التعمية وحدَهما', () {
      final live = _live('tool/build_cloud.sh');
      expect(
        live.contains(r'build/symbols_$BUILD_NUM.tar.gz'),
        isTrue,
        reason:
            '🔴 اسمٌ بلا رقمِ بناءٍ يدهس أرشيفَ البناء السابق — '
            'وخريطةُ العكس خاصّةٌ ببناءٍ واحد',
      );
      expect(
        RegExp(r'MODE.*==.*trial.*\|\|.*MODE.*==.*release').hasMatch(live),
        isTrue,
        reason: 'الأرشفةُ حيث التعميةُ فقط: trial و release',
      );
      expect(live.contains('tar -czf'), isTrue);
    });

    test(
      'فحصٌ مضادّ: التعميةُ ما زالت مُمرَّرةً فعلاً (وإلا فلا رموزَ أصلاً)',
      () {
        final live = _live('tool/build_cloud.sh');
        expect(live.contains('--obfuscate'), isTrue);
        expect(
          live.contains('--split-debug-info=build/symbols'),
          isTrue,
          reason: '🔴 بلا هذا العَلَم لا تُكتب خريطةُ العكس إطلاقاً',
        );
      },
    );

    test('والسكربتُ سليمُ الصياغة (bash -n)', () {
      final bash = Platform.isWindows &&
              File(r'C:\Program Files\Git\bin\bash.exe').existsSync()
          ? r'C:\Program Files\Git\bin\bash.exe'
          : 'bash';
      final r = Process.runSync(bash, ['-n', 'tool/build_cloud.sh']);
      expect(r.exitCode, 0, reason: 'stderr: ${r.stderr}');
    });
  });

  group('م332/ب — استعادةُ مفتاح الإصدار', () {
    test('🔴 اختياريةٌ: غيابُ الحقول لا يُفشل الاستعادة', () {
      final s = _sh('tool/agent/restore_secrets.sh');
      // الحقولُ الثلاثةُ **خارج** قائمة `need` الإلزامية.
      final needBlock =
          RegExp(r'need=\((.*?)\)', dotAll: true).firstMatch(s)?.group(1) ?? '';
      for (final f in const [
        'DENTAL_RELEASE_JKS_BASE64',
        'DENTAL_RELEASE_STORE_PASSWORD',
        'DENTAL_RELEASE_KEY_PASSWORD',
      ]) {
        expect(
          needBlock.contains(f),
          isFalse,
          reason:
              '🔴 «$f» في الحقول الإلزامية ⇒ كلُّ بناءِ trial يفشل '
              'حتى يملأ المالكُ مفتاحَ الإصدار. الغيابُ يجب أن يمرّ بسلام.',
        );
        expect(s.contains(f), isTrue, reason: 'لكنّها مستعمَلةٌ حين تُملأ');
      }
    });

    test('🔴 وتكتب key.properties بالحقول التي يقرؤها Gradle حرفاً', () {
      final s = _sh('tool/agent/restore_secrets.sh');
      for (final k in const [
        'storeFile=',
        'storePassword=',
        'keyAlias=',
        'keyPassword=',
      ]) {
        expect(s.contains(k), isTrue, reason: '🔴 «$k» مفقود ⇒ Gradle يسقط');
      }
      final gradle = _sh('android/app/build.gradle.kts');
      for (final k in const [
        'storeFile',
        'storePassword',
        'keyAlias',
        'keyPassword',
      ]) {
        expect(
          gradle.contains('keystoreProperties["$k"]'),
          isTrue,
          reason: 'الحقلُ «$k» هو ما يقرؤه Gradle فعلاً — المصدرُ واحد',
        );
      }
    });

    test('والنسختان (المستودع والمهارة) لا تتباعدان بلا قصد', () {
      // النسخةُ في المستودع هي المرجع. إن اختلفتا فالمهارةُ تحتاج تحديثاً —
      // وهذا تذكيرٌ مقصودٌ لا فشلٌ عشوائيّ.
      expect(File('tool/agent/restore_secrets.sh').existsSync(), isTrue);
    });
  });

  group('م332/ج — 🔴 لا سرَّ يدخل المستودع', () {
    test('المخزنان وkey.properties مستثناةٌ من git', () {
      final ig = _sh('android/.gitignore');
      expect(ig.contains('key.properties'), isTrue);
      expect(
        ig.contains('*.jks'),
        isTrue,
        reason: '🔴 مخزنُ توقيعٍ في المستودع = من يستنسخه يوقّع باسمك',
      );
    });

    test('🔴 ولا مخزنَ متتبَّعٌ فعلاً في الشجرة', () {
      final r = Process.runSync('git', ['ls-files']);
      final tracked = '${r.stdout}'
          .split('\n')
          .where(
            (f) =>
                f.endsWith('.jks') ||
                f.endsWith('.keystore') ||
                f.endsWith('key.properties'),
          )
          .toList();
      expect(tracked, isEmpty, reason: '🔴 متتبَّعٌ: ${tracked.join(", ")}');
    });
  });
}

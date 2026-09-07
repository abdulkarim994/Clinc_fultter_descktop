/// م383 — رقمُ الملفّ: حرّاسُ الصيغة والتطبيع والاشتقاق.
///
/// كلُّ اختبارٍ هنا يحرس **قراراً** لا تفصيلَ تنفيذٍ: أيَّ شيءٍ لو انقلب
/// لفتح ملفَّ مريضٍ خاطئ، أو رفض رقماً صحيحاً كتبته الموظّفة بيدها.
library;

import 'package:dental_clinic_flutter/core/file_code.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('م383 — صيغةُ رقم الملفّ', () {
    test('الأبجديةُ بلا محارفَ تلتبس بالعين', () {
      // اللاصقةُ تُقرأ بالعين أحياناً: I تلتبس بـ1، وO وQ بـ0.
      for (final ch in ['I', 'O', 'Q']) {
        expect(kFileCodeAlphabet.contains(ch), isFalse,
            reason: '$ch يلتبس بصرياً ⇒ ممنوعٌ في اللاحقة');
      }
      // ولا تكرارَ فيها — تكرارُ حرفٍ ينقص التوزيعَ بلا فائدة.
      expect(kFileCodeAlphabet.split('').toSet().length,
          kFileCodeAlphabet.length);
    });

    test('التحليلُ يفصل الأرقامَ عن الأحرف بلا غموض', () {
      final p = parseFileCode('102AB');
      expect(p, isNotNull);
      expect(p!.seq, 102);
      expect(p.suffix, 'AB');
      expect(p.code, '102AB');
    });

    test('🔴 رقمٌ بلا لاحقة يُرفض — التسلسلُ وحدَه يتكرّر بين الأجهزة', () {
      // لو قُبل «102» لفتح ملفَّ مريضٍ آخرَ على جهازٍ آخر.
      expect(parseFileCode('102'), isNull);
      expect(normalizeFileCode('102'), isNull);
    });

    test('لاحقةٌ بطولٍ خاطئ تُرفض', () {
      expect(parseFileCode('102A'), isNull, reason: 'حرفٌ واحد');
      expect(parseFileCode('102ABC'), isNull, reason: 'ثلاثةُ أحرف');
    });

    test('لاحقةٌ فيها حرفٌ ممنوع تُرفض', () {
      expect(parseFileCode('102AI'), isNull);
      expect(parseFileCode('102OB'), isNull);
    });

    test('تسلسلٌ دون الحدّ الأدنى يُرفض', () {
      expect(parseFileCode('99AB'), isNull);
      expect(parseFileCode('${kFileCodeSeqStart}AB'), isNotNull);
    });

    test('الأحرفُ قبل الأرقام تُرفض', () {
      expect(parseFileCode('AB102'), isNull);
    });
  });

  group('م383 — تطبيعُ ما تكتبه الموظّفة أو يقرأه الماسح', () {
    test('الأحرفُ الصغيرة تُقبل', () {
      expect(normalizeFileCode('102ab'), '102AB');
    });

    test('المسافاتُ والشرطات تُتجاهل', () {
      expect(normalizeFileCode('  102 - AB '), '102AB');
      expect(normalizeFileCode('102-AB'), '102AB');
    });

    test('🔴 الأرقامُ العربيةُ الهندية تُقبل — لوحةُ المفاتيح العربية', () {
      // بلا هذا يُرفض رقمٌ صحيحٌ كتبته الموظّفةُ بلوحتها.
      expect(normalizeFileCode('١٠٢AB'), '102AB');
      expect(normalizeFileCode('١٠٢ab'), '102AB');
    });

    test('الأرقامُ الفارسية تُقبل', () {
      expect(normalizeFileCode('۱۰۲AB'), '102AB');
    });

    test('بادئةُ QR تُنزع', () {
      expect(normalizeFileCode('DENT:102AB'), '102AB');
      expect(normalizeFileCode('dent:102ab'), '102AB');
    });

    test('المدخلُ الفارغ أو العابث يعيد null لا استثناءً', () {
      expect(normalizeFileCode(null), isNull);
      expect(normalizeFileCode(''), isNull);
      expect(normalizeFileCode('   '), isNull);
      expect(normalizeFileCode('!!!'), isNull);
      expect(normalizeFileCode('https://example.com'), isNull);
    });
  });

  group('م383 — اشتقاقُ لاحقة الجهاز', () {
    test('ثابتٌ للبصمة نفسِها', () {
      expect(fileCodeSuffixFor('device-alpha'),
          fileCodeSuffixFor('device-alpha'));
    });

    test('طولُه المتّفَق عليه ومن الأبجدية المسموحة', () {
      for (final fp in ['a', 'device-1', 'x' * 200, '']) {
        final s = fileCodeSuffixFor(fp);
        expect(s.length, kFileCodeSuffixLen, reason: 'بصمة: $fp');
        for (final ch in s.split('')) {
          expect(kFileCodeAlphabet.contains(ch), isTrue,
              reason: '$ch خارج الأبجدية (بصمة: $fp)');
        }
      }
    });

    test('بصماتٌ مختلفةٌ توزَّع فعلاً ولا تنهار على لاحقةٍ واحدة', () {
      final seen = <String>{};
      for (var i = 0; i < 200; i++) {
        seen.add(fileCodeSuffixFor('device-fingerprint-$i'));
      }
      // 200 بصمةً على 529 احتمالاً: التوزيعُ السليم يعطي ~160 لاحقةً مميّزة.
      // والحدُّ 100 يكشف انهيارَ التجزئة بلا أن يكون هشّاً.
      expect(seen.length, greaterThan(100),
          reason: 'التجزئةُ منهارة — لاحقاتٌ قليلةٌ لبصماتٍ كثيرة');
    });

    test('🔴 اللاحقةُ ليست برهانَ تفرّد — والتصادمُ ممكنٌ عمداً', () {
      // هذا الاختبارُ يوثّق الحدَّ لا يخفيه: حرفان = 529 احتمالاً، فبصمتان
      // مختلفتان قد تتّفقان. ⇒ طبقةُ البحث تكشف التطابقَ المتعدّد.
      final all = <String, List<String>>{};
      for (var i = 0; i < 600; i++) {
        final fp = 'dev-$i';
        all.putIfAbsent(fileCodeSuffixFor(fp), () => []).add(fp);
      }
      final collided = all.values.where((v) => v.length > 1);
      expect(collided, isNotEmpty,
          reason: 'لو لم يتصادم شيءٌ في 600 بصمةٍ على 529 خانةً '
              'فالاختبارُ لا يقيس ما يدّعي');
    });
  });

  group('م383 — منحُ الرقم التالي', () {
    test('أوّلُ رقمٍ في حسابٍ فارغ يبدأ من الحدّ الأدنى', () {
      final c = nextFileCode(highestSeq: null, suffix: 'AB');
      expect(c.seq, kFileCodeSeqStart);
      expect(c.code, '${kFileCodeSeqStart}AB');
    });

    test('يزيد واحداً على أعلى تسلسلٍ مستعمَل', () {
      expect(nextFileCode(highestSeq: 250, suffix: 'AB').seq, 251);
    });

    test('تسلسلٌ فاسدٌ دون الحدّ لا ينتج رقماً دون الحدّ', () {
      expect(nextFileCode(highestSeq: 5, suffix: 'AB').seq, kFileCodeSeqStart);
    });

    test('الناتجُ يمرّ من التحليل — دورةٌ مغلقة', () {
      final c = nextFileCode(highestSeq: 700, suffix: 'AB');
      expect(parseFileCode(c.code), c);
    });
  });

  group('م383 — حمولةُ QR', () {
    test('تحمل البادئةَ فتُميَّز عن أيِّ رمزٍ آخر أمام الكاميرا', () {
      final payload = fileCodeQrPayload('102AB');
      expect(payload.startsWith(kFileCodeQrPrefix), isTrue);
      expect(normalizeFileCode(payload), '102AB');
    });

    test('دورةٌ كاملة: منحٌ ← حمولة ← قراءة', () {
      final c = nextFileCode(highestSeq: 341, suffix: fileCodeSuffixFor('d1'));
      expect(normalizeFileCode(fileCodeQrPayload(c.code)), c.code);
    });
  });
}

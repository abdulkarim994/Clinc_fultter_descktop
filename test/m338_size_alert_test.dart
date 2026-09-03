/// م338 — 🔴 **إنذارُ حجمِ الخادم قبل أن يتوقّف عن قبول البيانات**
///
/// ## العطلُ الذي يمنعه
///
/// الخطةُ المجانيةُ سقفُها **500 م.ب**، وعند تجاوزه يدخل المشروعُ **وضعَ
/// قراءةٍ فقط**: كلُّ `INSERT` يُرفض. فالعيادةُ تحفظ سجلاً ولا يصل الخادمَ
/// — **بلا إنذارٍ سابقٍ ولا رسالةٍ مفهومة**.
///
/// والمقيسُ على الإنتاج (2026-09-03): **58 م.ب = 11.6%**. فالبناءُ الآن
/// لأنّ بناءَه بعد الامتلاء لا معنى له.
///
/// ## ما يحرسه هذا الملف
///
/// §أ الوظيفةُ موجودةٌ ومجدولةٌ ولا تتنازع مع أخواتها في التوقيت.
/// §ب والعتباتُ حاضرةٌ بالأرقام المقرَّرة.
/// §ج 🔴 وحاجزٌ لا يكذب: إخفاقُ القراءة **يُسقط** الوظيفةَ ولا يُخرجها خضراء.
/// §د ولا سرَّ يُطبع، ولا مسألةٌ جديدةٌ كلَّ يوم.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _wf = '.github/workflows/db-size-alert.yml';

String _read(String p) => File(p).readAsStringSync();

/// أسطرُ الكودِ الحيِّ فقط — التعليقاتُ تحوي الأسماءَ حرفياً (درسُ liveCode).
String _live(String p) => File(p)
    .readAsLinesSync()
    .where((l) => !l.trimLeft().startsWith('#'))
    .join('\n');

void main() {
  group('م338/أ — الوظيفةُ موجودةٌ ومجدولةٌ بلا تنازع', () {
    test('🔴 الملفُّ موجودٌ ومجدولٌ يومياً', () {
      expect(File(_wf).existsSync(), isTrue,
          reason: '🔴 لا إنذارَ حجمٍ إطلاقاً — الجدارُ يُصطدم به بلا سابقِ علم');
      final live = _live(_wf);
      expect(live.contains("cron: '0 5 * * *'"), isTrue,
          reason: '🔴 بلا جدولةٍ لا يعمل إلا إن تذكّر أحدٌ تشغيلَه');
      expect(live.contains('workflow_dispatch'), isTrue,
          reason: 'تشغيلٌ يدويٌّ للتحقّق الفوريّ');
    });

    test('🔴 ولا تتنازع مع النسخِ والتقليمِ وملخّصِ الأخطاء', () {
      // الترتيبُ المقصود: نسخٌ 03:40 ← تقليمُ أثريات 04:10 ← حجمٌ 05:00
      // ← أخطاءٌ 06:00. ووظيفتان في الدقيقة نفسِها تتسابقان على الحصّة.
      final hours = <String, String>{};
      for (final f in Directory('.github/workflows')
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.yml'))) {
        for (final m
            in RegExp(r"cron:\s*'(\d+)\s+(\d+)").allMatches(_live(f.path))) {
          hours['${m.group(2)}:${m.group(1)}'] = f.path;
        }
      }
      expect(hours.keys.toSet().length, hours.length,
          reason: '🔴 وظيفتان في التوقيت نفسِه: $hours');
      expect(hours.containsKey('5:0'), isTrue,
          reason: 'إنذارُ الحجم عند 05:00 UTC');
    });
  });

  group('م338/ب — العتبات', () {
    test('🔴 السقفُ 500 والتنبيهُ 350 والحرِجُ 425', () {
      final live = _live(_wf);
      expect(live.contains('LIMIT_MB = 500'), isTrue,
          reason: 'سقفُ الخطة المجانية');
      expect(live.contains('WARN_MB  = 350'), isTrue,
          reason: '🔴 70% — وقتٌ للتحرّك قبل الجدار');
      expect(live.contains('CRIT_MB  = 425'), isTrue, reason: '85%');
    });

    test('ويقول **أين** ذهبت المساحةُ لا أنها نفدت فقط', () {
      expect(_live(_wf).contains('pg_total_relation_size'), isTrue,
          reason: 'أكبرُ الجداول — وإلّا فالإنذارُ بلا خطوةٍ تالية');
    });
  });

  group('م338/ج — 🔴 حاجزٌ لا يكذب', () {
    test('🔴 إخفاقُ القراءة يُسقط الوظيفةَ ولا يُخرجها خضراء', () {
      final live = _live(_wf);
      expect(live.contains('exit 1'), isTrue,
          reason:
              '🔴 مراقبٌ يخرج أخضرَ وهو عاجزٌ عن القراءة **أسوأُ من لا '
              'مراقب**: يُطمئن كذباً بينما القاعدةُ تمتلئ');
      expect(live.contains('set -euo pipefail'), isTrue);
      // وصفوفٌ فارغةٌ تُسقط أيضاً — لا تُقرأ صفراً.
      expect(live.contains('لا يُقرأ صفراً'), isTrue,
          reason: '🔴 استعلامٌ يرجع بلا صفوفٍ ليس «صفر ميغابايت»');
    });
  });

  group('م338/د — الأسرارُ والضجيج', () {
    test('🔴 لا قيمةَ سرٍّ تُطبع', () {
      expect(
        RegExp(r'echo.*secrets\.SUPABASE_MGMT_TOKEN').hasMatch(_read(_wf)),
        isFalse,
        reason: '🔴 سرٌّ في سجلِّ CI يصير عاماً إلى الأبد',
      );
      expect(_live(_wf).contains('SUPABASE_MGMT_TOKEN'), isTrue,
          reason: 'لكنه مستعمَلٌ في الترويسة');
    });

    test('🔴 ولا مسألةٌ جديدةٌ كلَّ يوم — واحدةٌ تُحدَّث بتعليق', () {
      final live = _live(_wf);
      expect(live.contains('listForRepo'), isTrue,
          reason:
              '🔴 مسألةٌ كلَّ يومٍ تصير ضجيجاً يُتجاهَل — '
              'وحاجزٌ يُتجاهل أسوأُ من لا حاجز',
      );
      expect(live.contains('createComment'), isTrue);
    });

    test('والأذونات أدنى ما يكفي', () {
      final live = _live(_wf);
      expect(live.contains('contents: read'), isTrue);
      expect(live.contains('issues: write'), isTrue);
      expect(live.contains('actions: write'), isFalse,
          reason: 'لا حاجةَ لكتابةِ Actions هنا — أدنى صلاحية');
    });
  });
}

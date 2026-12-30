/// م220 (بقية Phase 2 من تدقيق م214) — **مسوحٌ أقلُّ بالنتيجة نفسِها.**
///
///  بندان، وكلاهما **تكافؤُ نتائجَ** لا سلوكٌ جديد:
///
///   • **P1-5 — `effective_features` كانت تُنادى ثلاثَ مراتٍ داخل حلقة
///     `apply_changes`** ⇒ دفعةٌ من 200 عمليةٍ تمسّ صفوفَ العيادات قد تنادي
///     الدالةَ حتى 400 مرة. الاشتراكُ لا يتغيّر داخل الدفعة (كلُّ العمليات
///     كتاباتٌ في `sync_rows` لا في جداول الخطة) ⇒ الحفظُ في متغيّرٍ كسولٍ
///     يعطي النتيجةَ نفسَها حرفياً. هذه الحزمةُ تحرس **سجلَّ الهجرة** لأن
///     الرقعةَ نفسَها تُنفَّذ على القاعدة لا في Dart.
///
///   • **P1-2/ب — مسوحٌ كاملةٌ متكرّرةٌ في الشاشات الثقيلة.** والقياسُ صحّح
///     البندَ كما كُتب في التقرير: `getPage` **غيرُ آمن** هنا لأن أغلبَ هذه
///     المسوحِ تجميعاتٌ ماليةٌ لا عرضَ قوائم — فتصفيحُها يُغيّر رقماً معروضاً
///     على الشاشة. فالمنفَّذُ بدلاً منه سبعةُ إصلاحاتٍ كلُّها حِسابياً محايدة:
///     حقلٌ ميّتٌ يُمسح لأجله جدول · مسحٌ مكرَّرٌ في النداء الواحد · مسحُ
///     جدولٍ بحثاً عن صفٍّ بمفتاحه · مسوحٌ داخل `setSheet` تُرفع فوق الورقة ·
///     دالةٌ تُنادى مرتين في البناء الواحد.
///
///  والحُرّاسُ هنا مصدريّون بقصد: هذه ملفاتُ واجهةٍ ثقيلةٌ لا تُبنى في اختبارٍ
///  بلا محيطٍ كامل، والانحدارُ المخشيُّ هو **عودةُ المسحِ** لا كسرُ الودجة —
///  وعودةُ المسح تُقاس في المصدر بدقةٍ تامّة.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/core/utils/uid.dart' show genId;
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// نصُّ عضوٍ واحدٍ من صنف: من توقيعه إلى إغلاقه (`\n  }` بمسافتين).
String _memberBody(String src, String signature) {
  final start = src.indexOf(signature);
  expect(start, greaterThan(0), reason: 'لم يُعثر على التوقيع: $signature');
  // يتخطّى إغلاقَ كتلةِ المعاملات المسمّاة `  }) {` (ليس نهايةَ الجسم).
  var end = src.indexOf('\n  }', start);
  while (end > 0 && src.startsWith('\n  }) {', end)) {
    end = src.indexOf('\n  }', end + 1);
  }
  expect(end, greaterThan(start), reason: 'لم يُعثر على إغلاق: $signature');
  return src.substring(start, end);
}

int _count(String haystack, String needle) =>
    (haystack.length - haystack.replaceAll(needle, '').length) ~/ needle.length;

void main() {
  group('م220/١ — الخادم: سجلُّ هجرة 0081 وحراستُها', () {
    test('ملفُّ الهجرة موجودٌ ويوثّق الجذرَ والتمثيلَ والإثباتَ الحيّ', () {
      final f = File(
        'supabase/migrations/0081_apply_changes_cache_effective_features.sql',
      );
      expect(
        f.existsSync(),
        isTrue,
        reason: 'سجلُّ الهجرة جزءٌ من المستودع — حذفُه يفقد أثرَ التغيير',
      );
      final sql = f.readAsStringSync();
      // الجذرُ المقيس مذكورٌ برقمه لا بالوصف.
      expect(
        sql,
        contains('400'),
        reason: 'حتى 400 نداءٍ في دفعةٍ من 200 — الرقمُ هو المبرّر',
      );
      // التبريرُ الدلاليُّ الذي يجعل الحفظَ آمناً.
      expect(
        sql,
        contains('sync_rows'),
        reason: 'الأمانُ مبنيٌّ على أن العمليات لا تمسّ جداول الخطة',
      );
      // كسولٌ لا مبكّر — قيدٌ مقصود.
      expect(sql, contains('كسول'));
      // بصمةُ التمثيل قبل الاعتماد.
      expect(sql, contains('lazy_inits=2'));
      expect(sql, contains('v_feat_uses=8'));
    });

    test('الهجرةُ في تسلسلها ولا تكرارَ لرقمها', () {
      final names = Directory('supabase/migrations')
          .listSync()
          .map((e) => p.basename(e.path))
          .where((n) => n.startsWith('0081'))
          .toList();
      expect(names.length, 1, reason: 'رقمُ هجرةٍ واحدٌ لملفٍ واحد');
      expect(
        Directory('supabase/migrations')
            .listSync()
            .map((e) => p.basename(e.path))
            .any((n) => n.startsWith('0080')),
        isTrue,
        reason: 'التسلسلُ متّصلٌ — 0080 سابقتُها',
      );
    });
  });

  group(
    'م220/٢ — `getById` يكافئ المسحَ الكامل (برهانٌ على قاعدةٍ حقيقية)',
    () {
      late Directory tmp;
      late LocalDb db;
      late Repositories repos;

      setUp(() {
        tmp = Directory.systemTemp.createTempSync('m220_');
        db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
        db.setOwnerUid('u1');
        repos = Repositories(db);
      });
      tearDown(() {
        db.close();
        tmp.deleteSync(recursive: true);
      });

      /// المسحُ القديم حرفياً: أولُ صفٍّ في `getAll()` يطابق المعرّف.
      Map<String, Object?>? scanForId(String id) {
        for (final r in repos.records.getAll()) {
          if ('${r['id']}' == id) return Map<String, Object?>.from(r);
        }
        return null;
      }

      test('كلُّ صفٍّ حيٍّ: النتيجتان متطابقتان حقلاً بحقل', () {
        final ids = <String>[];
        for (var i = 1; i <= 25; i++) {
          final id = genId();
          ids.add(id);
          repos.records.upsertLocal({
            'id': id,
            'patient_name': 'مريض $i',
            'date': '2026-08-${(i % 28 + 1).toString().padLeft(2, '0')}',
            'amount': i * 10,
          });
        }
        for (final id in ids) {
          final viaScan = scanForId(id);
          final viaKey = repos.records.getById(id);
          expect(viaKey, isNotNull, reason: 'المفتاحُ يجد الصفَّ الحيّ');
          expect(viaScan, isNotNull);
          // مقارنةٌ حقلاً بحقل: التكافؤُ ليس «كِلاهما غيرُ فارغ».
          expect(viaKey!['id'], viaScan!['id']);
          expect(viaKey['patient_name'], viaScan['patient_name']);
          expect(viaKey['date'], viaScan['date']);
          expect(viaKey['amount'], viaScan['amount']);
        }
      });

      test('صفٌّ محذوف: كلتا الطريقتين تعيدان null (لا يُعاد إحياؤه)', () {
        final id = genId();
        repos.records.upsertLocal({
          'id': id,
          'patient_name': 'محذوف',
          'date': '2026-08-10',
        });
        expect(repos.records.getById(id), isNotNull);
        repos.records.delete(id);
        expect(
          repos.records.getById(id),
          isNull,
          reason: 'شرطُ `_deleted = 0` نفسُه في الطريقين',
        );
        expect(scanForId(id), isNull);
      });

      test('معرّفٌ لا وجودَ له: كلتاهما null', () {
        expect(repos.records.getById('لا-يوجد'), isNull);
        expect(scanForId('لا-يوجد'), isNull);
      });

      test('عزلُ المالك محفوظ: صفُّ مالكٍ آخرَ لا يُرى بأيِّ طريق', () {
        final id = genId();
        repos.records.upsertLocal({
          'id': id,
          'patient_name': 'لمالكٍ آخر',
          'date': '2026-08-11',
        });
        db.setOwnerUid('u2');
        expect(
          repos.records.getById(id),
          isNull,
          reason: 'شرطُ المالك مطبَّقٌ في مسارِ المفتاح كما في المسح',
        );
        expect(scanForId(id), isNull);
        db.setOwnerUid('u1');
        expect(repos.records.getById(id), isNotNull);
      });
    },
  );

  group('م220/٣ — لا عودةَ للمسوح الزائدة في الشاشات', () {
    test(
      'شاشةُ الديون: الحقلُ الميّتُ اختفى ولم يبقَ إلا مسحٌ واحدٌ للسجلات',
      () {
        final src = File(
          'lib/features/desktop/screens/debts_desktop.dart',
        ).readAsStringSync();
        // الجذر: مسحٌ كاملٌ يُمرَّر إلى حقلٍ لا يُقرأ، مع كلِّ حرفِ بحث.
        expect(
          _count(src, 'repos.records.getAll()'),
          0,
          reason: 'م410: وجهة الملف تُحلّ بالمعرّف الدقيق بلا أي مسحٍ للسجلات',
        );
        // ولا حقلَ سجلاتٍ في لوحة التفاصيل (تصريحاً ولا وسيطاً).
        final panel = src.substring(src.indexOf('class _DebtDetailPanel'));
        expect(
          panel.contains('List<_JMap> records'),
          isFalse,
          reason: 'الحقلُ الميّتُ حُذف من التصريح',
        );
        expect(
          src.contains('records: repos.records'),
          isFalse,
          reason: 'ولا يُمرَّر إليه شيء',
        );
      },
    );

    test('لوحةُ المكتب: البحثُ بالمفتاح لا بمسحِ الجدول', () {
      final src = File(
        'lib/features/desktop/screens/home_desktop.dart',
      ).readAsStringSync();
      final body = _memberBody(src, 'Future<void> _addRowAnalysis(');
      expect(
        body.contains('records.getById('),
        isTrue,
        reason: 'الصفُّ يُجلب بمفتاحه',
      );
      expect(
        body.contains('getAll()'),
        isFalse,
        reason: 'الجذر: مسحُ جدولٍ كاملٍ بحثاً عن صفٍّ بمفتاحه',
      );
    });

    test('تقريرُ الورديّة وإغلاقُ اليوم: قراءةٌ واحدةٌ مشتركةٌ لا مسحان', () {
      final src = File(
        'lib/features/desktop/screens/home_desktop.dart',
      ).readAsStringSync();
      for (final sig in [
        'Future<void> _printShiftReport(',
        'Future<void> _closeDayAndPrint(',
      ]) {
        final body = _memberBody(src, sig);
        expect(
          _count(body, 'repos.records.getAll()'),
          1,
          reason: 'كان جدولُ السجلات يُمسح مرتين في النداء الواحد — $sig',
        );
        // والمجاميعُ ما زالت تُحسب من التحاليل (لم نحذف حساباً).
        expect(
          body.contains('todayLedgerRows(') && body.contains('ledgerTotals(rows)'),
          isTrue,
          reason: 'تشمل صفوف الدخل الإيصالات وتحسب مرة واحدة — $sig',
        );
      }
    });

    test('تبويبُ المواعيد: قائمةُ العيادات لا تمسح الجدولَ ثانيةً', () {
      final src = File(
        'lib/features/appointments/appointments_tab.dart',
      ).readAsStringSync();
      final headerStart = src.indexOf('Widget _headerBar(');
      final headerEnd = src.indexOf('Widget _clinicMenuItem(', headerStart);
      expect(headerStart, greaterThan(0));
      expect(headerEnd, greaterThan(headerStart));
      final header = src.substring(headerStart, headerEnd);
      expect(
        header.contains('getAll()'),
        isFalse,
        reason: 'الجذر: مسحٌ ثانٍ كاملٌ داخل `menuChildren` غيرِ الكسولة',
      );
      expect(
        header.contains('required bool hasUnassigned'),
        isTrue,
        reason: 'القرارُ يأتي محسوباً من قائمةِ `build` نفسِها',
      );
      // والقرارُ ما زال يُحسب فعلاً (لم نُسقط عنصرَ «غير محددة»).
      expect(
        src.contains('hasUnassigned: hasUnassignedClinic(appointments)'),
        isTrue,
        reason: 'نفسُ الصفوف ⇒ نفسُ القرار',
      );
      expect(header.contains('if (hasUnassigned)'), isTrue);
    });

    test('معالجُ الحجز: القراءاتُ فوق الورقة لا داخل كلِّ ضغطةِ مفتاح', () {
      final src = File(
        'lib/features/appointments/appointments_tab.dart',
      ).readAsStringSync();
      final wizard = src.substring(src.indexOf('void _openWizard({'));
      final sheetStart = wizard.indexOf('showModalBottomSheet<void>(');
      expect(sheetStart, greaterThan(0));
      final before = wizard.substring(0, sheetStart);
      final inside = wizard.substring(sheetStart);

      // المصادرُ الأربعُ تُربَط **قبل** فتحِ الورقة.
      //
      // م231 حدّث هذا الحارس: كان يطلب النصَّ الحرفيَّ
      // `repos.records.getAll()` فوق الورقة، وصار المالُ يأتي من المصدر
      // المذكّر — أي **صفرُ قراءةٍ** لا «قراءةٌ مرفوعة»، وهو أقوى من الشرط
      // الأصلي لا أضعف. فالحارسُ يفحص المقصدَ: كلُّ متغيّرٍ مربوطٌ فوق
      // الورقة، والمالُ من المذكّر، والمواعيدُ **طازجةٌ بقصد** لأنها مدخلُ
      // فحصِ التعارض (قرارُ منعٍ قاطع — انظر م231).
      //
      // م470 — واشتدّ مرّةً أخرى: المالُ لم يعد من الجداول الكاملة المذكّرة
      // بل من `ApptNameRows` — صفوفُ الاسم المطلوب وحدَه، تُقرأ عند أوّلِ
      // حاجةٍ وتُحفظ لقطةً طوالَ عمرِ الورقة (تكافؤُه في اختبار م470).
      // فالمقصدُ نفسُه (المصدرُ مربوطٌ فوق الورقة، ولا مسحَ كاملَ لكلِّ
      // حرف) قائمٌ، ولا جدولَ مالٍ كاملٌ يُقرأ أصلاً.
      for (final v in [
        'final nameRows = ApptNameRows(repos)',
        'final dayCache =',
      ]) {
        expect(before.contains(v), isTrue, reason: 'مربوطٌ فوق الورقة: $v');
      }
      expect(
        wizard.contains('moneyTablesProvider'),
        isFalse,
        reason: 'م470 — لا جداولَ مالٍ كاملةً في الورقة إطلاقاً',
      );
      expect(
        before.contains('.getByDate(date)'),
        isTrue,
        reason: 'والمواعيدُ طازجةٌ: فحصُ التعارض لا يُبنى على ذاكرة',
      );
      // ولا واحدةَ منها بقيت داخل الباني الذي يُعاد مع كلِّ `setSheet`.
      expect(
        inside.contains('.getAll()'),
        isFalse,
        reason: 'الجذر: أربعةُ مسوحٍ كاملةٍ مع كلِّ حرفٍ يُكتب',
      );
      // و`setSheet` ما زال يعمل (لم نُجمّد الورقة).
      expect(inside.contains('setSheet('), isTrue);
    });

    test('الأرباح: دالةُ السنوات تُنادى مرةً واحدةً في البناء', () {
      final src = File(
        'lib/features/desktop/screens/profits_desktop.dart',
      ).readAsStringSync();
      // م281/ي-1 — **الحارسُ اشتدَّ لا خفّ**: كان العقدُ «مرّةً واحدةً»
      // (بدل مرّتين في `build` و`_yearlyBody`). وصار **صفراً**: القائمةُ
      // تأتي من `profitYearsProvider` الذي يسأل القاعدةَ بـ`DISTINCT`
      // بلا مسحِ أيِّ صفٍّ في Dart. فالنيّةُ نفسُها (لا مسحَ مكرَّر) محقَّقةٌ
      // أكثر، والرقمُ تغيّر لأن المسحَ زال أصلاً.
      expect(
        _count(src, 'profitYears('),
        0,
        reason: 'لا مسحَ سنواتٍ في Dart إطلاقاً — المصدرُ القاعدةُ',
      );
      expect(
        src.contains('profitYearsProvider'),
        isTrue,
        reason: 'القائمةُ من المزوّد المذكَّر لا من مسحٍ محليّ',
      );
      final yearly = _memberBody(src, 'Widget _yearlyBody(');
      expect(
        yearly.contains('List<String> years'),
        isTrue,
        reason: 'القائمةُ تُمرَّر بدل إعادةِ حسابها',
      );
      expect(yearly.contains('profitYears('), isFalse);
      // والاستعمالُ باقٍ كما كان.
      expect(
        yearly.contains('years.contains(prevYear)'),
        isTrue,
        reason: 'مقارنةُ السنةِ السابقة لم تتغيّر',
      );
    });
  });
}

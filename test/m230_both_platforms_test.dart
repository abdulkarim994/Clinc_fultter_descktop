/// م230 — **الإصلاحُ على النسختين: المكتبِ والهاتف.**
///
///  ## سؤالٌ من المالك كشف فجوةً حقيقية
///
///  سأل: «الإصلاحُ على نسخة الديسكتوب والهاتف صح؟» — فجردتُ الملفاتَ
///  فكان الجوابُ **لا**:
///
///   • **مشتركٌ فعلاً** (النسختان): فهرسُ تعبيرِ الديون و`getMonthlyTotals`
///     (م225) · فهارسُ الوصلات (م226) · التجميعُ بالشهر (م227) · وذاكرةُ
///     الأرشيف (م228 — و`archive_screen.dart` مشتركٌ لا مكتبيّ).
///
///   • **مكتبٌ فقط**: مزوّدا التذكير في `debts_desktop` و`home_desktop`
///     (م225) وشاشةُ الأرباح المكتبية (م229).
///
///  والأسوأ أن **نظائرَ الهاتف كانت على العيب نفسِه حرفياً**:
///  `debts_section.dart` فيها `onChanged: (_) => setState(() {})` مع
///  `getAll()` في البناء — أي **مسحٌ كاملٌ لكلِّ حرفٍ يُكتب**، وهو بالضبط
///  ما أُصلح للمكتب وقِيس فيه 12,800 صفاً لثمانية أحرف.
///
///  ## ما فُعل
///
///  نُقل المزوّدُ إلى `lib/features/finance/money_tables.dart` باسمٍ
///  **محايدٍ لا يذكر منصّة** (`moneyTablesProvider`) — كي لا يعود أحدٌ
///  يظنّه خاصاً بالمكتب — ثم وُصِّل بالشاشات:
///
///  | الشاشة | النسخة |
///  |---|---|
///  | `debts_section` | الهاتف — وفيها البحثُ لكلِّ حرف |
///  | `profits_section` | الهاتف |
///  | `daily_income_screen` | الهاتف — نظيرُ لوحة المكتب (أربعُ قراءات) |
///  | `statement_section` | **النسختان** (المكتبُ يعرضها في تبويبه) |
///  | `debts_desktop` · `home_desktop` · `profits_desktop` | المكتب |
///
///  ## وهذه الحزمةُ حارسٌ ضد تكرار الخطأ نفسِه
///
///  الخطأُ لم يكن في الشيفرة بل في **الغفلة**: أُصلحت نسخةٌ ونُسيت الأخرى.
///  فالحارسُ يفحص **كلَّ** شاشةٍ ماليةٍ في النسختين ويسقط إن قرأت جدولاً
///  في بنائها — فلا يمكن أن يتكرّر السؤالُ نفسُه.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// نصُّ أولِ `build` في الملف حتى إغلاقه.
String _buildBody(String src) {
  final i = src.indexOf('Widget build(BuildContext context)');
  expect(i, greaterThan(0), reason: 'لا دالةَ بناءٍ في الملف');
  final end = src.indexOf('\n  }', i);
  expect(end, greaterThan(i));
  return src.substring(i, end);
}

void main() {
  /// الشاشاتُ المالية التي أُصلحت — بنسختها، ولا يجوز أن تقرأ جدولاً في
  /// بنائها بعد اليوم.
  const fixed = <String, String>{
    'lib/features/finance/debts_section.dart': 'الهاتف — الديون',
    'lib/features/finance/profits_section.dart': 'الهاتف — الأرباح',
    'lib/features/finance/statement_section.dart': 'النسختان — كشف الحساب',
    'lib/features/records/daily_income_screen.dart': 'الهاتف — دخلُ اليوم',
    'lib/features/desktop/screens/debts_desktop.dart': 'المكتب — الديون',
    'lib/features/desktop/screens/home_desktop.dart': 'المكتب — اللوحة',
    'lib/features/desktop/screens/profits_desktop.dart': 'المكتب — الأرباح',
  };

  group('م230/١ — لا شاشةَ ماليةً تقرأ جدولاً في بنائها', () {
    for (final e in fixed.entries) {
      test('${e.value}  (${e.key.split('/').last})', () {
        final f = File(e.key);
        expect(f.existsSync(), isTrue, reason: 'الملفُّ موجود');
        final build = _buildBody(f.readAsStringSync());
        for (final t in [
          'records.getAll()',
          'prosthetics.getAll()',
          'debts.getAll()',
        ]) {
          expect(build.contains(t), isFalse,
              reason: 'قراءةٌ كاملةٌ في البناء (${e.value}): $t');
        }
        // م281/ي-1 · **م303** — المصادرُ المشتركةُ صارت **أربعةً** كلُّها في
        // `money_tables.dart`: الكاملُ `moneyTablesProvider`، والمقصورُ
        // على شهرٍ `monthMoneyTablesProvider`، والمقصورُ على مدىً
        // `rangeMoneyTablesProvider`، والمقصورُ على **يومٍ**
        // `dayMoneyTablesProvider` (م303) — وكلُّ مقصورٍ **يُعيد الكاملَ
        // حرفياً عند إطفاء مفتاحِه**. فالعقدُ نفسُه لم يُخفَّف: لا قراءةَ
        // جدولٍ في البناء، والبياناتُ من الملفِّ المشتركِ المذكَّرِ لا من
        // الشاشة. وتوسيعُ القائمةِ هنا **إضافةُ مصدرٍ مشروعٍ** لا تخفيفُ
        // شرط — والشرطُ الحقيقيُّ (`getAll()` في البناء) فوقَه كما هو.
        expect(
            const [
              'moneyTablesProvider',
              'monthMoneyTablesProvider',
              'rangeMoneyTablesProvider',
              'dayTablesProvider',
              // م311 — ومصدرُ الديونِ وحدَها: مُعرَّفٌ في الملفِّ المشترك،
              // يراقب نفسَ النبضات، ويُرجع نتيجةَ `getAll()` نفسَها. فهو
              // مصدرٌ مذكَّرٌ مشروعٌ لا نسخةٌ ثانيةٌ قد تتقادم.
              'debtsOnlyProvider',
              // تحديثُ صياغةٍ لا إضعافُ حارس (م470).
              // م470 — كشفُ الحساب مذكَّرٌ **مقصورٌ على مداه**: يراقب نفسَ
              // النبضات، ويُعيد الكاملَ حرفياً عند إطفاء مفتاحه (نمطُ
              // `rangeMoneyTablesProvider`) — وتكافؤُه في m470_finance_scoped.
              'statementTablesProvider',
              // E2 — نفسُه مع دفعِ الاسم والعيادة إلى SQL (مجموعةٌ أعمّ).
              'statementTablesFilteredProvider',
            ].any(build.contains),
            isTrue,
            reason: 'يجب أن تقرأ من أحد المصادر المذكَّرة المشتركة');
      });
    }
  });

  group('م230/٢ — المصدرُ واحدٌ محايدُ الاسم وصحيحُ المراقبة', () {
    late String ms;

    setUpAll(() {
      final f = File('lib/features/finance/money_tables.dart');
      expect(f.existsSync(), isTrue,
          reason: 'موضعٌ مشتركٌ لا داخل شاشةِ منصّةٍ بعينها');
      ms = f.readAsStringSync();
    });

    test('الاسمُ لا يذكر منصّة — وهذا سببُ الفجوة الأصلي', () {
      expect(ms.contains('final moneyTablesProvider'), isTrue);
      // اسمٌ فيه `desk` يعيد الظنَّ بأنه خاصٌّ بالمكتب فتُنسى نسخةُ الهاتف.
      expect(ms.toLowerCase().contains('deskledger'), isFalse);
      expect(ms.contains('/desktop/'), isFalse);
    });

    test('يراقب نبضتي البيانات وحدَهما', () {
      final prov = ms.substring(ms.indexOf('final moneyTablesProvider'));
      expect(prov.contains('patientsRevProvider'), isTrue);
      expect(prov.contains('financeRevProvider'), isTrue);
      for (final wrong in [
        'currencyProvider',
        'appConfigProvider',
        'ratesEnabledProvider',
        'debtsClinicFilterProvider',
        'authProvider', // درسُ م219: دورةُ اعتمادٍ أسقطت 478 اختباراً
      ]) {
        expect(prov.contains(wrong), isFalse,
            reason: 'مراقبةٌ تُبطل الذاكرةَ بلا تغيّرِ بيانات: $wrong');
      }
    });

    test('ولا مصدرَ ثانياً لنفس الجداول في أيِّ شاشة', () {
      // نسختان في الذاكرة = عملٌ مضاعفٌ عند كلِّ نبضة، **واحتمالُ أن تُبطَل
      // إحداهما دون الأخرى فتظهر شاشتان بأرقامٍ مختلفةٍ لحظةً**.
      for (final path in fixed.keys) {
        final s = File(path).readAsStringSync();
        expect(s.contains('final moneyTablesProvider'), isFalse,
            reason: 'المزوّدُ يُعرَّف مرةً واحدةً في ملفه المشترك: $path');
      }
    });
  });

  group('م230/٣ — ما هو مشتركٌ أصلاً يبقى مشتركاً', () {
    test('الأرشيفُ ومنطقُ الشهر والوصلاتُ ليست في مجلد المكتب', () {
      // هذه الملفاتُ تخدم النسختين — فنقلُ أيِّها إلى `desktop/` انحدارٌ
      // يحرم الهاتفَ من الإصلاح، وهو عينُ الخطأ الذي كشفه المالك.
      for (final p in [
        'lib/features/archive/archive_screen.dart',
        'lib/features/archive/month_stats.dart',
        'lib/features/appointments/appointments_logic.dart',
        'lib/data/repositories/debts_repository.dart',
        'lib/data/db/schema_sql.dart',
        'lib/features/finance/money_tables.dart',
      ]) {
        expect(File(p).existsSync(), isTrue, reason: 'مفقود: $p');
        expect(p.contains('/desktop/'), isFalse,
            reason: 'ملفٌ مشتركٌ لا يجوز أن يسكن مجلدَ المكتب: $p');
      }
    });

    test('مكاسبُ م225 و م226 و م227 و م228 حاضرةٌ في الملفات المشتركة', () {
      expect(File('lib/data/db/schema_sql.dart').readAsStringSync(),
          contains('idx_debts_data_date'));
      final ms = File('lib/features/archive/month_stats.dart')
          .readAsStringSync();
      expect(ms, contains('debtsByIdIndex'));
      expect(ms, contains('groupByMonth'));
      expect(File('lib/features/appointments/appointments_logic.dart')
          .readAsStringSync(), contains('debtsByNameIndex'));
      expect(File('lib/features/archive/archive_screen.dart')
          .readAsStringSync(), contains('archiveMonthsProvider'));
    });
  });

  // ══ م317 — 🔴 وقائمةُ المرضى: **الترقيمُ على الجهازين** ══
  //
  // أعاد المالكُ سؤالَ م230 نفسَه على حزمةٍ أخرى: «كلُّ التحسينات شملت
  // الهاتف والكمبيوتر صح؟» — فكان الجوابُ **لا**. فالحارسُ يتوسّع: لا
  // يكفي أن تُصلَح الشاشتان الماليّتان، بل **قائمةُ المرضى** كذلك.
  //
  // ⚠️ وهذا حارسُ **وصولٍ لا سرعة**: يُثبت أنّ النسختين تنادِيان مسارَ
  // الصفحةِ وتفتحان له باباً ينمو — لا أنّ إحداهما «أسرع».
  group('م317 — ترقيمُ قائمةِ المرضى على النسختين', () {
    const screens = <String, String>{
      'lib/features/patients/patients_tab.dart': 'الهاتف — قائمةُ المرضى',
      'lib/features/desktop/screens/records_desktop.dart':
          'المكتب — لوحُ السجلات',
    };

    for (final e in screens.entries) {
      group(e.value, () {
        late String src;
        setUpAll(() => src = File(e.key).readAsStringSync());

        test('تنادي مسارَ الصفحة', () {
          expect(
              src.contains('clinicPageRowsProvider') ||
                  src.contains('clinicsPageRowsProvider'),
              isTrue,
              reason: '🔴 ${e.value} لا يُرقَّم ⇒ الفجوةُ عادت: تحسينٌ '
                  'وصل جهازاً ونُسي الآخر (وهو عينُ ما كشفه المالكُ مرّتين)');
        });

        test('🔴 وللصفحةِ بابٌ ينمو — وإلا صار الترقيمُ حجباً (م315)', () {
          expect(src.contains('ScrollController'), isTrue,
              reason: '🔴 لا مُتحكِّمَ تمريرٍ ⇒ لا وسيلةَ لبلوغِ ما بعد '
                  'الصفحة الأولى');
          expect(src.contains('_pageOffset += kClinicPageSize'), isTrue,
              reason: '🔴 الحدُّ لا يكبر ⇒ ${e.value} يُخفي مرضى كما فعلت '
                  'نسخةُ 2283 بالهاتف');
          expect(src.contains('maxScrollExtent'), isTrue,
              reason: '🔴 التوسيعُ لا يُربط بقاعِ القائمة');
        });

        test('والعدُّ المعروضُ يُصرّح بالكامل ما بقيت صفحات', () {
          expect(src.contains('من \$'), isTrue,
              reason: '🔴 العددُ المعروضُ وحدَه يقول للمالك إنّ عيادتَه '
                  'أصغرُ ممّا هي — وهو نصفُ بلاغِ «20 اسم بس»');
        });
      });
    }

    test('ومزوّدا الصفحةِ في الملفِّ المشترك لا في شاشةِ منصّة', () {
      final shared =
          File('lib/features/patients/patients_tab.dart').readAsStringSync();
      expect(shared.contains('final clinicPageRowsProvider'), isTrue);
      expect(shared.contains('final clinicsPageRowsProvider'), isTrue);
      final desk =
          File('lib/features/desktop/screens/records_desktop.dart')
              .readAsStringSync();
      expect(desk.contains('final clinicsPageRowsProvider'), isFalse,
          reason: '🔴 المزوّدُ يُعرَّف مرّةً واحدةً في الملفِّ المشترك (م230)');
    });
  });
}

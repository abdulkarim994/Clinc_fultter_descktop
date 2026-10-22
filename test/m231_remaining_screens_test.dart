/// م231 — **آخرُ الشاشات التي كانت تقرأ الجداولَ كاملةً.**
///
///  ## الجذرُ المقيس — وهو أكبرُ رقمٍ في كلِّ هذه الحملة
///
///  م230 أصلح سبعَ شاشاتٍ مالية. وبقيت **شاشةُ إضافةِ السجل** — أكثرُ شاشةٍ
///  تُستعمل في العيادة — وفيها ما هو **أسوأُ من عيب الديون**:
///
///  | الموضع | الحدث | ما كان يجري |
///  |---|---|---|
///  | `onChanged: _refreshNameSuggestions` | كلُّ حرفٍ في الاسم | **ثلاثةُ مسوحٍ كاملة** |
///  | `onChanged: _refreshPhoneSuggestions` | كلُّ رقمٍ في الهاتف | **ثلاثةُ مسوحٍ كاملة** |
///
///  والمقيس على 20 ألف صفٍّ **مشفَّرة**:
///
///   • ثمانيةُ أحرفٍ في الاسم: **1,715.1 ← 213.1 م.ث = 8.1×** (قراءات 21 ← 3)
///   • عشرةُ أرقامٍ في الهاتف: **2,024.3 ← 11.1 م.ث = 182.8×** (قراءات 30 ← 3)
///   • الخزينة: **615.8 م.ث لكلِّ بناء ← صفر** (تسعُ قراءات)
///   • ملفُّ المريض: **265.9 م.ث** (خمسُ قراءات)
///   • تبويبُ المواعيد: **224.4 م.ث لكلِّ نقرةِ يوم** (أربعُ قراءات)
///
///  أي أن كتابةَ اسمِ مريضٍ ورقمِ هاتفه في شاشةِ الإدخال كانت تكلّف **قريباً
///  من أربعِ ثوانٍ** من العملِ الحاجب. وهذا وحدَه يفسّر التلعثمَ الذي شعر به
///  المالك أكثرَ من أيِّ شيءٍ سبق.
///
///  ## خطأٌ ارتكبتُه هنا، وأبطله القياسُ فأُصلح المصدرُ لا الاختبار
///
///  كتبتُ أولاً أن «الانفصالَ صحيحٌ في الاتجاهين»: أن جداولَ المال تُبطَل بـ
///  `patientsRev`/`financeRev` وحدَهما، وأن `apptRev` شأنُ المواعيد فقط.
///
///  **فأسقطت الحزمةُ ثلاثةَ اختباراتِ م169.** والسببُ مسارٌ حقيقيٌّ يكتب
///  **سجلَّ زيارةٍ** يحمل حقلَ موعدٍ ثم يزيد `apptRev` **وحدَه** — فبقيت
///  جداولُ المال على نسختها القديمة و**اختفى الموعدُ المشتقُّ من جدول
///  الأسبوع**. أي أن `apptRev` نبضةُ بياناتٍ أيضاً، بالواقع لا بالتصنيف.
///
///  فصارت `MoneyTables` تراقب النبضاتِ الثلاث. والثمنُ ضئيلٌ ومحسوب: الحجزُ
///  فعلُ مستخدمٍ نادر، والكتابةُ لكلِّ حرفٍ لا تمسّ `apptRev` إطلاقاً — فكلُّ
///  مكاسبِ م225…م231 باقيةٌ كما قِيست.
///
///  ويبقى مزوّدُ المواعيد منفصلاً لسببٍ قائم: جدولُ المواعيد ليس جدولَ مال،
///  فدمجُه يُحمّل كلَّ شاشةٍ ماليةٍ قراءةَ جدولٍ لا تستعمله.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/utils/js_compat.dart'
    show getCurrentDate;
import 'package:dental_clinic_flutter/core/utils/uid.dart' show genId;
import 'package:dental_clinic_flutter/features/appointments/appointments_table.dart'
    show appointmentsTableProvider;
import 'package:dental_clinic_flutter/features/appointments/appointments_tab.dart'
    show apptRevProvider;
import 'package:dental_clinic_flutter/features/finance/finance_screen.dart'
    show financeRevProvider;
import 'package:dental_clinic_flutter/features/finance/money_tables.dart'
    show moneyTablesProvider;
import 'package:dental_clinic_flutter/features/records/home_logic.dart'
    show localNameSearch, phoneFirstSearch;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

/// نصُّ أولِ `build` في الملف حتى إغلاقه.
String _buildBody(String src) {
  final i = src.indexOf('Widget build(BuildContext context)');
  expect(i, greaterThan(0), reason: 'لا دالةَ بناءٍ في الملف');
  final end = src.indexOf('\n  }', i);
  expect(end, greaterThan(i));
  return src.substring(i, end);
}

void main() {
  // ═══ الجزءُ الأول: برهانٌ سلوكيٌّ على قاعدةٍ حقيقية ═══════════════════
  group('م231/١ — سلوكُ المصدرين على قاعدةٍ حقيقية', () {
    late Directory tmp;
    late ProviderContainer c;

    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('m231_');
      c = ProviderContainer(overrides: [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(tmp.path),
      ]);
      final auth = c.read(authServiceProvider);
      await auth.register('doc@clinic.ly', 'secret12');
      await auth.login('doc@clinic.ly', 'secret12', remember: true);
    });

    tearDown(() {
      c.dispose();
      tmp.deleteSync(recursive: true);
    });

    void seedVisit(String name, String phone) {
      c.read(reposProvider).records.upsertLocal({
        'id': genId(),
        'patient_name': name,
        'name': name,
        'phone': phone,
        'date': '2026-06-05',
        'amount': 100,
        'payment': 'كاش',
        'clinic': 'ع1',
      });
    }

    void seedAppt(String name, String date) {
      c.read(reposProvider).appointments.upsertLocal({
        'id': genId(),
        'name': name,
        'date': date,
        'time': '10:00',
        'clinic': 'ع1',
      });
    }

    test('اقتراحاتُ الاسم: من المذكّر = من القراءةِ المباشرة', () {
      seedVisit('عبدالكريم الإبراهيم', '0912345678');
      seedVisit('عبدالله سالم', '0918888888');
      seedVisit('محمد حسين', '0925555555');

      final repos = c.read(reposProvider);
      final tb = c.read(moneyTablesProvider);
      for (final q in ['عب', 'عبد', 'محم', 'لا-أحد']) {
        final direct = localNameSearch(q,
            selectedClinic: '',
            records: repos.records.getAll(),
            prosthetics: repos.prosthetics.getAll(),
            debts: repos.debts.getAll());
        final memo = localNameSearch(q,
            selectedClinic: '',
            records: tb.records,
            prosthetics: tb.prosthetics,
            debts: tb.debts);
        expect([for (final s in memo) s.name], [for (final s in direct) s.name],
            reason: 'اقتراحاتُ «$q» — عدداً وترتيباً واسماً');
      }
      // وبالإيجاب: بحثٌ حقيقيٌّ يُرجع نتيجةً فعلاً وإلا كانت المقارنةُ بلا معنى.
      expect(
          localNameSearch('عب',
              selectedClinic: '',
              records: tb.records,
              prosthetics: tb.prosthetics,
              debts: tb.debts),
          isNotEmpty);
    });

    test('اقتراحاتُ الهاتف: من المذكّر = من القراءةِ المباشرة', () {
      seedVisit('عبدالكريم', '0912345678');
      seedVisit('سالم', '0912349999');
      final repos = c.read(reposProvider);
      final tb = c.read(moneyTablesProvider);
      for (final q in ['09', '0912', '09123456', '0999']) {
        final direct = phoneFirstSearch(q,
            selectedClinic: '',
            records: repos.records.getAll(),
            prosthetics: repos.prosthetics.getAll(),
            debts: repos.debts.getAll());
        final memo = phoneFirstSearch(q,
            selectedClinic: '',
            records: tb.records,
            prosthetics: tb.prosthetics,
            debts: tb.debts);
        expect([for (final s in memo) s.name], [for (final s in direct) s.name],
            reason: 'اقتراحاتُ الهاتف «$q»');
      }
      // ملاحظةٌ مقيسة: `phoneFirstSearch` تطابق الهاتفَ **كاملاً** لا
      // بادئةً (`normPhoneDigits(r) != ph ⇒ تخطَّ`). فالإيجابُ بالرقم التام.
      expect(
          phoneFirstSearch('0912345678',
              selectedClinic: '',
              records: tb.records,
              prosthetics: tb.prosthetics,
              debts: tb.debts),
          isNotEmpty,
          reason: 'الرقمُ التامُّ يطابق — والبادئةُ لا، بالتصميم');
    });

    test('الكتابةُ المالية تُبطل جداولَ المال فوراً', () {
      seedVisit('أ', '0911111111');
      final before = c.read(moneyTablesProvider);
      expect(before.records.length, 1);
      seedVisit('ب', '0922222222');
      c.read(financeRevProvider.notifier).state++;
      final after = c.read(moneyTablesProvider);
      expect(identical(before.records, after.records), isFalse);
      expect(after.records.length, 2);
    });

    test('المواعيدُ مذكّرة، ونبضةُ الموعد تُبطلها فوراً', () {
      // A1 — النافذةُ = آخر 31 يوماً + القادم، فنبذر بتاريخ اليوم.
      final today = getCurrentDate();
      seedAppt('عبدالكريم', today);
      final a = c.read(appointmentsTableProvider);
      final b = c.read(appointmentsTableProvider);
      expect(identical(a, b), isTrue, reason: 'قراءةٌ ثانيةٌ = نفسُ الكائن');
      expect(a.length, 1);

      seedAppt('سالم', today);
      c.read(apptRevProvider.notifier).state++;
      final after = c.read(appointmentsTableProvider);
      expect(identical(a, after), isFalse);
      expect(after.length, 2, reason: 'الحجزُ يظهر فوراً — لا يتأخّر');
    });

    test('**نبضةُ الموعد نبضةُ بياناتٍ أيضاً** — تصحيحٌ فرضه القياس', () {
      seedVisit('أ', '0911111111');
      seedAppt('أ', '2026-09-01');
      // ⚠ المقارنةُ على **القائمة** لا على السجل: سجلُّ Dart قيمةٌ، و
      //   `identical` عليه ليس ضماناً — والقائمةُ هي ما يُعاد قراؤه فعلاً.
      final money0 = c.read(moneyTablesProvider).records;
      final appts0 = c.read(appointmentsTableProvider);

      // (أ) **الانحدارُ الذي أسقطته الحزمةُ فعلاً — وهو الاختبارُ الأهمّ.**
      //
      //   ظننتُ أن نبضةَ الموعد لا تخصّ جداولَ المال، فأسقطت الحزمةُ ثلاثةَ
      //   اختباراتِ م169: مسارٌ حقيقيٌّ يكتب **سجلَّ زيارةٍ** يحمل حقلَ موعدٍ
      //   ثم يزيد `apptRev` **وحدَه**، فبقيت جداولُ المال على نسختها القديمة
      //   واختفى الموعدُ المشتقُّ من جدول الأسبوع. فالصحيحُ أن `apptRev`
      //   نبضةُ بياناتٍ أيضاً — وهذا يُثبته هنا بالسلوك.
      seedVisit('ج', '0933333333');
      c.read(apptRevProvider.notifier).state++;
      final money1 = c.read(moneyTablesProvider).records;
      expect(identical(money0, money1), isFalse,
          reason: 'نبضةُ الموعد **يجب** أن تُبطل جداولَ المال — وإلا اختفى '
              'الموعدُ المشتقُّ من سجلِّ الزيارة');
      expect(money1.length, 2, reason: 'السجلُّ الجديدُ ظاهرٌ فوراً');

      // (ب) والمواعيدُ تُبطَل بنبضتها كذلك.
      expect(identical(appts0, c.read(appointmentsTableProvider)), isFalse);

      // (ج) ومع ذلك يبقى المزوّدانِ منفصلَين: جدولُ المواعيد ليس جدولَ مال،
      //     فلا يُحمَّل كلُّ شاشةٍ ماليةٍ قراءةَ جدولٍ لا تستعمله.
      final src = File('lib/features/finance/money_tables.dart')
          .readAsStringSync();
      expect(src.contains('appointments.getAll()'), isFalse,
          reason: 'جداولُ المال لا تقرأ جدولَ المواعيد');
      expect(src.contains('apptRevProvider'), isTrue,
          reason: 'لكنها **تراقب** نبضتَه — وهذا هو التصحيح');
      final at = File('lib/features/appointments/appointments_table.dart')
          .readAsStringSync();
      expect(at.contains('apptRevProvider'), isTrue);
    });
  });

  // ═══ الجزءُ الثاني: حارسٌ بنيويٌّ على النسختين ═══════════════════════════
  group('م231/٢ — لا شاشةَ باقيةً تقرأ جدولاً في بنائها', () {
    const screens = <String, String>{
      'lib/features/records/add_record_screen.dart': 'الهاتف — إضافةُ سجل',
      'lib/features/finance/treasury_section.dart': 'النسختان — الخزينة',
      'lib/features/patients/patient_profile_screen.dart':
          'النسختان — ملفُّ المريض',
      'lib/features/appointments/appointments_tab.dart':
          'الهاتف — تبويبُ المواعيد',
      'lib/features/desktop/screens/appointments_desktop.dart':
          'المكتب — المواعيد',
    };

    for (final e in screens.entries) {
      test('${e.value}  (${e.key.split('/').last})', () {
        final f = File(e.key);
        expect(f.existsSync(), isTrue);
        final src = f.readAsStringSync();
        final build = _buildBody(src);
        for (final t in [
          'records.getAll()',
          'prosthetics.getAll()',
          'debts.getAll()',
          'appointments.getAll()',
        ]) {
          expect(build.contains(t), isFalse,
              reason: 'قراءةٌ كاملةٌ في البناء (${e.value}): $t');
        }
        expect(
            build.contains('moneyTablesProvider') ||
                build.contains('appointmentsTableProvider') ||
                src.contains('moneyTablesProvider') ||
                // تحديثُ صياغةٍ لا إضعافُ حارس (م470).
                // م470 — الخزينةُ على المقصورِ المذكَّر وحدَه (الشهرُ من
                // `monthMoneyTablesProvider` والروابطُ بالمعرّف) — تكافؤُه
                // في m470_finance_scoped.
                src.contains('monthMoneyTablesProvider'),
            isTrue,
            reason: 'يجب أن تقرأ من مصدرٍ مذكّر');
      });
    }

    test('**مُعالِجا الكتابةِ لكلِّ حرفٍ** لا يقرآن جدولاً — أخطرُ موضعَين', () {
      final src =
          File('lib/features/records/add_record_screen.dart').readAsStringSync();
      for (final fn in ['_refreshNameSuggestions', '_refreshPhoneSuggestions']) {
        final i = src.indexOf('void $fn(');
        expect(i, greaterThan(0), reason: 'الدالةُ $fn موجودة');
        // حتى نهايةِ الدالة (أولُ `\n  }` بعدها).
        final body = src.substring(i, src.indexOf('\n  }', i));
        for (final t in [
          'records.getAll()',
          'prosthetics.getAll()',
          'debts.getAll()',
        ]) {
          expect(body.contains(t), isFalse,
              reason: '$fn تُنادى **لكلِّ حرف** — لا يجوز فيها $t');
        }
        // 🔴 م470 — تحديثُ صياغةٍ لا إضعافُ حارس: المصدرُ المذكّرُ صار
        // `EntrySuggestIndex` (دليلٌ مفهرسٌ مذكَّرٌ بنبضات البيانات نفسِها)
        // بدل الجداول الكاملة. والخاصّيةُ المحروسة كما هي — لا قراءةَ جدولٍ
        // لكلِّ حرف — وتكافؤُ الناتج حرفاً بحرف في
        // `test/m470_entry_suggestions_test.dart`.
        expect(body.contains('moneyTablesProvider'), isFalse,
            reason: '$fn لا تحمّل التاريخ كلَّه لكلِّ حرف');
        expect(
            body.contains(fn == '_refreshNameSuggestions'
                ? '_suggest.names('
                : '_suggest.phones('),
            isTrue,
            reason: '$fn يجب أن تقرأ من الدليل المذكّر');
      }
      // والوصلُ نفسُه ما زال قائماً — لم نحذف الاقتراحات.
      expect(src.contains('onChanged: _refreshNameSuggestions'), isTrue);
      expect(src.contains('onChanged: _refreshPhoneSuggestions'), isTrue);
    });

    test('**فحصُ التعارضِ يقرأ طازجاً بقصد** — حدُّ التذكيرِ المعلَن', () {
      // أسقطت الحزمةُ اختبارَين حين غذّيتُ فحصَ التعارض من قائمةٍ مذكّرة:
      // فصحّةُ **قرارِ منعٍ قاطعٍ** صارت رهينةَ أن يكون كلُّ كاتبٍ قد نبض
      // نبضتَه. والقراءةُ هنا **واحدةٌ عند فتحِ النموذج** لا لكلِّ حرف، فلا
      // مكسبَ في تذكيرها وفيه هشاشة. فالحدُّ مقصودٌ ومكتوب.
      final d = File('lib/features/desktop/screens/appointments_desktop.dart')
          .readAsStringSync();
      final ci = d.indexOf('Future<bool> _conflictOk(');
      expect(ci, greaterThan(0), reason: 'دالةُ فحصِ التعارض موجودة');
      final conflict = d.substring(ci, d.indexOf('\n  }', ci));
      expect(conflict.contains('appointmentsTableProvider'), isFalse,
          reason: 'فحصُ التعارض لا يقرأ من ذاكرة — أسقطت الحزمةُ اختبارَين');
      expect(conflict.contains('reposProvider).appointments.getByDate('), isTrue,
          reason: 'بل طازجاً من المستودع');
      // A1 — نموذجُ المكتب لم يعد يحمل قائمةَ مواعيدَ كاملة أصلاً.
      expect(
          d.contains('appointments: ref.read(reposProvider).appointments'),
          isFalse,
          reason: 'نموذجُ المكتب لا يُمرَّر الجدولَ كلَّه');
      final m = File('lib/features/appointments/appointments_tab.dart')
          .readAsStringSync();
      final wi = m.indexOf('void _openWizard(');
      expect(wi, greaterThan(0));
      // ⚠ `_openWizard` وسائطُها مُسمّاةٌ على أسطر، فتُغلق بـ`\n  }) {` —
      //   والبحثُ الساذجُ عن `\n  }` كان يقف عندها فيعطي نافذةً بطول 107
      //   محرفاً، أي حارساً يفحص التوقيعَ لا الجسد. فنبدأ بعد بدء الجسد.
      final wBody = m.indexOf('}) {', wi);
      expect(wBody, greaterThan(wi), reason: 'بدايةُ جسدِ الدالة');
      final wizard = m.substring(wBody, m.indexOf('\n  }', wBody + 4));
      expect(wizard.length, greaterThan(400),
          reason: 'نافذةٌ قصيرةٌ = حارسٌ يفحص لا شيء');
      expect(wizard.contains('.getByDate(date)'), isTrue,
          reason: 'A1 — ورقةُ الهاتف: يومُ الموعد طازجٌ من المستودع');
      // ومع ذلك المالُ فيها غيرُ طازجٍ لكلِّ حرف — فالحدُّ على جدولِ المواعيد
      // وحدَه. م470: وصار المالُ صفوفَ الاسم وحدَه (`ApptNameRows`) لقطةً
      // طوالَ عمرِ الورقة، بدل الجداول الكاملة المذكّرة.
      expect(wizard.contains('ApptNameRows(repos)'), isTrue);
      expect(wizard.contains('moneyTablesProvider'), isFalse);
    });

    test('مصدرُ المواعيد مشتركٌ لا مكتبيّ، ويُعرَّف مرةً واحدة', () {
      const p = 'lib/features/appointments/appointments_table.dart';
      expect(File(p).existsSync(), isTrue);
      expect(p.contains('/desktop/'), isFalse,
          reason: 'ملفٌ مشتركٌ — درسُ م230: مجلدُ المكتب يحرم الهاتف');
      for (final s in [
        'lib/features/appointments/appointments_tab.dart',
        'lib/features/desktop/screens/appointments_desktop.dart',
        'lib/features/desktop/screens/appointments_week_view.dart',
      ]) {
        expect(File(s).readAsStringSync().contains(
            'final appointmentsTableProvider'), isFalse,
            reason: 'لا نسخةَ ثانيةً من مصدرِ المواعيد: $s');
      }
    });
  });
}

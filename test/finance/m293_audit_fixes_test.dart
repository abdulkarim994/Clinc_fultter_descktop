/// م293 — حارسُ **إصلاحاتِ تدقيقِ م292 الأربعة**.
///
/// أبلغ المالكُ بعد م291 أنّ البطءَ باقٍ، فأُطلق تدقيقٌ شاملٌ (م292) على كلِّ
/// شاشةٍ وكلِّ جدول. وأخرج **أربعةَ عيوبٍ قابلةٍ للإصلاح فوراً**:
///
///   ١) `_TreasuryDetailScreen` (الهاتف) بقي على المصدر الكامل — **وفات
///      م280**، ونظيرُه المكتبيُّ مقصورٌ ⇒ خرقُ §17-٣ في الاتجاه المعاكس.
///   ٢) المختبراتُ (الهاتفُ والمكتب) تمسح الجداولَ **في `build`** مع
///      `onChanged → setState` بلا تأجيل ⇒ مسحٌ كاملٌ لكلِّ حرفٍ يُكتب.
///   ٣) `_movesTable` في سجلِّ التحاليل تمسح الثلاثةَ في **كلِّ إطار** —
///      فمكسبُ م291 ذهب إلى مزوّد الصفوف وبقي أثقلُ جزءٍ خارجَه.
///   ٤) `expenses` بلا فهرسِ تاريخٍ مفرد ⇒ مجموعُ الشهر مسحٌ كامل.
///
/// ## 🔴 وأخطرُ ما في التدقيق: **لماذا لم يمسك حارسُ م280 العيبَ الأول**
///
/// حارسُ م280/٤ يفحص أنّ **الملفَّ** يحتوي `monthMoneyTablesProvider(` —
/// وشاشةُ الملخّص في الملفِّ نفسِه تُشبعه. فبقي صنفٌ ثانٍ كاملَ القراءة في
/// ملفٍّ «أخضر» بلا أن يُلاحظ. وهذا نمطُ **«حارسٌ يُطمئن ولا يحرس»** (§17-٤)،
/// وهو أخطرُ من لا حارس. فحارسُ م293 يفحص **الصنفَ** لا الملف.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/features/finance/treasury_logic.dart';
import 'package:flutter_test/flutter_test.dart';

import 'money_db_fixture.dart' hide JMap;
import 'money_fingerprint.dart' show diffMoney;

/// الشيفرةُ الحيّةُ بلا تعليقات — فلا يُحسب ذكرُ المعرّف في تعليقٍ عربيٍّ
/// استعمالاً (مصيدةٌ موثّقة في هذا المشروع: حارسٌ بقي أخضرَ لأن اسمَ الملف
/// باقٍ في تعليق).
String liveCode(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

/// جسمُ **صنفٍ** بعينه من الشيفرة الحيّة — لا الملفُّ كلُّه.
///
/// 🔴 هذه الدالةُ **جوهرُ م293**: الفحصُ على مستوى الملفِّ هو ما سمح للعيب
/// الأول أن يعيش. تُقتطع من سطر `class <الاسم>` حتى `class` التالي.
String classBody(String path, String className) {
  final lines = liveCode(path).split('\n');
  var start = -1;
  for (var i = 0; i < lines.length; i++) {
    if (RegExp('^class\\s+$className\\b').hasMatch(lines[i].trimLeft())) {
      start = i;
      break;
    }
  }
  if (start < 0) {
    throw StateError('لم يُوجد الصنفُ «$className» في $path — '
        'أُعيد تسميتُه؟ الحارسُ يجب أن يُحدَّث لا أن يُحذف.');
  }
  var end = lines.length;
  for (var i = start + 1; i < lines.length; i++) {
    if (RegExp(r'^class\s+\w+').hasMatch(lines[i].trimLeft())) {
      end = i;
      break;
    }
  }
  return lines.sublist(start, end).join('\n');
}

const _treasuryMobile = 'lib/features/finance/treasury_section.dart';
const _treasuryDesktop = 'lib/features/desktop/screens/treasury_desktop.dart';
const _labsMobile = 'lib/features/labs/labs_tab.dart';
const _labsDesktop = 'lib/features/desktop/screens/labs_desktop.dart';
const _labsScoped = 'lib/features/labs/labs_scoped.dart';
const _analyses = 'lib/features/finance/analyses_registry.dart';
const _migrations = 'lib/data/db/migrations.dart';

void main() {
  group('م293 — إصلاحاتُ تدقيق م292', () {
    late MoneyFixture fx;

    setUpAll(() => fx = buildMoneyFixture());
    tearDownAll(() => fx.dispose());

    // ── ١) توأمُ الخزينة ────────────────────────────────────────────────
    test('١ — 🔴 حارسٌ على **الصنف**: شاشةُ تفصيلِ الخزينة مقصورة', () {
      final body = classBody(_treasuryMobile, '_TreasuryDetailScreenState');
      expect(body.contains('monthMoneyTablesProvider(widget.month)'), isTrue,
          reason: '🔴 شاشةُ التفصيل عادت إلى المصدر الكامل. وهذا ما فات '
              'م280 سنةً كاملةً لأنّ حارسَه كان على الملفِّ لا الصنف');
      // ولا يُبنى `TreasurySlice` من مصدرٍ كاملٍ في هذا الصنف.
      expect(body.contains('ref.watch(moneyTablesProvider);'), isFalse,
          reason: 'قراءةٌ كاملةٌ مُسندةٌ لمتغيّرٍ ⇒ الشريحةُ قد تُبنى منها');
    });

    test('٢ — 🔴 و`allPros`/`allDebts` تبقيان **كاملتين** في التوأمين', () {
      // هذا الشاهدُ يحرس الاتجاهَ المعاكس: التقصيرُ هنا **يُخفي مالاً**.
      // `prosCaseRows` تُخرج «حالاتِ الشهر + دفعاتِ ديونِ الشهور السابقة»
      // (م157)، فدفعةُ اليومَ على تركيبةٍ من شهرٍ ماضٍ تحتاج التركيبةَ
      // الأمَّ ودَينَها — وكلاهما خارجَ نافذةِ الشهر.
      //
      // تحديثُ صياغةٍ لا إضعافُ حارس (م470).
      // م470 — «الكمالُ» المطلوبُ كمالُ **الروابط** لا كمالُ الجدول: صارتا من
      // `prosCaseLinkTables` (بالمعرّف، من أيِّ شهر) — وتكافؤُهما مع الجدولين
      // الكاملين مُثبَتٌ حقلاً بحقلٍ في m470_finance_scoped. والمحظورُ باقٍ:
      // لا تُؤخذان من جداولِ الشهر المقصورة.
      for (final f in [_treasuryMobile, _treasuryDesktop]) {
        final code = liveCode(f);
        expect(code.contains('_prosLinks(tb).prosthetics') && code.contains('treasuryStoredScopeRows('), isTrue,
            reason: '$f — `allPros` يجب أن تكون روابطَ كاملة');
        expect(code.contains('_prosLinks(tb).debts') && code.contains('treasuryStoredScopeRows('), isTrue,
            reason: '$f — `allDebts` يجب أن تكون روابطَ كاملة');
        for (final bad in ['allPros: tb.prosthetics', 'allDebts: tb.debts']) {
          expect(code.contains(bad), isFalse,
              reason: '🔴 $f — جداولُ الشهر تُخفي دفعاتِ الشهور السابقة');
        }
      }
    });

    test('٣ — 🔴 وصفرُ فرقٍ ماليّ: شريحةٌ مقصورةٌ = شريحةٌ كاملة', () {
      // الإصلاحُ الوحيدُ في م293 الذي يمسّ مساراً ماليّاً هو توأمُ الخزينة.
      // فيُثبَت حقلاً بحقلٍ على كلِّ شهرٍ وكلِّ عيادةٍ في العيّنة.
      const pct = 40;
      var compared = 0;
      for (final month in fx.months) {
        final scopedRecs = fx.repos.records.getForMonth(month).cast<JMap>();
        final scopedPros = fx.repos.prosthetics.getForMonth(month).cast<JMap>();

        final sFull = TreasurySlice(month,
            records: fx.records, prosthetics: fx.prosthetics, debts: fx.debts);
        final sScoped = TreasurySlice(month,
            records: scopedRecs, prosthetics: scopedPros, debts: fx.debts);

        for (final clinic in fx.clinics) {
          // 🔴 و`allPros`/`allDebts` **كاملتان في الحالين** — كما في الكود.
          final a = prosCaseRows(sFull, clinic,
              allDebts: fx.debts, allPros: fx.prosthetics, doctorPct: pct);
          final b = prosCaseRows(sScoped, clinic,
              allDebts: fx.debts, allPros: fx.prosthetics, doctorPct: pct);

          expect(b.length, a.length,
              reason: '$month/$clinic — عددُ صفوفِ الحالات اختلف');
          Map<String, int> fp(List<ProsCaseRow> rows) => {
                for (final r in rows) ...{
                  '${r.id}.total': (r.total * 100).round(),
                  '${r.id}.paid': (r.paid * 100).round(),
                  '${r.id}.remaining': (r.remaining * 100).round(),
                  '${r.id}.labShare': (r.labShare * 100).round(),
                  '${r.id}.units': (r.units * 100).round(),
                  '${r.id}.isDebtPay': r.isDebtPay ? 1 : 0,
                  '${r.id}.otherPays': r.otherMonthPays.length,
                },
              };
          final d = diffMoney(fp(a), fp(b));
          expect(d, isEmpty,
              reason: '🔴 $month/$clinic — فرقٌ ماليّ: $d');
          compared += a.length;
        }
      }
      expect(compared, greaterThan(0),
          reason: 'بلا صفوفِ حالاتٍ في العيّنة لا معنى للمقارنة');
    });

    // ── ٢) المختبرات ───────────────────────────────────────────────────
    test('٤ — 🔴 المختبراتُ لا تمسح جدولاً في `build` (التوأمان)', () {
      for (final f in [_labsMobile, _labsDesktop, _labsScoped]) {
        final code = liveCode(f);
        for (final t in ['prosthetics', 'debts', 'records']) {
          expect(code.contains('repos.$t.getAll()'), isFalse,
              reason: '🔴 $f — `repos.$t.getAll()` رجع إلى `build`. '
                  'وحقلُ البحث ينادي `setState` بلا تأجيل ⇒ مسحٌ كاملٌ '
                  'لكلِّ حرفٍ (نقضُ §17-١ في موضعين معاً)');
        }
      }
    });

    test('٥ — 🔴 المكتبُ: الفترةُ مقصورة **والمستحقُّ المفتوحُ عابرٌ للفترات**',
        () {
      // تحديثُ صياغةٍ لا إضعافُ حارس (المرحلة 8 — قرارُ «الفترة المختارة
      // فقط»): شاشةُ المكتب صارت تقرأ تركيباتِ الفترة (شهر/سنة) وديونَها
      // ودفعاتِها، أمّا عدّادُ «غير مدفوعة» والمستحقُّ فمن استعلامٍ منفصلٍ
      // عابرٍ للفترات (`labsOpenDueTables`) — فلا تنقلب حالةُ تحصيلٍ ولا
      // يختفي دَينٌ بتغيّر الفترة. ومخرجُ الطوارئ ما زال التاريخَ الكامل
      // المذكَّر (`labsDeskTablesProvider`). التكافؤُ بالقرش في
      // p8_labs_scoped_test.
      final code = liveCode(_labsDesktop);
      expect(code.contains('labsDeskDataProvider('), isTrue,
          reason: 'المكتبُ يقرأ بياناتِ الفترة + المفتوحَ من المزوّد المذكَّر');
      expect(code.contains('monthMoneyTablesProvider'), isFalse,
          reason: '🔴 جداولُ الشهر وحدَها تُخفي المستحقَّ المفتوحَ القديم');
      final scoped = liveCode(_labsScoped);
      expect(scoped.contains('labsOpenDueTables(repos, labs)'), isTrue,
          reason: '🔴 المستحقُّ المفتوحُ يجب أن يُقرأ عابراً للفترات');
      expect(scoped.contains('labsDeskTablesProvider(k.labsJson)'), isTrue,
          reason: 'مخرجُ الطوارئ: التاريخُ الكاملُ المذكَّر');
      // والهاتفُ يعرض فترةً فيقرأ فترةً (شهرٌ افتراضياً = صفوفُ الشهر نفسُها).
      expect(liveCode(_labsMobile).contains('labsPeriodProsProvider(period)'),
          isTrue,
          reason: 'الهاتفُ يعرض فترةً فيقرأ فترة');
    });

    // ── ٣) سجلُّ التحاليل ───────────────────────────────────────────────
    test('٦ — 🔴 `_movesTable` و`_print` من المزوّد المذكَّر لا من مسحٍ', () {
      final code = liveCode(_analyses);
      // المسحُ الكاملُ الوحيدُ المسموحُ هو **داخل المزوّد** المذكَّر.
      final inProvider = code.contains('analysesPhoneIndexProvider');
      expect(inProvider, isTrue, reason: 'المزوّدُ المذكَّرُ مفقود');
      // ولا مسحَ في أيِّ صنفِ واجهة.
      for (final cls in [
        '_AnalysesRegistryCardState',
        '_AnalysesRegistryCard',
      ]) {
        String body;
        try {
          body = classBody(_analyses, cls);
        } on StateError {
          continue; // اسمٌ غيرُ موجودٍ في هذه النسخة — يفحصه التاليُ
        }
        for (final t in ['records', 'prosthetics', 'debts']) {
          expect(body.contains('repos.$t.getAll()'), isFalse,
              reason: '🔴 $cls يمسح `$t` — مكسبُ م291 يذهب هنا');
        }
      }
    });

    test('٧ — 🔴 والقوائمُ لا تُقصَر في التحاليل: الهويةُ تحتاج المشيَ (م181)',
        () {
      // صفُّ التحليل غالباً **بلا هاتف** (على قاعدة المالك: 106 من 8,693)،
      // فهويتُه تُحلُّ بالمشي على `analysisOf` ⇐ `debtId` ⇐ `recordId`.
      // وتقصيرُ القوائم يقطع السلسلةَ ⇒ الصفُّ يُنسب إلى **سميِّ صاحبه**.
      // وهذا خطأُ **هويةِ مريضٍ** لا خطأُ سرعة.
      final code = liveCode(_analyses);
      expect(code.contains('records.getForMonth'), isFalse,
          reason: '🔴 تقصيرُ السجلات يقطع سلسلةَ الهوية');
      expect(code.contains('prosthetics.getForMonth'), isFalse,
          reason: '🔴 تقصيرُ التركيبات يقطع سلسلةَ الهوية');
      expect(code.contains('debts.getForMonth'), isFalse,
          reason: '🔴 والديونُ لا تُقصَر أبداً — قاعدةُ المالك');
      // 🔴 و«الأوّلُ يفوز» في خريطةِ الخام محفوظٌ — **حراسةُ دلالةٍ لا اسم**.
      //
      // أمسك هذا الحارسُ نقلَ الخريطة إلى خاصّةٍ مؤجَّلةٍ في م294 (تغيّر اسمُ
      // المتغيّر المحلّي) — وهو **سقوطٌ نافع**: أيُّ نقلٍ لهذا الكود يجب أن
      // يُعيد تأكيدَ الدلالة لا أن يمرّ صامتاً. فالفحصُ على النمط:
      // `putIfAbsent(normPhone(...)` موجودٌ، وإسنادٌ بـ`[...] =` غائب.
      expect(
          RegExp(r'putIfAbsent\(\s*normPhone\(').hasMatch(code), isTrue,
          reason: '🔴 «الأوّلُ يفوز» ضاع — `[]=` تجعل **الأخيرَ** يفوز ⇒ '
              'يتغيّر الرقمُ المعروض للمالك');
      expect(RegExp(r'\[normPhone\([^)]*\)\]\s*=').hasMatch(code), isFalse,
          reason: '🔴 إسنادٌ مباشرٌ إلى الخريطة ⇒ الأخيرُ يفوز');
    });

    // ── ٤) فهرسُ المصروفات ─────────────────────────────────────────────
    test('٨ — فهرسُ تاريخٍ **مفردٌ** للمصروفات', () {
      final code = liveCode(_migrations);
      expect(code.contains('idx_expenses_date ON expenses(date)'), isTrue,
          reason: '🔴 فهرسا المصروفات مركّبان (يبدآن بـ`clinic_id` أو '
              '`category`)، وكلُّ استعلاماتِ المدى تقيّد التاريخَ وحدَه ⇒ '
              'مسحٌ كامل. وهي م279 نفسُها في جدولٍ آخر');
    });

    test('٩ — والفهرسُ يُنشأ فعلاً في قاعدةٍ حقيقية', () {
      // شاهدٌ تنفيذيٌّ لا نصّيّ: الفهرسُ موجودٌ في `sqlite_master` بعد
      // الهجرات. فحارسٌ نصّيٌّ وحدَه يبقى أخضرَ لو فشلت الهجرةُ صامتةً.
      final idx = fx.db
          .query("SELECT name FROM sqlite_master WHERE type = 'index' "
              "AND tbl_name = 'expenses'")
          .map((r) => '${r['name']}')
          .toSet();
      expect(idx, contains('idx_expenses_date'),
          reason: '🔴 الهجرةُ لم تُنشئ الفهرسَ — فهارسُ المصروفات: $idx');
    });
  });
}

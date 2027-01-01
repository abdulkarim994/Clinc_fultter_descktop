/// اختبارات م263 (خارطةُ الطريق ج-1 · ج-2 · ج-3 · ج-4) — قائمةُ المرضى:
/// تذكيرُ الصفوف ومهلةُ البحث في التوأمين.
///
/// ## الجذرُ المقيس
///
/// `clinicPatients(...)` كان يُستدعى **داخل `build` مباشرةً** في التوأمين
/// (`patients_tab.dart` و`records_desktop.dart`) بلا أيِّ تذكير، وحقلا
/// البحث كانا يستدعيان `setState` مع **كلِّ ضغطةِ مفتاح**. فكانت كلُّ
/// ضغطةٍ تعيد بناءَ خريطةِ المرضى وصفوفِهم من الجداول كاملة.
///
/// والقياسُ على عتادِ خادم (لا هاتف):
///
/// | السجلات | المرضى | بناءُ الخريطة | **بناءُ الصفوف** | الفلترة |
/// |---|---|---|---|---|
/// | 2,000 | 500 | 129 مث | 50 مث | 17 مث |
/// | 10,000 | 2,500 | 350 مث | 232 مث | 40 مث |
/// | 30,000 | 7,500 | 856 مث | **717 مث** | 77 مث |
///
/// أي **717 مث لكلِّ حرف** عند 30 ألف سجل — وعلى هاتفٍ متوسط أربعةُ
/// أضعافِ ذلك. وهذا وحدَه أكبرُ من كلِّ ما عالجته حزمةُ «ب» مجتمعة.
///
/// ## لماذا **تذكيرٌ** لا **ترقيمُ صفحات**
///
/// شاراتُ المال في الصف تُحسب داخل `clinicPatients` بوراثةِ الهوية
/// (م181/م90): صفُّ دينٍ أو دفعةٍ بلا هاتفٍ يرث هويتَه من صفِّ منشئِه.
/// وهذه معرفةٌ **عابرةٌ للصفوف** — فترقيمُ الصفحات يقطعها ويُنتج شاراتٍ
/// خاطئةً، وهو خطأٌ أسوأُ من البطء. وحزمةُ «د» ستحدُّ بياناتِ الجهاز
/// أصلاً، فالتذكيرُ هو الصوابُ هنا.
///
/// ## ما تحرسه هذه الاختبارات
///   • **تذكيرٌ حقيقيّ** على المزوّد الحقيقيّ: نفسُ كائنِ القائمة عبر
///     قراءاتٍ متتالية (§17-٤: البوّابةُ على العدد لا الزمن).
///   • **ولا يُشترى الأداءُ بصحّة**: نبضةُ بياناتٍ — ونبضةُ أرشفةٍ —
///     تُبطلان المذكَّرَ فعلاً.
///   • **الأرقامُ لا تتغيّر**: الصفوفُ من المزوّد مطابقةٌ حقلاً بحقل
///     للصفوف من الحساب المباشر.
///   • **ج-4**: الشاشاتُ الماليةُ تبقى على الجداول الكاملة **بقصد**.
///   • حرّاسٌ بنيويّون على الأسطر **العاملة** فقط (فخُّ م244).
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/finance/finance_screen.dart'
    show financeRevProvider;
import 'package:dental_clinic_flutter/features/finance/money_tables.dart'
    show moneyTablesProvider;
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:dental_clinic_flutter/features/patients/patients_tab.dart'
    show
        ClinicPatientsScreen,
        clinicRowsProvider,
        patientMapProvider,
        patientsRevProvider;
import 'package:flutter/material.dart' hide Row;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

typedef JMap = Map<String, Object?>;

/// يُعيد الملفَّ بلا أسطرِ التعليق — فخُّ م244 (تعليقٌ يقتبس الكودَ القديم
/// فيُطابقه الفحص) وقع مرتين في هذا المشروع؛ لا ثالثةَ.
String liveCode(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

// Only the local financial-card filter is debounced here. Thin canonical and
// source-bound historical discovery have separate query/intent contracts.
bool phoneFinancialFilterUsesAppliedQuery(String source) {
  final calls = RegExp(
    r'\bfilterClinicPatients\(\s*rows,\s*query:\s*([^,]+),',
  ).allMatches(source).toList();
  return calls.length == 1 && calls.single.group(1)!.trim() == '_query';
}

void main() {
  late Directory tmp;
  late ProviderContainer c;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m263_');
    c = ProviderContainer(
      overrides: [dbDirProvider.overrideWithValue(tmp.path)],
    );
    final repos = c.read(reposProvider);
    String nameOf(int k) => k == 7 ? 'زهرة المميزة' : 'مريض $k';
    for (var i = 0; i < 60; i++) {
      final d = (i % 28) + 1;
      repos.records.upsertLocal({
        'id': 'r$i',
        'name': nameOf(i % 12),
        'patient_name': nameOf(i % 12),
        'clinic': 'ع1',
        'phone': '09${(100000000 + (i % 12))}',
        'service': 'حشو',
        'amount': 100 + i,
        'payment': i.isEven ? 'كاش' : 'تحويل',
        'date': '2026-08-${d.toString().padLeft(2, '0')}',
      });
    }
    for (var i = 0; i < 12; i++) {
      repos.debts.upsertLocal({
        'id': 'd$i',
        'name': nameOf(i),
        'patient_name': nameOf(i),
        'clinic': 'ع1',
        'phone': '09${(100000000 + i)}',
        'totalAmount': 300 + i,
        'remaining': 300 + i,
        'status': 'active',
        'date': '2026-08-10',
      });
    }
  });

  tearDown(() {
    c.dispose();
    tmp.deleteSync(recursive: true);
  });

  group('م263/أ — تذكيرُ صفوف العيادة (ج-1 · ج-2)', () {
    test(
      '🔴 الشاهدُ السالب: الحسابُ المباشرُ يُنتج قائمةً جديدةً كلَّ مرة',
      () {
        final tb = c.read(moneyTablesProvider);
        final map = c.read(patientMapProvider);
        List<ClinicPatientRow> direct() => clinicPatients(
          'ع1',
          patientMap: map,
          records: tb.records,
          prosthetics: tb.prosthetics,
          debts: tb.debts,
          archivedKeys: const <String>{},
        );
        final a = direct();
        final b = direct();
        expect(
          identical(a, b),
          isFalse,
          reason:
              'هذا ما كان يقع مع **كلِّ ضغطةِ مفتاح**: 717 مث عند '
              '30 ألف سجل',
        );
        expect(a.length, b.length);
        expect(
          a.isNotEmpty,
          isTrue,
          reason: 'الاختبارُ لا يقيس شيئاً على فراغ',
        );
      },
    );

    test('✅ المزوّدُ يعيد **نفسَ** الكائن ما لم تتغيّر البيانات', () {
      final r1 = c.read(clinicRowsProvider('ع1'));
      final r2 = c.read(clinicRowsProvider('ع1'));
      final r3 = c.read(clinicRowsProvider('ع1'));
      expect(
        identical(r1, r2),
        isTrue,
        reason: 'إعادةُ رسمٍ (حرفُ بحثٍ، تبديلُ فرزٍ، فلتر دين) ⇒ صفرُ بناء',
      );
      expect(identical(r2, r3), isTrue);
      expect(r1.isNotEmpty, isTrue);
    });

    test('وكلُّ عيادةٍ مفتاحٌ مستقلٌّ (العائلةُ لا تخلط)', () {
      final a = c.read(clinicRowsProvider('ع1'));
      final b = c.read(clinicRowsProvider('عيادةٌ لا وجودَ لها'));
      expect(identical(a, b), isFalse);
      expect(b, isEmpty);
    });

    test('🔴 ولا يُشترى الأداءُ بصحّة: نبضةُ ماليةٍ تُبطل المذكَّر', () {
      final before = c.read(clinicRowsProvider('ع1'));
      c.read(financeRevProvider.notifier).state++;
      final after = c.read(clinicRowsProvider('ع1'));
      expect(
        identical(before, after),
        isFalse,
        reason: 'لو بقي المذكَّرُ بعد الكتابة لعُرضت شاراتُ مالٍ قديمة',
      );
      expect(after.length, before.length);
    });

    test('🔴 ونبضةُ الأرشفة تُبطله أيضاً (لا يبقى المؤرشَفُ ظاهراً)', () {
      final before = c.read(clinicRowsProvider('ع1'));
      c.read(patientsRevProvider.notifier).state++;
      final after = c.read(clinicRowsProvider('ع1'));
      expect(
        identical(before, after),
        isFalse,
        reason:
            'لو لم تُبطِل نبضةُ الأرشفةِ المذكَّرَ لبقي المريضُ '
            'المؤرشَفُ ظاهراً حتى إعادةِ التشغيل. (والإبطالُ يصل عبر '
            'مراقبتين معاً: `patientsRev` مباشرةً وداخل `moneyTables` — '
            'فإسقاطُ إحداهما وحدَها لا يُسقط هذا الاختبار، وهذا مقصود: '
            'المحروسُ هو السلوكُ لا سطرٌ بعينه.)',
      );
    });
  });

  group('م263/ب — لا يتغيّر رقمٌ بقرش (ج-2)', () {
    test('صفوفُ المزوّد مطابقةٌ حقلاً بحقلٍ للحساب المباشر', () {
      final tb = c.read(moneyTablesProvider);
      final direct = clinicPatients(
        'ع1',
        patientMap: c.read(patientMapProvider),
        records: tb.records,
        prosthetics: tb.prosthetics,
        debts: tb.debts,
        archivedKeys: const <String>{},
      );
      final memo = c.read(clinicRowsProvider('ع1'));

      expect(memo.length, direct.length);
      expect(direct.isNotEmpty, isTrue);
      var checkedDebt = false;
      for (var i = 0; i < direct.length; i++) {
        expect(memo[i].agg.name, direct[i].agg.name, reason: 'الصفُّ $i');
        expect(memo[i].agg.total, direct[i].agg.total, reason: 'الصفُّ $i');
        expect(
          memo[i].agg.debtRemaining,
          direct[i].agg.debtRemaining,
          reason: 'الصفُّ $i',
        );
        expect(
          memo[i].agg.visitCount,
          direct[i].agg.visitCount,
          reason: 'الصفُّ $i',
        );
        if (direct[i].agg.debtRemaining > 0) checkedDebt = true;
      }
      expect(
        checkedDebt,
        isTrue,
        reason: 'إثباتٌ على أرقامٍ حقيقيةٍ لا على أصفارٍ متساوية',
      );
    });
  });

  group('م263/ج — حرّاسٌ بنيويّون: التوأمان (ج-1 · ج-3)', () {
    const phone = 'lib/features/patients/patients_tab.dart';
    const desktop = 'lib/features/desktop/screens/records_desktop.dart';

    test('🔴 لا استدعاءَ مباشرٌ لـ clinicPatients في أيِّ من التوأمين', () {
      // النداءُ المشروعُ **داخلَ مزوّدٍ مذكَّر** لا في مسارِ الرسم.
      // وصاروا **ثلاثةً**: `clinicRowsProvider` (القائمةُ الكاملة) ·
      // `clinicPageRowsProvider` (صفحةُ عيادةٍ — الهاتف) ·
      // `clinicsPageRowsProvider` (صفحةُ نطاقٍ مدموج — المكتب، م317).
      // وكلُّهم مزوّدٌ مذكَّر، والاختيارُ بينهم في الشاشة بشروطٍ (م303).
      //
      // 🔴 والفحصُ يبقى على **العدد** لا الوجود: أيُّ نداءٍ رابعٍ يعني
      // غالباً عودةَ البناء إلى `build` — وهو جذرُ م263 نفسُه.
      final hits = 'clinicPatients('.allMatches(liveCode(phone)).length;
      expect(
        hits,
        3,
        reason:
            'المسموحُ ثلاثةُ نداءاتٍ داخل مزوّداتٍ مذكَّرة — وُجد '
            '$hits؛ وأيُّ زيادةٍ تعني عودةَ البناء إلى `build`',
      );
      expect(
        liveCode(desktop).contains('clinicPatients('),
        isFalse,
        reason: 'توأمُ المكتب يبني الصفوفَ في كلِّ رسمٍ — جذرُ م263',
      );
    });

    test('وكلُّ نداءٍ داخل جسمِ مزوّدِه لا داخل build', () {
      final live = liveCode(phone);
      // لكلِّ مزوّدٍ نداؤه، وقُربُ الموضعِ يُثبت أنه **في جسمه**.
      for (final prov in const [
        'final clinicRowsProvider',
        'final clinicPageRowsProvider',
        'final clinicsPageRowsProvider',
      ]) {
        final iProv = live.indexOf(prov);
        expect(iProv, greaterThanOrEqualTo(0), reason: '$prov غائب');
        final iCall = live.indexOf('clinicPatients(', iProv);
        expect(
          iCall > iProv && iCall - iProv < 1600,
          isTrue,
          reason: 'نداءُ $prov خارج جسمه ⇒ عاد البناءُ إلى مسار الرسم',
        );
      }
    });

    test('وكلاهما يقرأ من المزوّد المذكَّر نفسِه (§17-٣)', () {
      for (final f in [phone, desktop]) {
        expect(
          liveCode(f).contains('clinicRowsProvider('),
          isTrue,
          reason: '$f خارجَ المصدر المشترك',
        );
      }
    });

    test('🔴 ولا حقلَ بحثٍ يستدعي setState مع كلِّ حرف', () {
      final p = liveCode(phone);
      expect(p.contains('onChanged: (_) => setState(() {})'), isFalse);
      expect(p.contains('_onSearchChanged'), isTrue);

      final d = liveCode(desktop);
      expect(
        d.contains('onSearch: () => setState(() => _keyboardIndex = null)'),
        isFalse,
        reason: 'إعادةُ فلترةٍ وفرزٍ وبناءِ جدولٍ لكلِّ حرف',
      );
      expect(d.contains('_onSearchChanged'), isTrue);
    });

    test('والفلترةُ تقرأ النصَّ المُطبَّق لا محتوى الحقل لحظةً', () {
      // درسُ م262: قراءةُ الحقلِ لحظةً تُبطل المهلةَ من حيث لا يُشعر —
      // إعادةُ بناءٍ لسببٍ آخرَ تُطبّق كتابةً لم تنضج.
      expect(phoneFinancialFilterUsesAppliedQuery(liveCode(phone)), isTrue);
      expect(liveCode(desktop).contains('query: _searchCtl.text'), isFalse);
      for (final f in [phone, desktop]) {
        expect(liveCode(f).contains('query: _query'), isTrue, reason: f);
      }
    });

    test('financial-filter guard rejects raw and missing call controls', () {
      final source = liveCode(phone);
      expect(phoneFinancialFilterUsesAppliedQuery(source), isTrue);
      final call = RegExp(
        r'\bfilterClinicPatients\(\s*rows,\s*query:\s*_query,',
      );
      expect(call.allMatches(source), hasLength(1));
      final rawField = source.replaceFirstMapped(
        call,
        (match) => match[0]!.replaceFirst('_query,', 'searchCtl.text,'),
      );
      expect(phoneFinancialFilterUsesAppliedQuery(rawField), isFalse);
      expect(phoneFinancialFilterUsesAppliedQuery(''), isFalse);
      expect(phoneFinancialFilterUsesAppliedQuery('$source\n$source'), isFalse);
    });

    test('والمؤقّتُ يُلغى عند التخلّص في كليهما (درسُ م239)', () {
      for (final f in [phone, desktop]) {
        expect(
          liveCode(f).contains('_searchDebounce?.cancel()'),
          isTrue,
          reason:
              '$f: مؤقّتٌ حيٌّ بعد التخلّص يُسقط اختباراتِ الودجات '
              'بـ!timersPending',
        );
      }
    });
  });

  group('م263/هـ — مهلةُ البحث سلوكياً (ج-3)', () {
    /// الحارسُ البنيويُّ يثبت أن النمطَ موجود؛ وهذا يثبت أنه **موصولٌ
    /// فعلاً**: حروفٌ متتاليةٌ لا تُفلتر، وبعد المهلة تُفلتر مرةً واحدة.
    Future<void> boot(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2200);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [dbDirProvider.overrideWithValue(tmp.path)],
          child: const MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(body: ClinicPatientsScreen(clinicName: 'ع1')),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    testWidgets('🔴 حروفٌ متتاليةٌ ⇒ فلترةٌ واحدةٌ بعد المهلة لا لكلِّ حرف', (
      tester,
    ) async {
      await boot(tester);
      expect(
        find.textContaining('زهرة المميزة'),
        findsWidgets,
        reason: 'الشاشةُ لم تعرض القائمةَ أصلاً',
      );

      // Phase4 ordinary query uses thin registry hits, not these history-backed
      // financial rows. Exercise their explicitly local-rich activity filter;
      // retain every original debounce assertion rather than restoring the old
      // aggregate tier in ordinary search.
      await tester.tap(find.byKey(const Key('cp-tools')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('cp-sort-activity')));
      await tester.pumpAndSettle();

      final field = find.byType(TextField).first;
      for (final t in ['ز', 'زه', 'زهر', 'زهرة']) {
        await tester.enterText(field, t);
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(
        find.textContaining('مريض 3').evaluate().isNotEmpty,
        isTrue,
        reason: 'الفلترةُ وقعت فوراً ⇒ لا مهلةَ موصولة',
      );
      expect(find.byKey(const Key('phone-search-local-only')), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('زهرة المميزة'), findsWidgets);
      expect(
        find.textContaining('مريض 3'),
        findsNothing,
        reason: 'بعد المهلة يجب أن تُطبَّق الفلترة',
      );
    });

    testWidgets('ومسحُ النص يعيد القائمةَ كاملة', (tester) async {
      await boot(tester);
      final field = find.byType(TextField).first;
      await tester.enterText(field, 'زهرة');
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('مريض 3'), findsNothing);

      await tester.enterText(field, '');
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        find.textContaining('مريض 3').evaluate().isNotEmpty,
        isTrue,
        reason: 'المسحُ يجب أن يمرَّ بالمهلة نفسِها لا بمسارٍ فوريّ',
      );
    });

    testWidgets('pending rich query and clear survive unrelated rebuilds', (
      tester,
    ) async {
      await boot(tester);
      await tester.tap(find.byKey(const Key('cp-tools')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('cp-sort-activity')));
      await tester.pumpAndSettle();
      expect(find.textContaining('مريض 3'), findsWidgets);
      final mounted = ProviderScope.containerOf(
        tester.element(find.byType(ClinicPatientsScreen)),
        listen: false,
      );
      final field = find.byType(TextField).first;

      await tester.enterText(field, 'زهرة');
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const Key('phone-search-local-only')), findsOneWidget);
      mounted.read(patientsRevProvider.notifier).state++;
      await tester.pump();
      expect(find.textContaining('مريض 3'), findsWidgets);
      await tester.pump(const Duration(milliseconds: 179));
      expect(find.textContaining('مريض 3'), findsWidgets);
      await tester.pump(const Duration(milliseconds: 1));
      expect(find.textContaining('زهرة المميزة'), findsWidgets);
      expect(find.textContaining('مريض 3'), findsNothing);

      await tester.enterText(field, '');
      await tester.pump(const Duration(milliseconds: 100));
      mounted.read(patientsRevProvider.notifier).state++;
      await tester.pump();
      expect(find.textContaining('زهرة المميزة'), findsWidgets);
      expect(find.textContaining('مريض 3'), findsNothing);
      await tester.pump(const Duration(milliseconds: 179));
      expect(find.textContaining('مريض 3'), findsNothing);
      await tester.pump(const Duration(milliseconds: 1));
      expect(find.textContaining('مريض 3'), findsWidgets);
    });
  });

  group('م263/د — ج-4: الشاشاتُ الماليةُ تبقى على الجداول الكاملة بقصد', () {
    // الخزينةُ والأرباحُ وكشفُ الحساب تجمع على **كلِّ** الصفوف في المدى؛
    // تضييقُها بعيادةٍ أو بصفحةٍ يُسقط صفوفاً موروثةَ الهوية ويغيّر رقماً
    // مالياً. فبقاؤها على المصدر المذكَّر الكامل **قرارٌ لا سهو**.
    const finance = <String>[
      'lib/features/finance/treasury_section.dart',
      'lib/features/desktop/screens/treasury_desktop.dart',
      'lib/features/finance/statement_section.dart',
    ];

    test(
      'كلُّها على المصدر المذكَّر الكامل، ولا واحدةَ منها على صفوفِ عيادة',
      () {
        // تحديثُ صياغةٍ لا إضعافُ حارس (م470): خرج `moneyTablesProvider` من
        // هذه الشاشات إلى قراءاتٍ مقصورةٍ **بالمدى أو بالمعرّف** — لا بالعيادة —
        // وكلٌّ منها يُعيد المصدرَ الكاملَ نفسَه عند إطفاء مفتاحه. فالمقصدُ
        // المحروسُ نفسُه: لا شاشةَ ماليةً تُغذّى من صفوفِ عيادة (تُسقط الصفوفَ
        // موروثةَ الهوية)، ولا مزوّدَ مقصورٌ يستند إليها.
        const clinicScoped = [
          'clinicRowsProvider',
          'clinicPageRowsProvider',
          'clinicsPageRowsProvider',
        ];
        const sources = <String, List<String>>{
          'lib/features/finance/treasury_section.dart': [
            'treasuryLocalTablesProvider(',
            'prosCaseLinkTables(',
          ],
          'lib/features/desktop/screens/treasury_desktop.dart': [
            'treasuryLocalTablesProvider(',
            'prosCaseLinkTables(',
          ],
          'lib/features/finance/statement_section.dart': [
            'statementTables(',
            'ref.watch(_statementGroups(',
          ],
        };
        // Both treasury screens use this dedicated month reader. Guard
        // carried income dates and linked debts as well as the UI callers.
        final ledger = liveCode('lib/features/finance/treasury_read.dart');
        for (final source in [
          'repos.records.getForRange(',
          'repos.prosthetics',
          'repos.debts.getByIds(',
          'incomeDate',
          'repos.db.ownerClause()',
        ]) {
          expect(ledger.contains(source), isTrue, reason: source);
        }
        for (final bad in clinicScoped) {
          expect(ledger.contains(bad), isFalse, reason: bad);
        }
        expect(sources.keys.toSet(), finance.toSet());
        for (final f in finance) {
          final live = liveCode(f);
          for (final src in sources[f]!) {
            expect(
              live.contains(src),
              isTrue,
              reason: '$f لا يقرأ من المصدر المقصورِ المُثبَت ($src)',
            );
          }
          for (final bad in clinicScoped) {
            expect(
              live.contains(bad),
              isFalse,
              reason:
                  '$f تغذّى من صفوفِ عيادةٍ ($bad) — تضييقٌ يُسقط '
                  'صفوفاً موروثةَ الهوية ويغيّر رقماً مالياً',
            );
          }
        }
        // والمزوّداتُ المقصورةُ نفسُها: مخرجُ طوارئها المصدرُ الكاملُ حرفياً،
        // ولا واحدَ منها يقرأ صفوفَ عيادة.
        for (final f in [
          'lib/features/finance/money_tables.dart',
          'lib/features/finance/scoped_money_reads.dart',
        ]) {
          final live = liveCode(f);
          expect(
            live.contains('return ref.watch(moneyTablesProvider);'),
            isTrue,
            reason: '$f — مخرجُ الطوارئ ليس المصدرَ الكامل',
          );
          for (final bad in clinicScoped) {
            expect(live.contains(bad), isFalse, reason: '🔴 $f يقرأ $bad');
          }
        }
        String body(String src, String head) {
          final i = src.indexOf(head);
          expect(i, isNot(-1), reason: head);
          final rest = src.substring(i);
          return rest.substring(0, rest.indexOf('\n});') + 4);
        }

        final mt = liveCode('lib/features/finance/money_tables.dart');
        final sm = liveCode('lib/features/finance/scoped_money_reads.dart');
        for (final b in [
          body(mt, 'final rangeMoneyTablesProvider'),
          body(sm, 'final statementTablesProvider'),
        ]) {
          expect(
            b.contains(
              'if (!ref.watch(scopedMonthReadsProvider)) {\n'
              '    return ref.watch(moneyTablesProvider);',
            ),
            isTrue,
            reason: 'المفتاحُ مطفأٌ ⇒ المصدرُ الكاملُ نفسُه أوّلاً:\n$b',
          );
        }
      },
    );
  });
}

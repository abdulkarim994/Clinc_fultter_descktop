/// م299/ي-8 — **المرحلةُ ٣ · خطوة ٢: الوصلُ جُرِّب وتُراجَع عنه بقيدين
/// مقيسَين** — والبرهانُ باقٍ.
///
/// ## الخلاصةُ أوّلاً (فلا يُقرأ العنوانُ أوسعَ من الحقيقة)
///
/// م298 أثبت التصميمَ (×9.9 · صفرُ فرقٍ ماليّ · صفرُ مريضٍ يفوت). ثم فُتح
/// **الوصلُ** فظهر **قيدان لم يكونا في الحساب** — أحدهما دلاليٌّ والآخرُ
/// تنفيذيّ — فتُراجَع عن الوصل، **ولم يُشحن سطرُ إنتاجٍ واحد**. والمشحونُ:
/// هذا الملفُّ نفسُه — برهانُ صحّةٍ + حرّاسٌ يمنعان الغلطَ يومَ يُوصَل.
///
/// 🔴 **القيدُ المكتشف**: شاشةُ السجلات لا تعرض القائمةَ وحدَها — فيها
/// **بحثٌ شاملٌ** (`landingSearchResults`) يمشي على **خريطةِ المرضى كلِّها**.
/// فترقيمُ الخريطةِ يجعل البحثَ **يفقد نتائجَ صامتاً**: تكتب اسماً موجوداً
/// فلا يظهر، لا لأنه غيرُ موجودٍ بل لأنه خارجَ الصفحة. وذاك **أسوأُ من
/// البطء** — ويُخالف قاعدةَ المالك: لا نقصَ صامت.
///
/// ⇒ **فالترقيمُ يلزمه بحثٌ في القاعدة أوّلاً** (ي-5 · `patients_fts` مبنيٌّ
/// وغيرُ موصول). وهذا **ترتيبٌ لم تنصَّ عليه الخارطة** — كُشف بالوصل لا
/// بالقراءة، ويُسجَّل الآن.
///
/// ## 🔴🔴 وقيدٌ ثانٍ ظهر **بالتنفيذ لا بالقراءة**: عطلُ الإطار
///
/// وُصلت بطاقاتُ العيادات بالمصدر المقصور فعلاً، **فسقط اختبارُ م11** («حذف
/// المريض من اللوحة») بـ:
///
///     setState() or markNeedsBuild() called during build.
///     This UncontrolledProviderScope widget cannot be marked as needing
///     to build because the framework is already in the process of
///     building widgets.
///
/// و`monthMoneyTablesProvider` هو `Provider.autoDispose.family` — فمراقبتُه
/// من شاشةٍ **تُبطل مزوّداً آخرَ أثناء البناء** (الحذفُ ينبض `patientsRev`)
/// تُنتج إنشاءً/تخلُّصاً في لحظةٍ يمنعها Flutter.
///
/// ⚠️ **ولم أُداور العطل.** الشاشةُ هي **أكثرُ ما يستعمله المالكُ يومياً**،
/// و«حلٌّ يعمل في الاختبار» على مسارٍ كهذا يعني انهياراً عنده. فالوصلُ
/// **تُراجَع عنه**، وبقي **البرهانُ** — فالتصميمُ صحيحٌ والعائقُ تنفيذيٌّ
/// معروفٌ موضعُه، لا مجهول.
///
/// ## فالمشحونُ هنا: **البرهانُ وحدَه**
///
/// `clinicCards` تُرشّح صفوفَها بـ`date.substring(0,7) == month` ثم تحسب
/// (مرضى الشهر · زيارات · دخل · دفعاتُ ديونِ الشهر). فقراءةُ كلِّ التاريخ
/// لعرضِ شهرٍ **كلفةٌ بلا مقابل** تنمو مع عمرِ العيادة.
///
/// 🔴 **والديونُ تبقى كاملةً — شرطُ صحّةٍ لا تحسين**:
///
///   ١) `hasDebt` يستثني صفَّ الشهر إن كان مرتبطاً بدَينٍ **قد يكون من شهرٍ
///      آخر** ⇒ تقصيرُها يُدخل دخلاً **مرّتين**.
///   ٢) `cDebts` كلُّ ديونِ العيادة غيرِ المسدَّدة **بلا قيدِ شهر**.
///
/// والمصدرُ المقصور (م280) يُبقي الديونَ كاملةً **بالتصميم** — فالبديلُ صحيحٌ
/// بنيوياً لا بالحظّ. وهذا الملفُّ يُثبته حقلاً بحقل.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

typedef JMap = Map<String, Object?>;

const _ownerUid = 'm299-owner';

String liveCode(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

const _mobile = 'lib/features/patients/patients_tab.dart';
const _desktop = 'lib/features/desktop/screens/records_desktop.dart';

/// بصمةُ بطاقةٍ — كلُّ حقلٍ معروضٍ، والمالُ بالقروش (درسُ م281).
Map<String, Object> _fp(ClinicCard c) => {
      '${c.name}.patientCount': c.patientCount,
      '${c.name}.visitCount': c.visitCount,
      '${c.name}.income': (c.income * 100).round(),
      '${c.name}.debtCount': c.debtCount,
    };

void main() {
  group('م299 — بطاقاتُ العيادات مقصورةً على الشهر', () {
    late Directory tmp;
    late LocalDb db;
    late Repositories repos;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('m299_');
      db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
          encryptionKey: 'a' * 64);
      db.setOwnerUid(_ownerUid);
      repos = Repositories(db);
    });

    tearDown(() {
      db.close();
      tmp.deleteSync(recursive: true);
    });

    List<ClinicCard> cardsFrom(
      String month, {
      required List<JMap> recs,
      required List<JMap> pros,
      required List<JMap> dbts,
      List<String> clinics = const ['ع١', 'ع٢'],
    }) =>
        clinicCards(
          clinics: clinics,
          month: month,
          records: recs,
          prosthetics: pros,
          debts: dbts,
        );

    /// يقارن البطاقاتَ من المصدرين على شهرٍ واحد.
    void expectSame(String month, {String? why}) {
      final full = cardsFrom(month,
          recs: repos.records.getAll().cast<JMap>(),
          pros: repos.prosthetics.getAll().cast<JMap>(),
          dbts: repos.debts.getAll().cast<JMap>());
      // 🔴 المقصورُ: سجلاتٌ وتركيباتٌ بالشهر · **والديونُ كاملةٌ** كما
      // يفعل `monthMoneyTablesProvider` بالتصميم.
      final scoped = cardsFrom(month,
          recs: repos.records.getForMonth(month).cast<JMap>(),
          pros: repos.prosthetics.getForMonth(month).cast<JMap>(),
          dbts: repos.debts.getAll().cast<JMap>());

      final diffs = <String>[];
      for (var i = 0; i < full.length; i++) {
        final a = _fp(full[i]);
        final b = _fp(scoped[i]);
        for (final k in a.keys) {
          if (a[k] != b[k]) diffs.add('$k: كامل=«${a[k]}» مقصور=«${b[k]}»');
        }
      }
      expect(diffs, isEmpty, reason: '🔴 $month ${why ?? ''} — فرقٌ: $diffs');
    }

    test('١ — شهرٌ عاديّ: صفرُ فرق', () {
      repos.records.upsert({
        'id': 'r1',
        'name': 'أ',
        'clinic': 'ع١',
        'date': '2026-08-05',
        'amount': 1000,
        'service': 'حشوة',
      });
      repos.records.upsert({
        'id': 'r2',
        'name': 'ب',
        'clinic': 'ع٢',
        'date': '2026-08-06',
        'amount': 500,
        'service': 'قلع',
      });
      // وصفٌّ من شهرٍ آخرَ لا يجب أن يدخل.
      repos.records.upsert({
        'id': 'r3',
        'name': 'ج',
        'clinic': 'ع١',
        'date': '2026-07-20',
        'amount': 9999,
        'service': 'حشوة',
      });
      expectSame('2026-08');
      expectSame('2026-07');
    });

    test('٢ — 🔴 دَينٌ من شهرٍ **سابق** مرتبطٌ بصفِّ هذا الشهر', () {
      // أخطرُ حالةٍ: `hasDebt` يستثني الصفَّ من الدخل. ولو قُصِرت الديونُ
      // لَـ**دخل الدخلُ مرّتين** (مرّةً كصفٍّ ومرّةً كدفعةِ دَين).
      repos.records.upsert({
        'id': 'rec-aug',
        'name': 'د',
        'clinic': 'ع١',
        'date': '2026-08-10',
        'amount': 2000,
        'service': 'تلبيسة',
      });
      repos.debts.upsert({
        'id': 'debt-may',
        'name': 'د',
        'clinic': 'ع١',
        'recordId': 'rec-aug', // الدَّينُ أُنشئ في مايو ويشير لصفِّ أغسطس
        'date': '2026-05-01',
        'status': 'open',
        'remaining': 2000,
      });
      expectSame('2026-08', why: 'دَينُ مايو يستثني صفَّ أغسطس من الدخل');
    });

    test('٣ — 🔴 ودَينُ تركيبةٍ عابرٌ للشهور', () {
      repos.prosthetics.upsert({
        'id': 'pros-aug',
        'name': 'هـ',
        'clinic': 'ع٢',
        'date': '2026-08-12',
        'total': 3000,
        'prosType': 'زركون',
      });
      repos.debts.upsert({
        'id': 'debt-jun',
        'name': 'هـ',
        'clinic': 'ع٢',
        'prostheticId': 'pros-aug',
        'date': '2026-06-01',
        'status': 'open',
        'remaining': 3000,
      });
      expectSame('2026-08', why: 'دَينُ يونيو يستثني تركيبةَ أغسطس');
    });

    test('٤ — 🔴 وديونٌ غيرُ مسدَّدةٍ من سنواتٍ ماضية تُعدَّ كلُّها', () {
      // `cDebts` **بلا قيدِ شهرٍ إطلاقاً** — فتقصيرُ الديون يُنقص العدّاد.
      for (final y in ['2022', '2023', '2024', '2025']) {
        repos.debts.upsert({
          'id': 'd-$y',
          'name': 'و$y',
          'clinic': 'ع١',
          'date': '$y-03-01',
          'status': 'open',
          'remaining': 100,
        });
      }
      repos.records.upsert({
        'id': 'r-now',
        'name': 'ز',
        'clinic': 'ع١',
        'date': '2026-08-01',
        'amount': 700,
        'service': 'حشوة',
      });
      expectSame('2026-08', why: 'أربعةُ ديونٍ قديمةٍ يجب أن تُعدَّ');
      // وشاهدٌ مباشرٌ على العدّاد نفسِه.
      final scoped = cardsFrom('2026-08',
          recs: repos.records.getForMonth('2026-08').cast<JMap>(),
          pros: repos.prosthetics.getForMonth('2026-08').cast<JMap>(),
          dbts: repos.debts.getAll().cast<JMap>());
      expect(scoped.first.debtCount, 4,
          reason: '🔴 عدّادُ الديون نقص ⇒ الديونُ قُصِرت');
    });

    test('٥ — ودفعاتُ ديونِ الشهر تدخل الدخل', () {
      repos.debts.upsert({
        'id': 'd-old',
        'name': 'ح',
        'clinic': 'ع١',
        'date': '2026-05-01',
        'status': 'open',
        'remaining': 500,
      });
      repos.records.upsert({
        'id': 'pay-aug',
        'name': 'ح',
        'clinic': 'ع١',
        'date': '2026-08-15',
        'amount': 500,
        'isDebtPayment': true,
        'debtId': 'd-old',
      });
      expectSame('2026-08', why: 'دفعةُ أغسطس على دَينِ مايو');
    });

    test('٦ — 🔴 حارسُ النظير: التوأمان **على نفسِ المصدر** (§17-٣)', () {
      // الوصلُ تُراجَع عنه (عطلُ الإطار أعلاه)، فالحارسُ يمنع أن يُوصَل
      // **أحدُهما وحدَه** — وهو نصُّ الخرقِ الذي وقع في م293 للخزينة:
      // ملفٌّ «أخضر» وصنفٌ فيه كاملُ القراءة.
      final mobileScoped =
          liveCode(_mobile).contains('monthMoneyTablesProvider(month)');
      final desktopScoped =
          liveCode(_desktop).contains('monthMoneyTablesProvider(month)');
      expect(mobileScoped, desktopScoped,
          reason: '🔴 توأمٌ مقصورٌ والآخرُ كاملٌ ⇒ خرقُ §17-٣. '
              'الهاتف=$mobileScoped · المكتب=$desktopScoped');
    });

    test('٧ — 🔴 وحين يُوصَل: الديونُ لا تُقصَر في أيِّ توأم', () {
      // شرطُ الصحّة المقيسُ في هذا الملف. يُحرس **قبل** الوصل فلا يُنسى
      // يومَ يُوصَل — والتقصيرُ هنا يُدخل دخلاً مرّتين ويُنقص عدّادَ الديون.
      //
      // 🔴 **م470 — تحديثُ صياغةٍ لا إضعافُ حارس.** وُصلت البطاقاتُ فعلاً:
      // الشاشتان تقرآن `clinicCardsProvider` المشترك، ومصدرُه
      // `clinicCardTables` يجلب **كلَّ** دَينٍ مرتبطٍ بصفوف الشهر (من أيِّ
      // شهر، بـ`recordId`/`prostheticId`) وكلَّ دَينٍ مفتوح — لا ديونَ الشهر.
      // والخاصّيةُ المحروسة نفسُها تُفحص هنا نصّاً، وتُثبَت **سلوكاً** حقلاً
      // بحقل في `test/m470_clinic_cards_scoped_test.dart` (ومعه شاهدٌ سالبٌ
      // يُقصر الديونَ على الشهر فيرى الفرق).
      for (final f in [_mobile, _desktop]) {
        final code = liveCode(f).replaceAll(RegExp(r'\s+'), '');
        expect(code.contains('ref.watch(clinicCardsProvider('), isTrue,
            reason: '🔴 $f — البطاقاتُ خارجَ المصدر المشترك المُثبَت');
        expect(code.contains('debts.getForMonth'), isFalse,
            reason: '🔴 $f — تقصيرُ الديون يُدخل دخلاً مرّتين');
      }
      final src = liveCode('lib/features/finance/money_tables.dart');
      final body = src.substring(src.indexOf('MoneyTables clinicCardTables('));
      final fn = body.substring(0, body.indexOf('\n}') + 2);
      expect(fn.contains("getByJsonFieldIn('recordId'"), isTrue);
      expect(fn.contains("getByJsonFieldIn('prostheticId'"), isTrue);
      expect(fn.contains('openDebtsSuperset(repos)'), isTrue);
      expect(RegExp(r'debts\s*\.\s*get(ForMonth|ForRange|ByJsonDateRange)')
              .hasMatch(fn),
          isFalse,
          reason: '🔴 تقصيرُ الديون بالتاريخ يُدخل دخلاً مرّتين');
    });

    test('٨ — 🔴 والقائمةُ **لم تُرقَّم**: البحثُ الشاملُ يمنعه (ي-5 أوّلاً)',
        () {
      // حارسُ قرارٍ لا حارسُ كود: `landingSearchResults` يمشي على الخريطة
      // **كلِّها**. فترقيمُها يجعل البحثَ يفقد نتائجَ **صامتاً** — وذاك
      // أسوأُ من البطء. فيُمنع الترقيمُ حتى ينزل البحثُ إلى القاعدة (ي-5).
      //
      // وهذا الشاهدُ يسقط يومَ يُرقَّم شيءٌ قبل البحث، فيُذكّر بالترتيب.
      // 🔴 **تحديثُ صياغةٍ لا إضعافُ حارس (م392)**: كان يفحص السطرَ حرفياً
      //  `patientMap: ref.watch(patientMapProvider)`. وم392 استخرجت الخريطةَ
      //  إلى متغيّرٍ لأنّ **اقتراحاتِ رقمِ الملفّ** تحتاجها أيضاً — فتغيّر
      //  الإملاءُ والخاصّيّةُ المحروسةُ كما هي: القراءةُ للخريطة **كاملةً**
      //  ثمّ تمريرُها للبحث بلا تقصير. ⇒ يُفحص الأمران معاً.
      final code = liveCode(_mobile);
      expect(code.contains('ref.watch(patientMapProvider)'), isTrue,
          reason: '🔴 لم تُقرأ خريطةُ المرضى كاملةً');
      expect(code.contains('patientMap: patientMap'), isTrue,
          reason: '🔴 البحثُ الشاملُ لم يعد على الخريطة الكاملة ⇒ إن كان '
              'ذلك ترقيماً فهو **يفقد نتائجَ بحثٍ صامتاً**؛ ولا يجوز قبل '
              'وصلِ `patients_fts` (ي-5)');
      // ولا تقصيرَ تسلّل بين القراءةِ والتمرير.
      expect(code.contains('patientMapProvider).take('), isFalse,
          reason: '🔴 ترقيمٌ على الخريطة قبل نزولِ البحث إلى القاعدة');
    });
  });
}

/// م235 — **قيمةُ التحاليل في الإجمالي، وخيارُ طباعةٍ بلا المتبقي.**
///
///  ## طلبُ المالك، وقرارُه (أ)
///
///  «أضف قيمةَ التحاليل للإجمالي — في الملخّص المالي وطباعةِ PDF ملفِّ
///  المريض» + «أضف خيارَ PDF: طباعةٌ بدون المتبقي».
///
///  وقِستُ الشيفرةَ قبل السطر الأول فوجدتُ أن الطلبَ **يعكس قراراً مقصوداً
///  موثَّقاً** في `patients_logic.dart`:
///
///  > `} else if (!jsTruthy(r['isAnalysis'])) {`
///  > «التحليلُ لا يزيد عددَ الزيارات ولا الإجمالي — **دخلٌ مخبريٌّ معزول**»
///
///  و`grossTotal`/`total` **لا يخدمان الملفَّ وحدَه**: يُغذّيان **بطاقاتَ
///  العيادات وصفوفَ البحث والترتيب**. فعرضتُ الاختيارَين واختار المالكُ
///  **(أ)**: الإضافةُ عند **العرض** في الملفِّ وورقته، بلا مساسٍ بقلب الحساب.
///
///  **وهذه الحزمةُ تُثبت الشرطَين معاً**: أن التحاليلَ ظهرت في الملف، وأن
///  **ولا رقماً واحداً تغيّر** في بطاقات العيادات وصفوف البحث. الثاني أهمُّ
///  من الأول — فهو ما يجعل (أ) اختياراً حقيقياً لا وعداً.
///
///  ## ولماذا تُضاف إلى **الإجمالي والمدفوع معاً**
///
///  صفُّ التحليل يُكتب دائماً بـ`isDebt: 0` و`isDebtPayment: 0` مع وسيلةِ
///  دفع (`record_saver.dart:165` و`:591`) — أي **مقبوضٌ بالكامل ولا يمكن
///  أن يكون ديناً**. فإضافتُه للإجمالي وحدَه تكسر المعادلةَ المعروضة
///  «الإجمالي = المدفوع + المتبقي». وهذا مقيسٌ في هذه الحزمة لا مُدَّعى.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/utils/uid.dart' show genId;
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart'
    show buildPatientMap, clinicCards, clinicPatients, patientForClinic;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

void main() {
  group('م235/١ — الضمانةُ الجوهرية: (أ) لا تمسّ قلبَ الحساب', () {
    late Directory tmp;
    late ProviderContainer c;

    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('m235_');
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

    void visit(String name, num amount) {
      c.read(reposProvider).records.upsertLocal({
        'id': genId(),
        'patient_name': name,
        'name': name,
        'phone': '0912345678',
        'date': '2026-06-05',
        'amount': amount,
        'paid': amount,
        'payment': 'كاش',
        'clinic': 'ع1',
        'isAnalysis': 0,
        'isDebt': 0,
        'isDebtPayment': 0,
      });
    }

    /// صفُّ تحليلٍ كما يكتبه `record_saver` حرفياً.
    void analysis(String name, num price) {
      c.read(reposProvider).records.upsertLocal({
        'id': genId(),
        'patient_name': name,
        'name': name,
        'phone': '0912345678',
        'date': '2026-06-06',
        'amount': price,
        'payment': 'كاش',
        'clinic': 'ع1',
        'service': 'تحاليل',
        'isAnalysis': 1,
        'isDebt': 0,
        'isPros': 0,
        'isDebtPayment': 0,
      });
    }

    test('**بطاقاتُ العيادات لا تتغيّر بقرش** بعد إضافة تحليل', () {
      visit('عبدالكريم', 100);
      final repos = c.read(reposProvider);
      List<Object?> cards() => clinicCards(
            clinics: const ['ع1'],
            month: '2026-06',
            records: repos.records.getAll(),
            prosthetics: repos.prosthetics.getAll(),
            debts: repos.debts.getAll(),
          );
      final before = cards().map((e) => '$e').toList();
      expect(before, isNotEmpty);

      analysis('عبدالكريم', 75);
      final after = cards().map((e) => '$e').toList();
      expect(after, before,
          reason: 'قرارُ (أ): التحليلُ يظهر في الملفِّ لا في بطاقةِ العيادة');
    });

    test('**صفوفُ البحث لا تتغيّر بقرش** بعد إضافة تحليل', () {
      visit('عبدالكريم', 100);
      final repos = c.read(reposProvider);
      ({num gross, num total, num rem, int visits}) row() {
        final pm = buildPatientMap(repos.records.getAll(),
            repos.prosthetics.getAll(), repos.debts.getAll());
        final rows = clinicPatients('ع1',
            patientMap: pm,
            records: repos.records.getAll(),
            prosthetics: repos.prosthetics.getAll(),
            debts: repos.debts.getAll(),
            archivedKeys: const <String>{});
        expect(rows, isNotEmpty);
        final a = rows.first.agg;
        return (
          gross: a.grossTotal,
          total: a.total,
          rem: a.debtRemaining,
          visits: a.visitCount,
        );
      }

      final before = row();
      expect(before.gross, 100);
      analysis('عبدالكريم', 75);
      final after = row();
      expect(after.gross, before.gross, reason: 'الإجماليُّ الخام');
      expect(after.total, before.total, reason: 'المدفوع');
      expect(after.rem, before.rem, reason: 'المتبقي');
      expect(after.visits, before.visits,
          reason: 'التحليلُ لا يزيد عددَ الزيارات — كما كان');
    });

    test('وتجميعةُ الملفِّ نفسُها لا تحمل التحليل — فالإضافةُ عند العرض', () {
      visit('عبدالكريم', 100);
      analysis('عبدالكريم', 75);
      final repos = c.read(reposProvider);
      final agg = patientForClinic('عبدالكريم', 'ع1',
          records: repos.records.getAll(),
          prosthetics: repos.prosthetics.getAll(),
          debts: repos.debts.getAll());
      expect(agg, isNotNull);
      expect(agg!.grossTotal, 100,
          reason: 'قلبُ الحساب كما هو — والعرضُ يُضيف 75 فوقه');
      expect(agg.total, 100);
      // والصفُّ موجودٌ فعلاً في القائمة (وإلا كان الاختبارُ بلا معنى).
      final analyses = repos.records
          .getAll()
          .where((r) => '${r['isAnalysis']}' == '1')
          .toList();
      expect(analyses.length, 1);
      expect(analyses.first['amount'], 75);
    });

    test('**المعادلةُ محفوظة**: الإجمالي = المدفوع + المتبقي، قبلَ وبعد', () {
      visit('عبدالكريم', 100);
      analysis('عبدالكريم', 75);
      final repos = c.read(reposProvider);
      final agg = patientForClinic('عبدالكريم', 'ع1',
          records: repos.records.getAll(),
          prosthetics: repos.prosthetics.getAll(),
          debts: repos.debts.getAll())!;
      // كما تعرضه الشاشةُ بعد م235: الاثنان يزيدان بنفس القيمة.
      const anal = 75;
      expect(agg.grossTotal + anal, agg.total + anal + agg.debtRemaining,
          reason: 'إضافةُ التحاليل للإجمالي **وحدَه** كانت تكسر المعادلة');
      expect(agg.grossTotal + anal, 175);
      expect(agg.total + anal, 175);
    });
  });

  // ═══ بنيويّ: العرضُ والطباعةُ والنسختان ═══════════════════════════════
  group('م235/٢ — العرضُ والطباعةُ', () {
    late String prof;
    late String rep;

    setUpAll(() {
      prof = File('lib/features/patients/patient_profile_screen.dart')
          .readAsStringSync();
      rep = File('lib/features/print/reports.dart').readAsStringSync();
    });

    test('الملخّصُ يضمّ التحاليلَ في الإجمالي والمدفوع — كلُّ متغيّراته', () {
      // للملخّص أربعُ صيغٍ (مضغوطةٌ · موسّعةٌ عريضةٌ · موسّعةٌ ضيّقةٌ)، ولو
      // عُدِّلت واحدةٌ فقط لاختلف الرقمُ بين حالتَي عرضٍ لنفس المريض.
      final normalized = prof.replaceAll(RegExp(r'\s+'), '');
      expect(RegExp(r'n\(agg\.grossTotal\+anal,?\)').allMatches(normalized).length, 4,
          reason: 'أربعُ صيغِ الملخّص كلُّها');
      expect(RegExp(r'n\(agg\.total\+anal,?\)').allMatches(normalized).length, 4);
      // ولا صيغةٌ بقيت على الرقم القديم.
      expect(normalized.contains('n(agg.grossTotal),'), isFalse,
          reason: 'صيغةٌ لم تُعدَّل = رقمانِ مختلفانِ لنفس المريض');
      expect(normalized.contains('n(agg.total),'), isFalse);
    });

    test('التحاليلُ تُحسب مرةً لكلِّ بناء لا في أربعة مواضع (درسُ م234)', () {
      // The compact/server header already includes the receipts. Only
      // the legacy header reads them, once per identity cache.
      final normalized = prof.replaceAll(RegExp(r'\s+'), ' ');
      expect(normalized, contains('final anal = opening || compact || cents != null '
          '? 0 : (cache.analyses ??= _analysesTotal);'));
      expect(RegExp(r'\b_analysesTotal\b').allMatches(prof).length, 2,
          reason: 'تعريف واحد وقراءة واحدة من الذاكرة المؤقتة');
      final g = prof.substring(prof.indexOf('num get _analysesTotal'));
      final body = g.substring(0, g.indexOf('\n  }'));
      expect(body.contains("jsTruthy(r['isAnalysis'])"), isTrue);
      expect(body.contains('_records'), isTrue,
          reason: 'من الصفوف **بعد ترشيح الهوية** — لا من الجدول الكامل');
      expect(body.contains('.getAll()'), isFalse,
          reason: 'ولا قراءةً جديدةً — درسُ م234');
    });

    test('ورقةُ الـPDF: الإجمالي والمدفوع من الصفوف المطبوعة والتحاليل', () {
      // م451 — مصدرُ إجمالي الطباعة صار الصفوفَ المعروضة فعلياً؛ لا أصلَ
      // دينٍ مجمّعٍ يدخل مع دفعاته. يقرأ مسار الطباعة نطاقه الصريح، ويضيف
      // تحليل صفوفه المؤهلة؛ أما المديونية فتبقى من التجميعة.
      final normalized = prof.replaceAll(RegExp(r'\s+'), ' ');
      expect(
        normalized.contains(
          "for (final row in records) { if (jsTruthy(row['isAnalysis'])) analysisTotal += jsNumOr0(row['amount']); }",
        ),
        isTrue,
        reason: 'التحاليل تُحتسب من الصفوف المقروءة صراحةً للطباعة',
      );
      expect(
        normalized.contains(
          'totalServices: rows.fold<num>(0, (sum, row) => sum + row.paid) + analysisTotal',
        ),
        isTrue,
      );
      expect(
        normalized.contains(
          'totalPaid: rows.fold<num>(0, (sum, row) => sum + row.paid) + analysisTotal',
        ),
        isTrue,
      );
      expect(normalized.contains('totalRemaining: agg.debtRemaining'), isTrue);
    });

    test('**خيارُ بلا المتبقي**: يُسقط العمودَ والصندوق، ولا يضع صفراً', () {
      expect(rep.contains('bool hideRemaining = false,'), isTrue);
      // الرأسُ وخليةُ كلِّ صف وصندوقُ المجاميع، دون الاعتماد على تنسيق الأسطر.
      final normalized = rep.replaceAll(RegExp(r'\s+'), ' ');
      expect(normalized.contains("if (!hideRemaining) 'الدين',"), isTrue);
      expect(
        normalized.contains(
          "if (!hideRemaining) _cell(rows[i].debt > 0 ? _n(rows[i].debt) : '—')",
        ),
        isTrue,
        reason: 'الخليةُ تُسقط لا تُفرَّغ',
      );
      expect(
        normalized.contains(
          "if (!hideRemaining) _pfLedgerTotal('الرصيد المتبقي'",
        ),
        isTrue,
      );
      // وعرضُ الأعمدة يتبع: ستةٌ عند الإسقاط لا سبعةٌ بمفتاحٍ معلَّق.
      expect(rep.contains('columnWidths: hideRemaining'), isTrue,
          reason: 'مفتاحُ عمودٍ لا وجودَ له يُفسد التخطيط');
      // وما بقي لا يتغيّر: الإجماليُّ والمدفوعُ حاضرانِ في الحالتين.
      final bar = rep.substring(rep.indexOf("_pfLedgerTotal('إجمالي الخدمات'"));
      expect(bar.substring(0, 400).contains('if (!hideRemaining)'), isTrue);
      expect(bar.startsWith("_pfLedgerTotal('إجمالي الخدمات'"), isTrue,
          reason: 'إجماليُّ الخدمات غيرُ مشروط');
    });

    test('زرٌّ ثالثٌ بمفتاحٍ خاصّ، والأصلُ باقٍ', () {
      expect(prof.contains("Key('pp-act-print-nodebt')"), isTrue);
      expect(prof.contains('طباعة PDF بدون المتبقي'), isTrue);
      expect(prof.contains('_printPatientSummary(hideRemaining: true)'), isTrue);
      // والخيارُ الأصليُّ لم يُمَسّ.
      expect(prof.contains("Key('pp-act-print')"), isTrue);
      // واسمُ الملفِّ يفرّق النسختين فلا تُدهس إحداهما الأخرى في المشاركة.
      expect(prof.contains('_no_debt.pdf'), isTrue);
    });

    test('**لوحةُ الإجراءات تنزلق** — لا تفيض بإجراءٍ جديد', () {
      // الزرُّ الثالثُ جعلها تفيض 23 بكسلاً فأسقط اختبارَ م11. والعلاجُ
      // ليس حذفَ الزرّ: لوحةٌ ثابتةُ الطول تفيض عند **كلِّ** إجراءٍ يُضاف
      // مستقبلاً، وعند تكبيرِ خطِّ النظام، وعلى الشاشات القصيرة.
      final i = prof.indexOf('Widget body(BuildContext sheetCtx) => SafeArea(');
      expect(i, greaterThan(0));
      final head = prof.substring(i, i + 200);
      expect(head.contains('SingleChildScrollView'), isTrue,
          reason: 'لوحةٌ لا تنزلق تفيض عند أوّلِ إجراءٍ يُضاف');
      expect(head.contains('mainAxisSize: MainAxisSize.min'), isTrue,
          reason: 'وتبقى بحجمها الطبيعي حين تتّسع — لا تمتدّ');
    });

    test('**النسختان معاً** — درسُ م230: الطباعةُ في ملفٍّ مشترك', () {
      const p = 'lib/features/patients/patient_profile_screen.dart';
      expect(p.contains('/desktop/'), isFalse);
      expect(File(p).existsSync(), isTrue);
      // ولا نسخةَ ثانيةً من نداء الورقة في مكانٍ آخر تُنسى عند التعديل.
      var hits = 0;
      for (final d in [Directory('lib')]) {
        for (final f in d.listSync(recursive: true).whereType<File>()) {
          if (!f.path.endsWith('.dart')) continue;
          if (f.path.endsWith('reports.dart')) continue;
          if (f.readAsStringSync().contains('await patientFilePdf(')) hits++;
        }
      }
      expect(hits, 1,
          reason: 'نداءٌ واحدٌ في ملفٍّ مشترك ⇒ المكتبُ والهاتفُ سواء');
    });
  });
}

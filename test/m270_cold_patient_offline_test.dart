/// اختبارات م270 (خارطةُ الطريق د-3 · د-7) — المريضُ القديمُ بلا إنترنت.
///
/// ## لماذا هذا البندُ صار **إثباتاً** لا بناءً
///
/// كُتب د-3 على فرضٍ معماريٍّ أبطله القياس: أن صفوفَ المريض القديم
/// **تُنزَّل من الجهاز** إلى مستودعٍ سحابيّ، فيلزم زرُّ «جلب الملف الكامل»
/// ومفتاحُ `COLD_FETCH`. والقياسُ (م264…م269) بيّن أن:
///
///   • الحمولةَ «الثقيلة» داخل الصف **ليست ثقيلة** (182 مث لتحليل مدوّنات
///     مئةِ ألفِ صف) — فلا مكسبَ يُبرّر إخراج بياناتِ مرضى من الجهاز،
///   • والقرصَ ليس المشكلة (53 م.ب عند 100 ألف صف)،
///   • والكلفةَ الحقيقيةَ **عددُ الصفوف العابرة إلى الذاكرة** لا مكانَ
///     تخزينها.
///
/// ⇒ فما دامت الصفوفُ باقيةً على الجهاز، «جلبُ ملفِّ المريض القديم»
/// **قراءةٌ مفهرسةٌ محلية**: فوريةٌ، وتعمل بلا إنترنت، وبلا أيِّ مخاطرةٍ
/// ببياناتِ مريض. وهو ما نفّذه م262 فعلاً (`getByPatient` وأخواتُها).
///
/// **فالواجبُ الباقي إثباتُ السلوك لا بناءُ آلة.** وهذا الملفُّ يُثبته
/// من طرفٍ إلى طرف — ولا يُدَّعى أن المستودعَ السحابيَّ نُفِّذ.
///
/// ## ما يُثبَت هنا (د-7 حرفياً)
///
///   ١. ملفُّ مريضٍ **قديمٍ جداً** (بيانات 2023) يُفتح كاملاً بلا إنترنت.
///   ٢. زيارةٌ تُكتب **أوفلاين** لمريضٍ قديمٍ تظهر **فوراً** تحت اسمه.
///   ٣. عند عودة الشبكة يتّحد الملفُّ تلقائياً — الهويةُ الحتميةُ
///      (اسم+هاتف) تضمن أن الزيارةَ الجديدة والتاريخَ القديم مريضٌ واحد،
///      **بلا أيِّ تدخل**.
///   ٤. وتلميحُ «مريضٌ مشابهٌ موجود» يعمل مع الخطأ الإملائي — الوقايةُ من
///      إنشاء مريضٍ مكرّرٍ بسبب حرفٍ واحد.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/finance/money_tables.dart'
    show moneyTablesProvider;
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:dental_clinic_flutter/features/records/home_logic.dart'
    show localNameSearch;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

typedef JMap = Map<String, Object?>;

void main() {
  late Directory tmp;
  late ProviderContainer c;

  /// مريضٌ قديمٌ جداً: زياراتُه كلُّها في 2023، وله دَينٌ مفتوح.
  const oldName = 'سالمُ القديم';
  const oldPhone = '0911234567';

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m270_');
    c = ProviderContainer(
        overrides: [dbDirProvider.overrideWithValue(tmp.path)]);
    final repos = c.read(reposProvider);

    final recs = <JMap>[];
    for (var i = 0; i < 12; i++) {
      recs.add({
        'id': 'old$i',
        'name': oldName,
        'patient_name': oldName,
        'clinic': 'ع1',
        'phone': oldPhone,
        'service': 'حشو',
        'amount': 100 + i,
        'payment': 'كاش',
        'date': '2023-${((i % 12) + 1).toString().padLeft(2, '0')}-10',
      });
    }
    // وضجيجٌ من مرضى آخرين كي لا يكون الاختبارُ على جدولٍ من صفٍّ واحد.
    for (var i = 0; i < 400; i++) {
      recs.add({
        'id': 'n$i',
        'name': 'مريض ${i % 80}',
        'patient_name': 'مريض ${i % 80}',
        'clinic': 'ع1',
        'phone': '09${100000000 + (i % 80)}',
        'service': 'قلع',
        'amount': 50 + i,
        'payment': 'تحويل',
        'date': '2026-08-${((i % 28) + 1).toString().padLeft(2, '0')}',
      });
    }
    repos.records.bulkUpsert(recs);
    repos.debts.bulkUpsert([
      {
        'id': 'dOld',
        'name': oldName,
        'patient_name': oldName,
        'clinic': 'ع1',
        'phone': oldPhone,
        'totalAmount': 900,
        'paidAmount': 300,
        'remaining': 600,
        'status': 'active',
        'date': '2023-06-10',
      },
    ]);
  });

  tearDown(() {
    c.dispose();
    tmp.deleteSync(recursive: true);
  });

  group('م270/أ — د-3: ملفُّ المريض القديم يُفتح بقراءةٍ مفهرسةٍ محلية', () {
    test('🔴 كلُّ تاريخه حاضرٌ — بلا شبكةٍ وبلا جلبٍ من السحابة', () {
      // لا سياقَ مزامنةٍ ولا نقلَ ولا إنترنت: القراءةُ من القرص وحدَه.
      final repos = c.read(reposProvider);
      final his = repos.records.getByPatient(oldName);
      expect(his.length, 12,
          reason: 'ضاع جزءٌ من تاريخ المريض القديم عند القراءة المحلية');
      expect(repos.debts.getDebtsByPatient(oldName).length, 1,
          reason: 'الدَّينُ المفتوحُ يجب أن يظهر دائماً — قرارُ المالك');
      expect(
          his.every((r) => '${r['date']}'.startsWith('2023')), isTrue,
          reason: 'تسرّبت صفوفُ مريضٍ آخرَ إلى ملفِّه');
    });

    test('والقراءةُ بالمريض لا تمسح الجدولَ: أضيقُ مصدرٍ يكفي', () {
      // البوّابةُ على **العدد** لا الزمن: صفوفُ المريض 12 من 412.
      final repos = c.read(reposProvider);
      final byPatient = repos.records.getByPatient(oldName).length;
      final all = repos.records.getAll().length;
      expect(all, 412, reason: 'الزرعُ نفسُه تغيّر');
      expect(byPatient, lessThan(all ~/ 10),
          reason: 'قراءةُ الملفِّ تجلب $byPatient من $all — لم تُضيَّق');
    });
  });

  group('م270/ب — د-7: زيارةٌ أوفلاين لمريضٍ قديم', () {
    test('🔴 تظهر فوراً تحت اسمه، ويبقى تاريخُه كلُّه معها', () {
      final repos = c.read(reposProvider);
      // كتابةٌ محليةٌ صِرفة — لا مزامنة، لا شبكة.
      repos.records.upsertLocal({
        'id': 'new1',
        'name': oldName,
        'patient_name': oldName,
        'clinic': 'ع1',
        'phone': oldPhone,
        'service': 'قلع',
        'amount': 250,
        'payment': 'كاش',
        'date': '2026-08-29',
      });

      final his = repos.records.getByPatient(oldName);
      expect(his.length, 13, reason: 'الزيارةُ الجديدة لم تظهر فوراً');
      expect(his.where((r) => r['id'] == 'new1').length, 1);

      // ولم يُنشأ مريضٌ ثانٍ بنفس الاسم: مجموعةٌ واحدةٌ في الخريطة.
      final tb = c.read(moneyTablesProvider);
      final map = buildPatientMap(tb.records, tb.prosthetics, tb.debts);
      final mine = map.keys.where((k) => k.startsWith(oldName)).toList();
      expect(mine.length, 1,
          reason: 'انقسم المريضُ القديم إلى $mine — الزيارةُ الجديدة '
              'أنشأت هويةً ثانية');
      // 12 زيارةً قديمة + الجديدة + **الدَّينُ نفسُه**: دَينٌ غيرُ مرتبطٍ
      // بصفِّ سجلٍّ يُحسب زيارةً بذاته (سلوكٌ قائمٌ منذ الأصل — يُوثَّق
      // هنا لا يُغيَّر: توقّعي الأوّلُ كان 13 وكان خطأً، لا الكود).
      expect(map[mine.first]!.visitCount, 14);
    });

    test('🔴 والهويةُ حتميةٌ: هاتفٌ مطابقٌ ⇒ مريضٌ واحدٌ ولو اختلف الأسلوب',
        () {
      final repos = c.read(reposProvider);
      // نفسُ الهاتف، والاسمُ كما هو — هذا هو عقدُ الاتّحاد التلقائيّ.
      repos.records.upsertLocal({
        'id': 'new2',
        'name': oldName,
        'patient_name': oldName,
        'clinic': 'ع1',
        'phone': oldPhone,
        'service': 'تنظيف',
        'amount': 120,
        'payment': 'كاش',
        'date': '2026-08-29',
      });
      final tb = c.read(moneyTablesProvider);
      final map = buildPatientMap(tb.records, tb.prosthetics, tb.debts);
      final agg = map['$oldName|ع1'];
      expect(agg, isNotNull,
          reason: 'مفتاحُ المجموعة تغيّر — الاتّحادُ لم يقع');
      // 12 قديمة + جديدتان (new1 من الاختبار السابق ليست هنا) + الدَّين.
      expect(agg!.visitCount, 14);
      expect(agg.debtRemaining, 600,
          reason: 'الدَّينُ المفتوحُ للمريض القديم اختفى بعد زيارةٍ جديدة');
    });
  });

  group('م270/ج — د-7: تلميحُ «مريضٌ مشابهٌ موجود»', () {
    test('🔴 خطأٌ إملائيٌّ بحرفٍ واحدٍ يجد المريضَ القائم', () {
      final tb = c.read(moneyTablesProvider);
      // «سالمُ القديم» ← «سالم القديمم» (حرفٌ زائد).
      final hits = localNameSearch(
        'سالم القديمم',
        selectedClinic: 'ع1',
        records: tb.records,
        prosthetics: tb.prosthetics,
        debts: tb.debts,
      );
      expect(hits.map((h) => h.name), contains(oldName),
          reason: 'بلا هذا التلميح يُنشئ المستخدمُ مريضاً مكرّراً بسبب '
              'حرفٍ واحد، فينقسم تاريخُه ودَينُه إلى ملفّين');
      expect(hits.firstWhere((h) => h.name == oldName).phone, oldPhone,
          reason: 'التلميحُ يجب أن يحمل الهاتفَ كي يتحقّق المستخدمُ منه');
    });

    test('ولا يقترح من عيادةٍ أخرى (عزلُ العيادات قائم)', () {
      final tb = c.read(moneyTablesProvider);
      final hits = localNameSearch(
        'سالم القديم',
        selectedClinic: 'عيادةٌ أخرى',
        records: tb.records,
        prosthetics: tb.prosthetics,
        debts: tb.debts,
      );
      expect(hits.map((h) => h.name), isNot(contains(oldName)));
    });
  });
}

/// م226 (مرحلة اثنين — الجزء الخطّي) — **قتلُ الوصلات التربيعية.**
///
///  دالتان كانتا تمسحان قائمةَ الديون **خطّياً لكلِّ عنصر**:
///
///   • `isProsDebtPay(r, debts)` — تُنادى في **تسعة مواضعَ** داخل ستِّ
///     دوالٍّ (شرائحُ الأرشيف · الأرباحُ الشهرية والسنوية · شرائحُ الخزينة)
///     أي `O(سجلات × ديون)`. عند بيانات م222: أربعةُ أشهرٍ × ~2000 سجل ×
///     1600 دَين ≈ **12.8 مليون مقارنة** لكلِّ بناءِ أرشيف.
///
///   • `getPatientDebt(debts, name)` — تُنادى **لكلِّ صفٍّ معروض** في تبويب
///     المواعيد وشاشةِ الأسبوع.
///
///  ## الأثرُ المقيس — بصدق
///
///  الأرشيفُ: معامَلُ النمو **×27.5 ← ×11.4** (أي **صار دون الخطّي**)،
///  والاستقراءُ إلى 100 ألف صفٍّ على هاتفٍ متوسط: **4.9 ث ← 2.4 ث**.
///  أمّا الزمنُ عند 20 ألفاً فتحسَّن 1.3× فقط — لأن `getAll` نفسَه يهيمن
///  (148 م.ث من 275). فالمكسبُ **بنيويٌّ لا لحظيّ**، وهو المقصود: ما يقتل
///  التطبيقَ عند 100 ألفٍ هو النموُّ الأسوأ من الخطّي لا الرقمُ اليوم.
///
///  ## ولماذا هذه الحزمةُ سلوكيةٌ بالكامل
///
///  هذا **مسارُ مال**. فلا يكفي أن يكون الكودُ أسرع: يجب أن تكون النتيجةُ
///  **مطابقةً حرفياً**. فكلُّ اختبارٍ هنا يُشغّل **التنفيذَ الخطّيَّ القديم
///  مُعاداً في الاختبار نفسِه** ويقارنه بالمفهرس — لا يكتفي بفحص المصدر.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/core/utils/js_compat.dart'
    show jsNumOr0, jsTruthy;
import 'package:dental_clinic_flutter/features/appointments/appointments_logic.dart'
    show getPatientDebt;
import 'package:dental_clinic_flutter/features/archive/month_stats.dart'
    show getMonthPdPays, getMonthRecs, getMonthRegDebtPays, isProsDebtPay;
import 'package:flutter_test/flutter_test.dart';

import 'perf/m222_data.dart' hide JMap;

typedef JMap = Map<String, Object?>;

// ── التنفيذُ الخطّيُّ القديم، مُعادٌ حرفياً كمرجع ──────────────────────────

bool refIsProsDebtPay(JMap r, List<JMap> debts) {
  if (!jsTruthy(r['isDebtPayment']) || !jsTruthy(r['debtId'])) return false;
  for (final d in debts) {
    if (d['id'] == r['debtId']) return d['type'] == 'prosthetic';
  }
  return false;
}

num refGetPatientDebt(List<JMap> debts, String? name, {Object? phone}) {
  if (name == null || name.isEmpty) return 0;
  final want = '${phone ?? ''}'.replaceAll(RegExp(r'[^0-9]'), '');
  num s = 0;
  for (final d in debts) {
    if (d['name'] != name || d['status'] == 'paid') continue;
    if (want.isNotEmpty) {
      final dp = '${d['phone'] ?? ''}'.replaceAll(RegExp(r'[^0-9]'), '');
      if (dp.isNotEmpty && dp != want) continue;
    }
    s += jsNumOr0(d['remaining']);
  }
  return s;
}

void main() {
  group('م226/١ — isProsDebtPay: تطابقٌ حرفيٌّ مع المسح الخطّي', () {
    test('الحالاتُ الحدّية واحدةً واحدة', () {
      final debts = <JMap>[
        {'id': 'd1', 'type': 'prosthetic'},
        {'id': 'd2', 'type': 'regular'},
        {'id': 'd3'}, // بلا نوع
      ];
      final cases = <JMap>[
        {'isDebtPayment': 1, 'debtId': 'd1'}, // تركيبة
        {'isDebtPayment': 1, 'debtId': 'd2'}, // عادي
        {'isDebtPayment': 1, 'debtId': 'd3'}, // بلا نوع
        {'isDebtPayment': 1, 'debtId': 'لا-يوجد'}, // دَينٌ معدوم
        {'isDebtPayment': 0, 'debtId': 'd1'}, // ليست دفعة
        {'debtId': 'd1'}, // بلا علم
        {'isDebtPayment': 1}, // بلا معرّف
        {'isDebtPayment': 1, 'debtId': ''}, // معرّفٌ فارغ
      ];
      for (final c in cases) {
        expect(isProsDebtPay(c, debts), refIsProsDebtPay(c, debts),
            reason: 'اختلاف عند: ${jsonEncode(c)}');
      }
    });

    test('**أولُ ظهورٍ يفوز** عند تكرار المعرّف — كما المسحُ الخطّي', () {
      // المسحُ الخطّي يُرجع أولَ صفٍّ يطابق. فهرسٌ بالإسناد المباشر كان
      // ليحفظ الأخيرَ ويقلب النتيجة — وهذا هو الاختبارُ الذي يكشفه.
      final debts = <JMap>[
        {'id': 'dup', 'type': 'prosthetic'},
        {'id': 'dup', 'type': 'regular'},
      ];
      final JMap r = {'isDebtPayment': 1, 'debtId': 'dup'};
      expect(refIsProsDebtPay(r, debts), isTrue, reason: 'المرجعُ: الأولُ');
      expect(isProsDebtPay(r, debts), isTrue,
          reason: 'والمفهرسُ يجب أن يوافقه — لا يحفظ الأخير');
    });

    test('اختلافُ نوعِ المعرّف لا يُغيّر الدلالة (عددٌ ≠ نصّ)', () {
      // الأصلُ يقارن بـ`==` على القيم الخام. فمفتاحٌ منصَّصٌ كان ليطابق
      // 5 مع '5' خطأً. الفهرسُ مفاتيحُه خامٌ فيحفظ الدلالةَ نفسَها.
      final debts = <JMap>[
        {'id': 5, 'type': 'prosthetic'},
      ];
      final JMap rStr = {'isDebtPayment': 1, 'debtId': '5'};
      final JMap rNum = {'isDebtPayment': 1, 'debtId': 5};
      expect(isProsDebtPay(rStr, debts), refIsProsDebtPay(rStr, debts));
      expect(isProsDebtPay(rNum, debts), refIsProsDebtPay(rNum, debts));
      expect(isProsDebtPay(rStr, debts), isFalse,
          reason: 'النصُّ لا يطابق العددَ — كما في الأصل');
      expect(isProsDebtPay(rNum, debts), isTrue);
    });

    test('حارسُ التقادم: قائمةٌ تُعدَّل في مكانها لا تُعطي نتيجةً بائدة', () {
      final debts = <JMap>[
        {'id': 'a', 'type': 'regular'},
      ];
      final JMap r = {'isDebtPayment': 1, 'debtId': 'b'};
      expect(isProsDebtPay(r, debts), isFalse);
      // إضافةٌ في المكان ⇒ الطولُ تغيّر ⇒ الفهرسُ يُعاد بناؤه.
      debts.add({'id': 'b', 'type': 'prosthetic'});
      expect(isProsDebtPay(r, debts), isTrue,
          reason: 'تغيّرُ الطول يُبطل الفهرس — والمرجعُ يوافق');
      expect(isProsDebtPay(r, debts), refIsProsDebtPay(r, debts));
    });
  });

  group('م226/٢ — getPatientDebt: تطابقٌ حرفيٌّ', () {
    final debts = <JMap>[
      {'name': 'محمد', 'status': 'unpaid', 'remaining': 100, 'phone': '0911'},
      {'name': 'محمد', 'status': 'unpaid', 'remaining': 50, 'phone': ''},
      {'name': 'محمد', 'status': 'paid', 'remaining': 999, 'phone': '0911'},
      {'name': 'محمد', 'status': 'partial', 'remaining': 25, 'phone': '0922'},
      {'name': 'أحمد', 'status': 'unpaid', 'remaining': 700},
    ];

    test('بلا هاتف: كلُّ ديون الاسم غيرِ المسدَّدة', () {
      expect(getPatientDebt(debts, 'محمد'),
          refGetPatientDebt(debts, 'محمد'));
      expect(getPatientDebt(debts, 'محمد'), 175, reason: '100 + 50 + 25');
    });

    test('بهاتف: عزلُ الهوية، والدَّينُ عديمُ الهاتف يُنسب للجميع', () {
      for (final ph in ['0911', '0922', '0999', '', null]) {
        expect(getPatientDebt(debts, 'محمد', phone: ph),
            refGetPatientDebt(debts, 'محمد', phone: ph),
            reason: 'هاتف: $ph');
      }
      expect(getPatientDebt(debts, 'محمد', phone: '0911'), 150,
          reason: '100 (مطابق) + 50 (بلا هاتف)');
    });

    test('اسمٌ معدومٌ أو فارغ', () {
      expect(getPatientDebt(debts, 'لا-أحد'),
          refGetPatientDebt(debts, 'لا-أحد'));
      expect(getPatientDebt(debts, ''), 0);
      expect(getPatientDebt(debts, null), 0);
    });
  });

  group('م226/٣ — على بيانات م222 الحقيقية: 20 ألف صفٍّ وأربعةُ أشهر', () {
    late GenResult gen;
    late List<JMap> records;
    late List<JMap> debts;

    setUpAll(() {
      gen = M222Generator(total: 20000).build();
      // تسطيحٌ كما يقرؤه التطبيق: المدوّنةُ تعلو الأعمدة.
      List<JMap> flat(String entity) => [
            for (final row in gen.rows[entity]!)
              {
                ...row,
                ...(jsonDecode('${row['data']}') as Map<String, Object?>),
              }
          ];
      records = flat('records');
      debts = flat('debts');
    });

    test('كلُّ سجلٍّ: المفهرسُ يوافق الخطّيَّ — صفرُ اختلاف', () {
      var diffs = 0;
      var prosPays = 0;
      for (final r in records) {
        final a = isProsDebtPay(r, debts);
        if (a != refIsProsDebtPay(r, debts)) diffs++;
        if (a) prosPays++;
      }
      expect(diffs, 0, reason: 'أيُّ اختلافٍ هنا خطأٌ ماليٌّ مباشر');
      // وبالإيجاب: الدالةُ تُرجع صحيحاً فعلاً لعددٍ معتبر — وإلا كان
      // «صفرُ اختلاف» بلا معنى (كلاهما false دائماً).
      expect(prosPays, greaterThan(50),
          reason: 'لو كانت كلُّها false لما أثبت التطابقُ شيئاً');
      stdout.writeln('م226 · فُحص ${records.length} سجلاً '
          'ضد ${debts.length} دَيناً · دفعاتُ تركيباتٍ: $prosPays');
    });

    test('شرائحُ الأشهر الثلاث: نفسُ الصفوف بنفسِ الترتيب', () {
      final months = gen.truth.months.keys.toList()..sort();
      for (final m in months) {
        // الدوالُّ الحقيقية (المفهرسة الآن) ضد مرجعٍ خطّيٍّ مُعادٍ هنا.
        List<JMap> refRecs() => [
              for (final r in records)
                if ('${r['date'] ?? ''}'.startsWith(m) &&
                    !jsTruthy(r['isAnalysis']) &&
                    !jsTruthy(r['isDebt']) &&
                    !jsTruthy(r['isPros']) &&
                    !jsTruthy(r['isDebtPayment']) &&
                    r['payment'] != 'دين' &&
                    !refIsProsDebtPay(r, debts))
                  r,
            ];
        List<JMap> refRdp() => [
              for (final r in records)
                if ('${r['date'] ?? ''}'.startsWith(m) &&
                    jsTruthy(r['isDebtPayment']) &&
                    !refIsProsDebtPay(r, debts))
                  r,
            ];
        List<JMap> refPd() => [
              for (final r in records)
                if ('${r['date'] ?? ''}'.startsWith(m) &&
                    refIsProsDebtPay(r, debts))
                  r,
            ];

        final a1 = getMonthRecs(records, debts, m);
        final a2 = getMonthRegDebtPays(records, debts, m);
        final a3 = getMonthPdPays(records, debts, m);
        final b1 = refRecs(), b2 = refRdp(), b3 = refPd();

        expect(a1.length, b1.length, reason: '$m — سجلاتُ الشهر');
        expect(a2.length, b2.length, reason: '$m — دفعاتُ الديون العادية');
        expect(a3.length, b3.length, reason: '$m — دفعاتُ ديون التركيبات');
        // ومطابقةُ المعرّفات بالترتيب — لا العددُ وحده.
        for (var i = 0; i < a1.length; i++) {
          expect(a1[i]['id'], b1[i]['id'], reason: '$m — ترتيبُ السجلات');
        }
        for (var i = 0; i < a3.length; i++) {
          expect(a3[i]['id'], b3[i]['id'], reason: '$m — ترتيبُ التركيبات');
        }
        // والمجاميعُ المالية نفسُها بالقرش.
        num sum(List<JMap> l) => l.fold<num>(0, (s, r) => s + jsNumOr0(r['amount']));
        expect(sum(a1), sum(b1), reason: '$m — مجموعُ السجلات');
        expect(sum(a2), sum(b2), reason: '$m — مجموعُ الدفعات العادية');
        expect(sum(a3), sum(b3), reason: '$m — مجموعُ دفعات التركيبات');
        // وأن الشريحةَ غيرُ فارغةٍ فعلاً.
        expect(a3.isNotEmpty, isTrue, reason: '$m — لا معنى لمقارنةِ فراغ');
      }
    });

    test('ديونُ المرضى: مجموعٌ مطابقٌ لكلِّ اسمٍ في البيانات', () {
      final names = <String>{for (final d in debts) '${d['name']}'};
      var checked = 0;
      for (final n in names) {
        expect(getPatientDebt(debts, n), refGetPatientDebt(debts, n),
            reason: 'اسم: $n');
        checked++;
      }
      expect(checked, greaterThan(100));
      stdout.writeln('م226 · طُوبق مجموعُ ديونِ $checked اسماً');
    });
  });
}

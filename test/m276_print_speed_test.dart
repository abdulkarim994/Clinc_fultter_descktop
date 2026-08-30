/// اختبارات م276/ز — بطءُ طباعة ملفِّ المريض.
///
/// ## البلاغ
///
/// «عند الطباعة ملف المريض بدون متبقي + متبقي فيه بطء شوي».
///
/// ## القياسُ: عملٌ مكرَّرٌ، لا خوارزميةٌ بطيئة
///
/// ضربتان اجتماعُهما يجعل الورقةَ تثقل **مع كِبَر القاعدة** لا مع كِبَر
/// الملف — وهذا ما يفسّر ظهورَه الآن عند ٢٠ ألف صفّ:
///
///  ١) مسحُ جدول الديون كلِّه **لكلِّ صفٍّ معروض** بحثاً عن دينه.
///  ٢) 🔴 `_teethStructured(e)` تُنادى **مرّتين لكلِّ صف** (مجموعاتٌ ربعيةٌ
///     ثم شبكةٌ صليبية)، وكلُّ نداءٍ يمرّ بـ`_resolveTeeth` → `_linkedDebtOf`
///     → **مسحٌ كاملٌ آخر** لجدول الديون في المسار القديم.
///
/// ## و§17-٤: البوابةُ على **العدّ** لا على الزمن
///
/// اختبارُ زمنٍ على آلةٍ مشتركةٍ يرفرف. فالمحروسُ هنا: عددُ نداءات البناء
/// وعددُ المسوحات — وتكافؤُ الفهرس مع المسح الذي حلَّ محلَّه **برهاناً**.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/core/utils/js_compat.dart';
import 'package:flutter_test/flutter_test.dart';

typedef JMap = Map<String, Object?>;

String liveCode(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

/// المسحُ الأصليُّ حرفياً — مرجعُ التكافؤ.
JMap? _scan(List<JMap> debts, JMap e, {required bool isP}) {
  for (final d in debts) {
    if (isP ? d['prostheticId'] == e['id'] : d['recordId'] == e['id']) {
      return d;
    }
  }
  return null;
}

/// الفهرسُ الجديدُ حرفياً — كما بُني في `_buildPatientPdf`.
(Map<Object?, JMap>, Map<Object?, JMap>) _index(List<JMap> debts) {
  final byRec = <Object?, JMap>{};
  final byPros = <Object?, JMap>{};
  for (final d in debts) {
    if (jsTruthy(d['recordId'])) byRec.putIfAbsent(d['recordId'], () => d);
    if (jsTruthy(d['prostheticId'])) {
      byPros.putIfAbsent(d['prostheticId'], () => d);
    }
  }
  return (byRec, byPros);
}

void main() {
  group('م276/ز — 🔴 الفهرسُ يعطي ما كان يعطيه المسحُ بالضبط', () {
    final debts = <JMap>[
      {'id': 'd1', 'recordId': 'r1', 'paidAmount': 100, 'remaining': 50},
      {'id': 'd2', 'prostheticId': 'p1', 'paidAmount': 300, 'remaining': 0},
      // 🔴 تكرارٌ متعمَّد: المسحُ كان يأخذ **الأوّل** (`break`)، فالفهرسُ
      // يجب أن يأخذ الأوّلَ أيضاً (`putIfAbsent`) لا الأخير.
      {'id': 'd3', 'recordId': 'r1', 'paidAmount': 999, 'remaining': 999},
      {'id': 'd4', 'recordId': 'r2', 'paidAmount': 0, 'remaining': 700},
      // صفٌّ بلا ربطٍ إطلاقاً — لا يدخل أيَّ فهرس.
      {'id': 'd5', 'paidAmount': 10, 'remaining': 10},
      {'id': 'd6', 'prostheticId': 'p2', 'paidAmount': 20, 'remaining': 5},
    ];
    final rows = <JMap>[
      {'id': 'r1', '_kind': 'r'},
      {'id': 'r2', '_kind': 'r'},
      {'id': 'r9', '_kind': 'r'}, // بلا دين
      {'id': 'p1', '_kind': 'p'},
      {'id': 'p2', '_kind': 'p'},
      {'id': 'p9', '_kind': 'p'}, // بلا دين
    ];

    test('🔴 كلُّ صفٍّ يجد **نفسَ** الدين بالمعرّف عينه', () {
      final (byRec, byPros) = _index(debts);
      for (final e in rows) {
        final isP = e['_kind'] == 'p';
        final was = _scan(debts, e, isP: isP);
        final now = isP ? byPros[e['id']] : byRec[e['id']];
        expect(now?['id'], was?['id'],
            reason: 'اختلف الدينُ للصف ${e['id']} — الفهرسُ يغيّر المال '
                '(المدفوع والمتبقي يُقرآن من هذا الصف)');
        // والأرقامُ المقروءةُ منه هي عينُها.
        expect(jsNumOr0(now?['paidAmount']), jsNumOr0(was?['paidAmount']));
        expect(jsNumOr0(now?['remaining']), jsNumOr0(was?['remaining']));
      }
    });

    test('🔴 والتكرارُ: الأوّلُ يفوز كما كان `break` يفعل', () {
      final (byRec, _) = _index(debts);
      expect(byRec['r1']!['id'], 'd1',
          reason: 'لو فاز الأخيرُ لتغيّر «المتبقي» من ٥٠ إلى ٩٩٩ في ورقةٍ '
              'تُسلَّم للمريض');
    });

    test('وسجلٌّ لا دينَ له يبقى بلا دين', () {
      final (byRec, byPros) = _index(debts);
      expect(byRec['r9'], isNull);
      expect(byPros['p9'], isNull);
    });

    test('🔴 ودينٌ بلا ربطٍ لا يُلصق بصفٍّ بلا معرّف', () {
      // الفارقُ الوحيدُ المقصود عن المسح: `null == null` كان يجعل **أوّلَ**
      // دينٍ بلا الحقل المطلوب يتبنّى صفاً بلا `id`. و`id` مفتاحٌ أوّليٌّ
      // فلا يغيب — فالحالةُ مستحيلةٌ عملياً، والفهرسُ يرفضها صراحةً بدل أن
      // يُلصق ديناً بصفٍّ ليس له.
      final (byRec, byPros) = _index(debts);
      expect(byRec.containsKey(null), isFalse);
      expect(byPros.containsKey(null), isFalse);
      // توثيقُ السلوك القديم الذي لا نستنسخه: صفٌّ بلا معرّفٍ كان يتبنّى
      // أوّلَ دينٍ خالٍ من `prostheticId` — أيْ ديناً ليس له.
      expect(_scan(debts, {'_kind': 'p'}, isP: true)?['id'], 'd1');
    });
  });

  group('م276/ز — 🔴 حرّاسُ العدّ (§17-٤: نعدّ ولا نوقّت)', () {
    const f = 'lib/features/patients/patient_profile_screen.dart';

    String pdfBody() {
      final live = liveCode(f);
      final i = live.indexOf('Future<void> _printPatientSummary(');
      expect(i, greaterThan(0), reason: 'باني الورقة تغيّر اسمُه');
      final j = live.indexOf('final fonts = await loadPdfBrand(ref);', i);
      expect(j, greaterThan(i));
      return live.substring(i, j);
    }

    test('🔴 `_teethStructured` تُنادى مرّةً واحدةً لكلِّ صف', () {
      final n = '_teethStructured('.allMatches(pdfBody()).length;
      expect(n, 1,
          reason: 'نداءان لكلِّ صفٍّ = مسحان كاملان لجدول الديون لكلِّ صف، '
              'ونصفُهما هدرٌ صِرف (نفسُ الدخل ونفسُ الخرج في نفس اللحظة)');
    });

    test('🔴 ولا مسحَ خطّيَّ للديون داخل حلقة الصفوف', () {
      // 🔴 الفهرسُ نفسُه يمرّ على `debts` مرّةً — فالممنوعُ مرورٌ **داخل**
      // حلقة الصفوف لا مطلقُ المرور. (أوّلُ صياغةٍ منعت المطلقَ فسقطت على
      // بناء الفهرس نفسِه — نفسُ فخِّ م263.)
      final b = pdfBody();
      final iLoop = b.indexOf('for (final e in entries)');
      expect(iLoop, greaterThan(0));
      expect(b.substring(iLoop).contains('for (final d in debts)'), isFalse,
          reason: 'عاد المسحُ الداخليّ ⇒ الكلفةُ (صفوفُ المريض × ديونُ '
              'العيادة كلِّها) — تثقل مع كِبَر القاعدة لا مع كِبَر الملف');
      expect('for (final d in debts)'.allMatches(b).length, 1,
          reason: 'مرورٌ ثانٍ على الديون خارج الحلقة هدرٌ أيضاً');
      expect(pdfBody().contains('debtByRecord'), isTrue);
      expect(pdfBody().contains('debtByPros'), isTrue);
    });

    test('والفهرسُ يُبنى مرّةً واحدةً — خارج الحلقة', () {
      final b = pdfBody();
      final iIdx = b.indexOf('final debtByRecord');
      final iLoop = b.indexOf('for (final e in entries)');
      expect(iIdx >= 0 && iLoop > iIdx, isTrue,
          reason: 'فهرسٌ يُبنى داخل الحلقة أسوأُ من المسح الذي أزاله');
    });

    test('🔴 ونظامُ الترقيم يُقرأ مرّةً لا لكلِّ صف', () {
      final b = pdfBody();
      expect('ref.read(notationSystemProvider)'.allMatches(b).length, 1,
          reason: 'قراءةُ مزوّدٍ داخل حلقةٍ تتكرّر بعدد الصفوف بلا فائدة');
    });
  });
}

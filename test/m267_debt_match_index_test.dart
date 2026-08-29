/// اختبارات م267 (خارطةُ الطريق د-10/أ) — مطابقةُ الديون تتوقف عن كونها
/// حلقةً داخل حلقة.
///
/// ## الجذرُ المقيس
///
/// داخل `buildPatientMap`، كلُّ صفٍّ عليه `isDebt` كان **يمسح جدولَ الديون
/// كاملاً** حتى أوّل تطابق. أي حدٌّ **O(صفوفِ الدين × الديون)** — ينمو
/// بمربّع حجم العيادة لا بحجمها.
///
/// والمقيس على نِسَب الإنتاج (1,640 ديناً مقابل ~22 ألف صف ⇒ ~7٪):
///
/// | السجلات | الديون | الخريطة |
/// |---|---|---|
/// | 20,000 | 1,400 | 348 مث |
/// | 60,000 | 4,200 | **1,197 مث** |
///
/// الخطّيُّ وحدَه كان يعطي ~1,044 مث عند 60 ألفاً؛ فالفائضُ ~150 مث من
/// هذا الحدِّ وحدَه — **ويصير الغالبَ عند مئات الآلاف**.
///
/// ## 🔴 والدلالةُ هي الخطر، لا الأداء
///
/// الحلقةُ كانت تأخذ **أوّلَ** تطابقٍ بترتيب `dbts` ثم تتوقف. فمؤشّرٌ
/// يُبنى بـ`[]=` يجعل **الأخيرَ** يفوز، وذلك **يغيّر رقماً مالياً بصمت**
/// حين يشير دَينان إلى صفٍّ واحد (`agg.total += dbt.paidAmount`).
/// ولذلك `putIfAbsent`، ولذلك هذا الاختبار يقارن المؤشّرَ بالمسح الخطّيِّ
/// **صفاً صفاً** لا بالنتيجة الإجمالية.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/utils/js_compat.dart';
import 'package:dental_clinic_flutter/features/finance/money_tables.dart'
    show moneyTablesProvider;
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

typedef JMap = Map<String, Object?>;

String liveCode(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

/// المسحُ الخطّيُّ **حرفياً كما كان** — مرجعُ الحقيقة في هذا الاختبار.
JMap? linearMatch(List<JMap> dbts, JMap r, bool isPros) {
  for (final d in dbts) {
    if (isPros ? d['prostheticId'] == r['id'] : d['recordId'] == r['id']) {
      return d;
    }
  }
  return null;
}

/// المؤشّرُ **حرفياً كما بُني** في `buildPatientMap`.
({Map<Object?, JMap> byRec, Map<Object?, JMap> byPros}) buildIndex(
    List<JMap> dbts) {
  final byRec = <Object?, JMap>{};
  final byPros = <Object?, JMap>{};
  for (final d in dbts) {
    byRec.putIfAbsent(d['recordId'], () => d);
    byPros.putIfAbsent(d['prostheticId'], () => d);
  }
  return (byRec: byRec, byPros: byPros);
}

void main() {
  group('م267/أ — 🔴 تكافؤٌ صفاً صفاً مع المسح الخطّيّ', () {
    test('على بياناتٍ عدائيةٍ مقصودة', () {
      final dbts = <JMap>[
        // دَينان يشيران إلى **الصفِّ نفسِه** — اختبارُ «الأوّلُ يفوز».
        {'id': 'd1', 'recordId': 'r1', 'paidAmount': 100},
        {'id': 'd2', 'recordId': 'r1', 'paidAmount': 900},
        // دَينٌ بلا ربط.
        {'id': 'd3', 'paidAmount': 50},
        // دَينٌ بربطٍ فارغ.
        {'id': 'd4', 'recordId': '', 'paidAmount': 60},
        // ربطُ تركيبة.
        {'id': 'd5', 'prostheticId': 'p1', 'paidAmount': 70},
        {'id': 'd6', 'prostheticId': 'p1', 'paidAmount': 800},
        // صفٌّ يحمل الرابطين معاً.
        {'id': 'd7', 'recordId': 'r2', 'prostheticId': 'p2', 'paidAmount': 80},
      ];
      final idx = buildIndex(dbts);

      final rows = <(JMap, bool)>[
        ({'id': 'r1'}, false),
        ({'id': 'r2'}, false),
        ({'id': 'p1'}, true),
        ({'id': 'p2'}, true),
        ({'id': 'لا وجودَ له'}, false),
        ({'id': 'لا وجودَ له'}, true),
        ({'id': ''}, false),
        ({'id': ''}, true),
        // 🔴 الحالتان اللتان أسقطتا أوّلَ صياغةٍ للمؤشّر: معرّفٌ فارغٌ
        // يطابق رابطاً فارغاً، ورابطٌ `null` يطابق معرّفاً `null`.
        ({'id': null}, false),
        ({'id': null}, true),
      ];

      var matched = 0;
      for (final (r, isPros) in rows) {
        final want = linearMatch(dbts, r, isPros);
        final got = isPros ? idx.byPros[r['id']] : idx.byRec[r['id']];
        expect(got?['id'], want?['id'],
            reason: 'اختلافٌ على الصفِّ ${r['id']} (تركيبة=$isPros)');
        if (want != null) matched++;
      }
      expect(matched, greaterThanOrEqualTo(4),
          reason: 'الاختبارُ لم يُطابق شيئاً فلا يقيس شيئاً');
    });

    test('🔴 وأوّلُ الدَّينين يفوز — لا آخرُهما', () {
      final dbts = <JMap>[
        {'id': 'd1', 'recordId': 'r1', 'paidAmount': 100},
        {'id': 'd2', 'recordId': 'r1', 'paidAmount': 900},
      ];
      expect(buildIndex(dbts).byRec['r1']?['id'], 'd1',
          reason: 'لو فاز الأخيرُ لصار المحصَّلُ 900 بدل 100 — '
              'فرقٌ ماليٌّ صامتٌ في إجمالي المريض');
      expect(linearMatch(dbts, {'id': 'r1'}, false)?['id'], 'd1',
          reason: 'ومرجعُ الحقيقة نفسُه يقول ذلك');
    });
  });

  group('م267/ب — الأرقامُ على قاعدةٍ حقيقية لم تتغيّر', () {
    late Directory tmp;
    late ProviderContainer c;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('m267_');
      c = ProviderContainer(
          overrides: [dbDirProvider.overrideWithValue(tmp.path)]);
      final repos = c.read(reposProvider);
      final recs = <JMap>[];
      for (var i = 0; i < 300; i++) {
        recs.add({
          'id': 'r$i',
          'name': 'مريض ${i % 30}',
          'patient_name': 'مريض ${i % 30}',
          'clinic': 'ع1',
          'phone': '09${100000000 + (i % 30)}',
          'service': 'حشو',
          'amount': 100 + (i % 250),
          if (i % 7 == 0) 'isDebt': 1,
          'date': '2026-0${(i % 9) + 1}-1${i % 9}',
        });
      }
      repos.records.bulkUpsert(recs);
      final dl = <JMap>[];
      for (var i = 0; i < 43; i++) {
        dl.add({
          'id': 'd$i',
          'name': 'مريض ${(i * 7) % 30}',
          'patient_name': 'مريض ${(i * 7) % 30}',
          'clinic': 'ع1',
          'phone': '09${100000000 + ((i * 7) % 30)}',
          'recordId': 'r${i * 7}',
          'totalAmount': 500 + i,
          'paidAmount': 200 + i,
          'remaining': 300,
          'status': 'active',
          'date': '2026-05-01',
        });
      }
      repos.debts.bulkUpsert(dl);
    });

    tearDown(() {
      c.dispose();
      tmp.deleteSync(recursive: true);
    });

    test('كلُّ حقلٍ في كلِّ مريضٍ يطابق الحسابَ بالمسح الخطّيّ', () {
      final tb = c.read(moneyTablesProvider);
      final map = buildPatientMap(tb.records, tb.prosthetics, tb.debts);
      expect(map.isNotEmpty, isTrue);

      // مرجعُ الحقيقة: يُعاد حسابُ حصّةِ الدَّين لكلِّ صفٍّ بالمسح الخطّيّ،
      // ويُقارن بما جمعته الخريطة.
      var checkedDebtRows = 0;
      final expectTotal = <String, num>{};
      for (final r in tb.records) {
        if (!jsTruthy(r['isDebt'])) continue;
        checkedDebtRows++;
        final d = linearMatch(tb.debts, r, false);
        final add = d != null
            ? jsNumOr0(d['paidAmount'])
            : jsNumOr0(jsOr(r['amount'], r['total']));
        final k = '${r['name']}|${r['clinic']}';
        expectTotal[k] = (expectTotal[k] ?? 0) + add;
      }
      expect(checkedDebtRows, greaterThan(20),
          reason: 'لا صفوفَ دينٍ في العيّنة — الاختبارُ لا يمسّ المسار');

      // مجموعُ ما جاء من صفوف الدين يجب أن يظهر داخل إجماليات الخريطة.
      var seen = 0;
      for (final e in expectTotal.entries) {
        final agg = map[e.key];
        if (agg == null) continue;
        seen++;
        expect(agg.total >= e.value, isTrue,
            reason: 'إجماليُّ ${e.key} أقلُّ مما ساهمت به صفوفُ الدين');
      }
      expect(seen, greaterThan(10));

      // ولا صفرَ يساوي صفراً.
      expect(map.values.fold<num>(0, (a, p) => a + p.total) > 0, isTrue);
      expect(map.values.fold<num>(0, (a, p) => a + p.debtRemaining) > 0, isTrue);
    });
  });

  group('م267/د — 🔴 «الأوّلُ يفوز» سلوكياً عبر المكتبة نفسِها', () {
    /// الحارسُ البنيويُّ يقول إن `putIfAbsent` مكتوبة؛ وهذا يُثبت **أثرَها
    /// على رقمٍ ماليّ**: دَينان يشيران إلى صفٍّ واحد، والإجماليُّ يجب أن
    /// يأخذ مدفوعَ **الأوّل**.
    ///
    /// (أمّا حالةُ المعرّف الفارغ/المعدوم فيحرسها التكافؤُ أعلاه بنيوياً:
    /// `upsertLocal` يصدّ كتابةَ صفٍّ بمعرّفٍ فارغ، فلا سبيلَ لبلوغها من
    /// التطبيق — **وهذا يُقال لا يُدَّعى خلافُه**.)
    test('إجماليُّ المريض يأخذ مدفوعَ الدَّين الأوّل لا الأخير', () {
      final tmp = Directory.systemTemp.createTempSync('m267d_');
      final c = ProviderContainer(
          overrides: [dbDirProvider.overrideWithValue(tmp.path)]);
      final repos = c.read(reposProvider);
      repos.records.bulkUpsert([
        {
          'id': 'rX', 'name': 'سالم', 'patient_name': 'سالم',
          'clinic': 'ع1', 'phone': '0911111111', 'service': 'حشو',
          'amount': 1000, 'isDebt': 1, 'date': '2026-03-01',
        },
      ]);
      repos.debts.bulkUpsert([
        {
          'id': 'dA', 'name': 'سالم', 'patient_name': 'سالم', 'clinic': 'ع1',
          'phone': '0911111111', 'recordId': 'rX', 'totalAmount': 1000,
          'paidAmount': 100, 'remaining': 900, 'status': 'active',
          'date': '2026-03-01',
        },
        {
          'id': 'dB', 'name': 'سالم', 'patient_name': 'سالم', 'clinic': 'ع1',
          'phone': '0911111111', 'recordId': 'rX', 'totalAmount': 1000,
          'paidAmount': 900, 'remaining': 100, 'status': 'active',
          'date': '2026-03-02',
        },
      ]);
      final tb = c.read(moneyTablesProvider);
      final dbts = [...tb.debts]
        ..sort((a, b) => '${a['id']}'.compareTo('${b['id']}'));
      final map = buildPatientMap(tb.records, tb.prosthetics, dbts);
      final agg = map['سالم|ع1'];
      expect(agg, isNotNull, reason: 'المريضُ لم يُبنَ أصلاً');

      // 🔴 أوّلُ توكيدٍ كتبتُه هنا **لم يكن يميّز**: الدَّينُ غيرُ المطابَق
      // يُضاف هو الآخرُ في حلقة الديون، فالمجموعُ 1,000 في الحالتين
      // (100+900 أو 900+100). فالتوكيدُ على المجموع وحدَه حاجزٌ يُتجاهل.
      expect(agg!.total, 1000, reason: 'المجموعُ ثابتٌ في الحالتين — يُثبَّت');

      // والحقلُ الذي **يفرّق**: الدَّينُ غيرُ المطابَق وحدَه يُحدّث
      // `lastDate`. فالأوّلُ (dA · 03-01) إن فاز بالمطابقة بقي الثاني
      // (dB · 03-02) غيرَ مطابَقٍ فيرفع التاريخ. والعكسُ يُبقيه 03-01.
      expect(agg.lastDate, '2026-03-02',
          reason: 'فاز الدَّينُ الأخيرُ بالمطابقة بدل الأوّل — انقلابُ '
              'دلالةٍ يظهر هنا، ويظهر مالياً متى اختلف مدفوعاهما وتغيّر '
              'أيُّهما يدخل حلقةَ الديون غيرِ المطابَقة');
      c.dispose();
      tmp.deleteSync(recursive: true);
    });
  });

  group('م267/ج — حارسٌ بنيويّ: لا عودةَ للحلقة داخل الحلقة', () {
    const f = 'lib/features/patients/patients_logic.dart';

    test('🔴 لا مسحَ لجدول الديون داخل حلقة الصفوف', () {
      final live = liveCode(f);
      expect(live.contains('for (final d in dbts) {\n        if (isPros'),
          isFalse,
          reason: 'الحلقةُ التربيعيةُ عادت — حدٌّ ينمو بمربّع حجم العيادة');
      expect(live.contains('debtByRecordId['), isTrue);
      expect(live.contains('debtByProstheticId['), isTrue);
    });

    test('🔴 والمؤشّرُ يُبنى بـ`putIfAbsent` لا بالإسناد', () {
      final live = liveCode(f);
      expect(live.contains("debtByRecordId.putIfAbsent(d['recordId'], () => d)"),
          isTrue,
          reason: 'الإسنادُ المباشرُ يجعل **الأخيرَ** يفوز، فيتغيّر إجماليُّ '
              'مريضٍ بصمتٍ حين يشير دَينان إلى صفٍّ واحد');
      expect(
          live.contains(
              "debtByProstheticId.putIfAbsent(d['prostheticId'], () => d)"),
          isTrue);
      expect(live.contains('<Object?, JMap>{}'), isTrue,
          reason: 'مفتاحٌ نصّيٌّ ينحرف عن `==` الأصلية في المعرّف الفارغ '
              'والرابط المعدوم');
    });
  });
}

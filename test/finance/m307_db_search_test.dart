/// م307/ي-5 — **الخطوةُ ١**: البحثُ من القاعدة يُعطي نفسَ ما يُعطيه المسح.
///
/// ## البنيةُ التي أُضيفت
///
///   • فهرسُ القاعدة (م306) يُرجع **الأسماءَ المطبَّعة** المحتوية للمقطع.
///   • وفهرسٌ مذكَّرٌ على خريطةِ المرضى: **اسمٌ ⇒ مجموعاته** (`nameIndexOf`)
///     يُبنى مرّةً لكلِّ خريطةٍ لا لكلِّ حرفٍ يُكتب.
///
/// ## 🔴 وقاعدةُ التكافؤ — وهي جوهرُ البند
///
/// فهرسُ القاعدة يُرجع مجموعةَ **الاحتواء**، ودرجتُها في `fuzzyScore` **≤ 2**
/// دائماً. وذيلُ مسافةِ التحرير درجتُه **3 فأعلى** ⇒ يأتي بعدها في الترتيب.
///
/// ⇒ فإن بلغ المُحضَرُ **حدَّ العرض** (15) فالمعروضُ كلُّه منه، **ويستحيل**
/// أن يزحمه صفٌّ من الذيل. وإن لم يبلغه **يُعاد المسحُ الكامل** فلا نتيجةَ
/// تُفقد. وهذا ما تفحصه الاختباراتُ أدناه على الحالتين معاً.
///
/// ## وتصحيحٌ مقصودٌ في الترتيب
///
/// `List.sort` في Dart **غيرُ مستقرّ**، والمقارِنُ كان يقايس الدرجةَ وحدَها
/// ⇒ ترتيبُ المتعادلين كان **غيرَ محدَّدٍ أصلاً**. فصار الفكُّ بالاسمِ
/// فالعيادةِ في **المسارَين معاً** — وبلا ذلك لا يمكن إثباتُ التكافؤ.
library;

import 'package:dental_clinic_flutter/features/finance/money_tables.dart'
    show dbNameSearchEnabled;
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:flutter_test/flutter_test.dart';

import 'money_db_fixture.dart';

typedef JMap = Map<String, Object?>;

void main() {
  group('م307 — البحثُ من القاعدة = المسحُ الكامل', () {
    late MoneyFixture fx;
    late Map<String, PatientAgg> map;

    setUpAll(() {
      fx = buildMoneyFixture(total: 20000);
      map = buildPatientMap(
        fx.repos.records.getAll(),
        fx.repos.prosthetics.getAll(),
        fx.repos.debts.getAll(),
        collectEntries: false,
      );
    });
    tearDownAll(() => fx.dispose());

    Set<String>? dbNames(String q) =>
        fx.repos.patients.containsNormNames(q);

    List<LandingResult> slow(String q) =>
        landingSearchResults(q, patientMap: map, phoneMode: false);

    List<LandingResult> fast(String q) => landingSearchResults(q,
        patientMap: map, phoneMode: false, normNamesOf: dbNames);

    String sig(List<LandingResult> r) =>
        r.map((e) => '${e.agg.name}|${e.clinic}').join('\n');

    test('٠ — العيّنةُ صالحةٌ: خريطةٌ كبيرةٌ وفهرسٌ معمور', () {
      expect(map.length, greaterThan(1000),
          reason: 'خريطةٌ صغيرةٌ لا تُثبت شيئاً');
      expect(nameIndexOf(map).length, greaterThan(300));
      // ignore: avoid_print
      print('م307 — ${map.length} مجموعةً · '
          '${nameIndexOf(map).length} اسماً مميّزاً');
    });

    test('١ — 🔴 حين يبلغ المُحضَرُ حدَّ العرض: النتيجةُ **متطابقةٌ حرفاً**',
        () {
      // استعلاماتٌ قصيرةٌ شائعةٌ ⇒ مطابقاتٌ كثيرةٌ ⇒ المسارُ السريعُ يعمل.
      final names = nameIndexOf(map).keys.toList();
      final queries = <String>{
        for (final n in names.take(400))
          if (n.trim().length >= 6) n.trim().substring(0, 3),
      }..removeWhere((q) => q.trim().length < 3);
      expect(queries.length, greaterThan(30));

      var fastUsed = 0;
      for (final q in queries) {
        final a = slow(q);
        final b = fast(q);
        if (a.length == kLandingLimit) fastUsed++;
        expect(sig(b), sig(a),
            reason: '🔴 اختلفت نتائجُ «$q» — المسارُ السريعُ لا يساوي المسح');
      }
      expect(fastUsed, greaterThan(10),
          reason: '🔴 لم يبلغ المُحضَرُ حدَّ العرض في أيِّ استعلامٍ ⇒ '
              'المسارُ السريعُ **لم يُختبر أصلاً** (سقوطٌ صامتٌ إلى القديم)');
      // ignore: avoid_print
      print('م307/١ — ${queries.length} استعلاماً · $fastUsed منها بلغ '
          'حدَّ العرض ⇒ تطابقٌ تامّ');
    });

    test('٢ — 🔴 حين لا يبلغه: يُعاد المسحُ فلا تُفقد نتيجةُ الذيل', () {
      // اسمٌ نادرٌ يُزرع بيدٍ، ثم يُبحث بخطأٍ إملائيٍّ لا يطابقه احتواءً —
      // فلا يجده الفهرسُ، ويجده المسحُ بمسافةِ التحرير. والمطلوب: يظهر.
      const rare = 'زقزوقة';
      seedRawRows(fx.db, 'patients', [
        {
          'id': 'm307-rare',
          'owner_uid': 'money-fixture-owner',
          'name': rare,
          '_deleted': 0,
        },
      ]);
      final m2 = <String, PatientAgg>{...map};
      // مجموعةٌ لهذا الاسم في الخريطة (كما تبنيه القراءةُ الحقيقية).
      m2['|$rare'] = PatientAgg(rare, '', '', '');

      const typo = 'زقزوقه'; // ة ⇒ ه: يطابق احتواءً بعد التطبيع
      const far = 'زقزوفة'; // حرفٌ مختلف: لا احتواءَ، مسافةُ تحريرٍ 1

      final byDb = fx.repos.patients.containsNormNames(far);
      expect(byDb, isNotNull);
      final slowFar =
          landingSearchResults(far, patientMap: m2, phoneMode: false);
      final fastFar = landingSearchResults(far,
          patientMap: m2, phoneMode: false, normNamesOf: dbNames);

      expect(slowFar.any((r) => r.agg.name == rare), isTrue,
          reason: 'المسحُ نفسُه لا يجده ⇒ الحالةُ غيرُ مُختبَرة');
      expect(sig(fastFar), sig(slowFar),
          reason: '🔴 المسارُ السريعُ فقد نتيجةَ الذيل — وهو ما يمنعه شرطُ '
              'حدِّ العرض');
      // والتطبيعُ يجعل «ه» تجد «ة» احتواءً:
      expect(
          landingSearchResults(typo,
                  patientMap: m2, phoneMode: false, normNamesOf: dbNames)
              .any((r) => r.agg.name == rare),
          isTrue);
    });

    test('٣ — 🔴 «لا أعرف» تُعيد المسحَ: استعلامٌ من حرفين', () {
      for (final q in ['ال', 'م']) {
        expect(fx.repos.patients.containsNormNames(q), isNull,
            reason: 'العقدُ انكسر: أقصرُ من ثلاثةٍ يجب أن يُعيد null');
        expect(sig(fast(q)), sig(slow(q)),
            reason: '🔴 «$q» أعطت نتيجةً مختلفةً ⇒ الفراغُ فُسِّر «لا أحد»');
      }
    });

    test('٤ — الترتيبُ حتميٌّ: نفسُ المدخلِ يُعطي نفسَ الخرج دائماً', () {
      // قبل م307 كان `sort` غيرَ مستقرٍّ والمقارِنُ يقايس الدرجةَ وحدَها.
      final names = nameIndexOf(map).keys.toList();
      final q = names.firstWhere((n) => n.trim().length >= 6).substring(0, 3);
      final first = sig(slow(q));
      for (var i = 0; i < 5; i++) {
        expect(sig(slow(q)), first, reason: '🔴 ترتيبٌ غيرُ حتميّ');
      }
    });

    test('٥ — وضعُ الهاتف لا يمسّه هذا البند إطلاقاً', () {
      final digits = fx.repos.patients
          .getAll()
          .map((r) => '${r['phone'] ?? ''}')
          .firstWhere((p) => p.replaceAll(RegExp(r'[^0-9]'), '').length >= 5,
              orElse: () => '');
      if (digits.isEmpty) return; // لا هواتفَ في العيّنة ⇒ لا شيءَ يُفحص
      final q = digits.replaceAll(RegExp(r'[^0-9]'), '').substring(0, 5);
      final a = landingSearchResults(q, patientMap: map, phoneMode: true);
      final b = landingSearchResults(q,
          patientMap: map, phoneMode: true, normNamesOf: dbNames);
      expect(sig(b), sig(a),
          reason: '🔴 وضعُ الهاتف تغيّر — والمسارُ السريعُ لا يخصّه');
    });

    group('٦ — المفتاحُ مُشغَّلٌ بإذن المالك', () {
      for (final c in <(String, Object?, bool)>[
        ('غائبٌ ⇒ **مُشغَّل** (إذنُ المالك 2026-09-01)', null, true),
        ('true ⇒ مُشغَّل', true, true),
        ('false ⇒ مطفأ', false, false),
        ("نصُّ 'true' ⇒ مطفأ", 'true', false),
        ('الرقمُ 1 ⇒ مطفأ', 1, false),
      ]) {
        test(c.$1, () {
          expect(
              dbNameSearchEnabled(
                  c.$2 == null ? const {} : {'dbNameSearch': c.$2}),
              c.$3);
        });
      }
    });
  });
}

/// م306/ي-5 — فهرسُ الثلاثيات يُعيد **عينَ** ما يُعيده شرطُ الاحتواء.
///
/// ## العقدُ المطلوبُ إثباتُه (وهو ما يُبنى عليه ي-8)
///
/// `containsNamePids(q)` تُرجع **بالضبط** مجموعةَ الأسماء التي
/// `normAr(name).contains(normAr(q))` — وهي الشرطُ الأولُ في `fuzzyMatch`،
/// وتساوي في `fuzzyScore` **كلَّ ما درجتُه ≤ 2** (تطابقٌ · بادئةٌ · احتواء).
///
/// فما لا تشمله هو ذيلُ **مسافةِ التحرير** (درجة 3+)، وهو يأتي بعدها في
/// الترتيب دائماً. ⇒ فمن كفاه ما هنا استغنى عن المسحِ الكامل، ومن لم يكفِه
/// عاد إليه. وبلا هذا العقد **يُمنع الترقيم** (م299).
///
/// ## 🔴 ولماذا لا يكفي «الاختبارُ على اسمٍ واحد»
///
/// م305 وقعت فيه غلطةٌ صريحة: اسمٌ أوّلُ كلمةٍ فيه ثلاثةُ أحرفٍ جعل ثلاثةَ
/// استعلاماتٍ تنهار إلى واحد، فخرجت أربعةُ أرقامٍ متطابقةٍ تبدو نظيفة.
/// فهذا الملفُّ يفحص **كلَّ الأسماء المميّزة في القاعدة** (آلافٌ) على خمسةِ
/// أنماطٍ مشتقّةٍ من كلِّ اسمٍ مفحوص، **ويوازن المجموعتين عنصراً عنصراً**.
///
/// ## والعربيةُ تُفحص بحروفها المتقلّبة لا بوصفها
///
/// التطبيعُ يطوي الهمزاتِ والتاءَ المربوطةَ والألفَ المقصورةَ ويحذف التشكيل
/// (`arNormSql` في القاعدة · `normAr` في Dart). فيُفحص أن **الكتابتين
/// تلتقيان**: اسمٌ مكتوبٌ بـ«أ» يُوجَد ببحثِ «ا»، و«ة» بـ«ه»، ومع التشكيل
/// وبدونه — وإلا كان الفهرسُ يعِد بما لا يفي.
library;

import 'package:dental_clinic_flutter/core/utils/ar_normalize.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:flutter_test/flutter_test.dart';

import 'money_db_fixture.dart';

typedef JMap = Map<String, Object?>;

/// كلُّ الأسماء الحيّة مع معرّفاتها، من جدول المرضى مباشرةً.
({Map<String, String> byPid, List<String> names}) _allNames(
    Repositories repos) {
  final byPid = <String, String>{};
  for (final r in repos.patients.getAll()) {
    final n = '${r['name'] ?? ''}';
    if (n.trim().isEmpty) continue;
    byPid['${r['id']}'] = n;
  }
  return (byPid: byPid, names: byPid.values.toList());
}

void main() {
  group('م306 — فهرسُ الثلاثيات = شرطُ الاحتواء', () {
    late MoneyFixture fx;
    late Map<String, String> byPid;
    late List<String> names;

    setUpAll(() {
      fx = buildMoneyFixture(total: 20000);
      final all = _allNames(fx.repos);
      byPid = all.byPid;
      names = all.names;
    });
    tearDownAll(() => fx.dispose());

    /// الحقيقةُ المرجعية: من يحتوي اسمُه المقطعَ، بالتطبيع نفسِه.
    Set<String> truthFor(String q) {
      final nq = normAr(q);
      return {
        for (final e in byPid.entries)
          if (normAr(e.value).contains(nq)) e.key,
      };
    }

    test('٠ — القاعدةُ والفهرسُ معمورانِ فعلاً', () {
      expect(names.length, greaterThan(300),
          reason: 'عيّنةٌ صغيرةٌ لا تُثبت شيئاً');
      final n = fx.db
          .query('SELECT COUNT(*) c FROM patients_tri')
          .first['c'] as int;
      expect(n, greaterThan(0),
          reason: '🔴 فهرسُ الثلاثيات فارغٌ ⇒ الهجرةُ لم تعمرْه');
      // ignore: avoid_print
      print('م306 — ${names.length} اسماً · $n صفّاً في فهرس الثلاثيات');
    });

    test('١ — 🔴 تطابقٌ عنصراً بعنصرٍ على آلافِ الاستعلامات', () {
      // خمسةُ أنماطٍ من كلِّ اسم: بادئةٌ · وسطٌ · نهايةٌ · كلمةٌ ثانيةٌ ·
      // ومقطعٌ عابرٌ للمسافة (وهو ما يعجز عنه `unicode61` تماماً).
      final queries = <String>{};
      for (final n in names) {
        final t = n.trim();
        if (t.length < 6) continue;
        queries.add(t.substring(0, 3));
        queries.add(t.substring(t.length ~/ 2, t.length ~/ 2 + 3));
        queries.add(t.substring(t.length - 3));
        final parts = t.split(' ');
        if (parts.length > 1 && parts[1].length >= 3) {
          queries.add(parts[1].substring(0, 3));
        }
        final sp = t.indexOf(' ');
        if (sp > 1 && sp + 2 < t.length) {
          queries.add(t.substring(sp - 1, sp + 3)); // يعبر المسافة
        }
      }
      // 🔴 والاستعلامُ يُشذَّب **كما تفعل الشاشةُ قبل النداء**
      // (`landingSearchResults` أوّلُ سطرٍ فيها `query.trim()`): فمقطعٌ
      // طرفُه فراغٌ يقصُر إلى حرفين، وتُعيد الدالّةُ `null` بحقّ. ولو
      // قارنتُه بلا تشذيبٍ لكنتُ أفحص مدخلاً **لا يصل إليها في الإنتاج**
      // فأُسقط البندَ بعطلٍ من صنعِ الاختبار. (وقع فعلاً في أوّل تشغيل.)
      queries.removeWhere((q) => q.trim().length < 3);
      expect(queries.length, greaterThan(250),
          reason: 'عددُ الاستعلامات قليلٌ ⇒ التغطيةُ وهمية');

      var checked = 0;
      var nonEmpty = 0;
      for (final q in queries) {
        final got = fx.repos.patients.containsNamePids(q.trim());
        expect(got, isNotNull,
            reason: '🔴 «$q» أعادت null رغم أنّ طولَها ≥ 3 ⇒ الفهرسُ '
                'يسقط حيث يجب أن يجيب');
        final truth = truthFor(q.trim());
        if (truth.isNotEmpty) nonEmpty++;
        expect(got!.toSet(), truth,
            reason: '🔴 اختلفت المجموعةُ عند «$q» — الفهرسُ لا يساوي '
                'شرطَ الاحتواء');
        checked++;
      }
      expect(nonEmpty, greaterThan(queries.length ~/ 2),
          reason: 'أكثرُ الاستعلامات بلا نتائج ⇒ الاختبارُ يوازن فراغاً');
      // ignore: avoid_print
      print('م306/١ — $checked استعلاماً · $nonEmpty منها ذاتُ نتائج · '
          'تطابقٌ تامّ');
    });

    test('٢ — 🔴 العربيةُ بحروفها المتقلّبة: الكتابتان تلتقيان', () {
      // اسمٌ يُكتب بصيغتين، ويجب أن يجده البحثُ بأيِّهما.
      const pairs = <(String, String)>[
        ('أحمد', 'احمد'),
        ('إبراهيم', 'ابراهيم'),
        ('فاطمة', 'فاطمه'),
        ('يحيى', 'يحيي'),
        ('مُحَمَّد', 'محمد'),
      ];
      for (final (a, b) in pairs) {
        // يُزرع الاسمُ بالصيغة الأولى ثم يُبحث بالثانية والعكس.
        final id = 'm306-${a.hashCode}';
        seedRawRows(fx.db, 'patients', [
          {
            'id': id,
            'owner_uid': 'money-fixture-owner',
            'name': '$a السرياني',
            '_deleted': 0,
          },
        ]);
        for (final q in [a, b]) {
          final got = fx.repos.patients.containsNamePids(q.trim());
          expect(got, isNotNull, reason: 'null عند «$q»');
          expect(got, contains(id),
              reason: '🔴 «$a» لا يُوجَد ببحثِ «$q» ⇒ التطبيعُ في القاعدة '
                  'لا يطابق التطبيعَ في Dart');
        }
      }
    });

    test('٣ — 🔴 الشاهدُ السالب: `unicode61` وحدَه يُسقط نتائج', () {
      // لو مرّ هذا أخضرَ لكان الفهرسُ الجديدُ بلا مبرَّر: أي لكان القديمُ
      // يكفي، ولكانت م305 قد أخطأت في تشخيصها.
      // 🔴 مقطعٌ **بلا مسافة**: مقطعٌ طرفُه فراغٌ يقصُر بالتشذيب إلى حرفين
      // فتُعيد الدالّةُ `null` بحقّ — فيسقط الشاهدُ لسببٍ لا علاقةَ له به.
      // (وقع فعلاً في أوّل تشغيل.)
      final t = names.firstWhere(
          (n) => n.trim().split(' ').first.length >= 6,
          orElse: () => '');
      expect(t, isNotEmpty);
      final mid = normAr(t.trim().split(' ').first).substring(2, 5);

      final tri = fx.repos.patients.containsNamePids(mid)!.toSet();
      final uni = <String>{
        for (final r in fx.db.query(
            'SELECT f.pid FROM patients_fts f '
            'JOIN patients p ON p.rowid = f.rowid '
            'WHERE f.norm MATCH ? AND p._deleted = 0',
            ['"$mid"*']))
          '${r['pid']}',
      };
      expect(tri, isNotEmpty, reason: 'المقطعُ لا يطابق أحداً ⇒ لا شاهد');
      expect(tri.difference(uni), isNotEmpty,
          reason: '🔴 `unicode61` لم يُسقط شيئاً عند مقطعِ وسطٍ ⇒ فهرسُ '
              'الثلاثيات بلا مبرَّر، أو الشاهدُ لا يفحص ما يدّعيه');
      // ignore: avoid_print
      print('م306/٣ — عند «$mid»: الثلاثياتُ ${tri.length} · '
          'unicode61 ${uni.length} ⇒ يفقد ${tri.difference(uni).length}');
    });

    test('٤ — 🔴 «لا أعرف» ليست «لا أحد»: الأقصرُ من ثلاثةٍ يُعيد null', () {
      // الفرقُ جوهريّ: الفارغةُ تعني «لا مريض»، وnull تعني «اسألِ المسارَ
      // القديم». وخلطُهما يُخفي مرضى موجودين — وهو عطلُ م299 بعينه.
      for (final q in ['', ' ', 'ا', 'اح', '  م ']) {
        expect(fx.repos.patients.containsNamePids(q), isNull,
            reason: '🔴 «$q» أعادت قائمةً بدل null');
      }
      // وثلاثةُ أحرفٍ فأكثرُ تُجيب دائماً (ولو بلا نتائج).
      expect(fx.repos.patients.containsNamePids('زقزق'), isNotNull);
    });

    test('٥ — المحفّزاتُ حيّة: اسمٌ جديدٌ يُوجَد فوراً، والمعدَّلُ يتبع', () {
      const id = 'm306-trigger';
      seedRawRows(fx.db, 'patients', [
        {
          'id': id,
          'owner_uid': 'money-fixture-owner',
          'name': 'زقزوقة الغريبة',
          '_deleted': 0,
        },
      ]);
      expect(fx.repos.patients.containsNamePids('زقزوق'), contains(id),
          reason: '🔴 محفّزُ الإدخال لا يعمر الفهرس');

      fx.db.db.execute("UPDATE patients SET name = ? WHERE id = ?",
          ['نخنوخة الغريبة', id]);
      expect(fx.repos.patients.containsNamePids('زقزوق'), isNot(contains(id)),
          reason: '🔴 محفّزُ التعديل لا يحذف القديم ⇒ نتيجةٌ شبح');
      expect(fx.repos.patients.containsNamePids('نخنوخ'), contains(id),
          reason: '🔴 محفّزُ التعديل لا يُدخل الجديد');
    });
  });
}

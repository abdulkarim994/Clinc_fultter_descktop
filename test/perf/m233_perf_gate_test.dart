/// م233 (مرحلة خمس) — **بوّابةُ منعِ انحدارِ الأداء.**
///
///  ## لماذا هذه هي المرحلةُ التي تحفظ كلَّ ما سبق
///
///  م225…م231 كسبت مكاسبَ كبيرة. لكن **القياسَ مرةً واحدةً لا يحفظ شيئاً
///  لسنوات**: يكفي أن يُضيف أحدٌ `getAll()` في `build`، أو `onChanged` جديداً
///  يقرأ جدولاً، فتعود الشاشةُ إلى ما كانت عليه — **ولا شيءَ يُنبّه**. وقد
///  حدث هذا فعلاً في هذا المشروع: م220 رفع القراءاتَ فوق ورقةِ الحجز، ثم
///  وجدتُ في م230 وم231 **سبعَ شاشاتٍ أخرى** على العيب نفسِه.
///
///  ## القرارُ الهندسيُّ الحاكم: الحاجزُ على **عددِ القراءات** لا على الزمن
///
///  الزمنُ يتغيّر بتغيّر الآلة (حاويةُ الوكيل · هاتفُ المالك · جهازُ CI)،
///  فسقفٌ زمنيٌّ صارمٌ يعطي **سقوطاً كاذباً** يُدرّب الفريقَ على تجاهله —
///  وحاجزٌ يُتجاهل أسوأُ من لا حاجز.
///
///  أمّا **عددُ الاستعلامات وعددُ الصفوف المقروءة فحتميّان**: لا يتغيّران
///  بسرعةِ المعالج ولا بحمل النظام. فهما الحاجزُ الأول، وهما بالضبط ما
///  ينحدر عند إعادةِ العيب (21 قراءةً لثمانيةِ أحرفٍ بدل 3).
///
///  والزمنُ يُقاس ويُطبَع **كإشارة**، وسقفُه فضفاضٌ بقصدٍ (يمسك رتبةَ
///  الانحدار لا تقلّبَ الآلة) — والحدُّ معلَنٌ في الشيفرة لا مخفيّ.
///
///  ## ما يحرسه هذا الملف
///
///  السقوفُ معلَنةٌ في `_gates` أدناه، مقيسةٌ عند **5,000 و20,000** صفٍّ على
///  قاعدةٍ **مشفَّرة** (كما يعمل التطبيقُ فعلاً — لا قاعدةٍ عادية).
///
///  ## حاجزٌ فارغٌ بنيتُه أولاً — والدرسُ مكتوبٌ هنا لا مطموس
///
///  في نسختي الأولى قرأتُ الجداولَ **مرةً في `setUpAll`** ثم شغّلتُ
///  السيناريوهات على تلك القوائم. فطبع الحاجزُ **«استعلامات 0/5»** في كلِّ
///  سيناريو، ونجح — **وهو لا يحرس شيئاً**: لو أعاد أحدٌ القراءةَ لكلِّ حرفٍ
///  داخل شاشةٍ لبقي العدُّ صفراً، لأن الحاجزَ لم يكن يمرّ على المزوّد أصلاً.
///  وهذا **اختبارٌ ينجح للسبب الخطأ** — وهو أخطرُ من اختبارٍ يسقط.
///
///  فصار الحاجزُ يعمل على **`ProviderContainer` حقيقيّ** مع
///  `localDbProvider` مستبدَلاً بقاعدةٍ عادّةٍ للاستعلامات، ويقرأ
///  `moneyTablesProvider` **مرةً لكلِّ حرف** كما تفعل الشاشةُ بالضبط. فإن
///  انكسر التذكيرُ لأيِّ سببٍ — مراقبةُ مزوّدٍ زائد، أو قراءةٌ مباشرة —
///  انفجر العدُّ من 3 إلى 24 وسقط الحاجز.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/features/appointments/appointments_table.dart'
    show appointmentsTableProvider;
import 'package:dental_clinic_flutter/features/finance/money_tables.dart'
    show MoneyTables, moneyTablesProvider;
import 'package:dental_clinic_flutter/features/archive/month_stats.dart'
    show groupByMonth, monthData, monthsOf;
import 'package:dental_clinic_flutter/features/finance/profits_logic.dart'
    show getMonthlyReport, profitYears;
import 'package:dental_clinic_flutter/features/records/home_logic.dart'
    show localNameSearch, phoneFirstSearch;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../staff_test_session.dart' show staffAdminSession;

import 'm222_counting_db.dart';
import 'm222_data.dart' hide JMap;

typedef JMap = Map<String, Object?>;

/// سقفٌ معلَنٌ لسيناريو: عددُ الاستعلامات **حتميّ**، والزمنُ إشارةٌ فضفاضة.
typedef Gate = ({int maxQueries, int maxMs});

/// ═══ السقوفُ المعلَنة ═══════════════════════════════════════════════════
///
///  `maxQueries` مقيسٌ لا مُخمَّن: هو ما تُصدره الشيفرةُ الحالية، بلا هامش
///  إلا واحدٌ أو اثنان لتغييرٍ بريء. فأيُّ عودةٍ إلى القراءةِ لكلِّ حرفٍ
///  تُضاعفه أضعافاً — فيسقط الحاجزُ فوراً.
///
///  `maxMs` فضفاضٌ **بقصد**: يمسك رتبةَ الانحدار (أضعافاً) لا تقلّبَ الآلة.
const _gates = <String, Map<int, Gate>>{
  // كتابةُ ثمانيةِ أحرفٍ في حقل اسم المريض (شاشةُ إضافةِ السجل).
  'اسم-٨-أحرف': {
    5000: (maxQueries: 5, maxMs: 900),
    20000: (maxQueries: 5, maxMs: 2500),
  },
  // كتابةُ عشرةِ أرقامٍ في حقل الهاتف.
  'هاتف-١٠-أرقام': {
    5000: (maxQueries: 5, maxMs: 400),
    20000: (maxQueries: 5, maxMs: 1200),
  },
  // خمسُ إعاداتِ بناءٍ لشاشة الأرباح (تبديلُ عرضٍ/شهرٍ/عملة).
  'أرباح-٥-إعادات': {
    5000: (maxQueries: 5, maxMs: 900),
    20000: (maxQueries: 5, maxMs: 2500),
  },
  // بناءُ الأرشيف كاملاً (كلُّ الأشهر).
  'أرشيف-كامل': {
    5000: (maxQueries: 5, maxMs: 900),
    20000: (maxQueries: 5, maxMs: 2500),
  },
  // ثمانيةُ أحرفٍ في بحث الديون.
  'بحث-ديون-٨-أحرف': {
    5000: (maxQueries: 3, maxMs: 400),
    20000: (maxQueries: 3, maxMs: 1200),
  },
  // خمسُ نقراتٍ على أيامٍ مختلفةٍ في تبويب المواعيد.
  'مواعيد-٥-أيام': {
    5000: (maxQueries: 5, maxMs: 500),
    20000: (maxQueries: 5, maxMs: 1500),
  },
};

int _seed(LocalDb db, String table, List<JMap> rows) {
  if (rows.isEmpty) return 0;
  final cols = {
    for (final r in db.query('PRAGMA table_info($table)')) '${r['name']}'
  };
  final union = <String>{};
  for (final r in rows) {
    union.addAll(r.keys);
  }
  final dropped = union.where((k) => !cols.contains(k)).toList();
  if (dropped.isNotEmpty) {
    throw StateError('م233: مفاتيحُ لا أعمدةَ لها في $table: $dropped');
  }
  final keys = union.toList();
  final stmt = db.db.prepare('INSERT OR REPLACE INTO $table '
      '(${keys.join(', ')}) VALUES (${List.filled(keys.length, '?').join(', ')})');
  db.db.execute('BEGIN');
  try {
    for (final r in rows) {
      stmt.execute([for (final k in keys) r[k]]);
    }
    db.db.execute('COMMIT');
  } finally {
    stmt.close();
  }
  return rows.length;
}

void main() {
  for (final size in [5000, 20000]) {
    group('م233 — بوّابةُ الأداء عند $size صفٍّ (مشفَّرة)', () {
      late Directory tmp;
      late LocalDb real;
      late CountingDb cdb;
      late ProviderContainer c;

      setUpAll(() {
        tmp = Directory.systemTemp.createTempSync('m233_$size');
        real = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
            encryptionKey: 'a' * 64);
        final gen = M222Generator(total: size).build();
        for (final e in gen.rows.entries) {
          _seed(real, e.key, e.value.cast<JMap>());
        }
        cdb = CountingDb(real);
        // ⚠ **المزوّداتُ الحقيقيةُ فوق قاعدةٍ عادّة** — هذا هو ما يجعل
        //   الحاجزَ حاجزاً: كلُّ قراءةٍ يُصدرها المزوّدُ أو أيُّ شيفرةٍ
        //   خلفَه تُعَدّ.
        c = ProviderContainer(overrides: [
          staffAdminSession(),
          dbDirProvider.overrideWithValue(tmp.path),
          localDbProvider.overrideWithValue(cdb),
        ]);
      });

      tearDownAll(() {
        c.dispose();
        real.close();
        tmp.deleteSync(recursive: true);
      });

      /// ما تفعله الشاشةُ في كلِّ إعادةِ بناءٍ أو ضغطةِ مفتاح: تسأل المزوّد.
      MoneyTables money() => c.read(moneyTablesProvider);
      List<Map<String, Object?>> appts() => c.read(appointmentsTableProvider);

      /// يقيس سيناريو ويقارنه بسقفه المعلَن.
      void gate(String name, void Function() body) {
        final g = _gates[name]![size]!;
        cdb.reset();
        final sw = Stopwatch()..start();
        body();
        sw.stop();
        final ms = sw.elapsedMicroseconds / 1000;
        final q = cdb.queries;
        // ignore: avoid_print
        print('م233/$size · $name: استعلامات $q/${g.maxQueries} · '
            '${ms.toStringAsFixed(1)}/${g.maxMs} م.ث');

        // ── الحاجزُ الأول: حتميٌّ لا يتأثّر بالآلة ──────────────────────
        expect(q, lessThanOrEqualTo(g.maxQueries),
            reason: 'انحدارٌ في **عددِ القراءات** ($name عند $size): '
                '$q > ${g.maxQueries}. هذا يعني أن قراءةً كاملةً عادت إلى '
                'مسارٍ يُنفَّذ مراراً — راجع آخرَ تعديلٍ على هذه الشاشة، '
                'واقرأ من `moneyTablesProvider` لا من المستودع مباشرةً.');

        // ── الحاجزُ الثاني: إشارةٌ زمنيةٌ فضفاضة ─────────────────────────
        expect(ms, lessThan(g.maxMs.toDouble()),
            reason: 'انحدارٌ في **الزمن** ($name عند $size): '
                '${ms.toStringAsFixed(1)} م.ث > ${g.maxMs}. السقفُ فضفاضٌ '
                'بقصد، فتجاوزُه يعني رتبةَ انحدارٍ لا تقلّبَ آلة.');
      }

      test('اسم-٨-أحرف — كتابةُ اسمِ مريضٍ في شاشةِ إضافةِ السجل', () {
        gate('اسم-٨-أحرف', () {
          const name = 'عبدالكري';
          for (var i = 2; i <= name.length; i++) {
            // كلُّ حرفٍ يسأل المزوّدَ — كما `_refreshNameSuggestions` بالضبط.
            final tb = money();
            localNameSearch(name.substring(0, i),
                selectedClinic: '',
                records: tb.records,
                prosthetics: tb.prosthetics,
                debts: tb.debts);
          }
        });
      });

      test('هاتف-١٠-أرقام — كتابةُ رقمِ الهاتف', () {
        gate('هاتف-١٠-أرقام', () {
          const phone = '0912345678';
          for (var i = 1; i <= phone.length; i++) {
            final tb = money();
            phoneFirstSearch(phone.substring(0, i),
                selectedClinic: '',
                records: tb.records,
                prosthetics: tb.prosthetics,
                debts: tb.debts);
          }
        });
      });

      test('أرباح-٥-إعادات — تبديلُ عرضٍ وشهرٍ وعملة', () {
        gate('أرباح-٥-إعادات', () {
          for (var i = 0; i < 5; i++) {
            final tb = money();
            profitYears(tb.records, tb.prosthetics);
            getMonthlyReport(
                tb.records, tb.prosthetics, tb.debts, '2026-06', 50);
          }
        });
      });

      test('أرشيف-كامل — كلُّ الأشهر', () {
        gate('أرشيف-كامل', () {
          final tb = money();
          final rb = groupByMonth(tb.records);
          final pb = groupByMonth(tb.prosthetics);
          const empty = <Map<String, Object?>>[];
          for (final m in monthsOf(tb.records, tb.prosthetics)) {
            monthData(m,
                records: rb[m] ?? empty,
                prosthetics: pb[m] ?? empty,
                debts: tb.debts);
          }
        });
      });

      test('بحث-ديون-٨-أحرف — الترشيحُ أثناء الكتابة', () {
        gate('بحث-ديون-٨-أحرف', () {
          const q = 'عبدالكري';
          for (var i = 1; i <= q.length; i++) {
            final needle = q.substring(0, i);
            // نفسُ ما تفعله شاشةُ الديون: تسأل المزوّدَ ثم تُرشّح.
            money().debts.where((d) {
              return '${d['name'] ?? ''}'.contains(needle);
            }).length;
          }
        });
      });

      test('مواعيد-٥-أيام — نقراتٌ على أيامٍ مختلفة', () {
        gate('مواعيد-٥-أيام', () {
          for (var i = 1; i <= 5; i++) {
            final day = '2026-06-0\$i';
            appts().where((a) => '${a['date'] ?? ''}' == day).length;
            money().records.where((r) => '${r['date'] ?? ''}' == day).length;
          }
        });
      });

      test('**شاهدٌ سالبٌ: البوّابةُ تسقط فعلاً عند إعادةِ العيب**', () {
        // بوّابةٌ لا يُثبَت أنها تسقط = ادّعاءٌ لا حاجز. فنُعيد **العيبَ
        // نفسَه** الذي أُصلح في م231 — قراءةٌ مباشرةٌ من المستودع لكلِّ حرفٍ
        // بدل سؤال المزوّد — ونُثبت أن العدَّ يخرق السقفَ المعلَن.
        final repos = c.read(reposProvider);
        cdb.reset();
        const name = 'عبدالكري';
        for (var i = 2; i <= name.length; i++) {
          localNameSearch(name.substring(0, i),
              selectedClinic: '',
              records: repos.records.getAll(),
              prosthetics: repos.prosthetics.getAll(),
              debts: repos.debts.getAll());
        }
        final q = cdb.queries;
        final ceiling = _gates['اسم-٨-أحرف']![size]!.maxQueries;
        // ignore: avoid_print
        print('م233/$size · شاهدٌ سالب (العيبُ معاداً): استعلامات $q '
            '— والسقفُ $ceiling');
        expect(q, greaterThan(ceiling),
            reason: 'لو لم يخرق العيبُ المعادُ السقفَ لكانت البوّابةُ '
                'عاجزةً عن كشفه — وهذا ما يجعلها حاجزاً حقيقياً');
        // وبالرقم: ثلاثُ قراءاتٍ لكلِّ حرفٍ من سبعةِ أحرفٍ فعّالة.
        expect(q, greaterThanOrEqualTo(21),
            reason: 'العيبُ يُصدر 3 × 7 = 21 قراءةً على الأقل');
      });

      test('برهانُ الصحة: الأرقامُ الماليةُ لم تتغيّر بقرش', () {
        // الحاجزُ لا معنى له إن كان الأسرعُ خاطئاً. فنُثبت أن كلَّ شهرٍ
        // يعطي **نفسَ** المجاميع من القائمةِ الكاملةِ ومن الدلاء.
        final tb = money();
        final rec = tb.records;
        final pro = tb.prosthetics;
        final deb = tb.debts;
        final rb = groupByMonth(rec);
        final pb = groupByMonth(pro);
        const empty = <Map<String, Object?>>[];
        final months = monthsOf(rec, pro);
        expect(months, isNotEmpty);
        var checked = 0;
        for (final m in months) {
          final full = monthData(m, records: rec, prosthetics: pro, debts: deb);
          final bucketed = monthData(m,
              records: rb[m] ?? empty,
              prosthetics: pb[m] ?? empty,
              debts: deb);
          expect(jsonEncode([
            bucketed.cash,
            bucketed.xfer,
            bucketed.total,
            bucketed.prosTotal,
            bucketed.prosDoc,
          ]), jsonEncode([
            full.cash,
            full.xfer,
            full.total,
            full.prosTotal,
            full.prosDoc,
          ]), reason: 'اختلافٌ ماليٌّ في الشهر $m');
          checked++;
        }
        expect(checked, months.length);
        // وبالإيجاب: رقمٌ غيرُ صفريٍّ وإلا كانت المقارنةُ بلا معنى.
        expect(
            monthData(months.first,
                    records: rb[months.first] ?? empty,
                    prosthetics: pb[months.first] ?? empty,
                    debts: deb)
                .total,
            greaterThan(0));
      });
    });
  }
}

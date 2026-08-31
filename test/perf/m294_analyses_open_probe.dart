/// م294 — **مسبارُ فتحِ شاشة «إيراد التحاليل الثلاثية»** (داخل السجلات).
///
/// ## البلاغُ الثالثُ على هذه الشاشة بعينها
///
///   • م276: كانت تُبنى **في كلِّ إطار** ⇒ صار مزوّدٌ مذكَّر.
///   • م291: كان المزوّدُ يقرأ **كلَّ** السجلات ⇒ صار مرشَّحاً (11.6% · ×3.3).
///   • م293: بقي `_movesTable` يمسح الثلاثةَ في كلِّ إطار ⇒ صار مذكَّراً.
///   • **وأعاد المالكُ البلاغَ (2026-08-31، نسخة 2270)**: «إيرادُ التحاليل
///     الثلاثية بالسجلات بطيء».
///
/// 🔴 **والفرضيةُ الآن — وهي فرضيةٌ تُقاس لا تُشحن**: م293 أصلح كلفةَ
/// **إعادةِ البناء** ولم يمسّ كلفةَ **الفتح**. فالتذكيرُ يجعل الثمنَ يُدفع
/// مرّةً واحدةً — لكنّ تلك المرّةَ هي بالضبط ما يشكو منه المالك.
///
/// وعلى مسار الفتح ثلاثةُ أثقالٍ محتملة:
///
///   ١) `analysesRegistryRowsProvider` — قراءةٌ مرشَّحةٌ (م291).
///   ٢) `analysesPhoneIndexProvider` — **ثلاثُ قراءاتٍ كاملةٍ** + بناءُ
///      `IdentityIndex` + خريطةُ `rawByCanon`. يُدفع كاملاً عند الفتح.
///   ٣) الترشيحُ والفرزُ وحسابُ مجموعِ الشهر.
///
/// ## 🔴 وشكلُ العيّنة هنا حاسم — ولا يُترك للمولّد كما هو
///
/// على قاعدة المالك: **106 صفَّ سجلٍّ فقط من 8,693 يحمل هاتفاً** (1.2%).
/// أي أنّ **98.8% من الصفوف تحتاج حلَّ الهوية بالمشي على الروابط** — وهو
/// أغلى مسارٍ في `phoneOf`. ومولّدُ م222 يضع الهاتفَ على جدول المرضى وحدَه
/// فيوافق الإنتاجَ في هذا بالذات. ⚠️ لكنّ **نسبةَ التحاليل** فيه لا توافق
/// (تُحقن 11.6%)، ولا **حجمَ الصف** (الحقيقيُّ ×1.75).
///
/// فهذا المسبارُ يقيس المسارَ كما يعيشه المالكُ، ويقيس **بديلاً** لا يبني
/// فهرساً عالمياً: حلُّ الهوية **لصفوفِ الشاشة وحدَها** بقراءاتٍ مفهرسة.
///
///     flutter test --no-pub test/perf/m294_analyses_open_probe.dart
library;

import 'dart:io';

import 'package:dental_clinic_flutter/core/utils/ar_normalize.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/finance/analyses_registry.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../finance/money_db_fixture.dart' show seedRawRows;
import 'm222_data.dart' hide JMap;

typedef JMap = Map<String, Object?>;

const _ownerUid = 'm294-owner';
const _reps = 5;

int _median(List<int> xs) {
  final s = xs.toList()..sort();
  return s[s.length ~/ 2];
}

int _timeMedian(void Function() body) => _median([
      for (var i = 0; i < _reps; i++)
        (() {
          final sw = Stopwatch()..start();
          body();
          sw.stop();
          return sw.elapsedMicroseconds;
        })(),
    ]);

String _ms(int us) => (us / 1000).toStringAsFixed(1);

void main() {
  test('م294 — أين يذهب زمنُ فتحِ سجلِّ التحاليل', () {
    final tmp = Directory.systemTemp.createTempSync('m294_');
    final db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
        encryptionKey: 'a' * 64);
    db.setOwnerUid(_ownerUid);
    final repos = Repositories(db);

    final gen = M222Generator(total: 20000).build();
    for (final e in gen.rows.entries) {
      for (final r in e.value) {
        r['owner_uid'] = _ownerUid;
      }
      seedRawRows(db, e.key, e.value.cast<JMap>());
    }

    // نسبةُ الإنتاج: 11.6% صفوفَ تحليل، ومعها `analysisOf` يشير إلى صفٍّ
    // آخرَ حقيقيّ — فمسارُ «الهاتفُ من الزيارة الأصل» يُمارَس فعلاً.
    final ids = db
        .query('SELECT id FROM records WHERE _deleted = 0')
        .map((r) => '${r['id']}')
        .toList();
    final target = (ids.length * 0.116).round();
    final st = db.db.prepare(
        "UPDATE records SET data = json_set(IFNULL(data,'{}'), "
        "'\$.isAnalysis', json('true'), '\$.analysisName', ?, "
        "'\$.analysisOf', ?) WHERE id = ?");
    db.db.execute('BEGIN');
    for (var i = 0; i < target; i++) {
      st.execute(['تحليلٌ مخبريّ', ids[(i * 7919) % ids.length], ids[i]]);
    }
    db.db.execute('COMMIT');
    st.close();
    db.db.execute('ANALYZE');

    final nAll =
        db.query('SELECT COUNT(*) c FROM records WHERE _deleted = 0').first['c'];
    final withPhone = db
        .query("SELECT COUNT(*) c FROM records WHERE _deleted = 0 "
            "AND IFNULL(json_extract(data,'\$.phone'),'') <> ''")
        .first['c'];

    // ── ١) قراءةُ الصفوف المرشَّحة (م291) ────────────────────────────────
    final rowsRead = _timeMedian(
        () => repos.records.getWhereJsonFlagPresent('isAnalysis'));
    final analRows = analysesRegistryRows(
        repos.records.getWhereJsonFlagPresent('isAnalysis'));

    // ── ٢) فهرسُ الهاتف كما يُبنى اليوم: ثلاثُ قراءاتٍ كاملة + فهرس ──────
    final phoneIdxFull = _timeMedian(() {
      final recs = repos.records.getAll().cast<JMap>();
      final pros = repos.prosthetics.getAll().cast<JMap>();
      final dbts = repos.debts.getAll().cast<JMap>();
      final rawByCanon = <String, String>{};
      for (final row in [...recs, ...pros, ...dbts]) {
        final d = '${row['phone'] ?? ''}'.replaceAll(RegExp(r'[^0-9]'), '');
        if (d.isEmpty) continue;
        rawByCanon.putIfAbsent(normPhone(d), () => d);
      }
      final _ = {for (final r in recs) '${r['id']}': r};
      IdentityIndex(recs, pros, dbts);
    });

    // وتفصيلُ الثلاثةِ داخلَه — فلا يُصلَح العَرَض.
    final justRead = _timeMedian(() {
      repos.records.getAll();
      repos.prosthetics.getAll();
      repos.debts.getAll();
    });
    final recsF = repos.records.getAll().cast<JMap>();
    final prosF = repos.prosthetics.getAll().cast<JMap>();
    final dbtsF = repos.debts.getAll().cast<JMap>();
    final justIdx = _timeMedian(() => IdentityIndex(recsF, prosF, dbtsF));
    final justRaw = _timeMedian(() {
      final rawByCanon = <String, String>{};
      for (final row in [...recsF, ...prosF, ...dbtsF]) {
        final d = '${row['phone'] ?? ''}'.replaceAll(RegExp(r'[^0-9]'), '');
        if (d.isEmpty) continue;
        rawByCanon.putIfAbsent(normPhone(d), () => d);
      }
    });

    // ── ٣) الترشيحُ والفرز ───────────────────────────────────────────────
    final filterSort = _timeMedian(() {
      analysesRegistryRows(
          repos.records.getWhereJsonFlagPresent('isAnalysis'));
    });

    // ── ٤) 🔴 والبديل: حلُّ الهوية **لصفوفِ الشاشة وحدَها** بقراءاتٍ
    //      مفهرسة — لا فهرسٌ عالميٌّ على 11,500 صفّ.
    //
    // ما تحتاجه الشاشةُ فعلاً لعمود الهاتف (`_rowPhoneText`): هاتفُ الصف ⇐
    // هاتفُ **زيارته الأصل** (`analysisOf` — قراءةٌ بالمفتاح الأوّليّ) ⇐
    // القانونيُّ من الحلّال. والصفوفُ المرئيةُ في القائمة عشرون لا ألف.
    //
    // ⚠️ **وهذا قياسُ سقفٍ لا تصميمٌ مُقرّ**: الفرعُ الثالث (القانونيُّ من
    // الحلّال) لا يُغطّيه هذا البديلُ بعد، وهو ما يجعل ي-7 شرطاً. فالرقمُ
    // أدناه يقول «كم يمكن أن نكسب لو حُلّت الهوية بلا فهرسٍ عالميّ»، لا
    // «هذا جاهزٌ للشحن».
    final visible = analRows.take(20).toList();
    // 🔴 المسارُ الحقيقيُّ المشحون (م294): حلّالٌ كسولٌ + خريطةٌ مؤجَّلة.
    final lazyTwenty = _timeMedian(() {
      final lazy = LazyIdentityResolver(
        records: (id) => repos.records.getById(id),
        prosthetics: (id) => repos.prosthetics.getById(id),
        debts: (id) => repos.debts.getById(id),
      );
      for (final r in visible) {
        final own = '${r['phone'] ?? ''}'.replaceAll(RegExp(r'[^0-9]'), '');
        if (own.isNotEmpty) continue;
        final parentId = '${r['analysisOf'] ?? ''}';
        if (parentId.isNotEmpty && parentId != 'null') {
          final parent = repos.records.getById(parentId);
          final pph =
              '${parent?['phone'] ?? ''}'.replaceAll(RegExp(r'[^0-9]'), '');
          if (pph.isNotEmpty) continue;
        }
        lazy.phoneOf(r);
      }
    });
    // وكلُّ الصفوف لا العشرين — سقفُ أسوأِ حالةٍ لو مُرّر الجدولُ كلُّه.
    final lazyAll = _timeMedian(() {
      final lazy = LazyIdentityResolver(
        records: (id) => repos.records.getById(id),
        prosthetics: (id) => repos.prosthetics.getById(id),
        debts: (id) => repos.debts.getById(id),
      );
      for (final r in analRows) {
        lazy.phoneOf(r);
      }
    });

    // ── ٥) 🔴 والبديلُ الصحيح: **قراءةٌ واحدةٌ مجمَّعةٌ للآباء** ─────────
    //
    // الجدولُ يبني **كلَّ** الصفوف (حلقةُ `for` لا `ListView.builder`)،
    // فالكسلُ وحدَه لا يكفي: 1,853 بحثةً بالمفتاح ≈ القراءةُ الكاملة.
    // لكنّ الآباءَ المطلوبين **مجموعةٌ محدودةٌ معروفةٌ سلفاً**: قيمُ
    // `analysisOf` المميّزة. فتُقرأ بـ`WHERE id IN (...)` مرّةً واحدة.
    final parentIds = <String>{
      for (final r in analRows)
        if ('${r['analysisOf'] ?? ''}'.isNotEmpty &&
            '${r['analysisOf']}' != 'null')
          '${r['analysisOf']}',
    };
    // 🔴 المسارُ المشحونُ حرفياً: `prefetch` ثم `phoneOf` لكلِّ صفّ.
    final batched = _timeMedian(() {
      final lazy = LazyIdentityResolver(
        records: (id) => repos.records.getById(id),
        prosthetics: (id) => repos.prosthetics.getById(id),
        debts: (id) => repos.debts.getById(id),
      );
      lazy.prefetch(
        analRows,
        recordsBatch: (ids) => repos.records.getByIds(ids).cast<JMap>(),
        prostheticsBatch: (ids) =>
            repos.prosthetics.getByIds(ids).cast<JMap>(),
        debtsBatch: (ids) => repos.debts.getByIds(ids).cast<JMap>(),
      );
      for (final r in analRows) {
        lazy.phoneOf(r);
      }
    });

    // وكم صفّاً من المرئيّة يُحلُّ فعلاً بالمسارين الأوّلين (بلا حلّال)؟
    var byOwn = 0, byParent = 0, needsWalk = 0;
    for (final r in visible) {
      final own = '${r['phone'] ?? ''}'.replaceAll(RegExp(r'[^0-9]'), '');
      if (own.isNotEmpty) {
        byOwn++;
        continue;
      }
      final parent = repos.records.getById('${r['analysisOf'] ?? ''}');
      final pph = '${parent?['phone'] ?? ''}'.replaceAll(RegExp(r'[^0-9]'), '');
      if (pph.isNotEmpty) {
        byParent++;
      } else {
        needsWalk++;
      }
    }

    final open = rowsRead + phoneIdxFull + filterSort;
    final bar = '═' * 76;
    stdout.writeln('\n$bar');
    stdout.writeln('م294 · فتحُ «إيراد التحاليل الثلاثية»');
    stdout.writeln('سجلات $nAll · منها تحاليل ${analRows.length} · '
        'تحمل هاتفاً $withPhone '
        '(${(withPhone as int) * 100 ~/ (nAll as int)}%)');
    stdout.writeln('─' * 76);
    void row(String label, int us) => stdout.writeln(
        '${label.padRight(40)}: ${_ms(us).padLeft(8)} مث '
        '${(us * 100 / open).toStringAsFixed(0).padLeft(3)}%');
    row('١) قراءةُ الصفوف المرشَّحة (م291)', rowsRead);
    row('٢) فهرسُ الهاتف (٣ قراءاتٍ + فهرس)', phoneIdxFull);
    row('٣) الترشيحُ والفرز', filterSort);
    stdout.writeln('─' * 76);
    stdout.writeln('⇒ زمنُ الفتح التقديريّ                   : ${_ms(open)} مث');
    stdout.writeln('─' * 76);
    stdout.writeln('وتفصيلُ البند ٢ — أين ثقلُه:');
    row('   • القراءاتُ الثلاثُ وحدَها', justRead);
    row('   • بناءُ IdentityIndex وحدَه', justIdx);
    row('   • خريطةُ rawByCanon وحدَها', justRaw);
    stdout.writeln('─' * 76);
    stdout.writeln('والبديلُ (حدٌّ أعلى): حلُّ 20 صفّاً بقراءاتٍ مفهرسة '
        ': ${_ms(lazyTwenty)} مث');
    stdout.writeln('   ⇒ مقابل ${_ms(phoneIdxFull)} مث للفهرس العالميّ '
        '= ×${(phoneIdxFull / (lazyTwenty == 0 ? 1 : lazyTwenty)).toStringAsFixed(0)}');
    stdout.writeln('   وتغطيةُ العشرين: بهاتفِه $byOwn · '
        'بزيارته الأصل $byParent · **يحتاج الحلّال** $needsWalk');
    stdout.writeln('وحلُّ **كلِّ** ${analRows.length} صفَّ تحليلٍ كسولاً    '
        ': ${_ms(lazyAll)} مث ⇒ ×'
        '${(phoneIdxFull / (lazyAll == 0 ? 1 : lazyAll)).toStringAsFixed(1)}');
    final newOpen = rowsRead + lazyAll + filterSort;
    stdout.writeln('⇒ زمنُ الفتح بالكسلِ وحدَه (أسوأُ حالة) : ${_ms(newOpen)} مث '
        '⇒ ×${(open / (newOpen == 0 ? 1 : newOpen)).toStringAsFixed(1)}');
    stdout.writeln('─' * 76);
    stdout.writeln('🔴 والقراءةُ المجمَّعةُ للآباء (${parentIds.length} أباً) '
        ': ${_ms(batched)} مث ⇒ ×'
        '${(phoneIdxFull / (batched == 0 ? 1 : batched)).toStringAsFixed(1)} '
        'على فهرسِ اليوم');
    final bestOpen = rowsRead + batched + filterSort;
    stdout.writeln('⇒ زمنُ الفتح بها                        : ${_ms(bestOpen)} مث '
        '⇒ ×${(open / (bestOpen == 0 ? 1 : bestOpen)).toStringAsFixed(1)}');
    stdout.writeln(bar);

    expect(analRows, isNotEmpty, reason: 'بلا تحاليلَ لا معنى للقياس');

    db.close();
    tmp.deleteSync(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 30)));
}

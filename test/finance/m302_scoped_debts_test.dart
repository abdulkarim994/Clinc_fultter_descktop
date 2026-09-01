/// م302 — **أرضيةُ الديون**: صفوفُ المدى وحدَها، بصفرِ فرقٍ ماليّ.
///
/// ## من أين جاء البند
///
/// بدأ القياسُ على المرحلةِ ٦ (ي-1/ب · الجمعُ داخلَ SQL) **فأسقطه**: بعد
/// تقصيرِ القراءةِ على الشهر (م279…م288) صار الجمعُ في Dart **1%** من زمنِ
/// الشاشة — والقراءةُ **99%**، و**92–94% منها جدولُ الديونِ كاملاً**.
/// والصفوفُ اللازمةُ فعلاً **2.1%** ⇒ **×65** (`test/perf/m302_*_probe.dart`).
///
/// ## والفرقُ بين هذا وبين ما أُسقط في م279 وم283
///
/// | المحاولة | ما فعلت | الحكم |
/// |---|---|---|
/// | م279 · الشاهدُ السالب | ديونُ **الشهر** وحدَها | ❌ المالُ يتغيّر |
/// | م283/ي-2 · القراءةُ النحيفة | **أعمدةٌ** بدل الكتلة | ❌ عقدان يُكسران |
/// | م302 · هذا البند | **اتحادُ ثلاثةِ أبوابٍ** بالكتلةِ كاملةً | يُقاس هنا |
///
/// فالبابُ الذي أسقط م279 هو **بابُ المعرّف**: دَينُ تركيبةٍ من شهرٍ سابقٍ
/// تُدفع دفعتُه هذا الشهر. وهو أوّلُ ما يُحضره [debtsForRange].
///
/// 🔴 **ولا يُقاس هذا بحقولٍ قليلة**: خطرُ البند أنّ غيابَ دَينِ تركيبةٍ
/// **لا يُفشل شيئاً** — بل تُصنَّف دفعتُه «عادية» فينتقل مالٌ بين حصّةِ
/// الطبيبِ والعيادةِ **صامتاً**. فالحُكمُ ببصمةٍ شاملةٍ حقلاً بحقل، ومعها
/// **شاهدان سالبان** لكلِّ بابٍ يُشتبه فيه.
library;

import 'package:dental_clinic_flutter/features/finance/money_tables.dart';
import 'package:flutter_test/flutter_test.dart';

import 'money_db_fixture.dart';
import 'money_fingerprint.dart' hide JMap;

typedef JMap = Map<String, Object?>;

/// حقولُ البصمةِ التي يمسّها التغيير: الشهريةُ وحدَها.
///
/// (السنويةُ ودفترُ اليوم مسارانِ لا يقرآن من هذا المزوّد.)
Map<String, int> _monthly(Map<String, int> f) => {
      for (final e in f.entries)
        if (!e.key.startsWith('today/') && !e.key.contains('/year'))
          e.key: e.value,
    };

/// المسارُ القائم: صفوفُ الشهر · **والديونُ كاملة**.
Map<String, int> _fullDebts(MoneyFixture fx) {
  final merged = <String, int>{};
  for (final m in fx.months) {
    merged.addAll(moneyFingerprint(
      records: fx.repos.records.getForMonth(m).cast<JMap>(),
      prosthetics: fx.repos.prosthetics.getForMonth(m).cast<JMap>(),
      debts: fx.debts,
      months: [m],
      clinics: fx.clinics,
      doctorPct: 50,
    ));
  }
  return merged;
}

/// حدُّ الشهر الأعلى نصفَ مفتوح — نفسُ دلالةِ `monthRange` في م280.
String _toExcl(String month) {
  final y = int.parse(month.substring(0, 4));
  final mo = int.parse(month.substring(5, 7));
  return mo == 12
      ? '${y + 1}-01'
      : '$y-${(mo + 1).toString().padLeft(2, '0')}';
}

/// المسارُ الجديد: الديونُ من [debtsForRange].
///
/// و[mutate] تُتيح **حجبَ بابٍ** لبناءِ شاهدٍ سالب.
Map<String, int> _scopedDebts(
  MoneyFixture fx, {
  List<JMap> Function(List<JMap> got, String month)? mutate,
}) {
  final merged = <String, int>{};
  for (final m in fx.months) {
    final recs = fx.repos.records.getForMonth(m).cast<JMap>();
    final pros = fx.repos.prosthetics.getForMonth(m).cast<JMap>();
    var debts = debtsForRange(fx.repos,
        records: recs, prosthetics: pros, from: m, toExcl: _toExcl(m));
    if (mutate != null) debts = mutate(debts, m);
    merged.addAll(moneyFingerprint(
      records: recs,
      prosthetics: pros,
      debts: debts,
      months: [m],
      clinics: fx.clinics,
      doctorPct: 50,
    ));
  }
  return merged;
}

void main() {
  group('م302 — صفوفُ الديونِ اللازمةُ وحدَها', () {
    late MoneyFixture fx;

    setUpAll(() => fx = buildMoneyFixture());
    tearDownAll(() => fx.dispose());

    test('١ — 🔴 صفرُ فرقٍ ماليّ: الأبوابُ الثلاثةُ = الجدولُ كلُّه', () {
      final full = _monthly(_fullDebts(fx));
      final scoped = _monthly(_scopedDebts(fx));

      // حارسٌ أوّل: البصمةُ ليست فارغةً ولا أصفاراً — وإلا لكانت خضراءَ عبثاً.
      expect(realMoneyProblem(_fullDebts(fx)), isNull);
      expect(full.length, greaterThan(100),
          reason: 'مقارنةٌ على حقولٍ قليلةٍ لا تُثبت شيئاً');
      expect(scoped.length, full.length,
          reason: 'اختلافُ عددِ الحقول = مسارٌ ماليٌّ اختفى من أحد الطرفين');

      final diff = diffMoney(full, scoped);
      // ignore: avoid_print
      print('م302 · حقولٌ مقارَنة: ${full.length}\n${formatMoneyDiff(diff)}');
      expect(diff, isEmpty,
          reason: '🔴 تغيّر رقمٌ ماليّ — قاعدةُ المالك تمنع الدمج');
    });

    test('٢ — 🔴 الشاهدُ السالبُ الأول: بحجبِ **بابِ المعرّف** يتغيّر المال',
        () {
      // العيبُ المُعاد عمداً: الاكتفاءُ بديونِ الشهر وتركيباتِه — أي إسقاطُ
      // `getByIds` على `debtId`. وهو بالضبط ما أسقطه م279، ويجب أن يبقى
      // ساقطاً وإلا كان الاختبارُ الأولُ لا يحرس شيئاً.
      final full = _monthly(_fullDebts(fx));
      final broken = _monthly(_scopedDebts(fx, mutate: (got, m) {
        final recs = fx.repos.records.getForMonth(m).cast<JMap>();
        final wanted = {
          for (final r in recs)
            if (r['debtId'] != null) '${r['debtId']}',
        };
        // يُحجب كلُّ دَينٍ **لم يأتِ إلا من بابِ المعرّف**.
        return [
          for (final d in got)
            if (!wanted.contains('${d['id']}') ||
                '${d['date'] ?? ''}'.startsWith(m))
              d,
        ];
      }));
      final diff = diffMoney(full, broken);
      expect(diff, isNotEmpty,
          reason: '🔴 حُجب بابُ المعرّف ولم يتغيّر رقمٌ ⇒ البصمةُ لا تحرس '
              'المسارَ الذي يحميه هذا البند');
      // ignore: avoid_print
      print('م302/شاهد١ — حقولٌ تغيّرت: ${diff.length}');
    });

    test('٣ — 🔴 الشاهدُ السالبُ الثاني: بحجبِ **بابِ التاريخ** تختفي '
        'الديونُ المفتوحة', () {
      // `openDebts` بابٌ لا يمرّ بمعرّفٍ ولا بتركيبة: دَينٌ نشأ هذا الشهرَ
      // ولم تُدفع منه دفعةٌ بعد. فحجبُه لا يمسّ إجمالياً بل **رصيدَ الديون**
      // — وهو رقمٌ يقرؤه المالكُ في الخزينة.
      final full = _monthly(_fullDebts(fx));
      final broken = _monthly(_scopedDebts(fx, mutate: (got, m) => [
            for (final d in got)
              if (!'${d['date'] ?? ''}'.startsWith(m)) d,
          ]));
      final diff = diffMoney(full, broken);
      expect(diff, isNotEmpty,
          reason: '🔴 حُجب بابُ التاريخ ولم يتغيّر رقمٌ ⇒ البصمةُ لا تقرأ '
              'رصيدَ الديون');
      expect(diff.keys.any((k) => k.contains('debtRem')), isTrue,
          reason: 'المتوقَّعُ أن يمسّ الحجبُ `debtRem` تحديداً');
    });

    test('٤ — الإغلاقُ البنيوي: كلُّ `debtId` في صفوفِ المدى مُحضَرٌ', () {
      // البرهانُ المكتوبُ في [scopedDebtReadsEnabled] يُنفَّذ هنا لا يُوصَف:
      // `isProsDebtPay` تُنادى على صفوفِ المدى حصراً، فلو غاب معرّفٌ واحدٌ
      // منها لأمكن أن تنقلب دفعةُ دَينِ تركيبةٍ إلى «عادية» صامتةً.
      var checked = 0;
      for (final m in fx.months) {
        final recs = fx.repos.records.getForMonth(m).cast<JMap>();
        final pros = fx.repos.prosthetics.getForMonth(m).cast<JMap>();
        final got = debtsForRange(fx.repos,
            records: recs, prosthetics: pros, from: m, toExcl: _toExcl(m));
        final have = {for (final d in got) '${d['id']}'};
        final live = {for (final d in fx.debts) '${d['id']}'};
        for (final r in recs) {
          final id = r['debtId'];
          if (id == null) continue;
          // ديونٌ محذوفةٌ لا تُحضَر أصلاً في المسارين ⇒ تُستثنى بعدلٍ.
          if (!live.contains('$id')) continue;
          checked++;
          expect(have.contains('$id'), isTrue,
              reason: '🔴 معرّفٌ في صفوفِ الشهر $m غائبٌ عن المُحضَر: $id');
        }
      }
      expect(checked, greaterThan(0),
          reason: 'لا صفَّ يحمل `debtId` ⇒ الاختبارُ لا يُثبت الإغلاق');
      // ignore: avoid_print
      print('م302/إغلاق — معرّفاتٌ تحقَّق منها: $checked');
    });

    test('٥ — الصفوفُ **أقلُّ** فعلاً (وإلا فلا بند)', () {
      var maxTaken = 0;
      for (final m in fx.months) {
        final recs = fx.repos.records.getForMonth(m).cast<JMap>();
        final pros = fx.repos.prosthetics.getForMonth(m).cast<JMap>();
        maxTaken = [
          maxTaken,
          debtsForRange(fx.repos,
                  records: recs, prosthetics: pros, from: m, toExcl: _toExcl(m))
              .length,
        ].reduce((a, b) => a > b ? a : b);
      }
      // ignore: avoid_print
      print('م302 — أكثرُ ما أُحضر في شهرٍ: $maxTaken من ${fx.debts.length}');
      expect(maxTaken, lessThan(fx.debts.length),
          reason: 'أُحضر الجدولُ كلُّه ⇒ لا مكسبَ ولا بند');
    });

    test('٦ — الصفُّ **بكتلته كاملةً**: لا حقلَ ينقص عن القراءةِ الكاملة',
        () {
      // العقدُ الذي أسقط ي-2 (م283): `installments` تُقرأ **كقائمة**،
      // و`containsKey` يفرّق بين غيابِ مفتاحٍ ووجودِه فارغاً. فيُثبَت هنا
      // أنّ هذا المسارَ **لا يمسّ ذلك**: الصفُّ مطابقٌ مفتاحاً بمفتاح.
      final byId = {for (final d in fx.debts) '${d['id']}': d};
      var compared = 0;
      for (final m in fx.months) {
        final recs = fx.repos.records.getForMonth(m).cast<JMap>();
        final pros = fx.repos.prosthetics.getForMonth(m).cast<JMap>();
        for (final d in debtsForRange(fx.repos,
            records: recs, prosthetics: pros, from: m, toExcl: _toExcl(m))) {
          final ref = byId['${d['id']}'];
          expect(ref, isNotNull,
              reason: 'صفٌّ مُحضَرٌ لا نظيرَ له في القراءةِ الكاملة');
          expect(d.keys.toSet(), ref!.keys.toSet(),
              reason: '🔴 مفاتيحُ الصفِّ اختلفت ⇒ إسقاطُ عمودٍ تسلَّل');
          for (final k in ref.keys) {
            final a = d[k], b = ref[k];
            if (a is List || b is List) {
              expect(a, isA<List>(),
                  reason: '🔴 قائمةٌ صارت غيرَ قائمةٍ في «$k» — '
                      'وهو بعينه عقدُ `installments` (م283)');
              expect('${(a! as List).length}', '${(b! as List).length}');
            } else {
              expect('$a', '$b', reason: 'حقلٌ اختلف: «$k»');
            }
          }
          compared++;
        }
      }
      expect(compared, greaterThan(0));
      // ignore: avoid_print
      print('م302 — صفوفٌ قُورنت مفتاحاً بمفتاح: $compared');
    });

    group('٧ — المفتاحُ مُشغَّلٌ بإذن المالك، والنوعُ الغريبُ يُطفئ', () {
      // نظيرُ حارسِ م293 على `scopedMonthReads`: العلّةُ التي كادت تشحن
      // ميزةً ماليةً مُشغَّلةً هي أنّ نوعاً غريباً فُسِّر تشغيلاً.
      for (final c in <(String, Object?, bool)>[
        ('غائبٌ ⇒ **مُشغَّل** (إذنُ المالك 2026-09-01)', null, true),
        ('true ⇒ مُشغَّل', true, true),
        ('false ⇒ مطفأ', false, false),
        ("نصُّ 'true' ⇒ مطفأ", 'true', false),
        ("نصُّ 'false' ⇒ مطفأ", 'false', false),
        ('الرقمُ 1 ⇒ مطفأ', 1, false),
        ('الرقمُ 0 ⇒ مطفأ', 0, false),
      ]) {
        test(c.$1, () {
          expect(
              scopedDebtReadsEnabled(
                  c.$2 == null ? const {} : {'scopedDebtReads': c.$2}),
              c.$3);
        });
      }
    });
  });
}

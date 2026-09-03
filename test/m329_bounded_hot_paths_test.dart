/// م329 — 🔴 **المرحلةُ 0 من خارطة السعة: مساراتٌ ساخنةٌ تقرأ الجدولَ كلَّه**
///
/// ## ما قاسه تحليلُ م328 (2026-09-03)
///
/// على قاعدةٍ اصطناعيةٍ بعشر سنوات (847 ألف صف) كلُّ قراءةٍ كاملةٍ لجدول
/// السجلات **5.9 ثانية و+953 ميغابايت** — خطّيةٌ تامّةٌ (16 مايكروثانية
/// للسجل). والمساراتُ المحدودةُ بـSQL في الملّي ثوانٍ عند الحجم نفسِه.
///
/// ## ما يحرسه هذا الملف (ثلاثةُ مواضعَ بلا تغييرِ رقمٍ واحد)
///
/// 1. **`navIdentityOf`** — ستّةُ مواضعَ استدعاءٍ كانت تبني `IdentityIndex`
///    من **ثلاثةِ جداولَ كاملةٍ** لتعرف هاتفَ **صفٍّ واحد**. والبديلُ الكسولُ
///    (`LazyIdentityResolver`، م310) موجودٌ أصلاً بنفسِ خوارزمية `phoneOf`.
/// 2. **`record_saver`** — حفظُ سجلٍّ واحدٍ كان يبني `IdentityIndex` نفسَه
///    مرّتين من ثلاثةِ جداولَ كاملة. يبقى مسحُ السجلات لبوّابة التحاليل
///    (`scanTriAnalyses`) خارجَ هذه الجولة — تصميمُه يحتاج قراراً.
/// 3. **م326 `archivedClinicsShownProvider`** — عملي أنا أمس: ستُّ قراءاتٍ
///    كاملةٍ عند كلِّ نبضة (**11.4 ث** عند عشر سنوات، مقيس). والحسمُ صار
///    استعلامَ وجودٍ (`LIMIT 1`) لكلِّ اسمٍ مؤرشف.
///
/// ## ولماذا الشواهدُ تسقط قبل الإصلاح
///
/// `CountingDb` (م222) يعدّ الصفوفَ المقروءةَ فعلاً من القاعدة. فشاهدٌ
/// يقول «قراءةُ هويّةِ صفٍّ واحدٍ لا تقرأ الجدولَ كلَّه» **يسقط حتماً** على
/// الشجرة القديمة — وهذا شرطُ المالك: «شاهدٌ لا يسقط = ادّعاءٌ خاطئ».
///
/// ## وتصحيحٌ مسجَّل
///
/// خارطةُ م328 قالت «شغّل الأعلامَ الثلاثة» — وهي **مشغَّلةٌ أصلاً** (غائبٌ
/// ⇒ `true` بإذن المالك م288 و2026-09-01). الفاحصُ استنتج الإطفاءَ من
/// تعليقٍ قديمٍ ولم أتحقّق قبل أن أضعه في الخارطة. §أ يثبّت الحقيقةَ كي لا
/// يعود الخطأُ في تقريرٍ لاحق.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart'
    show archivedClinicsShownProvider, reposProvider;
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/finance/money_tables.dart'
    show patientsPageEnabled, scopedDebtReadsEnabled, scopedMonthReadsEnabled;
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart'
    show IdentityIndex, identityOfRow, navIdentityOf;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'perf/m222_counting_db.dart';

typedef JMap = Map<String, Object?>;

const _clinicA = 'عيادةُ الأمل';
const _clinicB = 'عيادةُ النور';
const _ghost = 'اسمٌ مؤرشفٌ فارغ';
const _liveOld = 'اسمٌ مؤرشفٌ له تاريخ';

/// أسطرُ الكودِ الحيِّ فقط — التعليقاتُ تحوي الأسماءَ حرفياً (درسُ `liveCode`).
List<String> _live(String path) => File(path).readAsLinesSync().where((l) {
  final t = l.trimLeft();
  return !t.startsWith('//') && !t.startsWith('///');
}).toList();

class _Fx {
  _Fx() : tmp = Directory.systemTemp.createTempSync('m329_') {
    real = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
    cdb = CountingDb(real);
    repos = Repositories(cdb);
    repos.settings.set('app.config', <String, Object?>{
      'centerName': 'مركزُ الاختبار',
      'clinics': [_clinicA, _clinicB],
      'archivedClinics': [_ghost, _liveOld],
    });
  }

  final Directory tmp;
  late final LocalDb real;
  late final CountingDb cdb;
  late final Repositories repos;

  /// يزرع N سجلاً + تركيباتٍ + ديوناً بسلاسلِ ربطٍ حقيقية (دَينٌ ← سجلّ).
  void seed(int n) {
    for (var i = 0; i < n; i++) {
      final phone = '09${(10000000 + i).toString()}';
      repos.records.upsertLocal({
        'id': 'r$i',
        'name': 'مريض $i',
        'phone': phone,
        'clinic': i.isEven ? _clinicA : _clinicB,
        'date': '2026-0${1 + i % 6}-1${i % 9}',
        'amount': 100 + i,
        'payment': 'كاش',
      });
      if (i % 5 == 0) {
        repos.prosthetics.upsertLocal({
          'id': 'p$i',
          'name': 'مريض $i',
          'clinic': i.isEven ? _clinicA : _clinicB,
          'date': '2026-0${1 + i % 6}-1${i % 9}',
          'total': 500,
        });
      }
      if (i % 4 == 0) {
        // دَينٌ **بلا هاتفٍ** يشير إلى سجلِّه — فالهويةُ تُستنتج بالربط.
        repos.debts.upsertLocal({
          'id': 'd$i',
          'name': 'مريض $i',
          'clinic': i.isEven ? _clinicA : _clinicB,
          'recordId': 'r$i',
          'total': 50,
          'remaining': 50,
        });
      }
    }
    // صفٌّ واحدٌ يجعل «الاسمَ المؤرشفَ ذا التاريخ» حقيقياً.
    repos.xrays.upsertLocal({
      'id': 'x-old',
      'name': 'قديم',
      'clinic': _liveOld,
      'date': '2025-01-05',
    });
  }

  int get totalRows {
    var t = 0;
    for (final tb in const ['records', 'prosthetics', 'debts', 'xrays']) {
      t +=
          real.query('SELECT COUNT(*) c FROM $tb WHERE _deleted = 0').first['c']
              as int;
    }
    return t;
  }

  void dispose() {
    real.close();
    tmp.deleteSync(recursive: true);
  }
}

void main() {
  // ══════════════════════════════════════════════════════════════════════
  //  §أ — تثبيتُ الحقيقة: الأعلامُ الثلاثةُ مشغَّلةٌ بالغياب (فحصٌ مضادّ)
  // ══════════════════════════════════════════════════════════════════════
  group('م329/أ — الأعلامُ المحدودةُ مشغَّلةٌ أصلاً (تصحيحُ خارطة م328)', () {
    test('غائبٌ ⇒ مشغَّل · false صريحةٌ مخرجُ طوارئ · نوعٌ غريبٌ ⇒ مطفأ', () {
      for (final f in [
        scopedMonthReadsEnabled,
        scopedDebtReadsEnabled,
        patientsPageEnabled,
      ]) {
        expect(f(const {}), isTrue, reason: 'الغيابُ تشغيلٌ بإذن المالك');
        expect(
          f(const {
            'scopedMonthReads': false,
            'scopedDebtReads': false,
            'patientsPage': false,
          }),
          isFalse,
          reason: 'مخرجُ الطوارئ يعمل',
        );
        expect(
          f(const {
            'scopedMonthReads': 'yes',
            'scopedDebtReads': 1,
            'patientsPage': 'on',
          }),
          isFalse,
          reason: 'نوعٌ لا نثق به ⇒ مطفأ',
        );
      }
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  //  §ب — 🔴 navIdentityOf: هويّةُ صفٍّ واحدٍ لا تقرأ ثلاثةَ جداولَ كاملة
  // ══════════════════════════════════════════════════════════════════════
  group('م329/ب — 🔴 navIdentityOf محدودةٌ', () {
    late _Fx fx;
    setUpAll(() {
      fx = _Fx();
      fx.seed(240);
    });
    tearDownAll(() => fx.dispose());

    test('شرطٌ مسبق: القاعدةُ ليست فارغة', () {
      expect(fx.totalRows, greaterThan(300));
    });

    test(
      '🔴 دَينٌ بلا هاتفٍ يُحلّ هاتفُه بالربط — بقراءاتٍ معدودةٍ لا بمسح',
      () {
        final debt = fx.repos.debts.getById('d8')!;
        // المرجعُ من الفهرس الكامل (الخوارزميةُ القديمة) — لا من رقمٍ حرفيٍّ قد
        // يختلف بالتطبيع؛ ويُثبَت أنّ الربطَ حلّ هاتفاً فعلاً (لا 'none').
        final expected = identityOfRow(
          debt,
          IdentityIndex(
            fx.repos.records.getAll().cast<JMap>(),
            fx.repos.prosthetics.getAll().cast<JMap>(),
            fx.repos.debts.getAll().cast<JMap>(),
          ),
        );
        expect(
          expected,
          startsWith('p:'),
          reason: 'شرطٌ مسبق: الدَينُ بلا هاتفٍ وهاتفُه يُستنتج من سجلِّه',
        );
        fx.cdb.reset();
        final id = navIdentityOf(fx.repos, debt);
        expect(
          id,
          expected,
          reason: '💰 الهويةُ نفسُها — الذي يتغيّر ما يُقرأ لا ما يُستنتج',
        );
        expect(
          fx.cdb.rowsRead,
          lessThanOrEqualTo(6),
          reason:
              '🔴 قراءةُ هويّةِ صفٍّ واحدٍ قرأت ${fx.cdb.rowsRead} صفاً '
              'من ${fx.totalRows} — أي بنت فهرسَ الجداول الثلاثة كلِّها. '
              'استعمل LazyIdentityResolver (getById عند الحاجة).',
        );
        expect(
          fx.cdb.bySql.keys.where((k) => k.startsWith('SELECT * FROM')),
          isEmpty,
          reason: '🔴 لا مسحَ جدولٍ كاملٍ في مسار هويّةِ صفٍّ واحد',
        );
      },
    );

    test(
      '💰 التكافؤُ: الهويةُ نفسُها لكلِّ صفٍّ في الجداول الثلاثة (فحصٌ مضادّ)',
      () {
        final recs = fx.repos.records.getAll().cast<JMap>();
        final pros = fx.repos.prosthetics.getAll().cast<JMap>();
        final debts = fx.repos.debts.getAll().cast<JMap>();
        final full = IdentityIndex(recs, pros, debts);
        var checked = 0;
        for (final r in [...recs, ...pros, ...debts]) {
          expect(
            navIdentityOf(fx.repos, r),
            identityOfRow(r, full),
            reason: 'صفٌّ ${r['id']} اختلفت هويّتُه بين الفهرس الكامل والكسول',
          );
          checked++;
        }
        expect(checked, greaterThan(300), reason: 'عيّنةٌ كافية');
      },
    );
  });

  // ══════════════════════════════════════════════════════════════════════
  //  §ج — 🔴 record_saver لا يبني IdentityIndex من ثلاثةِ جداولَ كاملة
  // ══════════════════════════════════════════════════════════════════════
  group('م329/ج — 🔴 حفظُ السجلِّ لا يبني فهرسَ الهوية من الجداول كلِّها', () {
    test('IdentityIndex( غائبٌ من record_saver والبديلُ الكسولُ حاضر', () {
      final src = _live('lib/features/records/record_saver.dart').join('\n');
      expect(
        src.contains('IdentityIndex('),
        isFalse,
        reason:
            '🔴 بناءُ IdentityIndex من getAll ×3 داخل مسار الحفظ '
            '= مليونُ صفٍّ يُقرأ قبل كتابةِ صفٍّ واحدٍ عند عشر سنوات',
      );
      expect(
        src.contains('LazyIdentityResolver('),
        isTrue,
        reason: 'البديلُ الكسولُ (م310) هو المعتمد',
      );
    });

    test('وقراءاتُ getAll في الحفظ ≤ 2 (مسحُ التحاليل وحدَه يبقى — بقرار)', () {
      final n = _live(
        'lib/features/records/record_saver.dart',
      ).where((l) => l.contains('.getAll()')).length;
      expect(
        n,
        lessThanOrEqualTo(2),
        reason:
            '🔴 كانت ستّاً: ثلاثةُ جداولَ × مرّتين. يبقى مسحُ السجلات '
            'لبوّابة التحاليل (scanTriAnalyses) حتى يُقرَّر تحديدُه.',
      );
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  //  §د — 🔴 م326: الاسمُ المؤرشفُ يُحسم باستعلامِ وجودٍ لا بقراءةٍ كاملة
  // ══════════════════════════════════════════════════════════════════════
  group('م329/د — 🔴 archivedClinicsShownProvider بلا قراءةٍ كاملة', () {
    late _Fx fx;
    setUpAll(() {
      fx = _Fx();
      fx.seed(120);
    });
    tearDownAll(() => fx.dispose());

    test(
      '🔴 النتيجةُ نفسُها — والصفوفُ المقروءةُ معدودةٌ لا الجدولُ كلُّه',
      () {
        final container = ProviderContainer(
          overrides: [reposProvider.overrideWithValue(fx.repos)],
        );
        addTearDown(container.dispose);

        fx.cdb.reset();
        final shown = container.read(archivedClinicsShownProvider);
        expect(shown, [
          _liveOld,
        ], reason: '💰 الدلالةُ ثابتة: الفارغُ يختفي وذو التاريخِ يبقى');
        expect(
          fx.cdb.rowsRead,
          lessThanOrEqualTo(2 * 6),
          reason:
              '🔴 قرأ ${fx.cdb.rowsRead} صفاً من ${fx.totalRows} '
              'لحسمِ اسمين مؤرشفين — قراءةٌ كاملةٌ ستُّ مرّات. '
              'استعلامُ وجودٍ بـLIMIT 1 لكلِّ (اسم، كيان) يكفي.',
        );
        expect(
          fx.cdb.bySql.keys.where((k) => k.startsWith('SELECT * FROM')),
          isEmpty,
          reason: '🔴 لا مسحَ جدولٍ كاملٍ في مزوّدٍ يُعاد عند كلِّ نبضة',
        );
      },
    );
  });
}

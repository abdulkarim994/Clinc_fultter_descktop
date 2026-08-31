/// م297 — حارسُ **«الأرباحُ السنويةُ لا تنقص بصمت»** (المرحلةُ ٢).
///
/// ## الفراغُ الذي يسدُّه — عطلٌ **لم يقع بعد**
///
/// تقريرُ السنة يُبنى بـ١٢ نداءً لـ`getMonthlyReport` على الصفوف **المُمرَّرة**.
/// فإن ضاقت المدخلاتُ عن السنة — مدىً خاطئٌ أو نافذةُ ذاكرةٍ (ي-9) — فالنتيجةُ
/// **رقمٌ أصغرُ صحيحُ الشكل**: لا استثناءَ ولا فراغَ ولا علامةَ استفهام.
/// و`getForRange` تُرجع `const []` عند مدىً فاسدٍ ⇒ **صفرٌ هادئ**.
///
/// وتدقيقُ م292 وجد أنّ الخارطةَ تُنبّه على هذا حرفياً في ي-9، **ولا حارسَ
/// له**: `m281_scoped_profits_test` يقارن المقصورَ بالكاملِ على قاعدةٍ
/// **كاملة** — أي يحرس **التكافؤَ** لا **الديمومةَ عند النقص**. وهما ليسا
/// الشيءَ نفسَه: تكافؤٌ على بياناتٍ كاملةٍ لا يقول شيئاً عن سلوكِ النقص.
///
/// 🔴 **وهذا الحارسُ يُشحن قبل ي-9 لا بعده** — فالبندُ الذي يُنقص الأرقامَ
/// لا يجوز أن يسبق الحارسَ الذي يكشف نقصَها (§٥-٤ بروحها لا بحرفها).
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/finance/money_tables.dart'
    show yearsRange;
import 'package:dental_clinic_flutter/features/finance/profits_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

typedef JMap = Map<String, Object?>;

const _ownerUid = 'm297-owner';

/// الشيفرةُ الحيّةُ بلا تعليقات — مصيدةٌ موثّقة: حارسٌ بقي أخضرَ لأن النصَّ
/// الذي يفحصه كان في **تعليق**.
String liveCode(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

const _mobile = 'lib/features/finance/profits_section.dart';
const _desktop = 'lib/features/desktop/screens/profits_desktop.dart';

void main() {
  group('م297 — اكتمالُ السنة', () {
    late Directory tmp;
    late LocalDb db;
    late Repositories repos;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('m297_');
      db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
          encryptionKey: 'a' * 64);
      db.setOwnerUid(_ownerUid);
      repos = Repositories(db);
    });

    tearDown(() {
      db.close();
      tmp.deleteSync(recursive: true);
    });

    /// يزرع إيراداً في كلِّ شهرٍ من السنة — فيُظهر النقصُ نفسَه رقماً.
    void seedYear(String year, {required num perMonth}) {
      for (var m = 1; m <= 12; m++) {
        final mm = '$m'.padLeft(2, '0');
        repos.records.upsert({
          'id': '$year-$mm-r',
          'name': 'مريض$m',
          'clinic': 'ع١',
          'date': '$year-$mm-15',
          'amount': perMonth,
          'payment': 'cash',
        });
      }
    }

    // ── أ) دالّةُ التغطية — الحكمُ نفسُه قبل أيِّ تكامل ──────────────────
    test('١ — `rangeCoversYear`: الحدودُ بالضبط لا بالتقريب', () {
      // مدىً يغطّي 2024 تماماً.
      expect(rangeCoversYear('2024', from: '2024-01', toExcl: '2025-01'),
          isTrue);
      // أوسعُ ⇒ يغطّي.
      expect(rangeCoversYear('2024', from: '2023-01', toExcl: '2026-01'),
          isTrue);
      // 🔴 وأضيقُ بشهرٍ واحدٍ من أيِّ طرف ⇒ **لا يغطّي**.
      expect(rangeCoversYear('2024', from: '2024-02', toExcl: '2025-01'),
          isFalse,
          reason: 'يناير مفقودٌ ⇒ السنةُ ناقصة');
      expect(rangeCoversYear('2024', from: '2024-01', toExcl: '2024-12'),
          isFalse,
          reason: 'ديسمبر مفقودٌ ⇒ السنةُ ناقصة (المدى نصفُ مفتوح)');
      // ⚠️ والمدى الغائبُ أو الفارغُ = «لا حكم» ⇒ لا تنبيهَ كاذب.
      expect(rangeCoversYear('2024'), isTrue);
      expect(rangeCoversYear('2024', from: '', toExcl: ''), isTrue);
      // وسنةٌ فاسدةُ الشكل لا تُنتج ضجيجاً.
      expect(rangeCoversYear('20x4', from: '2024-01', toExcl: '2024-06'),
          isTrue);
    });

    test('٢ — وهو نفسُ ما يُنتجه `yearsRange` للشاشة', () {
      // المدى الذي تبنيه الشاشةُ فعلاً (السنةُ والسابقة) يجب أن يغطّيهما.
      final r = yearsRange(['2023', '2024']);
      expect(rangeCoversYear('2024', from: r.from, toExcl: r.toExcl), isTrue);
      expect(rangeCoversYear('2023', from: r.from, toExcl: r.toExcl), isTrue);
      // ولا يغطّي سنةً خارجَهما.
      expect(rangeCoversYear('2022', from: r.from, toExcl: r.toExcl), isFalse);
    });

    // ── ب) التكاملُ الحقيقيّ: نقصٌ يُرفع علَمُه ولا يُكتم ────────────────
    test('٣ — 🔴 مدىً كاملٌ: الرقمُ صحيحٌ والعلَمُ مرفوع', () {
      seedYear('2024', perMonth: 1000);
      final r = yearsRange(['2023', '2024']);
      final rows = repos.records.getForRange(r.from, r.toExcl).cast<JMap>();
      final rep = yearReport(
        '2024',
        records: rows,
        prosthetics: const [],
        debts: const [],
        doctorPct: 40,
        sourceFrom: r.from,
        sourceToExcl: r.toExcl,
      );
      expect(rep.complete, isTrue);
      expect(rep.revenue, 12000, reason: '١٢ شهراً × ١٠٠٠');
    });

    test('٤ — 🔴🔴 مدىً ضيّقٌ: الرقمُ ينقص **والعلَمُ يكشفه**', () {
      // هذا **جوهرُ المرحلة ٢**. النافذةُ تحمل نصفَ السنة فقط.
      seedYear('2024', perMonth: 1000);
      const from = '2024-07';
      const toExcl = '2025-01';
      final rows = repos.records.getForRange(from, toExcl).cast<JMap>();

      // ── العقدُ الأول (عند المطوّر): `assert` يسقط فوراً ──────────────
      expect(
          () => yearReport(
                '2024',
                records: rows,
                prosthetics: const [],
                debts: const [],
                doctorPct: 40,
                sourceFrom: from,
                sourceToExcl: toExcl,
              ),
          throwsA(isA<AssertionError>()),
          reason: '🔴 مدىً ضيّقٌ يجب أن يسقط عند المطوّر قبل الشحن');

      // ── والعقدُ الثاني (عند المالك، الإصدارُ ينزع assert): العلَم ─────
      final rep = yearReport(
        '2024',
        records: rows,
        prosthetics: const [],
        debts: const [],
        doctorPct: 40,
        sourceFrom: from,
        sourceToExcl: toExcl,
        assertCoverage: false, // محاكاةُ الإصدار
      );

      // الرقمُ ناقصٌ فعلاً — وهذا ما كان يمرّ **صامتاً** قبل م297.
      expect(rep.revenue, 6000,
          reason: 'ستةُ أشهرٍ فقط ⇒ نصفُ الحقيقة');
      // 🔴 والعلَمُ يكشفه.
      expect(rep.complete, isFalse,
          reason: '🔴 رقمٌ ناقصٌ بلا علَمٍ = عطلُ م297 بعينه');
    });

    test('٥ — 🔴 ومدىً فاسدٌ (مقلوب): صفرٌ هادئٌ — والعلَمُ يكشفه', () {
      // `getForRange` تُرجع `const []` عند مدىً مقلوب. فالخطرُ **صفرٌ**
      // يبدو «سنةً بلا عمل» لا «بياناتٍ مفقودة».
      seedYear('2024', perMonth: 1000);
      const from = '2025-01';
      const toExcl = '2024-01'; // مقلوب
      final rows = repos.records.getForRange(from, toExcl).cast<JMap>();
      expect(rows, isEmpty, reason: 'المدى المقلوبُ يُرجع فارغاً بالتصميم');

      expect(
          () => yearReport('2024',
              records: rows,
              prosthetics: const [],
              debts: const [],
              doctorPct: 40,
              sourceFrom: from,
              sourceToExcl: toExcl),
          throwsA(isA<AssertionError>()),
          reason: 'المدى المقلوبُ خطأُ مبرمجٍ ⇒ يسقط عنده');
      final rep = yearReport(
        '2024',
        records: rows,
        prosthetics: const [],
        debts: const [],
        doctorPct: 40,
        sourceFrom: from,
        sourceToExcl: toExcl,
        assertCoverage: false,
      );
      expect(rep.revenue, 0);
      expect(rep.complete, isFalse,
          reason: '🔴 صفرٌ بلا علَمٍ يُقرأ «سنةً بلا إيراد» — وهو كذب');
    });

    test('٦ — سنةٌ فارغةٌ حقيقةً: الرقمُ صفرٌ **والعلَمُ سليم**', () {
      // فرقٌ جوهريّ: «لا بياناتٍ» ≠ «بياناتٌ ناقصة». والحارسُ لا يخلط.
      seedYear('2024', perMonth: 1000);
      final r = yearsRange(['2019', '2020']);
      final rows = repos.records.getForRange(r.from, r.toExcl).cast<JMap>();
      final rep = yearReport(
        '2020',
        records: rows,
        prosthetics: const [],
        debts: const [],
        doctorPct: 40,
        sourceFrom: r.from,
        sourceToExcl: r.toExcl,
      );
      expect(rep.revenue, 0);
      expect(rep.complete, isTrue,
          reason: '🔴 سنةٌ لا عملَ فيها ليست سنةً ناقصةً — تنبيهٌ كاذبٌ '
              'يُفقد الثقةَ بالتنبيه الحقيقيّ');
    });

    test('٧ — والتوافقُ الخلفيّ: بلا مدىً ⇒ لا حكمَ ولا تنبيه', () {
      seedYear('2024', perMonth: 1000);
      final rep = yearReport(
        '2024',
        records: repos.records.getAll().cast<JMap>(),
        prosthetics: const [],
        debts: const [],
        doctorPct: 40,
      );
      expect(rep.complete, isTrue);
      expect(rep.revenue, 12000);
    });

    // ── ج) حارسُ النظير: العلَمُ يظهر للمالك في المنصّتين ────────────────
    test('٨ — 🔴 حارسُ النظير: التنبيهُ موصولٌ في التوأمين (§17-٣)', () {
      for (final f in [_mobile, _desktop]) {
        final code = liveCode(f);
        expect(code.contains('!rep.complete'), isTrue,
            reason: '🔴 $f — العلَمُ محسوبٌ ولا يُعرض ⇒ حارسٌ بلا أثر. '
                'وهذا أسوأُ من لا حارس: يُطمئن التقريرَ ولا يُنبّه المالك');
        expect(code.contains('غيرُ مكتملة'), isTrue,
            reason: '🔴 $f — لا نصَّ تنبيهٍ للمالك');
        // والمدى يُمرَّر فعلاً — وإلا فالعلَمُ `true` دائماً بلا معنى.
        expect(code.contains('sourceFrom: sourceRange.from'), isTrue,
            reason: '🔴 $f — لا يُمرَّر المدى ⇒ الحارسُ معطَّلٌ صامتاً');
        // 🔴 ومفتاحُ الاختبار لا يُستعمل في الإنتاج أبداً.
        expect(code.contains('assertCoverage'), isFalse,
            reason: '🔴 $f — كودُ إنتاجٍ يُطفئ حارسَ المطوّر');
      }
    });

    test('٩ — 🔴 والمدى المُمرَّرُ هو **نفسُه** الذي قرأ الصفوف', () {
      // مصيدةٌ ممكنة: يُقرأ بمدىً ويُمرَّر مدىً آخرُ محسوبٌ من جديد ⇒
      // علَمٌ صحيحٌ شكلاً وكاذبٌ معنىً. فالحارسُ يُلزم متغيّراً واحداً.
      for (final f in [_mobile, _desktop]) {
        final code = liveCode(f);
        expect(code.contains('rangeMoneyTablesProvider(range)'), isTrue,
            reason: '🔴 $f — المدى يُبنى داخلَ نداء المزوّد ⇒ لا يمكن '
                'ضمانُ أنّ المُمرَّر هو المقروءُ به');
      }
    });
  });
}

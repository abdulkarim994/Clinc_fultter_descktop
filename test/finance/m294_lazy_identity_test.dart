/// م294 — حارسُ **الحلّالِ الكسول**: توأمٌ حرفيٌّ لـ`IdentityIndex` بلا
/// قراءةِ الجداول الثلاثة.
///
/// ## البلاغُ الثالثُ على شاشةٍ واحدة
///
/// «إيرادُ التحاليل الثلاثية بالسجلات بطيء» (نسخة 2270). وثلاثةُ ميلستونات
/// قبله عالجت **متى** يُبنى فهرسُ الهوية (م276 · م291 · م293)، ولم يسأل أحدٌ
/// **لماذا يحتاج بناؤه قراءةَ الجداول**. ومسبارُ م294 أجاب: **62% من زمنِ
/// الفتح هو القراءاتُ الثلاث**، وبناءُ الفهرس نفسِه **2.2 مث** فقط.
///
/// و`IdentityIndex` — عند قراءة كوده — خرائطُ «جدول + معرّف ← صف».
/// فيُستبدل كل رابط بـ`getById` على جدوله المحدد (مفتاح أولي مفهرس).
///
/// 🔴 **وهذا الملفُّ يُثبت التكافؤَ لا يزعمه**: كلُّ حالةٍ تُحلُّ بالحلّالين
/// معاً ويُقارن الناتج. وفيه **حالتان لا يولّدهما أيُّ مولّد**: تصادمُ معرّفٍ
/// بين جدولين، ودورةٌ في الروابط.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

typedef JMap = Map<String, Object?>;

const _ownerUid = 'm294-owner';

/// حلّالٌ كسولٌ فوق خرائطَ في الذاكرة — لعزلِ المنطق عن القاعدة.
LazyIdentityResolver _lazyOver(
  Map<String, JMap> recs,
  Map<String, JMap> pros,
  Map<String, JMap> dbts,
) => LazyIdentityResolver(
  records: (id) => recs[id],
  prosthetics: (id) => pros[id],
  debts: (id) => dbts[id],
);

void main() {
  group('م294 — الحلّالُ الكسولُ توأمٌ حرفيّ', () {
    /// يقارن الحلّالين على كلِّ صفٍّ في المجموعة.
    void expectSame(
      List<JMap> recs,
      List<JMap> pros,
      List<JMap> dbts, {
      String? why,
    }) {
      final eager = IdentityIndex(recs, pros, dbts);
      final lazy = _lazyOver(
        {for (final r in recs) '${r['id']}': r},
        {for (final r in pros) '${r['id']}': r},
        {for (final r in dbts) '${r['id']}': r},
      );
      final diffs = <String>[];
      for (final r in [...recs, ...pros, ...dbts]) {
        final a = eager.phoneOf(r);
        final b = lazy.phoneOf(r);
        if (a != b) diffs.add('${r['id']}: نهم=«$a» كسول=«$b»');
        // وهويةُ العرض المشتقّةُ منه أيضاً.
        final ia = identityOfRow(r, eager);
        final ib = identityOfRow(r, lazy);
        if (ia != ib) diffs.add('${r['id']}/identity: «$ia» ≠ «$ib»');
      }
      expect(diffs, isEmpty, reason: '🔴 ${why ?? ''} — فرقٌ: $diffs');
    }

    test('١ — هاتفُ الصفِّ نفسِه يفوز على كلِّ شيء', () {
      expectSame(
        [
          {'id': 'r1', 'phone': '0912345678', 'debtId': 'd1'},
          {'id': 'r2', 'phone': ''},
        ],
        [],
        [
          {'id': 'd1', 'phone': '0999999999'},
        ],
        why: 'الأسبقيةُ الأولى',
      );
    });

    test('٢ — المسكوكُ `p:` يفوز على الوراثة', () {
      expectSame(
        [
          {'id': 'r1', 'patient_id': 'p:912345678:أحمد', 'debtId': 'd1'},
        ],
        [],
        [
          {'id': 'd1', 'phone': '0999999999'},
        ],
        why: 'الأسبقيةُ الثانية',
      );
    });

    test('٣ — عرض الهوية يحافظ على أسبقية الروابط مع جدول typed', () {
      // ترتيب الحقول القديم محفوظ للعرض، لكن كل رابط يذهب إلى جدوله المحدد:
      // debtId يختار debts ولا يمكن أن يُخطف بسجل يحمل ID نفسه.
      expectSame(
        [
          {'id': 'r1', 'debtId': 'd1', 'analysisOf': 'r9'},
          {'id': 'r9', 'phone': '0777777777'},
        ],
        [],
        [
          {'id': 'd1', 'phone': '0888888888'},
        ],
        why: 'أسبقية debtId typed على analysisOf typed',
      );
      final child = <String, Object?>{
        'id': 'r1',
        'debtId': 'd1',
        'analysisOf': 'r9',
      };
      expect(
        IdentityIndex(
          [
            child,
            {'id': 'r9', 'phone': '0777777777'},
          ],
          const [],
          const [
            {'id': 'd1', 'phone': '0888888888'},
          ],
        ).phoneOf(child),
        '888888888',
      );
    });

    test('٤ — 🔴 تصادمُ ID بين جداول: نوع debtId يختار جدول الديون', () {
      // حالةٌ لا يولّدها أي مولّد: ID واحد موجود في الجداول الثلاثة.
      // debtId يجب أن يذهب إلى debts تحديداً؛ ترتيب القوائم لا يغير المالك.
      expectSame(
        [
          {'id': 'x', 'phone': '0111111111'}, // نفسُ المعرّف في السجلات
          {'id': 'child', 'debtId': 'x'},
        ],
        [
          {'id': 'x', 'phone': '0222222222'}, // وفي التركيبات
        ],
        [
          {'id': 'x', 'phone': '0333333333'}, // debtId يشير إلى هذا الجدول
        ],
        why: 'تصادمُ معرّفٍ ثلاثيّ',
      );

      // وشاهدٌ مباشرٌ على القيمة نفسِها — لا على التكافؤ وحدَه.
      final recs = [
        <String, Object?>{'id': 'x', 'phone': '0111111111'},
        <String, Object?>{'id': 'child', 'debtId': 'x'},
      ];
      final pros = [
        <String, Object?>{'id': 'x', 'phone': '0222222222'},
      ];
      final dbts = [
        <String, Object?>{'id': 'x', 'phone': '0333333333'},
      ];
      final lazy = _lazyOver(
        {for (final r in recs) '${r['id']}': r},
        {for (final r in pros) '${r['id']}': r},
        {for (final r in dbts) '${r['id']}': r},
      );
      expect(
        lazy.phoneOf(recs[1]),
        IdentityIndex(recs, pros, dbts).phoneOf(recs[1]),
      );
      expect(lazy.phoneOf(recs[1]), '333333333');
    });

    test('٥ — 🔴 دورةٌ في الروابط لا تُعلّق ولا تختلف', () {
      expectSame(
        [
          {'id': 'a', 'recordId': 'b'},
          {'id': 'b', 'recordId': 'a'},
        ],
        [],
        [],
        why: 'دورةٌ مباشرة',
      );
      expectSame(
        [
          {'id': 'a', 'recordId': 'b'},
          {'id': 'b', 'recordId': 'c'},
          {'id': 'c', 'recordId': 'a', 'phone': '0912345678'},
        ],
        [],
        [],
        why: 'دورةٌ ثلاثيةٌ فيها هاتف',
      );
    });

    test('٦ — معرّفٌ مفقودٌ أو نصُّ «null» لا يكسر شيئاً', () {
      expectSame(
        [
          {'id': 'r1', 'debtId': 'مفقود'},
          {'id': 'r2', 'debtId': 'null'},
          {'id': 'r3', 'debtId': ''},
          {'id': 'r4'},
        ],
        [],
        [],
        why: 'روابطُ فاسدة',
      );
    });

    test('٧ — سلسلةٌ طويلة: تحليل ⇒ زيارة ⇒ دَين ⇒ تركيبة', () {
      expectSame(
        [
          {'id': 'anal', 'analysisOf': 'visit'},
          {'id': 'visit', 'debtId': 'debt'},
        ],
        [
          {'id': 'pros', 'phone': '0955555555'},
        ],
        [
          {'id': 'debt', 'prostheticId': 'pros'},
        ],
        why: 'سلسلةٌ من أربع حلقات',
      );
    });

    test('٨ — والمخبأُ يمنع القراءةَ المكرَّرة', () {
      // عشرةُ صفوفٍ كلُّها ترث من أبٍ واحد ⇒ قراءةٌ **واحدة** لا عشر.
      final recs = <JMap>[
        for (var i = 0; i < 10; i++) {'id': 'c$i', 'debtId': 'shared'},
      ];
      final dbts = <JMap>[
        {'id': 'shared', 'phone': '0912345678'},
      ];
      final lazy = _lazyOver(
        {for (final r in recs) '${r['id']}': r},
        {},
        {for (final r in dbts) '${r['id']}': r},
      );
      for (final r in recs) {
        expect(lazy.phoneOf(r), '912345678');
      }
      expect(
        lazy.fetchCount,
        1,
        reason: 'المخبأُ لم يعمل — ${lazy.fetchCount} قراءةً لأبٍ واحد',
      );
    });

    test('٩ — 🔴 وعلى قاعدةٍ حقيقيةٍ مشفَّرة: تكافؤٌ + قراءاتٌ قليلة', () {
      final tmp = Directory.systemTemp.createTempSync('m294_db_');
      final db = LocalDb.open(
        p.join(tmp.path, 'dental_clinic_offline.db'),
        encryptionKey: 'a' * 64,
      );
      db.setOwnerUid(_ownerUid);
      final repos = Repositories(db);

      // بشكلِ الإنتاج: صفوفٌ **بلا هاتف** ترث عبر `analysisOf`.
      for (var i = 0; i < 200; i++) {
        repos.records.upsert({
          'id': 'v$i',
          'name': 'مريض$i',
          'date': '2026-08-01',
          // 1.2% وحدَها تحمل هاتفاً — نسبةُ الإنتاج المقيسة.
          if (i % 80 == 0) 'phone': '09123456$i',
        });
      }
      for (var i = 0; i < 60; i++) {
        repos.records.upsert({
          'id': 'a$i',
          'name': 'مريض$i',
          'date': '2026-08-02',
          'isAnalysis': true,
          'analysisOf': 'v${i * 3}',
          'amount': 100 + i,
        });
      }

      final recs = repos.records.getAll().cast<JMap>();
      final pros = repos.prosthetics.getAll().cast<JMap>();
      final dbts = repos.debts.getAll().cast<JMap>();
      final eager = IdentityIndex(recs, pros, dbts);
      final lazy = LazyIdentityResolver(
        records: (id) => repos.records.getById(id),
        prosthetics: (id) => repos.prosthetics.getById(id),
        debts: (id) => repos.debts.getById(id),
      );

      final anal = recs.where((r) => r['isAnalysis'] == true).toList();
      expect(anal, isNotEmpty);
      final diffs = <String>[];
      for (final r in anal) {
        final a = eager.phoneOf(r);
        final b = lazy.phoneOf(r);
        if (a != b) diffs.add('${r['id']}: «$a» ≠ «$b»');
      }
      expect(diffs, isEmpty, reason: '🔴 فرقٌ على قاعدةٍ حقيقية: $diffs');

      // 🔴 وجوهرُ البند: عددُ القراءات **بعددِ الآباء لا بحجمِ الجدول**.
      expect(
        lazy.fetchCount,
        lessThanOrEqualTo(anal.length),
        reason: 'قراءاتٌ أكثرُ من عددِ الصفوف المحلولة ⇒ المخبأُ لا يعمل',
      );
      expect(
        lazy.fetchCount,
        lessThan(recs.length),
        reason:
            'يجب أن تكون القراءاتُ **أقلَّ** من حجم الجدول بكثير — '
            'وإلا لم يُكسب شيء (${lazy.fetchCount} من ${recs.length})',
      );

      db.close();
      tmp.deleteSync(recursive: true);
    });

    test('١٠ — 🔴 التعبئةُ المسبقةُ: استعلاماتٌ قليلةٌ ونفسُ الجواب', () {
      final tmp = Directory.systemTemp.createTempSync('m294_pf_');
      final db = LocalDb.open(
        p.join(tmp.path, 'dental_clinic_offline.db'),
        encryptionKey: 'a' * 64,
      );
      db.setOwnerUid(_ownerUid);
      final repos = Repositories(db);

      for (var i = 0; i < 300; i++) {
        repos.records.upsert({
          'id': 'v$i',
          'name': 'مريض$i',
          'date': '2026-08-01',
          if (i % 5 == 0) 'phone': '091234${1000 + i}',
        });
      }
      final anal = <JMap>[];
      for (var i = 0; i < 120; i++) {
        final row = <String, Object?>{
          'id': 'a$i',
          'name': 'مريض$i',
          'date': '2026-08-02',
          'isAnalysis': true,
          'analysisOf': 'v$i',
        };
        repos.records.upsert(row);
        anal.add(repos.records.getById('a$i')!);
      }

      final recs = repos.records.getAll().cast<JMap>();
      final eager = IdentityIndex(
        recs,
        repos.prosthetics.getAll().cast<JMap>(),
        repos.debts.getAll().cast<JMap>(),
      );

      LazyIdentityResolver make() => LazyIdentityResolver(
        records: (id) => repos.records.getById(id),
        prosthetics: (id) => repos.prosthetics.getById(id),
        debts: (id) => repos.debts.getById(id),
      );

      // بلا تعبئة: بحثةٌ لكلِّ أب.
      final plain = make();
      for (final r in anal) {
        plain.phoneOf(r);
      }

      // ومعها: دفعاتٌ معدودة.
      final pf = make();
      pf.prefetch(
        anal,
        recordsBatch: (ids) => repos.records.getByIds(ids).cast<JMap>(),
        prostheticsBatch: (ids) => repos.prosthetics.getByIds(ids).cast<JMap>(),
        debtsBatch: (ids) => repos.debts.getByIds(ids).cast<JMap>(),
      );
      final afterPrefetch = pf.fetchCount;

      // 🔴 والجوابُ نفسُه في الثلاثة — وهذا الشرطُ قبل أيِّ حديثٍ عن سرعة.
      final diffs = <String>[];
      for (final r in anal) {
        final a = eager.phoneOf(r);
        final b = plain.phoneOf(r);
        final c = pf.phoneOf(r);
        if (a != b || a != c) {
          diffs.add('${r['id']}: نهم=«$a» كسول=«$b» معبَّأ=«$c»');
        }
      }
      expect(diffs, isEmpty, reason: '🔴 التعبئةُ غيَّرت جواباً: $diffs');

      // وعددُ الاستعلامات: دفعاتٌ معدودةٌ مقابل بحثةٍ لكلِّ أب.
      expect(
        afterPrefetch,
        lessThan(10),
        reason:
            'التعبئةُ يجب أن تكون دفعاتٍ معدودةً لا استعلاماً لكلِّ '
            'معرّف — سُجّل $afterPrefetch',
      );
      expect(
        plain.fetchCount,
        greaterThan(afterPrefetch * 5),
        reason:
            'بلا تعبئةٍ يجب أن تكون القراءاتُ أكثرَ بكثير '
            '(${plain.fetchCount} مقابل $afterPrefetch)',
      );
      // ولا قراءةَ إضافيةً بعد التعبئة لما كان فيها.
      expect(
        pf.fetchCount,
        afterPrefetch,
        reason: 'قُرئ صفٌّ بعد التعبئة ⇒ المخبأُ لم يُسجّل الغياب',
      );

      db.close();
      tmp.deleteSync(recursive: true);
    });

    test('١١ — 🔴 تجزئةُ الدفعات: أكثرُ من 999 معرّفاً لا تُفشل الاستعلام', () {
      // حدُّ متغيّرات SQLite الافتراضيُّ 999 — فقائمةٌ أطولُ **تُفشل
      // التحضيرَ** لا تُبطئه. وهذا شاهدٌ على العتبة نفسِها لا حولَها.
      final tmp = Directory.systemTemp.createTempSync('m294_chunk_');
      final db = LocalDb.open(
        p.join(tmp.path, 'dental_clinic_offline.db'),
        encryptionKey: 'a' * 64,
      );
      db.setOwnerUid(_ownerUid);
      final repos = Repositories(db);

      const n = 1500;
      for (var i = 0; i < n; i++) {
        repos.records.upsert({
          'id': 'r$i',
          'name': 'م$i',
          'date': '2026-08-01',
        });
      }
      final got = repos.records.getByIds([for (var i = 0; i < n; i++) 'r$i']);
      expect(
        got.length,
        n,
        reason: 'التجزئةُ أسقطت صفوفاً: ${got.length} من $n',
      );
      // ومعرّفاتٌ غيرُ موجودةٍ لا تكسر شيئاً.
      expect(repos.records.getByIds(['لا-يوجد', '', 'null']).length, 0);

      db.close();
      tmp.deleteSync(recursive: true);
    });
  });
}

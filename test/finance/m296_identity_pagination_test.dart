/// م296/ي-7 — 🔴 **هل ما زال ي-7 شرطاً لـي-8؟** سؤالٌ يُختبر لا يُفترض.
///
/// ## نصُّ القيد في الخارطة الحاكمة
///
/// «ي-7 🔴 هويةٌ مسبقةُ الحساب — **شرطُ ما بعده**. تُحسب هويةُ كلِّ صفٍّ مرّةً
/// وتُخزَّن، فتنقطع تبعيةُ الشارات المالية للمعرفة **العابرة للصفوف** (م181/
/// م90). **بدونه أيُّ ترقيمٍ لقائمة المرضى يُنتج شاراتِ ديونٍ خاطئة**».
///
/// وذلك القيدُ كُتب حين كان حلُّ الهوية يعتمد على [IdentityIndex] — وهو يُبنى
/// من **قوائمَ في الذاكرة**. فصفحةٌ من الصفوف تعني فهرساً ناقصاً ⇒ صفٌّ يرث
/// هويتَه من أبٍ **خارج الصفحة** يفقدها أو يُنسب إلى غيرِ صاحبه.
///
/// ## وما تغيّر في م294
///
/// [LazyIdentityResolver] يجلب الأبَ **من القاعدة بمعرّفه** (مفتاحٌ أوّليٌّ
/// مفهرس) لا من قائمةٍ محمَّلة. ⇒ **فرضيةٌ**: حلُّ الهوية صار مستقلاً عمّا هو
/// محمَّلٌ في الذاكرة، فيسقط سببُ اشتراطِ ي-7 قبل ي-8.
///
/// 🔴 **وهذا الملفُّ يقيسها لا يعلنها.** والحكمُ الحقيقيّ: هويةُ صفٍّ محسوبةً
/// من **صفحةٍ** يجب أن تساوي هويتَه محسوبةً من **كلِّ الجداول** — حتى حين
/// يكون أبوه خارج الصفحة تماماً.
///
/// ## ⚠️ وشكلُ العيّنة هنا حاسمٌ، وقد كاد يقلب الحكمَ للمرّة الخامسة
///
/// قياسٌ أوّليٌّ على قاعدة المالك كاملةً قال: **1.9% فقط من الصفوف تحلّ
/// هويتَها** ⇒ «الهويةُ ليست حمّالةً، فأسقِط ي-7». وهو **خاطئٌ تماماً**:
/// 8,499 من 8,693 صفّاً **مولَّدةٌ** (م222) بلا هواتف. وعلى الصفوف
/// **الحقيقية** وحدَها (194 صفّاً):
///
/// | | العدد | النسبة |
/// |---|---|---|
/// | تحمل هاتفَها | 106 | 55% |
/// | **ترث** بخطوةٍ واحدة | 55 | 28% |
/// | **⇒ تحلّ هويتَها** | **161** | **83%** |
/// | بلا هاتفٍ ولا روابط | 19 | 10% |
///
/// ⇒ **الهويةُ حمّالةٌ فعلاً على البيانات الحقيقية** (83% لا 1.9%). فالعيّنةُ
/// المولَّدةُ كانت ستُسقط بنداً صحيحاً. ولذلك تُحاكى النسبةُ الحقيقيةُ هنا.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

typedef JMap = Map<String, Object?>;

const _ownerUid = 'm296-owner';

void main() {
  group('م296/ي-7 — الهويةُ مستقلّةٌ عمّا هو محمَّل', () {
    late Directory tmp;
    late LocalDb db;
    late Repositories repos;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('m296_');
      db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
          encryptionKey: 'a' * 64);
      db.setOwnerUid(_ownerUid);
      repos = Repositories(db);
    });

    tearDown(() {
      db.close();
      tmp.deleteSync(recursive: true);
    });

    LazyIdentityResolver lazyFromDb() => LazyIdentityResolver(
          records: (id) => repos.records.getById(id),
          prosthetics: (id) => repos.prosthetics.getById(id),
          debts: (id) => repos.debts.getById(id),
        );

    test('١ — 🔴 صفٌّ يرث من أبٍ **خارج الصفحة**: نفسُ الهوية', () {
      // الحالةُ التي كُتب لها قيدُ «ي-7 قبل ي-8» حرفياً.
      repos.records.upsert({
        'id': 'parent',
        'name': 'سعاد',
        'date': '2020-01-01', // قديمٌ ⇒ يقع خارج أيِّ صفحةٍ حديثة
        'phone': '0912345678',
      });
      repos.records.upsert({
        'id': 'child',
        'name': 'سعاد',
        'date': '2026-08-20',
        'analysisOf': 'parent', // بلا هاتفٍ — يرث
        'isAnalysis': true,
        'amount': 500,
      });

      final all = repos.records.getAll().cast<JMap>();
      final eagerFull = IdentityIndex(all, const [], const []);
      final child = all.firstWhere((r) => r['id'] == 'child');

      // «صفحةٌ» تحتوي الابنَ وحدَه — الأبُ **غيرُ محمَّل**.
      final page = <JMap>[child];
      final eagerPage = IdentityIndex(page, const [], const []);

      final fromFull = eagerFull.phoneOf(child);
      final fromPageEager = eagerPage.phoneOf(child);
      final fromPageLazy = lazyFromDb().phoneOf(child);

      expect(fromFull, isNotEmpty, reason: 'الأبُ يحمل هاتفاً فالهويةُ تُحلّ');

      // 🔴 الشاهدُ على **صحّةِ القيد الأصلي**: الفهرسُ النهمُ على صفحةٍ
      // **يفقد** الهوية. فالقيدُ لم يكن وهماً، وهذا سببُ وجود ي-7.
      expect(fromPageEager, isEmpty,
          reason: 'لو لم يفقدها الفهرسُ النهمُ لكان القيدُ الأصليُّ بلا سبب '
              '— وهذا الشاهدُ يُثبت أنّ للقيد سبباً حقيقياً');

      // 🔴 وجوهرُ م296: الحلّالُ الكسولُ **لا يفقدها** ولو كانت الصفحةُ صفّاً.
      expect(fromPageLazy, fromFull,
          reason: '🔴 الحلّالُ الكسولُ فقد الهويةَ ⇒ ي-7 ما زال شرطاً '
              'ولا يجوز البدءُ بـي-8');
    });

    test('٢ — سلسلةٌ عبر ثلاثةِ جداولَ وكلُّها خارج الصفحة', () {
      repos.prosthetics.upsert({
        'id': 'pros',
        'name': 'كمال',
        'date': '2019-05-05',
        'phone': '0955555555',
      });
      repos.debts.upsert({
        'id': 'debt',
        'name': 'كمال',
        'prostheticId': 'pros',
      });
      repos.records.upsert({
        'id': 'pay',
        'name': 'كمال',
        'date': '2026-08-21',
        'debtId': 'debt',
        'isDebtPayment': true,
        'amount': 300,
      });

      final pay = repos.records.getById('pay')!;
      final full = IdentityIndex(
        repos.records.getAll().cast<JMap>(),
        repos.prosthetics.getAll().cast<JMap>(),
        repos.debts.getAll().cast<JMap>(),
      );
      expect(full.phoneOf(pay), '955555555');
      // الصفحةُ = صفُّ الدفعة وحدَه، والحلقتان الوسيطتان في جدولين آخرين.
      expect(lazyFromDb().phoneOf(pay), full.phoneOf(pay),
          reason: '🔴 السلسلةُ عبر ثلاثةِ جداولَ يجب أن تُحلَّ بالجلب');
    });

    test('٣ — 🔴 وعلى نسبةِ الإنتاج الحقيقية (55% بهاتفِه · 28% ترث)', () {
      // تُحاكى النسبةُ المقيسةُ على الصفوف **الحقيقية** لا المولَّدة.
      const total = 200;
      final ids = <String>[];
      for (var i = 0; i < total; i++) {
        final hasPhone = i % 100 < 55; // 55%
        repos.records.upsert({
          'id': 'v$i',
          'name': 'مريض${i % 40}',
          'date': '2026-0${(i % 8) + 1}-10',
          if (hasPhone) 'phone': '09123${40000 + i}',
        });
        ids.add('v$i');
      }
      // 28% ترث: صفوفٌ بلا هاتفٍ تشير إلى صفٍّ يحمل هاتفاً.
      final inheritors = <String>[];
      for (var i = 0; i < 56; i++) {
        final id = 'a$i';
        repos.records.upsert({
          'id': id,
          'name': 'مريض${i % 40}',
          'date': '2026-08-2${i % 9}',
          'isAnalysis': true,
          'analysisOf': 'v${(i * 3) % 55}', // أبٌ يحمل هاتفاً
          'amount': 100 + i,
        });
        inheritors.add(id);
      }

      final all = repos.records.getAll().cast<JMap>();
      final full = IdentityIndex(all, const [], const []);
      final lazy = lazyFromDb();

      // كم صفّاً يحلُّ هويتَه فعلاً؟ (يُطبع كي لا يكون الاختبارُ فارغاً)
      final resolved = all.where((r) => full.phoneOf(r).isNotEmpty).length;
      expect(resolved, greaterThan(all.length ~/ 2),
          reason: 'العيّنةُ لا تشبه الإنتاج — أكثرُ من نصفها يجب أن يحلّ');

      // 🔴 وكلُّ صفحةٍ من عشرين صفّاً: نفسُ الهوية بالضبط.
      final diffs = <String>[];
      for (var start = 0; start < all.length; start += 20) {
        final page = all.sublist(
            start, start + 20 > all.length ? all.length : start + 20);
        for (final r in page) {
          final a = full.phoneOf(r);
          final b = lazy.phoneOf(r);
          if (a != b) diffs.add('${r['id']}: كامل=«$a» صفحة=«$b»');
          // وهويةُ العرض المشتقّة.
          if (identityOfRow(r, full) != identityOfRow(r, lazy)) {
            diffs.add('${r['id']}/identity');
          }
        }
      }
      expect(diffs, isEmpty, reason: '🔴 فرقُ هويةٍ بين الصفحة والكلّ: $diffs');
    });

    test('٤ — والمحذوفُ أبٌ: الجلبُ لا يُحييه، ونفسُ الجواب', () {
      // `getById` يجب أن يوافق `getAll` في استبعاد المحذوف — وإلا صار
      // الحلّالُ الكسولُ **أوسعَ** من النهم فيرث هويةً من صفٍّ ميت.
      repos.records.upsert({
        'id': 'gone',
        'name': 'نور',
        'date': '2020-01-01',
        'phone': '0977777777',
      });
      repos.records.upsert({
        'id': 'kid',
        'name': 'نور',
        'date': '2026-08-22',
        'analysisOf': 'gone',
        'isAnalysis': true,
      });
      repos.records.delete('gone');

      final all = repos.records.getAll().cast<JMap>();
      final kid = all.firstWhere((r) => r['id'] == 'kid');
      final full = IdentityIndex(all, const [], const []);
      expect(lazyFromDb().phoneOf(kid), full.phoneOf(kid),
          reason: '🔴 الجلبُ أحيا أباً محذوفاً ⇒ هويةٌ من صفٍّ ميت');
    });

    test('٥ — عددُ القراءات ينمو بعددِ الآباء لا بحجمِ الجدول', () {
      for (var i = 0; i < 400; i++) {
        repos.records.upsert({
          'id': 'x$i',
          'name': 'م$i',
          'date': '2026-08-01',
          if (i == 0) 'phone': '0911111111',
        });
      }
      // عشرةُ صفوفٍ كلُّها ترث من أبٍ واحد.
      final kids = <JMap>[];
      for (var i = 0; i < 10; i++) {
        repos.records.upsert({
          'id': 'k$i',
          'name': 'م0',
          'date': '2026-08-25',
          'analysisOf': 'x0',
        });
        kids.add(repos.records.getById('k$i')!);
      }
      final lazy = lazyFromDb();
      for (final k in kids) {
        expect(lazy.phoneOf(k), '911111111');
      }
      expect(lazy.fetchCount, 1,
          reason: 'أبٌ واحدٌ لعشرةِ أبناءٍ ⇒ قراءةٌ واحدة، '
              'سُجّل ${lazy.fetchCount}');
    });
  });
}

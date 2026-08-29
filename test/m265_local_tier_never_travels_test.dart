/// اختبارات م265 (خارطةُ الطريق د-1) — أعمدةُ الطبقات المحلية لا تسافر.
///
/// ## لماذا هذا أخطرُ بندٍ في الحزمة د
///
/// النافذةُ الزمنيةُ تحتاج علامةً على الصف تقول «خارج نافذتي». والعلامةُ
/// **محليةٌ بالضرورة** لأن لكلِّ جهازٍ نافذتَه (الكمبيوترُ سنتان والهاتفُ
/// 180 يوماً). فلو سافرت:
///
///   • هاتفٌ يبرّد صفَّ 2024 ⇒ تصل العلامةُ الكمبيوترَ ⇒ يُخفي صفاً يجب
///     أن يراه — **بلا أيِّ رسالةِ خطأ**.
///   • ولو فُهمت يوماً حذفاً ⇒ ضاع الصفُّ على كلِّ الأجهزة.
///
/// ولذلك الحراسةُ هنا على **كلِّ الكيانات** لا على المُبرَّدة وحدَها، وعلى
/// **المنفذ** (`buildOp`) لا على المُستدعي.
///
/// ## والاتجاهُ المعاكس مضمونٌ بنيوياً
///
/// `LocalDb.upsertRecord` يكتب الأعمدةَ **الحاضرةَ في خريطة الصف فقط**.
/// فصفٌّ يصل من الخادم بلا `_tier` لا يدهس طبقةَ الجهاز. وهذا يُثبَت هنا
/// بكتابةِ صفٍّ ناقصٍ فعلاً لا بقراءة الكود.
///
/// ## وقرارُ المالك محروسٌ بنيوياً
///
/// «الديونُ لازم دائماً بالـhot data» ⇒ `debts` **خارج** `kTieredTables`،
/// واختبارٌ يمنع دخولَه.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/db/local_tiers.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/entities.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/merge/descriptors.dart'
    show splitSyncColumns, syncColumns;
import 'package:dental_clinic_flutter/data/sync/push.dart' show buildOp;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

String liveCode(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

SyncContext ctxOf(ProviderContainer c) => SyncContext(
      db: c.read(reposProvider).records.db,
      repos: c.read(reposProvider),
      transport: FakeSyncServer());

void main() {
  late Directory tmp;
  late ProviderContainer c;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m265_');
    c = ProviderContainer(
        overrides: [dbDirProvider.overrideWithValue(tmp.path)]);
  });

  tearDown(() {
    c.dispose();
    tmp.deleteSync(recursive: true);
  });

  group('م265/أ — العمودُ موجودٌ وقابلٌ للكتابة محلياً', () {
    test('الهجرةُ أضافته لكلِّ جدولٍ مُطبَّق، وغيابُه يعني «حارّ»', () {
      final db = c.read(reposProvider).records.db;
      for (final t in kTieredTables) {
        final cols = db
            .query('PRAGMA table_info($t)')
            .map((r) => '${r['name']}')
            .toSet();
        expect(cols.contains(kTierColumn), isTrue, reason: '$t بلا طبقة');
        expect(cols.contains(kTierStampColumn), isTrue, reason: '$t بلا ختم');
      }
      // القيمةُ الافتراضية 0 = حارّ ⇒ كلُّ قاعدةٍ قائمةٍ تبقى كما هي حرفياً.
      c.read(reposProvider).records.upsertLocal({
        'id': 'r1', 'name': 'مريض', 'patient_name': 'مريض',
        'clinic': 'ع1', 'amount': 100, 'date': '2026-08-01',
      });
      final row = c.read(reposProvider).records.getById('r1')!;
      expect(row[kTierColumn], kTierHot,
          reason: 'صفٌّ جديدٌ يجب أن يكون حارّاً بلا أيِّ تدخّل');
    });

    test('🔴 وقرارُ المالك بنيويّ: الديونُ ليست في الجداول المُبرَّدة', () {
      expect(kTieredTables.contains('debts'), isFalse,
          reason: '«الديون لازم دائماً بالـhot data» — قرارٌ صريحٌ للمالك. '
              'إدراجُ debts هنا يجعل ديناً مفتوحاً يختفي من الشاشة');
      expect(kTieredTables.contains('expenses'), isFalse,
          reason: 'المصروفاتُ تدخل صافيَ الخزينة — تبريدُها يغيّر رقماً');
    });
  });

  group('م265/ب — 🔴 لا تصل السلكَ أبداً (الضمانُ الحاسم)', () {
    test('حمولةُ الدفع لكلِّ كيانٍ خاليةٌ من كلِّ عمودٍ محليّ', () {
      final repos = c.read(reposProvider);
      repos.records.upsertLocal({
        'id': 'r9', 'name': 'مريض', 'patient_name': 'مريض',
        'clinic': 'ع1', 'amount': 100, 'date': '2026-08-01',
      });
      repos.records.db.execute(
          'UPDATE records SET $kTierColumn = ?, $kTierStampColumn = ? '
          'WHERE id = ?',
          [kTierCold, '2026-08-29', 'r9']);

      final ctx = ctxOf(c);
      final row = repos.records.getById('r9')!;
      expect(row[kTierColumn], kTierCold, reason: 'الزرعُ نفسُه لم ينجح');

      final op = buildOp(ctx, 'records', Map<String, Object?>.from(row));
      for (final col in kLocalOnlyColumns) {
        expect(op.row.containsKey(col), isFalse,
            reason: 'العمودُ المحليُّ «$col» يغادر الجهاز — جهازٌ سيُخفي '
                'عن جهازٍ آخرَ صفاً يجب أن يراه');
      }
      // ولم يُفقد شيءٌ آخر في الطريق.
      expect(op.row['id'], 'r9');
      expect(op.row['amount'], 100);
      expect(op.row['patient_name'], 'مريض');
    });

    test('والحراسةُ على **كلِّ** الكيانات لا على المُبرَّدة وحدَها', () {
      // كيانٌ غيرُ مُبرَّدٍ اليوم قد يصير مُبرَّداً غداً؛ والمنفذُ واحد.
      final ctx = ctxOf(c);
      var checked = 0;
      for (final e in syncEntities) {
        if (e == 'settings') continue;
        final op = buildOp(ctx, e, {
          'id': 'x1',
          '_hlc': '1:0:dev',
          '_dirty': 1,
          kTierColumn: kTierCold,
          kTierStampColumn: '2026-01-01',
        });
        for (final col in kLocalOnlyColumns) {
          expect(op.row.containsKey(col), isFalse, reason: '$e يسرّب $col');
        }
        checked++;
      }
      expect(checked, greaterThanOrEqualTo(6),
          reason: 'فُحص $checked كياناً فقط — الحارسُ لا يغطّي شيئاً');
    });
  });

  group('م265/ج — 🔴 والاتجاهُ المعاكس: صفُّ الخادم لا يدهس الطبقة', () {
    test('كتابةُ صفٍّ بلا `_tier` تُبقي الطبقةَ المحلية كما هي', () {
      final repos = c.read(reposProvider);
      repos.records.upsertLocal({
        'id': 'r5', 'name': 'مريض', 'patient_name': 'مريض',
        'clinic': 'ع1', 'amount': 250, 'date': '2024-01-05',
      });
      repos.records.db.execute(
          'UPDATE records SET $kTierColumn = ? WHERE id = ?',
          [kTierCold, 'r5']);

      // نفسُ شكلِ ما يصل من الخادم: خريطةٌ **بلا** أعمدةٍ محلية.
      repos.records.upsert({
        'id': 'r5', 'patient_name': 'مريض', 'clinic': 'ع1',
        'amount': 300, 'date': '2024-01-05', '_hlc': '9:0:other',
      });

      final row = repos.records.getById('r5')!;
      expect(row['amount'], 300, reason: 'الكتابةُ الواردة لم تُطبَّق أصلاً');
      expect(row[kTierColumn], kTierCold,
          reason: 'صفٌّ وارِدٌ من الخادم أعاد الصفَّ حارّاً — كلُّ مزامنةٍ '
              'ستُبطل عملَ النافذة بصمت');
    });
  });

  group('م265/هـ — 🔴 والأهمُّ: خارجَ نطاقِ الدمج من الأصل', () {
    /// 🔴 هذا الحارسُ وُلد من **عطلٍ حقيقيٍّ ارتكبتُه**.
    ///
    /// حذفتُ أعمدةَ الطبقات عند السلك وحسبتُ ذلك كافياً. فأسقط اختبارُ
    /// م53 العدائيُّ التقارُبَ فوراً: **مبلغُ سجلٍّ اختلف بين جهازين**
    /// (A=1759 ≠ B=1637). والسببُ أن الدمجَ **ثلاثيٌّ بلقطةِ أساس**، فحقلٌ
    /// حاضرٌ في الأساس وغائبٌ عن حمولة الطرف الآخر **يُقرأ نيّةَ حذف** —
    /// وهو حرفياً الخطرُ الذي كُتب البندُ د-1 لأجله.
    ///
    /// فالموضعُ الصحيحُ ليس السلكَ وحدَه بل **`syncColumns`**: أعمدةٌ لا
    /// تدخل نطاقَ الدمج من الأصل.
    test('كلُّ عمودٍ محليٍّ مُعلَنٌ عمودَ مزامنةٍ لا حقلَ نطاق', () {
      for (final col in kLocalOnlyColumns) {
        expect(syncColumns.contains(col), isTrue,
            reason: 'العمودُ «\$col» يدخل نطاقَ الدمج ⇒ كلُّ حمولةٍ واردةٍ '
                'تبدو كأنها تحذفه ⇒ ينحرف الدمجُ وتضيع قيمةٌ حقيقية');
      }
    });

    test('و`splitSyncColumns` تُخرجها فعلاً من النطاق', () {
      final split = splitSyncColumns({
        'id': 'r1',
        'amount': 500,
        kTierColumn: kTierCold,
        kTierStampColumn: '2026-01-01',
      });
      expect(split.domain.containsKey(kTierColumn), isFalse);
      expect(split.domain.containsKey(kTierStampColumn), isFalse);
      expect(split.domain['amount'], 500,
          reason: 'ولم يخرج من النطاق ما يجب أن يبقى فيه');
    });
  });

  group('م265/د — حارسٌ بنيويّ: مصدرٌ واحدٌ للقاعدة', () {
    test('🔴 المنفذُ إلى السلك يستدعي `stripLocalOnly`', () {
      final live = liveCode('lib/data/sync/push.dart');
      expect(live.contains('stripLocalOnly(payload)'), isTrue);
      expect(live.contains("payload.remove('_dirty')"), isFalse,
          reason: 'حذفٌ مفردٌ بجانب القائمة يعني مصدرَين للقاعدة — '
              'العمودُ المحليُّ التالي يُضاف ويُنسى');
    });

    test('وكلُّ عمودٍ محليٍّ معلَنٌ في مكانٍ واحد', () {
      expect(kLocalOnlyColumns.contains('_dirty'), isTrue);
      expect(kLocalOnlyColumns.contains(kTierColumn), isTrue);
      expect(kLocalOnlyColumns.contains(kTierStampColumn), isTrue);
    });
  });
}

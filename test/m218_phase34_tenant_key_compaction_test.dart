/// م218+م219 (Phase 3 و4 من تدقيق م214) — عزلُ المستأجرين، والتقليم،
/// وتصادمُ معرّفات الأجهزة.
///
///  **Phase 3 — هجرة 0080 (طُبّقت على الإنتاج ومُثِّلت قبلها وبعدها):**
///   • `applied_ops` كان مفتاحُه `op_id` وحدَه، و`op_id` مبنيٌّ من قيمٍ
///     **مشتركةٍ بين الحسابات** (معرّفاتُ الإعدادات حتميةٌ: `app.config`،
///     `cfg:s:centerName` يملكه 14 مستخدماً بالنصّ نفسه) ومعرّفِ جهازٍ
///     يتقاسمه 11-12 حساباً ⇒ عمليةُ الحساب الثاني تُقرأ تكراراً فتُفقد
///     كتابتُه **عبر حدود المستأجرين**. صار المفتاحُ `(user_id, op_id)`
///     وفحصُ التكرار مربوطاً بالحساب (وموضعُ `on conflict` معه — قِيس أن
///     إغفالَه يرمي 42P10 عند أول دفعة).
///   • `pull_changes` لم يكن يُرجع `horizon` إطلاقاً ⇒ **وحدةُ التقليم
///     شيفرةٌ ميتة** لم تعمل يوماً. صار يُرجعه = أدنى مؤشرِ جهازٍ للحساب.
///
///  **Phase 3 — العميل:** `runCompaction` كان يمسح الصفوفَ **القذرة**
///   وحدَها، والشواهدُ تصل من السحب بحالة `_dirty = 0` فلا يراها أبداً.
///   صار يمسح القذرةَ ثم صفحةً من الحيّة بسقفٍ لكل دورة.
///
///  **Phase 4 — م219:** بذرةُ الجهاز تُمزج بالحساب: تنصيبٌ مستنسخٌ
///   (نسخةُ ويندوز مع مجلد بياناتها) لا يتقاسم معرّفاً واحداً بين
///   حسابين — وهو ما كان يكسر فاصلَ تعادل HLC فيُنتج تأرجحاً لا يتقارب.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart'
    show deriveDeviceSeed;
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/data/sync/merge/compaction.dart';
import 'package:dental_clinic_flutter/data/sync/merge/tombstones.dart'
    show compactionHorizonKey;
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;
  late SyncContext ctx;

  setUp(() {
    syncFlags.resetForTest();
    tmp = Directory.systemTemp.createTempSync('m218_');
    db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
    db.setOwnerUid('u1');
    repos = Repositories(db);
    ctx = SyncContext(db: db, repos: repos, transport: FakeSyncServer());
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  group('م218/١ — التقليمُ يرى الصفوفَ النظيفة (كانت خارج مرماه)', () {
    /// دَينٌ بأقساطٍ فيها شاهدةُ قبرٍ قديمة — الشكلُ الذي يصل من السحب.
    void seedDebtWithTombstone({required bool dirty, required String id}) {
      repos.debts.upsertLocal({
        'id': id,
        'patient_name': 'مريض',
        'total_amount': 1000,
        'remaining': 500,
        'installments': [
          {'id': 'i1', 'amount': 300, 'date': '2026-01-01'},
          // شاهدةُ عنصرٍ **مبصومة** بـ`_seq` (بصمةُ الميلاد التي يشترطها
          // التقليمُ الآمن: تُقلَّم ⇔ البصمةُ ≤ الأفق). شاهدةٌ بلا بصمةٍ
          // تُحفظ عمداً (∞) — وهذا سلوكٌ صحيحٌ لا نكسره.
          {'id': 'i2', '_deleted': true, '_seq': 5},
        ],
      });
      if (!dirty) {
        db.execute('UPDATE debts SET _dirty = 0 WHERE id = ?', [id]);
      }
    }

    test('صفٌّ نظيفٌ يحمل شاهدةً يُقلَّم — وهذا كان مستحيلاً', () {
      seedDebtWithTombstone(dirty: false, id: 'd-clean');
      expect(getDirtyRows(db, 'debts'), isEmpty,
          reason: 'نظيرٌ: الصفُّ خارج المسار القذر تماماً');

      final r = runCompaction(ctx, horizon: 999999);

      expect(r.scanned, greaterThan(0),
          reason: 'الجذر: كان الماسحُ يقرأ القذرةَ وحدَها فيصفر هنا');
      final after = repos.debts.getById('d-clean')!;
      final inst = after['installments'] as List;
      expect(inst.length, 1, reason: 'الشاهدةُ القديمة قُلّمت');
      expect('${(inst.first as Map)['id']}', 'i1',
          reason: 'والقسطُ الحقيقيُّ باقٍ — لا حذفَ بيانات');
    });

    test('الصفوفُ القذرةُ ما زالت تُقلَّم كما كانت (لا انحدار)', () {
      seedDebtWithTombstone(dirty: true, id: 'd-dirty');
      final r = runCompaction(ctx, horizon: 999999);
      expect(r.compacted, greaterThan(0));
      expect((repos.debts.getById('d-dirty')!['installments'] as List).length,
          1);
    });

    test('أفقٌ صفرٌ (خادمٌ لا يُرسله) ⇒ لا تقليمَ إطلاقاً — فشلٌ آمن', () {
      seedDebtWithTombstone(dirty: false, id: 'd-safe');
      setMetaValue(db, compactionHorizonKey, '0');
      final r = runCompaction(ctx);
      expect(r.horizon, 0);
      expect(r.scanned, 0);
      expect((repos.debts.getById('d-safe')!['installments'] as List).length, 2,
          reason: 'بلا أفقٍ من الخادم لا يُمَس شيء');
    });

    test('شاهدةٌ أحدثُ من الأفق لا تُقلَّم (قد يحتاجها جهازٌ لم يسحب بعد)',
        () {
      repos.debts.upsertLocal({
        'id': 'd-recent',
        'patient_name': 'مريض',
        'installments': [
          {'id': 'i1', 'amount': 100},
          {'id': 'i2', '_deleted': true, '_seq': 9999999},
        ],
      });
      db.execute("UPDATE debts SET _dirty = 0 WHERE id = 'd-recent'");
      runCompaction(ctx, horizon: 1);
      expect((repos.debts.getById('d-recent')!['installments'] as List).length,
          2, reason: 'الأفقُ يحمي ما لم تره الأجهزةُ كلُّها');
    });

    test('سقفُ الصفحة معلَنٌ ومحدود (لا يُثقل الدورة)', () {
      expect(compactionCleanScanCap, greaterThan(0));
      expect(compactionCleanScanCap, lessThanOrEqualTo(1000));
    });
  });

  group('م219 — بذرةُ الجهاز لكل (تنصيبٍ × حساب)', () {
    test('نفسُ البذرة مع حسابين ⇒ معرّفان مختلفان (جذرُ التصادم)', () {
      const shared = 'dmssbulnb5fj34zvd'; // المعرّفُ المتصادم على الإنتاج
      final a = deriveDeviceSeed(shared, 'user-A');
      final b = deriveDeviceSeed(shared, 'user-B');
      expect(a, isNotNull);
      expect(b, isNotNull);
      expect(a, isNot(b),
          reason: 'الجذر: حسابان على تنصيبٍ مستنسخٍ كانا يتقاسمان معرّفاً '
              'واحداً فينكسر فاصلُ تعادل HLC');
    });

    test('نفسُ (البذرة + الحساب) ⇒ نفسُ المعرّف دائماً — غرضُ م192/أ محفوظ',
        () {
      final first = deriveDeviceSeed('seed-1', 'user-A');
      final again = deriveDeviceSeed('seed-1', 'user-A');
      expect(first, again,
          reason: 'المسحُ المصنعي لا يخلق مقعداً جديداً: البذرةُ والحسابُ '
              'لم يتغيرا');
    });

    test('بلا بذرةٍ ⇒ null (توليدٌ عشوائيٌّ كما كان)', () {
      expect(deriveDeviceSeed(null, 'user-A'), isNull);
      expect(deriveDeviceSeed('', 'user-A'), isNull);
      expect(deriveDeviceSeed('   ', 'user-A'), isNull);
    });

    test('بلا حسابٍ (قبل الدخول) ⇒ البذرةُ كما هي حرفياً', () {
      expect(deriveDeviceSeed('seed-1', 'anon'), 'seed-1');
      expect(deriveDeviceSeed('seed-1', ''), 'seed-1');
    });

    test('الناتجُ صالحٌ كمعرّفِ جهاز: يبدأ بـd وقصيرٌ وبلا فواصل', () {
      final id = deriveDeviceSeed('seed-1', 'user-A')!;
      expect(id.startsWith('d'), isTrue);
      expect(id.length, lessThanOrEqualTo(20),
          reason: 'يدخل في op_id وفي كل ساعةٍ — الطولُ يُكلّف');
      expect(id.contains(':'), isFalse,
          reason: 'النقطتان فاصلُ حقولِ HLC — لا تجوز في المعرّف');
    });

    test('التوصيلُ مؤجَّلٌ عمداً: سلسلةُ القاعدة لا تراقب المصادقة', () {
      // قِيس: `ref.watch(authProvider)` داخل `localDbProvider` أسقط 478
      // اختباراً — `authProvider` يقرأ المستودعات فتنشأ دورةُ اعتماد،
      // وهو ما تحذّر منه «قاعدةُ البناء الصارمة» في الملف نفسِه. فالدالةُ
      // جاهزةٌ ومُختبَرة، والتوصيلُ من مكانٍ يعرف الحسابَ بعد استقرار
      // المصادقة = ميلستونٌ مستقل. هذا الاختبارُ يحرس القرارَ من نسيان.
      final src = File('lib/app/providers.dart').readAsStringSync();
      final start = src.indexOf('final localDbProvider');
      final end = src.indexOf('const kDeviceIdSidecarFile', start);
      expect(start, greaterThan(0));
      expect(end, greaterThan(start));
      final body = src.substring(start, end);
      expect(body.contains('ref.watch(authProvider)'), isFalse,
          reason: 'دورةُ اعتمادٍ محقَّقة (478 اختباراً) — لا تُعَد');
      expect(src.contains('String? deriveDeviceSeed('), isTrue,
          reason: 'الدالةُ باقيةٌ جاهزةً للتوصيل');
    });

    test('معرّفٌ قائمٌ في القاعدة لا يُلمس (لا مقعدَ جديدٍ لجهازٍ عامل)', () {
      // القاعدةُ الحالية لها معرّفٌ سلفاً؛ إعادةُ الفتح ببذرةٍ مغايرة
      // يجب أن تُبقيه كما هو.
      final before = db.deviceId;
      final reopened = LocalDb.open(
        p.join(tmp.path, 'dental_clinic_offline.db'),
        deviceIdSeed: deriveDeviceSeed('a-totally-different-seed', 'user-Z'),
      );
      expect(reopened.deviceId, before,
          reason: 'التصادماتُ القائمة تبقى حتى مسحٍ مصنعيٍّ — عمداً');
      reopened.close();
    });
  });

  group('م218/٢ — نصُّ الهجرة يوثّق ما طُبّق', () {
    test('ملفُّ 0080 موجودٌ ويحمل الترقيعَ المحكومَ والحُرّاس', () {
      final f = File(
          'supabase/migrations/0080_applied_ops_tenant_key_and_prune_horizon.sql');
      expect(f.existsSync(), isTrue);
      final s = f.readAsStringSync();
      expect(s.contains('primary key (user_id, op_id)'), isTrue);
      expect(s.contains('on conflict (user_id, op_id) do nothing'), isTrue,
          reason: 'الموضعُ الثاني — إغفالُه يرمي 42P10 (قِيس)');
      expect(s.contains("'horizon'"), isTrue);
      expect(s.contains('device_sync_state'), isTrue,
          reason: 'الأفقُ أدنى مؤشرِ جهازٍ نشط لا رقمٌ مخترع');
      // ترقيعٌ محكومٌ يفشل صراحةً إن انحرف النصُّ الحي (نمطُ 0079).
      expect(s.contains('raise exception'), isTrue);
      expect(s.contains('already tenant-scoped'), isTrue,
          reason: 'إعادةُ التطبيق آمنة');
    });
  });
}

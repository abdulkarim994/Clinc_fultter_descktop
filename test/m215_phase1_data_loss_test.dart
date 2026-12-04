/// م215 (Phase 1 من تدقيق م214) — سدُّ مسارات فقد البيانات الصامتة.
///
///  التدقيقُ الشامل (ستةُ وكلاء، م214) وجد أن أخطرَ ما في النظام ليس بطئاً
///  بل **ثلاثةَ مساراتِ فقدٍ صامتة** لا تترك أثراً في `conflict_log` ولا
///  في الواجهة — والصمتُ أخطرُ من الفقد لأنه يمنع الاكتشاف. هذه الحزمة
///  تُثبت إغلاقَها بالسلوك لا بالوصف:
///
///   • **P0-1** الإقرارُ الكاذب: الخادمُ يقول «لم أطبّق» (صفُّه أحدث)
///     والعميلُ كان يمسح `_dirty` ⇒ تعديلُ المستخدم يتبخّر ولا يُعاد
///     إرسالُه أبداً. الآن يبقى قذراً فتحسمه دورةُ السحب دمجاً.
///   • **P0-2** صفٌّ يتعذّر دمجُه كان يمنع تقدّمَ المؤشر ⇒ **لا يصل
///     الجهازَ أيُّ صفٍّ بعده أبداً**. تُنقَذ الصفوف السليمة، لكن الصفحة
///     تبقى فاشلة حتى تُعاد بنجاح؛ لا شهادة اكتمال لنسخة ناقصة.
///   • **P0-4** `app.config` كان يُكتب كتلةً قذرة (قِيس 1.88 م.ب على
///     الإنتاج) فيسمّم كلَّ دفعة. الآن صفوفُ `cfg:*` المتغيّرة وحدها.
///   • **P0-5** العقوبةُ الجماعية: عطلُ شبكةٍ عابر كان يرفع عدّادَ 200
///     صفٍّ سليم ⇒ حجرُها كلِّها بعد ثماني دورات. الآن العابرُ لا يُعاقِب،
///     والميزانيةُ بالبايتات فلا تُبنى دفعةٌ تتجاوز المهلة.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart'
    show mergePage, unmergeableKey, IncompleteMergePageException;
import 'package:dental_clinic_flutter/data/sync/push.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// خادمٌ يرمي عطلاً **عابراً** (شبكة/مهلة) بدل رفضٍ دلالي.
class _TransientFailServer extends FakeSyncServer {
  _TransientFailServer(this.message);
  final String message;
  var calls = 0;

  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) async {
    calls++;
    throw Exception(message);
  }
}

/// خادمٌ يرمي رفضاً **دلالياً** (قيدُ قاعدةٍ/حارس) — يستحق العدَّ والحجر.
class _SemanticFailServer extends FakeSyncServer {
  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) async {
    throw Exception('clinics_over_limit: 5 of 1');
  }
}

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;
  late SyncContext ctx;
  late FakeSyncServer server;

  setUp(() {
    syncFlags.resetForTest();
    tmp = Directory.systemTemp.createTempSync('m215_');
    db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
    db.setOwnerUid('u1');
    repos = Repositories(db);
    server = FakeSyncServer();
    ctx = SyncContext(db: db, repos: repos, transport: server);
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  int dirtyCount(String entity) => getDirtyRows(db, entity).length;

  group('م215/١ — P0-1: الإقرارُ الكاذب لا يمسح العلم', () {
    test('الخادمُ أحدثُ منا ⇒ الصفُّ يبقى قذراً ولا يُعدّ مدفوعاً', () async {
      // الخادمُ يحمل قيمةً بساعةٍ متقدّمة (كتبها جهازٌ آخر).
      server.rows['patients'] = {
        'p1': SrvRow(
          payload: {'id': 'p1', 'name': 'من جهازٍ آخر'},
          hlc: '${DateTime.now().millisecondsSinceEpoch + 600000}:0:other',
          deleted: false,
          origin: 'other',
          clinicId: null,
          serverSeq: 1,
          txid: 1,
        ),
      };
      repos.patients.upsertLocal({'id': 'p1', 'name': 'تعديلي المحلي'});
      expect(dirtyCount('patients'), 1);

      final r = await pushOnce(ctx);

      expect(r.pushed, 0, reason: 'لم يُطبَّق شيء فلا يُعدّ نجاحاً');
      expect(r.notApplied, 1);
      expect(dirtyCount('patients'), 1,
          reason: 'الجذر: كان `_dirty` يُمسح فيتبخّر تعديلُ المستخدم');
      expect(r.hasMore, isTrue, reason: 'يُركل دوراً جديداً ليحسمه السحب');
      // ولا حجرَ ولا رفعَ عدّاد — حسمُ ساعةٍ مشروع لا عطل.
      expect(getMetaJson<List>(db, quarantineKey, const []), isEmpty);
      expect(getMetaJson<Map>(db, attemptsKey, const {}), isEmpty);
    });

    test('التخطي المتكرر (نفسُ العملية مرتين) يُعدّ نجاحاً لا فقداً',
        () async {
      repos.patients.upsertLocal({'id': 'p2', 'name': 'مريض'});
      final first = await pushOnce(ctx);
      expect(first.pushed, 1);
      expect(dirtyCount('patients'), 0);

      // نُعيد الصفَّ قذراً بنفس الساعة ونُعيد الدفع: الخادمُ يتخطّاه
      // (`applied:false`) لكن ساعتَه تطابق ساعتَنا ⇒ قيمتُنا هي القائمة.
      db.execute("UPDATE patients SET _dirty = 1 WHERE id = 'p2'");
      final again = await pushOnce(ctx);
      expect(again.notApplied, 0,
          reason: 'ساعةُ الخادم تطابق ساعتَنا ⇒ نجاحٌ لا فقد');
      expect(again.pushed, 1);
      expect(dirtyCount('patients'), 0);
    });

    test('الدفعُ الطبيعي لم يتغيّر: صفٌّ جديد يُدفع ويُنظَّف', () async {
      repos.patients.upsertLocal({'id': 'p3', 'name': 'جديد'});
      final r = await pushOnce(ctx);
      expect(r.pushed, 1);
      expect(r.notApplied, 0);
      expect(dirtyCount('patients'), 0);
      expect(server.rows['patients']!.containsKey('p3'), isTrue);
    });
  });

  group('م215/٢ — P0-2: صفٌّ يتعذّر دمجُه لا يجمّد السحب', () {
    test('صفٌّ عاطلٌ يُسجَّل والباقي يُدمج، لكن الصفحة تفشل صراحة', () {
      db.execute('''
        CREATE TEMP TRIGGER reject_bad_patient BEFORE INSERT ON patients
        WHEN NEW.id = 'bad1'
        BEGIN SELECT RAISE(ABORT, 'synthetic rejection'); END
      ''');
      final rows = [
        PullRow(
            entity: 'patients',
            id: 'ok1',
            payload: {'id': 'ok1', 'name': 'سليم'},
            deleted: false,
            hlc: '${DateTime.now().millisecondsSinceEpoch}:0:srv',
            serverSeq: 1,
            txid: 1),
        // رفض SQLite حقيقي في منتصف الصفحة، لا محاكاة لاستثناء الدمج.
        PullRow(
            entity: 'patients',
            id: 'bad1',
            payload: {'id': 'bad1', 'name': 'اختبار'},
            deleted: false,
            hlc: '${DateTime.now().millisecondsSinceEpoch}:1:srv',
            serverSeq: 2,
            txid: 2),
        PullRow(
            entity: 'patients',
            id: 'ok2',
            payload: {'id': 'ok2', 'name': 'سليمٌ ثانٍ'},
            deleted: false,
            hlc: '${DateTime.now().millisecondsSinceEpoch}:2:srv',
            serverSeq: 3,
            txid: 3),
      ];

      expect(() => mergePage(ctx, rows),
          throwsA(isA<IncompleteMergePageException>()
              .having((e) => e.merged, 'salvaged rows', 2)));
      expect(repos.patients.getById('ok1'), isNotNull);
      expect(repos.patients.getById('ok2'), isNotNull,
          reason: 'ما بعد الصفِّ العاطل وصل — وهذا كان مستحيلاً قبل م215');
      final stuck = getMetaJson<List>(db, unmergeableKey, const []);
      expect(stuck, isNotEmpty, reason: 'العطلُ مسجَّلٌ لا صامت');
    });

    test('صفحةٌ سليمةٌ كاملة: لا سجلَّ أعطالٍ ولا أثرَ جانبي', () {
      final merged = mergePage(ctx, [
        PullRow(
            entity: 'patients',
            id: 'g1',
            payload: {'id': 'g1', 'name': 'سليم'},
            deleted: false,
            hlc: '${DateTime.now().millisecondsSinceEpoch}:0:srv',
            serverSeq: 1,
            txid: 1),
      ]);
      expect(merged, 1);
      expect(getMetaJson<List>(db, unmergeableKey, const []), isEmpty);
    });
  });

  group('م215/٣ — P0-5: العقوبةُ الجماعية والميزانية', () {
    test('عطلٌ عابر (شبكة/مهلة) لا يرفع عدّادَ أي صف ولا يحجر', () async {
      for (var i = 0; i < 5; i++) {
        repos.patients.upsertLocal({'id': 'p$i', 'name': 'مريض $i'});
      }
      final flaky = _TransientFailServer('SocketException: Failed host lookup');
      final ctx2 = SyncContext(db: db, repos: repos, transport: flaky);

      // ثمانيةُ إخفاقاتٍ عابرة — الحدُّ الذي كان يحجر كلَّ شيء.
      for (var i = 0; i < maxAttempts; i++) {
        try {
          await pushOnce(ctx2);
        } catch (_) {/* متوقَّع */}
      }

      expect(flaky.calls, maxAttempts);
      expect(getMetaJson<Map>(db, attemptsKey, const {}), isEmpty,
          reason: 'الجذر: كان انقطاعُ الشبكة يُعدّ ذنباً على الصفوف');
      expect(getMetaJson<List>(db, quarantineKey, const []), isEmpty,
          reason: 'خمسةُ صفوفٍ سليمة ما كانت لتُحجر بعطل اتصال');
      expect(dirtyCount('patients'), 5, reason: 'لا شيء يُحذف أبداً');
    });

    test('الرفضُ الدلاليُّ المتكرر يُحجر كما كان (لم نُلغِ الحماية)',
        () async {
      repos.patients.upsertLocal({'id': 'px', 'name': 'مريض'});
      final ctx2 =
          SyncContext(db: db, repos: repos, transport: _SemanticFailServer());
      for (var i = 0; i < maxAttempts; i++) {
        try {
          await pushOnce(ctx2);
        } catch (_) {/* متوقَّع */}
      }
      expect(getMetaJson<List>(db, quarantineKey, const []), hasLength(1),
          reason: 'رفضٌ دلاليٌّ ثمانَ مراتٍ ⇒ حجرٌ — سلوكٌ مقصودٌ باقٍ');
    });

    test('الميزانيةُ بالبايتات تقطع الدفعة قبل حدِّ العدد', () async {
      // عشرةُ صفوفٍ ضخمة (~200 ك.ب لكلٍّ) ⇒ سقفُ 512 ك.ب يقطع دون العشرة.
      final big = 'ن' * 200000;
      for (var i = 0; i < 10; i++) {
        repos.patients.upsertLocal({'id': 'b$i', 'name': big});
      }
      final r = await pushOnce(ctx);
      expect(r.attempted, lessThan(10),
          reason: 'الجذر: كان القطعُ بالعدد وحده فتُبنى دفعةٌ بميغابايتات '
              'تتجاوز مهلةَ الدورة ⇒ رميٌ ⇒ حجرٌ جماعي');
      expect(r.attempted, greaterThanOrEqualTo(1));
      expect(r.hasMore, isTrue, reason: 'الباقي يُدفع في الدورة التالية');
    });

    test('صفٌّ أكبرُ من الميزانية وحدَه يُدفع مفرداً (وإلا لم يمرّ أبداً)',
        () async {
      repos.patients
          .upsertLocal({'id': 'huge', 'name': 'ط' * (600 * 1024)});
      final r = await pushOnce(ctx);
      expect(r.attempted, 1);
      expect(r.pushed, 1, reason: 'لا صفَّ يُحبَس أبداً بسبب حجمه');
    });
  });

  group('م215/٤ — P0-4: app.config لا يُكتب قذراً من مسار الدمج', () {
    test('الدمجُ يُخرج صفوفَ cfg المتغيّرة والكتلةُ تبقى نظيفة', () async {
      // إعدادٌ محليٌّ مدفوعٌ سلفاً (كتلةٌ نظيفة + صفوفُ cfg).
      repos.settings.set('app.config', {
        'centerName': 'مركزي',
        'currency': 'د.ل',
      });
      await pushOnce(ctx);
      db.execute("UPDATE settings SET _dirty = 0");

      // الجهازُ الآخر غيّر حقلاً مختلفاً ⇒ دمجٌ حقيقي (merged).
      final other = DateTime.now().millisecondsSinceEpoch + 1000;
      mergePage(ctx, [
        PullRow(
            entity: 'settings',
            id: 'app.config',
            payload: {
              'id': 'app.config',
              'value': {'centerName': 'مركزي', 'currency': 'دولار'},
            },
            deleted: false,
            hlc: '$other:0:other',
            serverSeq: 9,
            txid: 9),
      ]);

      final block = db.query(
          "SELECT _dirty FROM settings WHERE id = 'app.config'");
      if (block.isNotEmpty) {
        expect('${block.single['_dirty']}', '0',
            reason: 'الجذر: كانت الكتلةُ (1.88 م.ب على الإنتاج) تُكتب '
                'قذرةً فتُدفع في كل دفعة وتسمّمها — عقدُ v30 يقول '
                'إنها أرشيفُ قراءةٍ فقط');
      }
      // والفرقُ محفوظٌ في صفوفٍ مستقلة لا في الكتلة.
      final cfgRows = db.query(
          "SELECT id FROM settings WHERE id LIKE 'cfg:%'");
      expect(cfgRows, isNotEmpty,
          reason: 'الإعداداتُ تعيش صفوفاً مستقلة (v30)');
    });
  });
}

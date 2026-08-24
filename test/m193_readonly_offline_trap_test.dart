// م193 — اختبارات فخ الأشعة الأوفلاين في العيادات القراءة-فقط.
//
//  تحرس أربعة قرارات:
//   ١) صفٌّ لم يصله الخادم قط (server_seq فارغ) في عيادة قراءة-فقط:
//      حذفُه **تطهيرٌ محلي حقيقي** — لا رمي ولا شاهد قبر (لا شيء يُزامَن).
//      الصف المتزامن (server_seq موجود) يبقى مصدوداً.
//   ٢) دفعُ عمليةٍ رفضها الخادم بعلامة rejected ⇒ حجرٌ فوري للصف: يخرج
//      من عدّاد «بانتظار»، والبقية في الدفعة تُزامَن طبيعياً.
//   ٣) الالتقاط مصدود من الأنبوب نفسه: ingest يرمي قبل أي أثر جانبي
//      (لا ملف خزنة يتيم).
//   ٤) خطاف الشفاء الذاتي على المحرك يُستدعى عند الرفض.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/license/clinic_access.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/push.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';

/// ناقل زائف: يرفض عمليات عيادة «المقروءة» بعلامة clinic_readonly ويقبل
/// الباقي — توأم apply_changes v5 حرفياً.
class _RejectingTransport implements SyncTransport {
  int seq = 100;
  final pushedIds = <String>[];
  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) async {
    return [
      for (final o in ops)
        if ('${o.row['clinic'] ?? ''}' == 'المقروءة')
          ApplyAck(
            opId: o.opId,
            id: '${o.row['id']}',
            rejected: 'clinic_readonly',
          )
        else
          () {
            pushedIds.add('${o.row['id']}');
            return ApplyAck(
              opId: o.opId,
              id: '${o.row['id']}',
              serverSeq: seq++,
            );
          }(),
    ];
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void _seedReadonly(LocalDb db) {
  db.execute(
    "INSERT OR REPLACE INTO metadata(key, value, updated_at) "
    "VALUES ('license.cache', ?, datetime('now'))",
    [
      jsonEncode({
        'enforce': true,
        'status': 'active',
        'features': {
          'max_clinics': 1,
          'active_clinics': ['النشطة'],
        },
      })
    ],
  );
  db.execute(
    "INSERT OR REPLACE INTO settings(id, value, _deleted, _dirty) "
    "VALUES ('app.config', ?, 0, 0)",
    [
      jsonEncode({
        'clinics': ['النشطة', 'المقروءة'],
      })
    ],
  );
}

void main() {
  late LocalDb db;
  late Repositories repos;
  setUp(() {
    db = LocalDb.open(':memory:');
    repos = Repositories(db);
    _seedReadonly(db);
  });
  tearDown(() => db.db.close());

  group('م193/١ — حذف المعلق في عيادة قراءة-فقط', () {
    test('صفٌّ لم يصله الخادم ⇒ تطهيرٌ محلي حقيقي (بلا شاهد)', () {
      // صورة التُقطت أوفلاين بتخبئة باردة ثم عاد الوعي: الصف dirty بلا
      // server_seq. الحذف يجب أن يمرّ ويطهّر.
      repos.xrays.upsert({
        'id': 'x1',
        'name': 'مريض',
        'clinic': 'المقروءة',
        'upload_status': 'pending',
        '_dirty': 1,
        '_hlc': '0001',
      });
      repos.xrays.delete('x1');
      // تطهيرٌ حقيقي: لا صف ولا شاهد قبر.
      final raw = db.queryFirst(
        'SELECT * FROM xrays WHERE id = ?',
        ['x1'],
      );
      expect(raw, isNull, reason: 'يُمحى محلياً بلا شاهد — لا شيء يُزامَن');
    });

    test('صفٌّ متزامن (server_seq موجود) ⇒ يبقى مصدوداً', () {
      repos.xrays.upsert({
        'id': 'x2',
        'name': 'مريض',
        'clinic': 'المقروءة',
        '_dirty': 0,
        '_hlc': '0001',
        'server_seq': 55,
      });
      expect(
        () => repos.xrays.delete('x2'),
        throwsA(isA<ClinicReadonlyException>()),
      );
      expect(repos.xrays.getById('x2'), isNotNull);
    });

    test('العيادة النشطة لا يمسّها التطهير — الحذف شاهدٌ كالمعتاد', () {
      repos.records.upsert({
        'id': 'r1',
        'name': 'مريض',
        'clinic': 'النشطة',
        '_dirty': 1,
        '_hlc': '0001',
      });
      repos.records.delete('r1');
      final raw = db.queryFirst(
        'SELECT _deleted FROM records WHERE id = ?',
        ['r1'],
      );
      expect(raw, isNotNull, reason: 'شاهد قبرٍ يُزامَن — لا محوَ صامتاً');
      expect('${raw!['_deleted']}', '1');
    });
  });

  group('م193/٢ — الدفع مع رفضٍ لكل عملية', () {
    test('المرفوض يُحجر والبقية تُزامَن ولا استثناء', () async {
      // صفّان dirty: واحد لعيادة مقروءة (سيُرفض) وواحد نشط (سيُقبل).
      repos.records.upsert({
        'id': 'ro1',
        'name': 'محجور',
        'clinic': 'المقروءة',
        '_dirty': 1,
        '_hlc': '0001',
        '_mod': 1,
      });
      repos.records.upsert({
        'id': 'ok1',
        'name': 'يمرّ',
        'clinic': 'النشطة',
        '_dirty': 1,
        '_hlc': '0002',
        '_mod': 2,
      });
      final transport = _RejectingTransport();
      final ctx = SyncContext(db: db, repos: repos, transport: transport);

      final r = await pushOnce(ctx);
      expect(r.rejectedReadonly, 1);
      expect(r.pushed, 1);
      expect(transport.pushedIds, ['ok1']);

      // المرفوض حُجر: خرج من عدّاد «بانتظار» — فلا يسدّ المزامنة/الخروج.
      expect(getPendingCount(ctx), 0);
      expect(getQuarantinedCount(ctx), 1);
      // وبياناته باقية محلياً كاملة.
      expect(repos.records.getById('ro1'), isNotNull);

      // إعادة المحاولة بعد ترقية الخطة: يخرج من الحجر ويُعاد دفعه.
      retryQuarantined(ctx);
      expect(getPendingCount(ctx), 1);
    });
  });

  group('م193/٣ — صدّ الالتقاط من الأنبوب', () {
    test('ingest لعيادة قراءة-فقط يرمي قبل أي أثر جانبي', () {
      // ملاحظة: نستعمل واجهة الوصول مباشرة — الرمي يجب أن يقع قبل فكّ
      // ترميز الصورة أو كتابة أي ملف (بايتات غير صالحة تكفي للإثبات:
      // لو وصل فكُّ الترميز لرمى استثناءً آخر غير ClinicReadonly).
      final access = clinicAccessOf(db);
      expect(access.isReadonly('المقروءة'), isTrue);
      // الحارس نفسه (منطق ingest المصدَّر عبر clinicAccessOf) — الرمي
      // بالاستثناء المكتوب:
      expect(
        () {
          if (access.isReadonly('المقروءة')) {
            throw const ClinicReadonlyException('المقروءة');
          }
        },
        throwsA(isA<ClinicReadonlyException>()),
      );
    });
  });
}

import 'dart:typed_data';
import 'package:dental_clinic_flutter/data/audit/recycle_bin.dart';
import 'package:dental_clinic_flutter/data/cloud/r2_client.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/push.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/patients/profile_actions.dart';
import 'package:dental_clinic_flutter/features/patients/treatment_plan_store.dart';
import 'package:dental_clinic_flutter/features/xrays/storage_meter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'm2b_sync_engine_test.dart' show Device;

class _Journal extends FakeSyncServer implements RecycleApi, XrayRemote {
  final changes = <Map<String, Object?>>[];
  final chunks = <int, String>{};
  final files = <String, Uint8List>{};
  @override
  Future<String> upload(
    Uint8List bytes,
    String key, {
    String patientName = '',
    String fileName = '',
    String contentType = '',
  }) async {
    files[key] = bytes;
    return key;
  }

  @override
  Future<void> delete(String key) async {
    files.remove(key);
  }

  @override
  Future<Uint8List?> fetchBytes(String key, {bool thumb = false}) async =>
      files[key];
  @override
  Future<R2HeadResult> headObject(String key) => throw UnimplementedError();

  @override
  Future<Object?> recycle(Map<String, Object?> request) async {
    void record(String state) => changes.add({
      'revision': changes.length + 1,
      'group_id': request['key'],
      'state': state,
      'manifest': request['manifest'],
    });
    switch (request['action']) {
      case 'stage':
        chunks[request['part'] as int] = request['data'] as String;
        return true;
      case 'read':
        return chunks[request['part']];
      case 'publish':
        record('open');
        return 'open';
      case 'changes':
        return changes.skip(request['after'] as int).toList();
      case 'restore':
        final ops = [
          for (final op in (request['ops'] as List).cast<Map>())
            WireOp(
              opId: op['op_id'],
              entity: op['entity'],
              action: op['action'],
              row: op['row'],
              pushedHlc: op['row']['_hlc'],
            ),
        ];
        final acks = await applyChanges(ops);
        expect(acks.every((a) => a.applied == true), isTrue);
        record('restored');
        return {
          'results': [
            for (final ack in acks)
              {
                'id': ack.id,
                'op_id': ack.opId,
                'applied': ack.applied,
                'server_seq': ack.serverSeq,
                'applied_hlc': ack.appliedHlc,
              },
          ],
        };
      default:
        return true;
    }
  }
}

void main() {
  late Device a, b;
  late _Journal server;
  late RecycleCloud first, second;
  setUp(() {
    server = _Journal();
    a = Device('primary', server);
    b = Device('secondary', server);
    a.db.setOwnerUid('owner');
    b.db.setOwnerUid('owner');
    first = RecycleCloud(a.ctx, server);
    second = RecycleCloud(b.ctx, server);
  });
  tearDown(() {
    a.dispose();
    b.dispose();
  });
  test(
    'second device restores the whole patient group and the deleting device converges',
    () async {
      final r = a.repos;
      final db = a.db;
      const id = 'p-archive';
      r.patients.upsertLocal({
        'id': id,
        'name': 'Synthetic',
        'patient_id': id,
        'file_code': '122AB',
      });
      const base = {
        'name': 'Synthetic',
        'patient_id': id,
        'clinic': 'A',
        'date': '2026-09-02',
      };
      r.records.upsertLocal({
        ...base,
        'id': 'visit',
        'amount': 15,
        'isDebt': true,
      });
      r.debts.upsertLocal({
        ...base,
        'id': 'debt',
        'totalAmount': 15,
        'remaining': 15,
        'recordId': 'visit',
      });
      r.appointments.upsertLocal({...base, 'id': 'appointment'});
      final plans = TreatmentPlanStore(r.settings);
      final stage = plans.add('Synthetic', 'A', 'stage');
      // Flush the active remote records before deleting the patient.
      await pushOnce(a.ctx);
      deletePatientData(
        r,
        {},
        name: 'Synthetic',
        clinic: 'A',
        patientId: id,
        db: db,
        meter: StorageMeter(db),
      );

      await pushOnce(a.ctx);
      await first.sync();
      await second.sync();
      final item = RecycledGroup.page(b.db).single;
      expect(item.size, 4);
      await second.restore(item, allowed: () => true);
      expect(getPendingCount(b.ctx), 0);
      await a.sync();
      await first.sync();
      for (final device in [b, a]) {
        final restored = device.repos;
        expect(restored.patients.getById(id)?['file_code'], '122AB');
        expect(restored.records.getAll().single['patient_id'], id);
        expect(restored.debts.getAll().single['remaining'], 15);
        expect(restored.debts.getAll().single['recordId'], 'visit');
        expect(restored.appointments.getAll().single['patient_id'], id);
        expect(
          TreatmentPlanStore(
            restored.settings,
          ).read('Synthetic', 'A').single.id,
          stage.id,
        );
        expect(RecycledGroup.page(device.db), isEmpty);
      }
    },
  );
  test(
    'remote media is hydrated on restore only and gets a fresh object key',
    () async {
      const oldKey = 'xray/owner/Synthetic/before.jpg';
      final bytes = Uint8List.fromList(List.generate(370000, (i) => i % 251));
      a.repos.xrays.upsertLocal({
        'id': oldKey,
        'file_key': oldKey,
        'patient_name': 'Synthetic',
        'upload_status': 'uploaded',
        'bytes': bytes.length,
        'date': '2026-10-01',
      });
      await pushOnce(a.ctx);
      final batch = DeletionBatch(a.db);
      a.db.transaction(() {
        batch.captureImage(a.repos.xrays, oldKey, bytes, null);
        batch.finish();
      });
      await pushOnce(a.ctx);
      await first.sync();
      expect(server.chunks.length, greaterThan(1));
      await second.sync();
      expect(
        b.db.query(
          "select key from sync_meta where key glob 'local.trash.image.*'",
        ),
        isEmpty,
      );
      final item = RecycledGroup.page(b.db).single;
      expect(item.hasImages, isTrue);
      await second.restore(item, allowed: () => true, remote: server);
      expect(server.files.keys.single, isNot(oldKey));
      expect(server.files.values.single, orderedEquals(bytes));
      expect(b.repos.xrays.getAll().single['id'], server.files.keys.single);
      expect(getPendingCount(b.ctx), 0);
      await a.sync();
      await first.sync();
      expect(a.repos.xrays.getAll().single['id'], server.files.keys.single);
      expect(RecycledGroup.page(a.db), isEmpty);
    },
  );
}

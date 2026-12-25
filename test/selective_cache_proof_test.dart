import 'package:dental_clinic_flutter/data/sync/selective_cache_policy.dart';
import 'package:dental_clinic_flutter/data/sync/selective_cache_proof.dart';
import 'package:flutter_test/flutter_test.dart';

const local = (
  owner: 'owner',
  clinic: 'A',
  entity: 'records',
  id: 'r',
  serverSeq: 1,
  hlc: 'h',
  deleted: false,
);
const wire = <String, Object?>{
  'owner_uid': 'owner',
  'clinic_id': 'A',
  'entity': 'records',
  'id': 'r',
  'server_seq': 1,
  '_hlc': 'h',
  '_deleted': false,
};

void main() {
  test('only IDs sent and only explicit metadata accepted', () async {
    final result = await requestSelectiveCacheProof(
      owner: 'owner',
      clinic: 'A',
      rows: [local],
      rpc: (name, params) async {
        expect(name, selectiveCacheProofRpc);
        expect(params, {
          'p_owner': 'owner',
          'p_clinic': 'A',
          'p_rows': [{'entity': 'records', 'id': 'r'}],
        });
        return [wire];
      },
    );
    expect(result, [local]);
  });

  test('bad shape, identity, scope and incomplete proof rejected', () async {
    final wrong = [
      null,
      [],
      [wire, wire],
      [{...wire, 'owner_uid': 'other'}],
      [{...wire, 'clinic_id': 'B'}],
      [{...wire, 'id': 'other'}],
      [{...wire, 'entity': 'patients'}],
      [{...wire, 'server_seq': 0}],
      [{...wire, '_hlc': ''}],
      [{...wire, '_deleted': true}],
      [{...wire, 'payload': {}}],
    ];
    for (final response in wrong) {
      expect(
        await requestSelectiveCacheProof(
          owner: 'owner',
          clinic: 'A',
          rows: [local],
          rpc: (_, __) async => response,
        ),
        isNull,
      );
    }
  });

  test('oversized or ambiguous local inventory never requests a proof', () async {
    for (final rows in <List<CacheRowRevision>>[
      [],
      [local, local],
      List.filled(101, local),
    ]) {
      expect(await requestSelectiveCacheProof(
        owner: 'owner',
        clinic: 'A',
        rows: rows,
        rpc: (_, __) async => throw StateError('must not call'),
      ), isNull);
    }
  });

  test('failure propagates and never substitutes cached proof', () async {
    await expectLater(requestSelectiveCacheProof(
      owner: 'owner',
      clinic: 'A',
      rows: [local],
      rpc: (_, __) async => throw StateError('offline'),
    ), throwsStateError);
  });
}

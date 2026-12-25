import 'dart:async';
import 'dart:convert';

import 'package:dental_clinic_flutter/data/cloud/patient_visit_view.dart';
import 'package:dental_clinic_flutter/data/cloud/supabase_transport.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Map<String, Object?> row(String id, {String patient = 'p', bool deleted = false}) => {
  'entity': 'records', 'id': id, 'user_id': 'tenant', 'clinic_id': 'A',
  'txid': 5, '_deleted': deleted,
  'payload': {'patient_id': patient, 'diagnosis': 'synthetic'},
};

Map<String, Object?> response(List<Map<String, Object?>> rows, {bool more = false}) => {
  'rows': rows,
  'has_more': more,
  'next': more ? {'txid': rows.last['txid'], 'id': rows.last['id']} : null,
  'identity_scope': 'exact_registry_id',
  'legacy_resolution': 'unverified',
  'has_unlinked_name_matches': true,
};

PatientVisitViewPage decode(List<Map<String, Object?>> rows, {bool more = false, int limit = 20}) =>
    PatientVisitViewPage.decode(response(rows, more: more),
        patientId: 'p', tenantId: 'tenant', clinicId: 'A', limit: limit);

class PendingTransport implements PatientVisitViewTransport {
  final calls = <(PatientVisitViewCursor?, PatientSearchCancellation, Completer<PatientVisitViewPage>)>[];
  Completer<void>? _nextCall;

  Future<void> waitForCallCount(int count) async {
    while (calls.length < count) {
      final next = _nextCall ??= Completer<void>();
      await next.future.timeout(const Duration(seconds: 3));
    }
  }

  @override
  Future<PatientVisitViewPage> fetchPatientVisitView({
    required String patientId, required String tenantId, String? clinicId,
    PatientVisitViewCursor? after, int limit = 20,
    required PatientSearchCancellation cancellation,
  }) {
    expect(patientId, 'p');
    expect(tenantId, 'tenant');
    expect(clinicId, 'A');
    expect(limit, 20);
    final pending = Completer<PatientVisitViewPage>();
    calls.add((after, cancellation, pending));
    _nextCall?.complete();
    _nextCall = null;
    return pending.future;
  }
}

void main() {
  test('strict transport sends one exact-ID bounded RPC without a fallback', () async {
    var calls = 0;
    final transport = SupabaseTransport(
      baseUrl: 'https://visits.invalid', anonKey: 'test',
      accessToken: () async => 'token',
      httpClient: MockClient((request) async {
        calls++;
        expect(request.url.path, '/rest/v1/rpc/fetch_patient_visit_sync_page');
        expect(jsonDecode(request.body), {
          'p_patient_id': 'p', 'p_clinic_id': 'A', 'p_after_txid': null,
          'p_after_id': null, 'p_limit': 2,
        });
        return http.Response.bytes(utf8.encode(jsonEncode(
          response([row('a'),row('b',deleted:true)],more:true),
        )),200);
      }),
    );
    final page = await transport.fetchPatientVisitView(patientId:'p',tenantId:'tenant',
        clinicId:'A',limit:2,cancellation:PatientSearchCancellation());
    expect(calls,1);
    expect(page.visibleRows.map((r)=>r.id),['a']);
    expect(page.next!.id,'b');
    expect(page.legacyIdentityVerified,isFalse);
    expect(page.hasUnlinkedNameMatches,isTrue);
  });

  test('section adapter requests only selected entity and rejects mismatched section', () async {
    var malformed = false;
    final transport = SupabaseTransport(
      baseUrl: 'https://sections.invalid', anonKey: 'test',
      accessToken: () async => 'token',
      httpClient: MockClient((request) async {
        expect(request.url.path, '/rest/v1/rpc/fetch_patient_section_page');
        expect(jsonDecode(request.body), {
          'p_patient_id': 'p', 'p_entity': 'appointments',
          'p_clinic_id': 'A', 'p_after_txid': null,
          'p_after_id': null, 'p_limit': 20,
        });
        return http.Response.bytes(utf8.encode(jsonEncode({
          ...response([row('a')..['entity'] = 'appointments']),
          'section': malformed ? 'debts' : 'appointments',
        })), 200);
      }),
    );
    final adapter = PatientSectionViewAdapter(
      transport, PatientViewSection.appointments,
    );
    Future<PatientVisitViewPage> load() => adapter.fetchPatientVisitView(
      patientId: 'p', tenantId: 'tenant', clinicId: 'A',
      cancellation: PatientSearchCancellation(),
    );
    expect((await load()).visibleRows.single.id, 'a');
    malformed = true;
    await expectLater(load(), throwsFormatException);
  });

  test('misattributed, wrong tenant, duplicate and malformed cursor pages fail closed', () {
    expect(() => decode([row('a',patient:'other')]), throwsFormatException);
    expect(() => decode([row('a')..['user_id']='another-tenant']), throwsFormatException);
    expect(() => decode([row('a'),row('a')]), throwsFormatException);
    expect(() => decode([row('b'),row('a')]), throwsFormatException);
    expect(() => PatientVisitViewPage.decode(response([row('a')]),
        patientId: 'p',tenantId: 'tenant',clinicId: 'A',limit:20,
        after: const PatientVisitViewCursor(5,'b')), throwsFormatException);

    expect(() => decode([row('a')],more:true), throwsFormatException);
  });

  test('one memory page, single flight, failed continuation retains page, retry same cursor', () async {
    final transport = PendingTransport();
    final session = PatientVisitViewSession(transport:transport,patientId:'p',
        tenantId:'tenant',clinicId:'A',isScopeCurrent:()=>true);
    final first = session.open();
    expect(identical(first,session.open()),isTrue);
    expect(transport.calls.length,1);
    transport.calls[0].$3.complete(decode([row('a')],more:true,limit:1));
    await first;
    expect(session.page!.rows.single.id,'a');
    final next = session.next();
    expect(transport.calls[1].$1!.id,'a');
    transport.calls[1].$3.completeError(StateError('synthetic failure'));
    await next;
    expect(session.hasError,isTrue);
    expect(session.page!.rows.single.id,'a');
    final retry = session.retry();
    expect(transport.calls[2].$1!.id,'a');
    transport.calls[2].$3.complete(decode([row('b')]));
    await retry;
    expect(session.page!.rows.single.id,'b');
    expect(session.hasError,isFalse);
    session.close();
    expect(session.page,isNull);
  });

  test('transient failures retry only twice and report no early error', () async {
    final transport=PendingTransport();
    final session=PatientVisitViewSession(transport:transport,patientId:'p',
      tenantId:'tenant',clinicId:'A',isScopeCurrent:()=>true,
      retryBaseDelay:Duration.zero);
    final opening=session.open();
    for(var i=0;i<3;i++) {
      await transport.waitForCallCount(i+1);
      expect(transport.calls.length,i+1);
      expect(session.isLoading,isTrue);
      expect(session.hasError,isFalse);
      transport.calls[i].$3.completeError(const PatientViewTransientException());
    }
    await opening;
    expect(transport.calls.length,3);
    expect(session.isLoading,isFalse);
    expect(session.hasError,isTrue);
  });

  test('close cancels in-flight page and never publishes late results', () async {
    final transport=PendingTransport();
    final session=PatientVisitViewSession(transport:transport,patientId:'p',
        tenantId:'tenant',clinicId:'A',isScopeCurrent:()=>true);
    final opening=session.open();
    session.close();
    expect(transport.calls.single.$2.isCancelled,isTrue);
    await opening;
    transport.calls.single.$3.complete(decode([row('a')]));
    await Future<void>.delayed(Duration.zero);
    expect(session.page,isNull);
    expect(session.isLoading,isFalse);
  });

  test('owner/clinic scope invalidation hides and rejects pending data', () async {
    var current=true;
    final transport=PendingTransport();
    final session=PatientVisitViewSession(transport:transport,patientId:'p',
        tenantId:'tenant',clinicId:'A',isScopeCurrent:()=>current);
    final opening=session.open();
    current=false;
    transport.calls.single.$3.complete(decode([row('a')]));
    await opening;
    expect(session.page,isNull);
    expect(session.isLoading,isFalse);
    expect(session.hasError,isFalse);
  });
}

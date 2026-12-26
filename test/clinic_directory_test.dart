import 'dart:async';
import 'dart:convert';

import 'package:dental_clinic_flutter/data/cloud/supabase_transport.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/patients/clinic_directory.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

List<PatientSearchRow> page(int start, [int count = 20]) => List.generate(
  count,
  (i) => PatientSearchRow(
    id: 'p${start + i}',
    name: 'نور أحمد ${start + i}',
    clinicId: 'A',
    bucket: 0,
    sortKey: '',
    lastActivity: '2026-12-19',
    registered: i % 2 == 0,
  ),
);

void main() {
  test(
    'directory sends clinic + full cursor and rejects another clinic',
    () async {
      var other = false;
      final api = SupabaseTransport(
        baseUrl: 'https://x.test',
        anonKey: 'k',
        accessToken: () async => 'token',
        httpClient: MockClient((req) async {
          expect(req.url.path, '/rest/v1/rpc/list_patients_page');
          expect(jsonDecode(req.body), {
            'p_clinic': 'A',
            'p_after_activity': '2026-12-19',
            'p_after_key': 'p19',
            'p_limit': 20,
          });
          return http.Response.bytes(
            utf8.encode(
              jsonEncode([
                {
                  'patient_key': 'p20',
                  'name': 'نور أحمد',
                  'file_code': null,
                  'clinic_ids': [other ? 'B' : 'A'],
                  'registered': false,
                  'last_activity': '2026-12-19',
                },
              ]),
            ),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      addTearDown(api.close);
      Future<List<PatientSearchRow>> read() => api.clinicDirectoryPage(
        'A',
        page(0).last,
        PatientSearchCancellation(),
      );
      final result = await read();
      expect(result.single.id, 'p20');
      expect(result.single.registered, isFalse);
      other = true;
      await expectLater(read(), throwsFormatException);
    },
  );
  test('cancel on dispose, ignore late data', () async {
    final pending = Completer<List<PatientSearchRow>>();
    late PatientSearchCancellation token;
    final d = ClinicDirectory('A', (clinic, after, cancel) {
      token = cancel;
      return pending.future;
    });
    final flight = d.load();
    d.dispose();
    expect(token.isCancelled, isTrue);
    pending.complete(page(0));
    await flight;
    expect(d.hits, isEmpty);
  });
  for (final size in [const Size(360, 740), const Size(1100, 820)]) {
    testWidgets('first 20, scroll, placeholders, retry, stable pages $size', (
      t,
    ) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final scroll = ScrollController();
      final first = Completer<List<PatientSearchRow>>(),
          second = Completer<List<PatientSearchRow>>();
      final calls = <String?>[];
      final d = ClinicDirectory('A', (clinic, after, _) async {
        calls.add(after?.id);
        switch (calls.length) {
          case 1:
            return first.future;
          case 2:
            return second.future;
          case 3:
            return page(20);
          default:
            return page(39, 2);
        }
      });
      addTearDown(d.dispose);
      addTearDown(scroll.dispose);
      String? opened;
      final load = d.load();
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ClinicDirectoryList(
              directory: d,
              controller: scroll,
              local: const {},
              hidden: const {},
              pending: const {},
              open: (h) => opened = h.id,
              opening: null,
            ),
          ),
        ),
      );
      expect(
        find.byKey(const ValueKey('directory-skeleton-0')),
        findsOneWidget,
      );
      first.complete(page(0));
      await load;
      await t.pump();
      expect(calls, [null]);
      expect(d.hits, hasLength(20));
      await t.tap(find.text('نور أحمد 1'));
      expect(opened, 'p1');
      Future<void> end() async {
        scroll.jumpTo(scroll.position.maxScrollExtent);
        await t.pump();
        await t.pump();
      }

      await end();
      await d.load();
      expect(calls, [null, 'p19']);
      expect(
        find.byKey(const ValueKey('directory-skeleton-20')),
        findsOneWidget,
      );
      expect(find.text('نور أحمد 19'), findsOneWidget);
      second.completeError(TimeoutException('test'));
      await t.pump();
      await t.pump();
      expect(d.hits, hasLength(20));
      await t.ensureVisible(find.byKey(const Key('directory-retry')));
      await t.pump();
      await t.tap(find.byKey(const Key('directory-retry')));
      await t.pump();
      await t.pump();
      expect(calls, [null, 'p19', 'p19']);
      expect(d.hits, hasLength(40));
      await end();
      expect(d.hits, hasLength(41));
      expect(d.more, isFalse);
      expect(calls.last, 'p39');
      await t.pumpWidget(const SizedBox());
    });
  }
}

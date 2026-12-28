// Explicit opt-in. No production DB, DNS, auth or external network.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/utils/js_compat.dart';
import 'package:dental_clinic_flutter/data/cloud/money_close_transport.dart';
import 'package:dental_clinic_flutter/data/cloud/supabase_transport.dart';
import 'package:dental_clinic_flutter/data/repositories/patient_search_repository.dart';
import 'package:dental_clinic_flutter/data/search/patient_search_session.dart';
import 'package:dental_clinic_flutter/features/finance/money_server_close.dart';
import 'package:dental_clinic_flutter/features/finance/treasury_overview.dart';
import 'package:dental_clinic_flutter/main.dart' show DentalApp;
import 'package:flutter/widgets.dart' show SizedBox, Key;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import '../../test/staff_test_session.dart' show staffAdminSession;
import '../../test/support/phase3_patient_fixture.dart';
import 'stability_local.dart' show n, results, timed, record, seed;

void main() {
  test('verified cached summaries only', () {
    final f = Phase3PatientFixture();
    addTearDown(f.dispose);
    const uid = Phase3PatientFixture.owner;
    final store = ProfitMonthStore(f.db, uid, 'all');
    final months = [
      for (int i = 1; i <= 12; i++) '2025-${i.toString().padLeft(2, '0')}',
    ];
    store.write({for (final m in months) m: _summary(m)}, DateTime.utc(2026));
    final session = TreasurySession(uid)
      ..overview = TreasuryOverview.parse(
        {
          'actor': uid,
          'tenant': uid,
          'month': months.first,
          'allScope': true,
          'version': 1,
          'clinics': {'A': 101},
          'clinicCash': 101,
          'clinicXfer': 0,
          'prosCash': 0,
          'prosXfer': 0,
          'analCash': 0,
          'analXfer': 0,
          'expCash': 0,
          'expXfer': 0,
        },
        uid,
        months.first,
      );
    for (int i = 0; i < n; i++) {
      timed('cachedTreasury', () {
        expect(session.overview!.clinic('A'), 1.01);
      });
      for (final k in [1, 12]) {
        timed('cachedProfit$k', () {
          for (final m in months.take(k)) {
            expect(
              store.read(m)!.rows.first.fields['report/grandTotal'],
              100000,
            );
          }
        });
      }
    }
    results();
  });
  testWidgets('new and retained providers, remembered local account', (
    t,
  ) async {
    final dir = Directory.systemTemp.createTempSync('phase4_boot_');
    addTearDown(() => dir.deleteSync(recursive: true));
    ProviderContainer create() => ProviderContainer(
      overrides: [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(dir.path),
      ],
    );
    final setup = create();
    final auth = setup.read(authServiceProvider);
    const email = 'test@example.invalid', password = 'synthetic12';
    await auth.register(email, password);
    await auth.login(email, password, remember: true);
    final repos = setup.read(reposProvider);
    repos.settings.set('app.config', {
      'centerName': 'مركز',
      'clinics': ['ع1'],
      'services': ['حشو'],
      'payments': ['كاش'],
    });
    repos.patients.upsertLocal({
      'id': 'p1',
      'name': 'أحمد',
      'patient_id': 'p1',
      'clinic_id': 'ع1',
    });
    repos.records.upsertLocal({
      'id': 'r1',
      'name': 'أحمد',
      'patient_name': 'أحمد',
      'clinic': 'ع1',
      'patient_id': 'p1',
      'payment': 'كاش',
      'service': 'حشو',
      'amount': 50,
      'date': getCurrentDate(),
    });
    setup.dispose();
    final retained = create();
    addTearDown(retained.dispose);
    for (final mode in ['cold', 'warm']) {
      for (int i = 0; i < n; i++) {
        final sw = Stopwatch()..start();
        final c = mode == 'cold' ? create() : retained;
        if (mode == 'cold' &&
            const bool.fromEnvironment('PROFILE_CLINIC_BOOT')) {
          // Opt-in breakdown. The outer timer includes both steps.
          timed('openDatabase', () => c.read(localDbProvider));
          timed('restoreAccount', () => c.read(authProvider));
        }
        await t.pumpWidget(
          UncontrolledProviderScope(container: c, child: const DentalApp()),
        );
        bool ready = false;
        final button = find.byKey(const Key('fab-add')).hitTestable();
        final data = find.textContaining('أحمد');
        for (int j = 0; j < 20; j++) {
          if (!ready && button.evaluate().isNotEmpty) {
            record('shell-$mode', sw);
            ready = true;
          }
          if (ready && data.evaluate().isNotEmpty) break;
          await t.pump(const Duration(milliseconds: 50));
        }
        record('content-$mode', sw);
        expect(button, findsOneWidget);
        expect(data, findsWidgets);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
        if (mode == 'cold') c.dispose();
        await t.pump();
      }
    }
    results();
  }, timeout: const Timeout(Duration(minutes: 5)));
  test('typed Arabic search with controlled mock HTTP', () async {
    final f = Phase3PatientFixture();
    addTearDown(f.dispose);
    seed(f);
    final repo = LocalPatientSearchRepository(f.repos);
    final body = utf8.encode(
      jsonEncode([
        for (int i = 0; i < 20; i++)
          {
            'id': 'remote$i',
            'name': 'أحمد $i',
            'clinic_id': 'A',
            'file_code': 'F$i',
            'sort_key': i.toString().padLeft(3, '0'),
            'bucket': 1,
          },
      ]),
    );
    for (final lag in [20, 350]) {
      int calls = 0, up = 0, down = 0, local = 0;
      final httpClient = MockClient((request) async {
        calls++;
        up += request.bodyBytes.length;
        await Future<void>.delayed(Duration(milliseconds: lag));
        down += body.length;
        return http.Response.bytes(body, 200);
      });
      final transport = SupabaseTransport(
        baseUrl: 'https://benchmark.invalid',
        anonKey: 'x',
        accessToken: () async => 'token',
        httpClient: httpClient,
      );
      for (int i = 0; i < n; i++) {
        final done = Completer<void>();
        final session = PatientSearchSession(
          transport: () => transport,
          isOnline: () => true,
          deferTypedLocal: true,
          localPageSearch: (q, after, limit) {
            local++;
            return repo.searchPage(q, after: after, limit: limit, clinic: 'A');
          },
        );
        session.addListener(() {
          if (!done.isCompleted &&
              session.query == 'احمد' &&
              !session.loadingFirstPage &&
              session.hits.isNotEmpty) {
            done.complete();
          }
        });
        final watch = Stopwatch()..start();
        for (final text in ['اح', 'احم', 'احمد']) {
          session.setQuery(text);
        }
        record('typing-$lag', watch);
        await done.future.timeout(const Duration(seconds: 6));
        record('search-$lag', watch);
        expect(session.failure, isNull);
        expect(session.hits, hasLength(20));
        session.dispose();
      }
      expect(calls, n);
      stdout.writeln(
        'P4 lag_ms=$lag n=$n local=$local requests=$calls body_up=$up body_down=$down',
      );
      httpClient.close();
    }
    results();
  }, timeout: const Timeout(Duration(minutes: 5)));
}

List<ClosedMonthRow> _summary(
  String month, {
  int grandCents = 100000,
  int docCents = 50000,
  int clinCents = 50000,
}) {
  return [
    ClosedMonthRow(
      clinicKey: '*',
      month: month,
      source: "closed",
      revision: 1,
      pendingReclose: false,
      doctorPct: 50,
      fields: {
        'report/recCount': 1,
        'report/recCash': grandCents,
        'report/recXfer': 0,
        'report/recTotal': grandCents,
        'report/recDoctor': docCents,
        'report/recClinic': clinCents,
        'report/prosCount': 0,
        'report/prosRevenue': 0,
        'report/prosLabCost': 0,
        'report/prosProfit': 0,
        'report/prosDoctor': 0,
        'report/prosClinic': 0,
        'report/doctorTotal': docCents,
        'report/clinicTotal': clinCents,
        'report/grandTotal': grandCents,
        'treasury/cash': grandCents,
        'treasury/xfer': 0,
        'treasury/prosDoc': 0,
        'treasury/prosPaid': 0,
        'treasury/grand': grandCents,
        'analyses/total': 0,
        'analyses/cash': 0,
        'analyses/transfer': 0,
        'archive/cash': grandCents,
        'archive/xfer': 0,
        'archive/prosDoc': 0,
        'archive/prosTotal': 0,
        'archive/total': grandCents,
        'archive/inMem': 1,
        'yt/cash': grandCents,
        'yt/xfer': 0,
        'yt/prosDoc': 0,
        'yt/prosCash': 0,
        'yt/prosXfer': 0,
        'yr/analyses': 0,
        'exp/total': 0,
      },
    ),
    ClosedMonthRow(
      clinicKey: 'c:ع1',
      month: month,
      source: "closed",
      revision: 1,
      pendingReclose: false,
      doctorPct: 50,
      fields: {
        'revenue': grandCents,
        'doctor': docCents,
        'clinicShare': clinCents,
        'lab': 0,
        'ord': 0,
      },
    ),
  ];
}

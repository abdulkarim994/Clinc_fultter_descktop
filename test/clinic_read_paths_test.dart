import 'dart:async';
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:dental_clinic_flutter/features/shell/app_shell.dart'
    show activeTabProvider;
import 'package:dental_clinic_flutter/features/desktop/desktop_shell.dart'
    show desktopTabProvider;
import 'package:dental_clinic_flutter/features/finance/finance_screen.dart'
    show financeRevProvider;
import 'package:dental_clinic_flutter/features/finance/treasury_overview.dart'
    show treasurySessionProvider;
import 'package:dental_clinic_flutter/features/patients/patient_profile_screen.dart'
    show PatientProfileScreen;
import 'package:dental_clinic_flutter/widgets/app_skeleton.dart';
import 'dart:convert';
import 'package:dental_clinic_flutter/features/shell/bootstrap_banner.dart';
import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/auth/auth_contracts.dart';
import 'package:dental_clinic_flutter/data/cloud/cloud_config.dart';
import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart';
import 'package:dental_clinic_flutter/data/cloud/money_close_transport.dart';
import 'package:dental_clinic_flutter/data/cloud/supabase_transport.dart';
import 'package:dental_clinic_flutter/features/desktop/screens/records_desktop.dart';
import 'package:dental_clinic_flutter/features/desktop/screens/treasury_desktop.dart';
import 'package:dental_clinic_flutter/features/finance/treasury_section.dart';
import 'package:dental_clinic_flutter/features/finance/treasury_read.dart';
import 'package:dental_clinic_flutter/features/patients/clinic_directory.dart';
import 'package:dental_clinic_flutter/features/patients/patients_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'support/phase3_patient_fixture.dart';
import 'staff_test_session.dart' show staffAdminSession;

const owner = Phase3PatientFixture.owner;

class _Owner extends AuthController {
  @override
  AuthState build() =>
      const SignedIn(AuthUser(uid: owner, email: 'test@example.invalid'));
}

class _Access extends MembershipController {
  @override
  MembershipState build() => const MembershipState(
    membership: Membership(
      tenantId: owner,
      role: 'owner',
      clinics: [],
      active: true,
      leaseDays: 1,
      lastRenewedAt: null,
      epoch: 1,
      isOwner: true,
    ),
  );
}

void main() {
  testWidgets(
    'background sync does not insert a banner above the home screen',
    (t) async {
      await t.pumpWidget(
        ProviderScope(
          overrides: [
            bootstrapProgressProvider.overrideWith(
              (ref) => (
                stage: 2,
                rows: 2100,
                pages: 6,
                monthsDone: 1,
                monthsTotal: 1,
                coreReady: true,
                done: false,
              ),
            ),
          ],
          child: const BootstrapBanner(),
        ),
      );
      expect(find.byKey(const Key('bootstrap-banner')), findsNothing);
    },
  );
  const cfg = CloudConfig(
    supabaseUrl: 'https://example.invalid',
    anonKey: 'test',
  );
  http.Response reply(Object body) => http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    200,
    headers: {'content-type': 'application/json'},
  );
  for (final desktop in [false, true]) {
    Future<ProviderContainer> mount(
      WidgetTester t,
      Phase3PatientFixture f,
      Widget child,
      MockClient mock,
    ) async {
      t.view.physicalSize = desktop
          ? const Size(1520, 944)
          : const Size(390, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final transport = SupabaseTransport(
        baseUrl: cfg.supabaseUrl,
        anonKey: cfg.anonKey,
        accessToken: () async => 'test',
        httpClient: mock,
      );
      final money = MoneyCloseTransport(
        baseUrl: cfg.supabaseUrl,
        anonKey: cfg.anonKey,
        accessToken: () async => 'test',
        httpClient: mock,
      );
      addTearDown(transport.close);
      addTearDown(money.close);
      final c = ProviderContainer(
        overrides: [
          dbDirProvider.overrideWithValue(f.directory.path),
          localDbProvider.overrideWithValue(f.db),
          authProvider.overrideWith(_Owner.new),
          membershipProvider.overrideWith(_Access.new),
          staffAdminSession(),
          clinicsProvider.overrideWithValue(['A']),
          moneyCloseTransportProvider.overrideWithValue(money),
          transportProvider.overrideWithValue(transport),
          cloudConfigProvider.overrideWithValue(cfg),
          selectedMonthProvider.overrideWith((ref) => '2024-02'),
        ],
      );
      addTearDown(c.dispose);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(home: Scaffold(body: child)),
        ),
      );
      await t.pump();
      return c;
    }

    testWidgets(
      'clinic starts at 20 despite only five cached files desktop=$desktop',
      (t) async {
        final f = Phase3PatientFixture();
        addTearDown(f.dispose);
        for (var i = 0; i < 5; i++) {
          f.db.execute(
            'INSERT INTO patients (id,name,owner_uid) VALUES (?,?,?)',
            ['p$i', 'ليلى $i', owner],
          );
          f.insert(
            'records',
            'r$i',
            {'patient_id': 'p$i', 'name': 'ليلى $i'},
            columns: {
              'date': '2024-02-02',
              'clinic': 'A',
              'patient_id': 'p$i',
              'patient_name': 'ليلى $i',
            },
          );
        }
        final calls = <String>[];
        final mock = MockClient((req) async {
          calls.add(req.url.pathSegments.last);
          final after = jsonDecode(req.body)['p_after_key'];
          final start = after == null ? 0 : 20;
          return reply([
            for (var i = start; i < start + 20; i++)
              {
                'patient_key': 'p$i',
                'name': 'ليلى $i',
                'clinic_ids': ['A'],
                'registered': i < 5,
                'last_activity': '2024-02-02',
              },
          ]);
        });
        final c = await mount(
          t,
          f,
          desktop
              ? const DesktopRecordsScreen()
              : const ClinicPatientsScreen(clinicName: 'A'),
          mock,
        );
        if (desktop) {
          await t.tap(find.byKey(const Key('dr-clinic-card-A')));
        }
        await t.pumpAndSettle();
        expect(calls, ['list_patients_page']);
        final list = t.widget<ClinicDirectoryList>(
          find.byType(ClinicDirectoryList),
        );
        expect(list.directory.hits, hasLength(20));
        list.controller.jumpTo(list.controller.position.maxScrollExtent);
        await t.pumpAndSettle();
        expect(list.directory.hits, hasLength(40));
        expect(calls, ['list_patients_page', 'list_patients_page']);
        c.read(onlineProvider.notifier).state = false;
        await t.pumpAndSettle();
        final stillVisible = t.widget<ClinicDirectoryList>(
          find.byType(ClinicDirectoryList),
        );
        expect(stillVisible.directory, same(list.directory));
        expect(stillVisible.directory.hits, hasLength(40));
        expect(find.byType(AppSkeleton), findsNothing);
        list.controller.jumpTo(0);
        await t.pumpAndSettle();
        expect(find.text('ليلى 0'), findsWidgets);
        expect(calls, hasLength(2));
        expect(f.repos.patients.getAll(), hasLength(5));
        expect(f.repos.records.getAll(), hasLength(5));
        await t.pumpWidget(const SizedBox());
      },
    );
    for (final inside in [true, false]) {
      testWidgets(
        'leaving records cancels pending text inside=$inside desktop=$desktop',
        (t) async {
          final f = Phase3PatientFixture();
          addTearDown(f.dispose);
          final c = await mount(
            t,
            f,
            desktop
                ? const DesktopRecordsScreen()
                : inside
                ? const ClinicPatientsScreen(clinicName: 'A')
                : const PatientsTab(),
            MockClient((_) async => reply([])),
          );
          final tab = desktop ? desktopTabProvider : activeTabProvider;
          c.read(tab.notifier).state = 'clinics';
          if (desktop && inside) {
            await t.tap(find.byKey(const Key('dr-clinic-card-A')));
          }
          await t.pumpAndSettle();
          final field = find.byKey(
            Key(
              desktop
                  ? 'dr-patient-search'
                  : inside
                  ? 'cp-search'
                  : 'patient-search',
            ),
          );
          await t.enterText(field, 'سمر');
          await t.pump(const Duration(milliseconds: 70));
          c.read(tab.notifier).state = 'home';
          await t.pump(const Duration(milliseconds: 500));
          c.read(tab.notifier).state = 'clinics';
          await t.pumpAndSettle();
          expect(t.widget<TextField>(field).controller!.text, isEmpty);
          expect(c.read(patientSearchProvider), isEmpty);
          await t.pumpWidget(const SizedBox());
        },
      );
    }
    testWidgets(
      'unlinked visits appear automatically without a contradictory empty state desktop=$desktop',
      (t) async {
        final f = Phase3PatientFixture();
        addTearDown(f.dispose);
        f.insert(
          'records',
          'visit-01',
          {'name': 'ليلى سليم', 'clinic': 'A', 'service': 'زيارة'},
          columns: {
            'patient_name': 'ليلى سليم',
            'patient_id': null,
            'clinic': 'A',
            'date': '2024-01-01',
          },
        );
        await mount(
          t,
          f,
          desktop ? const DesktopRecordsScreen() : const PatientsTab(),
          MockClient((_) async => reply([])),
        );
        await t.pumpAndSettle();
        final field = find.byKey(
          Key(desktop ? 'dr-patient-search' : 'patient-search'),
        );
        await t.enterText(field, 'ليلى');
        await t.pump();
        await t.pump(const Duration(milliseconds: 400));
        await t.pumpAndSettle();
        expect(
          find.byKey(const Key('legacy-history-records-visit-01')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('search-no-results')), findsNothing);
        expect(find.textContaining('البحث أيضاً في الزيارات'), findsNothing);
        await t.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'remote registered card opens the ordinary profile by id desktop=$desktop',
      (t) async {
        final f = Phase3PatientFixture();
        addTearDown(f.dispose);
        final calls = <String>[];
        final mock = MockClient((req) async {
          final api = req.url.pathSegments.last;
          calls.add(api);
          if (api == 'list_patients_page') {
            return reply([
              {
                'patient_key': 'remote1',
                'name': 'ليلى',
                'registered': true,
                'clinic_ids': ['A'],
                'last_activity': '2024-02-02',
                'file_code': 'H100',
              },
            ]);
          }
          if (api == 'clinic_registry_match') {
            expect(jsonDecode(req.body)['p_id'], 'remote1');
            return reply([
              {
                'id': 'remote1',
                'entity': 'patients',
                'clinic_id': 'A',
                'user_id': owner,
                'payload': {
                  'id': 'remote1',
                  'name': 'ليلى',
                  'file_code': 'H100',
                  'phone': '0912345678',
                  'clinic': 'A',
                },
                'server_seq': 1,
                'txid': 1,
                '_deleted': false,
                '_hlc': '1670010000000:0:test',
              },
            ]);
          }
          return reply({'has_more': false, 'rows': []});
        });
        await mount(
          t,
          f,
          desktop
              ? const DesktopRecordsScreen()
              : const ClinicPatientsScreen(clinicName: 'A'),
          mock,
        );
        if (desktop) await t.tap(find.byKey(const Key('dr-clinic-card-A')));
        await t.pumpAndSettle();
        expect(calls, ['list_patients_page']);
        expect(f.repos.patients.getAll(), isEmpty);
        await t.tap(find.text('ليلى').first);
        await t.pumpAndSettle();
        expect(calls.where((a) => a == 'clinic_registry_match'), hasLength(1));
        expect(find.text('فتح الملف الكامل للتعديل'), findsNothing);
        expect(find.byType(PatientProfileScreen), findsOneWidget);
        expect(f.repos.patients.getById('remote1'), isNotNull);
        expect(f.db.query('SELECT id FROM patients WHERE _dirty=1'), isEmpty);
        await t.pumpWidget(const SizedBox());
      },
    );
    testWidgets(
      'current treasury starts from scoped device rows desktop=$desktop',
      (t) async {
        final f = Phase3PatientFixture();
        addTearDown(f.dispose);
        final now = DateTime.now();
        final month = '${now.year}-${now.month.toString().padLeft(2, '0')}';
        f.insert(
          'records',
          'now',
          {'payment': 'كاش', 'name': 'بيان حالي'},
          columns: {'date': '$month-01', 'amount': 27, 'clinic': 'A'},
        );
        f.insert(
          'records',
          'old',
          {'payment': 'كاش', 'name': 'بيان قديم'},
          columns: {'date': '2019-04-01', 'amount': 31, 'clinic': 'A'},
        );
        var calls = 0;
        final c = await mount(
          t,
          f,
          Consumer(
            builder: (_, ref, child) {
              final selected = ref.watch(selectedMonthProvider);
              if (selected != month) return const SizedBox();
              return desktop
                  ? const DesktopTreasuryScreen()
                  : const TreasurySection();
            },
          ),
          MockClient((req) async {
            calls++;
            return http.Response('', 500);
          }),
        );
        c.read(selectedMonthProvider.notifier).state = month;
        await t.pumpAndSettle();
        expect(find.byKey(const Key('tr2-row-A')), findsOneWidget);
        await t.tap(find.byKey(const Key('tr2-row-A')));
        await t.pumpAndSettle();
        expect(find.textContaining('بيان حالي'), findsWidgets);
        expect(find.textContaining('بيان قديم'), findsNothing);
        expect(calls, 0);
        await t.pumpWidget(const SizedBox());
      },
    );
    testWidgets(
      'only summary until a ledger is opened, no history writes desktop=$desktop',
      (t) async {
        final f = Phase3PatientFixture();
        addTearDown(f.dispose);
        final calls = <String>[];
        final refresh = Completer<void>();
        final mock = MockClient((req) async {
          final name = req.url.pathSegments.last;
          calls.add(name);
          if (calls.length > 2) await refresh.future;
          if (name == 'treasury_month_summary') {
            return reply({
              'month': '2024-02',
              'actor': owner,
              'tenant': owner,
              'version': 1,
              'allScope': true,
              'clinicCash': 2100,
              'clinicXfer': 0,
              'prosCash': 0,
              'prosXfer': 0,
              'analCash': 0,
              'analXfer': 0,
              'expCash': 0,
              'expXfer': 0,
              'clinics': {'A': 2100},
            });
          }
          return reply({
            'month': '2024-02',
            'actor': owner,
            'section': 'c:A',
            'debts': [],
            'origins': [],
            'rows': [
              {
                'id': 'id1',
                'entity': 'records',
                'data': {
                  'name': 'نموذج مؤقت',
                  'date': '2024-02-05',
                  'amount': 21,
                  'payment': 'كاش',
                  'clinic': 'A',
                },
              },
            ],
          });
        });
        final c = await mount(
          t,
          f,
          desktop ? const DesktopTreasuryScreen() : const TreasurySection(),
          mock,
        );
        await t.pumpAndSettle();
        expect(calls, ['treasury_month_summary']);
        await t.tap(find.byKey(const Key('tr2-row-A')));
        await t.pumpAndSettle();
        expect(calls, ['treasury_month_summary', 'treasury_detail_page']);
        void stillReading() {
          expect(find.textContaining('نموذج مؤقت'), findsWidgets);
          expect(find.byType(AppSkeleton), findsNothing);
        }

        stillReading();
        if (desktop) {
          final pos = t.getCenter(find.textContaining('نموذج مؤقت').first);
          await t.sendEventToBinding(
            PointerScrollEvent(position: pos, scrollDelta: const Offset(0, 90)),
          );
          await t.pump();
          stillReading();
          expect(calls, hasLength(2));
        }
        c.read(financeRevProvider.notifier).state++;
        await t.pump();
        await t.pump(const Duration(milliseconds: 500));
        expect(calls.length, greaterThan(2));
        stillReading();
        c.read(onlineProvider.notifier).state = false;
        await t.pump();
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        await t.pump();
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await t.pump(const Duration(milliseconds: 100));
        stillReading();
        c.read(onlineProvider.notifier).state = true;
        await t.pump();
        stillReading();
        refresh.complete();
        await t.pumpAndSettle();
        stillReading();
        expect(f.repos.records.getAll(), isEmpty);
        expect(f.repos.patients.getAll(), isEmpty);
        c.read(membershipProvider.notifier).markRevoked();
        await t.pumpAndSettle();
        expect(find.textContaining('نموذج مؤقت'), findsNothing);
        // Leave the pane while the application's ProviderScope stays alive.
        await t.pumpWidget(
          UncontrolledProviderScope(container: c, child: const SizedBox()),
        );
        await t.pump(const Duration(milliseconds: 10));
        expect(c.allProviders(family: treasuryDetailProvider), isEmpty);
        await t.pump();
        expect(c.allProviders(family: treasurySessionProvider), isEmpty);
      },
    );
  }
}

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/engine.dart'
    show PatientHistoryOutcome;
import 'package:dental_clinic_flutter/features/patients/patient_profile_reads.dart';
import 'package:dental_clinic_flutter/features/patients/patient_profile_screen.dart';
import 'package:dental_clinic_flutter/features/print/print_service.dart'
    show pdfFontsProvider, printOrSharePdf;
import 'package:dental_clinic_flutter/features/print/reports.dart'
    show PdfFonts;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart' show ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';

import 'support/phase3_patient_fixture.dart';

class _ObservedReads extends PatientReadRepository {
  _ObservedReads(super.db);
  int summaries = 0;

  @override
  PatientProfileSummary readProfileSummary(PatientReadScope scope) {
    summaries++;
    return super.readProfileSummary(scope);
  }
}

class _ObservedRepos extends Repositories {
  _ObservedRepos(super.db);

  late final _ObservedReads _observedReads = _ObservedReads(db);

  @override
  _ObservedReads get patientReads => _observedReads;
}

class _ReposSwitch extends ChangeNotifier {
  _ReposSwitch(this.value);
  Repositories value;
  void replace(Repositories next) {
    value = next;
    notifyListeners();
  }
}

final _switchProvider = ChangeNotifierProvider<_ReposSwitch>(
  (ref) => throw StateError('Override the test repository switch'),
);

PdfFonts _fonts() {
  ByteData load(String path) =>
      ByteData.sublistView(File(path).readAsBytesSync());
  return PdfFonts(
    regular: load('assets/fonts/Cairo-Regular.ttf'),
    bold: load('assets/fonts/Cairo-Bold.ttf'),
    fallback: load('assets/fonts/Amiri-Regular.ttf'),
  );
}

void main() {
  late Phase3PatientFixture fixture;
  late _ObservedRepos repos;
  late ProviderContainer container;
  late _ReposSwitch switcher;
  late Completer<PatientHistoryOutcome> history;
  late Completer<void> pdfReady;
  late Completer<void> releasePdf;
  late int exports;
  late int printedRows;
  late int historyCalls;
  Completer<PdfFonts>? suspendedFonts;
  Completer<void>? fontsRequested;
  var useRealExporter = false;
  PatientProfileVisitSessionFactory? visitFactory;

  setUp(() {
    fixture = Phase3PatientFixture();
    fixture.repos.patients.upsert({
      'id': 'synthetic-target',
      'name': Phase3PatientFixture.name,
      'clinic_id': Phase3PatientFixture.clinic,
    });
    repos = _ObservedRepos(fixture.db);
    switcher = _ReposSwitch(repos);
    history = Completer<PatientHistoryOutcome>();
    pdfReady = Completer<void>();
    releasePdf = Completer<void>();
    exports = 0;
    printedRows = 0;
    historyCalls = 0;
    visitFactory = null;
    suspendedFonts = null;
    fontsRequested = null;
    useRealExporter = false;
    container = ProviderContainer(
      overrides: [
        dbDirProvider.overrideWithValue(fixture.directory.path),
        _switchProvider.overrideWith((ref) => switcher),
        reposProvider.overrideWith((ref) => ref.watch(_switchProvider).value),
        localDbProvider.overrideWith(
          (ref) => ref.watch(_switchProvider).value.db,
        ),
        patientProfileHistoryFetcherProvider.overrideWithValue((_, _) {
          historyCalls++;
          return history.future;
        }),
        patientProfileVisitSessionFactoryProvider.overrideWithValue(
          (repos, scope) =>
              visitFactory?.call(repos, scope) ??
              PatientVisitPageSession(PatientProfileReads(repos), scope),
        ),
        pdfFontsProvider.overrideWith((ref) {
          fontsRequested?.complete();
          return suspendedFonts?.future ?? Future.value(_fonts());
        }),
        patientProfilePdfReadyHookProvider.overrideWithValue((count) {
          printedRows = count;
          if (useRealExporter) return Future<void>.value();
          pdfReady.complete();
          return releasePdf.future;
        }),
        patientProfilePdfExporterProvider.overrideWithValue(({
          required bytes,
          required filename,
          required patientName,
          required context,
        }) async {
          expect(bytes.length, greaterThan(1000));
          exports++;
          if (useRealExporter) {
            return printOrSharePdf(
              fixture.directory.path,
              bytes,
              filename,
              auditDb: switcher.value.db,
              auditEntity: 'patients',
              auditId: patientName,
              context: context,
            );
          }
          return '';
        }),
      ],
    );
  });

  tearDown(() {
    container.dispose();
    fixture.dispose();
  });

  void seedVisits(int count) {
    for (var i = 0; i < count; i++) {
      fixture.insert('records', 'corrective-$i', {
        'id': 'corrective-$i',
        'name': Phase3PatientFixture.name,
        'patient_id': 'synthetic-target',
        'clinic': Phase3PatientFixture.clinic,
        'date': '2026-12-05',
        'amount': i + 1,
        'service': 'Corrective visit $i',
      });
    }
  }

  Future<void> mount(
    WidgetTester tester, {
    bool autoPrint = false,
    String patientId = 'synthetic-target',
  }) async {
    tester.view.physicalSize = const Size(1100, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // Embedded hosting deliberately has no MembershipLockGate/route-pop safety.
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Row(
            children: [
              Expanded(
                child: PatientProfileScreen(
                  patientName: Phase3PatientFixture.name,
                  patientId: patientId,
                  clinic: Phase3PatientFixture.clinic,
                  autoPrint: autoPrint,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  Future<void> finishPdf(WidgetTester tester) async {
    await tester.runAsync(() async {
      releasePdf.complete();
      await Future<void>(() {});
    });
    await tester.pump();
    await tester.pump();
  }

  Future<void> openHistoryAction(WidgetTester tester) async {
    expect(find.textContaining('المعروض محلي'), findsNothing);
    expect(find.byKey(const Key('pp-history-limited')), findsNothing);
    await tester.tap(find.byKey(const Key('pp-actions')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('تحديث الزيارات من السحابة'), findsOneWidget);
  }

  testWidgets('empty local history waits for confirmation and supports a real retry', (
    tester,
  ) async {
    await mount(tester);
    expect(historyCalls, 1);
    expect(find.byKey(const Key('pp-visits-loading')), findsOneWidget);
    expect(find.text('السجلات (0)'), findsNothing);
    expect(find.byKey(const Key('pp-visits-empty')), findsNothing);
    await tester.runAsync(() async {
      history.complete(const PatientHistoryOutcome(merged: 0, ok: false, capped: false));
      await history.future;
    });
    await tester.pump();
    await tester.pump();
    expect(find.text('لا توجد زيارات محفوظة على هذا الجهاز'), findsOneWidget);
    history = Completer<PatientHistoryOutcome>();
    await openHistoryAction(tester);
    await tester.tap(find.byKey(const Key('pp-history-limited')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(historyCalls, 2);
    expect(find.byKey(const Key('pp-visits-loading')), findsOneWidget);
    expect(find.byKey(const Key('pp-visits-empty')), findsNothing);
    await tester.runAsync(() async {
      history.complete(const PatientHistoryOutcome(merged: 0, ok: true, capped: false));
      await history.future;
    });
    await tester.pump();
    await tester.pump();
    expect(find.text('لا سجلات بعد'), findsOneWidget);
    expect(find.byKey(const Key('pp-history-limited')), findsNothing);
  });

  for (final capped in [true, false]) {
    testWidgets(
      'actual screen retains ${capped ? 'capped' : 'offline'} outcome after audit revision',
      (tester) async {
        seedVisits(1);
        final revision = repos.patientReads.revision;
        await mount(tester);
        expect(
          fixture.db.query(
            "SELECT id FROM audit_events WHERE action = 'view.patient'",
          ),
          hasLength(1),
          reason: 'exercise the actual post-frame audit write',
        );
        expect(repos.patientReads.revision, isNot(revision));
        expect(historyCalls, 1);
        fixture.db.execute(
          "INSERT INTO sync_meta (key,value) VALUES ('history.test.completed','1')",
        );
        await tester.runAsync(() async {
          history.complete(
            PatientHistoryOutcome(merged: 0, ok: capped, capped: capped),
          );
          await history.future;
        });
        await tester.pump();
        await tester.pump();
        await openHistoryAction(tester);
        expect(
          repos.patientReads.summaries,
          0,
          reason: 'history-only recovery must not invoke the rejected summary',
        );
      },
    );
  }

  testWidgets(
    'actual screen exposes missing context and retries without legacy labels',
    (tester) async {
      fixture.insert('debts', 'context-debt', {
        'id': 'context-debt',
        'name': Phase3PatientFixture.name,
        'clinic': Phase3PatientFixture.clinic,
        'service': 'Original debt service',
        'total': 100,
        'paidAmount': 10,
        'remaining': 90,
        'installments': [
          {'recordId': 'context-payment', 'amount': 10},
        ],
      });
      fixture.insert('records', 'context-payment', {
        'id': 'context-payment',
        'name': Phase3PatientFixture.name,
        'clinic': Phase3PatientFixture.clinic,
        'date': '2026-12-05',
        'isDebtPayment': 1,
        'debtId': 'context-debt',
        'amount': 10,
        'service': 'دفعة دين',
      });
      var attempts = 0;
      visitFactory = (repos, scope) {
        final reads = PatientProfileReads(repos);
        return PatientVisitPageSession(
          reads,
          scope,
          readContexts: (scope, keys) async {
            attempts++;
            if (attempts == 1) throw StateError('bounded context unavailable');
            return reads.readVisitContexts(scope, keys);
          },
        );
      };
      await mount(tester);
      await tester.scrollUntilVisible(
        find.byKey(const Key('pp-visits-context-error')),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byKey(const Key('pp-visits-context-error')), findsOneWidget);
      // The visible page must not reconstruct a successful installment label
      // from the legacy full tables while its own context is unavailable.
      expect(find.byKey(const Key('rr-inst-0')), findsNothing);
      expect(
        find.byKey(const Key('pp-visit-context-unavailable')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('pp-visit-context-retry')));
      await tester.pump();
      await tester.pump();
      expect(attempts, 2);
      expect(find.byKey(const Key('pp-visits-context-error')), findsNothing);
      expect(
        find.byKey(const Key('pp-visit-context-unavailable')),
        findsNothing,
      );
      expect(find.text(' | دفعة 1'), findsOneWidget);
    },
  );

  testWidgets('ambiguous name-only legacy identity is explicitly unavailable', (
    tester,
  ) async {
    seedVisits(1);
    fixture.repos.patients.upsert({
      'id': 'same-name-second',
      'name': Phase3PatientFixture.name,
      'clinic_id': Phase3PatientFixture.clinic,
    });
    await mount(tester, patientId: '');
    await tester.scrollUntilVisible(
      find.byKey(const Key('pp-visit-unavailable')),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.byKey(const Key('pp-visit-unavailable')), findsOneWidget);
    expect(find.text('Corrective visit 0'), findsNothing);
    expect(historyCalls, 0);
  });

  for (final hide in [false,true]) {
    testWidgets('patient menu PDF hideRemaining=$hide survives background writes', (tester) async {
      seedVisits(41);
      await mount(tester);
      await tester.tap(find.byKey(const Key('pp-actions')));
      await tester.pumpAndSettle();
      final option=find.byKey(Key(hide?'pp-act-print-nodebt':'pp-act-print'));
      await tester.ensureVisible(option);
      await tester.tap(option);
      await tester.pump();
      await tester.runAsync(() => pdfReady.future.timeout(const Duration(seconds:20)));
      expect(printedRows,41);
      fixture.db.execute("INSERT INTO sync_meta(key,value) VALUES ('test.receipt','1')");
      await finishPdf(tester);
      expect(exports,1);
      await tester.pumpAndSettle();
    });
  }
  testWidgets('changed patient transactions cancel a prepared PDF', (tester) async {
    seedVisits(1);
    await mount(tester,autoPrint:true);
    await tester.runAsync(() => pdfReady.future.timeout(const Duration(seconds:20)));
    fixture.insert('records','added-after',{'id':'added-after','patient_id':'synthetic-target',
        'name':Phase3PatientFixture.name,'clinic':Phase3PatientFixture.clinic,'amount':77,'date':'2026-12-31'});
    await finishPdf(tester);
    expect(exports,0);
  });

  testWidgets('actual 41-row print remains complete with only 20 displayed', (
    tester,
  ) async {
    seedVisits(41);
    await mount(tester, autoPrint: true);
    expect(find.text('المحمّل: 20'), findsOneWidget);
    await tester.runAsync(() => pdfReady.future);
    expect(printedRows, 41);
    await finishPdf(tester);
    expect(exports, 1);
    expect(repos.patientReads.summaries, 0);
  });

  testWidgets(
    'embedded suspended real PDF rejects equal-revision repository replacement',
    (tester) async {
      seedVisits(1);
      final replacement = Phase3PatientFixture();
      addTearDown(replacement.dispose);
      replacement.repos.patients.upsert({
        'id': 'synthetic-target',
        'name': Phase3PatientFixture.name,
        'clinic_id': Phase3PatientFixture.clinic,
      });
      replacement.insert('records', 'replacement-row', {
        'id': 'replacement-row',
        'name': Phase3PatientFixture.name,
        'clinic': Phase3PatientFixture.clinic,
        'date': '2026-12-05',
        'amount': 10,
        'service': 'Replacement visit',
      });
      // Match the originating screen's one post-frame audit insertion.
      replacement.db.execute(
        "INSERT INTO sync_meta (key,value) VALUES ('test.revision','1')",
      );
      await mount(tester, autoPrint: true);
      await tester.runAsync(() => pdfReady.future);
      expect(
        repos.patientReads.revision,
        replacement.repos.patientReads.revision,
      );
      expect(exports, 0);
      switcher.replace(replacement.repos);
      await tester.pump();
      await tester.pump();
      await finishPdf(tester);
      expect(
        find.byType(PatientProfileScreen),
        findsOneWidget,
        reason: 'embedded screen remains mounted without a route-pop guard',
      );
      expect(
        exports,
        0,
        reason: 'originating database must not export after replacement',
      );
    },
  );

  testWidgets('embedded suspended real PDF rejects membership revocation', (
    tester,
  ) async {
    seedVisits(1);
    await mount(tester, autoPrint: true);
    await tester.runAsync(() => pdfReady.future);
    fixture.db.execute(
      "INSERT OR REPLACE INTO sync_meta (key,value) VALUES ('membership.revoked','1')",
    );
    // Deliberately do not rebuild or unmount the embedded screen.
    await finishPdf(tester);
    expect(find.byType(PatientProfileScreen), findsOneWidget);
    expect(
      exports,
      0,
      reason: 'fresh membership validation is required at export',
    );
  });

  for (final transition in ['unchanged', 'repository', 'membership']) {
    testWidgets(
      'real font-stage desktop export audit control: $transition',
      (tester) async {
        useRealExporter = true;
        suspendedFonts = Completer<PdfFonts>();
        fontsRequested = Completer<void>();
        seedVisits(1);
        Phase3PatientFixture? replacement;
        if (transition == 'repository') {
          replacement = Phase3PatientFixture();
          addTearDown(replacement.dispose);
          replacement.repos.patients.upsert({
            'id': 'synthetic-target',
            'name': Phase3PatientFixture.name,
            'clinic_id': Phase3PatientFixture.clinic,
          });
          replacement.insert('records', 'other-db-row', {
            'id': 'other-db-row',
            'name': Phase3PatientFixture.name,
            'clinic': Phase3PatientFixture.clinic,
            'date': '2026-12-05',
            'amount': 10,
            'service': 'Other database visit',
          });
          replacement.db.execute(
            "INSERT INTO sync_meta (key,value) VALUES ('test.revision','1')",
          );
        }
        await mount(tester, autoPrint: true);
        // autoPrint is registered after the real view audit callback. Its
        // originating snapshot therefore includes that audit, without bypass.
        expect(fontsRequested!.isCompleted, isTrue);
        expect(
          fixture.db.query(
            "SELECT id FROM audit_events WHERE action = 'view.patient'",
          ),
          hasLength(1),
        );
        if (replacement != null) {
          expect(
            repos.patientReads.revision,
            replacement.repos.patientReads.revision,
          );
          switcher.replace(replacement.repos);
          await tester.pump();
          await tester.pump();
        } else if (transition == 'membership') {
          fixture.db.execute(
            "INSERT OR REPLACE INTO sync_meta (key,value) VALUES ('membership.revoked','1')",
          );
        }
        await tester.runAsync(() async {
          suspendedFonts!.complete(_fonts());
          await suspendedFonts!.future;
          await Future<void>(() {});
        });
        await tester.pump();
        await tester.pump();
        expect(find.byType(PatientProfileScreen), findsOneWidget);
        final originExports = fixture.db.query(
          "SELECT id FROM audit_events WHERE action = 'export.pdf'",
        );
        if (transition == 'unchanged') {
          expect(exports, 1);
          expect(originExports, hasLength(1));
          expect(find.byKey(const Key('pdf-preview-dialog')), findsOneWidget);
          Navigator.of(
            tester.element(find.byKey(const Key('pdf-preview-dialog'))),
          ).pop();
          await tester.pump();
        } else {
          expect(exports, 0);
          expect(originExports, isEmpty);
          expect(find.byKey(const Key('pdf-preview-dialog')), findsNothing);
          if (replacement != null) {
            expect(
              replacement.db.query(
                "SELECT id FROM audit_events WHERE action = 'export.pdf'",
              ),
              isEmpty,
            );
          }
          expect(
            Directory('${fixture.directory.path}/exports').existsSync(),
            isFalse,
          );
        }
      },
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
    );
  }

  testWidgets('name-only unique allowed registry keeps bounded visits', (
    tester,
  ) async {
    seedVisits(1);
    await mount(tester, patientId: '');
    expect(find.text('المحمّل: 1'), findsOneWidget);
    expect(find.byKey(const Key('pp-visit-unavailable')), findsNothing);
    expect(historyCalls, 1);
  });

  for (final missing in ['registry', 'owner']) {
    testWidgets(
      'legacy $missing absence provides actionable unavailable state',
      (tester) async {
        seedVisits(1);
        if (missing == 'registry') {
          fixture.db.execute('DELETE FROM patients');
        } else {
          fixture.db.setOwnerUid(null);
        }
        await mount(tester, patientId: '');
        expect(
          find.byKey(const Key('pp-profile-identity-unavailable')),
          findsOneWidget,
        );
        expect(
          find.textContaining('سجّل الدخول للحساب الصحيح'),
          findsOneWidget,
        );
        expect(historyCalls, 0);
      },
    );
  }

  testWidgets('history ownership rebind rejects old database completion', (
    tester,
  ) async {
    seedVisits(1);
    final oldHistory = history;
    await mount(tester);
    final replacement = Phase3PatientFixture();
    addTearDown(replacement.dispose);
    replacement.repos.patients.upsert({
      'id': 'synthetic-target',
      'name': Phase3PatientFixture.name,
      'clinic_id': Phase3PatientFixture.clinic,
    });
    history = Completer<PatientHistoryOutcome>();
    switcher.replace(replacement.repos);
    await tester.pump();
    await tester.pump();
    expect(historyCalls, 2);
    await tester.runAsync(() async {
      oldHistory.complete(
        const PatientHistoryOutcome(merged: 0, ok: true, capped: true),
      );
      await oldHistory.future;
    });
    await tester.pump();
    expect(find.byKey(const Key('pp-history-limited')), findsNothing);
    await tester.runAsync(() async {
      history.complete(
        const PatientHistoryOutcome(merged: 0, ok: false, capped: false),
      );
      await history.future;
    });
    await tester.pump();
    await openHistoryAction(tester);
  });
}

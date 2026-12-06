import 'dart:async';
import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/features/patients/patient_registry_open.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

JMap visit(String id, String pid, String phone, {num amount = 100}) => {
  'id': id,
  'patient_id': pid,
  'name': 'سالم محمود',
  'clinic': 'A',
  'phone': phone,
  'amount': amount,
  'date': '2026-12-06',
};

JMap holder(String id, String phone, String code) => {
  'id': id,
  'name': 'سالم محمود',
  'phone': phone,
  'file_code': code,
};

void main() {
  group('exact file-code association without financial regrouping', () {
    for (final collectEntries in [true, false]) {
      test('only P1 code A holder, entries=$collectEntries', () {
        final rows = [visit('r1', 'P1', '0911'), visit('r2', 'P2', '0922')];
        final before = rows.map((r) => Map.of(r)).toList();
        final map = buildPatientMap(
          rows,
          [],
          [],
          collectEntries: collectEntries,
        );
        final out = fileCodeSearchResults([
          holder('P1', '0911', '150AB'),
        ], patientMap: map);
        expect(out.map((r) => r.agg.identity), ['p:911']);
        expect(out.map((r) => r.patientId), ['P1']);
        expect(out.single.fileCode, '150AB');
        expect(out.single.agg.total, 100);
        expect(rows, before);
      });
    }

    test('colliding codes retain both exact holders, not namesakes', () {
      final map = buildPatientMap(
        [
          visit('r1', 'P1', '0911'),
          visit('r2', 'P2', '0922'),
          visit('r3', 'P3', '0933'),
        ],
        [],
        [],
        collectEntries: false,
      );
      final out = fileCodeSearchResults([
        holder('P2', '0922', '150AB'),
        holder('P1', '0911', '150AB'),
        holder('P1', '0911', '150AB'),
      ], patientMap: map);
      expect(out.map((r) => r.agg.identity).toSet(), {'p:911', 'p:922'});
      expect(out.length, 2);
      expect(out.map((r) => r.patientId), ['P1', 'P2']);
    });

    for (final phone in ['', '0911']) {
      test('same phone "$phone" mixed PIDs never guess an aggregate', () {
        final map = buildPatientMap(
          [visit('r1', 'P1', phone), visit('r2', 'P2', phone)],
          [],
          [],
          collectEntries: false,
        );
        expect(map.length, 1, reason: 'financial grouping must not change');
        expect(map.values.single.total, 200);
        expect(
          fileCodeSearchResults([
            holder('P1', phone, '150AB'),
          ], patientMap: map),
          isEmpty,
        );
      });
    }

    test('a name without PID or phone is not code ownership evidence', () {
      final map = {'legacy': PatientAgg('سالم محمود', 'A')};
      expect(
        fileCodeSearchResults([holder('P1', '', '150AB')], patientMap: map),
        isEmpty,
      );
      expect(
        fileCodeSearchResults([
          {'name': 'سالم محمود', 'file_code': '150AB'},
        ], patientMap: map),
        isEmpty,
      );
    });

    test('exact PID works without a phone; a conflicting PID does not', () {
      final map = buildPatientMap([visit('r1', 'P1', '')], [], []);
      expect(
        fileCodeSearchResults([
          holder('P1', '', '150AB'),
        ], patientMap: map).single.agg,
        same(map.values.single),
      );
      expect(
        fileCodeSearchResults([holder('P2', '', '260CD')], patientMap: map),
        isEmpty,
      );
    });

    test('canonical primary or secondary phone alone is not PID proof', () {
      final map = buildPatientMap(
        [visit('r1', '', '٠٩١١'), visit('r2', '', '0922')],
        [],
        [],
        collectEntries: false,
      );
      expect(
        fileCodeSearchResults([
          holder('P1', '+218 911', '150AB'),
        ], patientMap: map),
        isEmpty,
        reason: 'canonical phone equality is not authoritative registry proof',
      );
      expect(
        fileCodeSearchResults([
          holder('P1', '0911', '150AB'),
          holder('P2', '٠٩١١', '150AB'),
        ], patientMap: map),
        isEmpty,
        reason: 'shared legacy phone is ambiguous',
      );
      expect(
        fileCodeSearchResults([
          holder('P1', '0933', '150AB')..['phone2'] = '0911',
        ], patientMap: map),
        isEmpty,
        reason: 'secondary phone is not identity',
      );
    });

    test('filtered code rows cannot prove legacy phone uniqueness', () {
      final fullRegistryFixture = [
        holder('P1', '0911', '150AB'),
        holder('P2', '+218 ٩١١', '260CD'),
      ];
      expect(fullRegistryFixture.map((r) => r['id']), ['P1', 'P2']);
      expect(
        rowIdentityPhone(fullRegistryFixture[0]),
        rowIdentityPhone(fullRegistryFixture[1]),
      );
      final filteredRows = fullRegistryFixture
          .where((r) => r['file_code'] == '150AB')
          .toList();
      expect(filteredRows.map((r) => r['id']), ['P1']);
      final map = buildPatientMap(
        [
          visit('legacy-shared-phone', '', '٠٩١١'),
          visit('other-phone', '', '0922'),
        ],
        [],
        [],
        collectEntries: false,
      );
      final legacy = map.values.singleWhere((a) => a.identity == 'p:911');
      final before = (legacy.total, legacy.visitCount, legacy.identity);

      expect(
        fileCodeSearchResults(filteredRows, patientMap: map),
        isEmpty,
        reason:
            'P2 is outside the code query, not proof that P1 owns the legacy aggregate',
      );
      expect((legacy.total, legacy.visitCount, legacy.identity), before);
      expect(map.length, 2);
    });

    test('phone inheritance and money survive code association', () {
      final debt = <String, Object?>{
        'id': 'd1',
        'name': 'سالم محمود',
        'clinic': 'A',
        'recordId': 'r1',
        'amount': 100,
        'paidAmount': 30,
      };
      final r1 = visit('r1', 'P1', '٠٩١١')..['isDebt'] = true;
      final payment = <String, Object?>{
        'id': 'pay',
        'name': 'سالم محمود',
        'clinic': 'A',
        'debtId': 'd1',
        'isDebtPayment': true,
        'amount': 20,
      };
      final map = buildPatientMap(
        [r1, payment, visit('r2', 'P2', '0922')],
        [],
        [debt],
        collectEntries: false,
      );
      final p1 = map.values.singleWhere((a) => a.identity == 'p:911');
      final before = (p1.total, p1.visitCount, p1.lastActivity);
      expect(IdentityIndex([r1, payment], [], [debt]).phoneOf(payment), '911');
      final out = fileCodeSearchResults([
        holder('P1', '+218 ٩١١', '150AB'),
      ], patientMap: map);
      expect(out.single.agg, same(p1));
      expect((p1.total, p1.visitCount, p1.lastActivity), before);
      expect(map.length, 2, reason: 'no phantom none group');
    });
  });

  group('Unicode phone and prefix read-side matching', () {
    for (final stored in [
      '(091) 234.567/8',
      '٠٩١٢٣٤٥٦٧٨',
      '۰۹۱۲۳۴۵۶۷۸',
      '+218 91 234 5678',
    ]) {
      test('landing and clinic normalize $stored without writes', () {
        final rows = [visit('r1', 'P1', stored)];
        final before = Map.of(rows.single);
        final map = buildPatientMap(rows, [], []);
        final clinic = clinicPatients(
          'A',
          patientMap: map,
          records: rows,
          prosthetics: [],
          debts: [],
        );
        for (final q in [
          '0912345678',
          '٠٩١٢٣٤٥٦٧٨',
          '۰۹۱۲۳۴۵۶۷۸',
          '00218 91 234 5678',
          '34',
        ]) {
          expect(
            landingSearchResults(
              q,
              patientMap: map,
              phoneMode: true,
            ).map((r) => r.agg),
            [map.values.single],
            reason: q,
          );
          expect(
            filterClinicPatients(
              clinic,
              query: q,
              phoneMode: true,
              sortBy: 'name',
            ).map((r) => r.agg),
            [map.values.single],
            reason: q,
          );
        }
        expect(rows.single, before);
      });
    }

    test('short zero partial and secondary phones remain searchable', () {
      final row = visit('r1', 'P1', '0911234')..['phone2'] = '۰۹۲.۵۶۷';
      final map = buildPatientMap([row], [], []);
      for (final q in ['0', '٠', '۵۶', '092567']) {
        expect(
          landingSearchResults(q, patientMap: map, phoneMode: true),
          hasLength(1),
          reason: q,
        );
      }
      expect(map.values.single.phone, '0911234');
    });

    test('normalized matching preserves the legacy phone display exactly', () {
      final row = visit('r1', 'P1', '0911 ')..['phone2'] = ' 0922';
      final map = buildPatientMap([row], [], []);
      final clinic = clinicPatients(
        'A',
        patientMap: map,
        records: [row],
        prosthetics: [],
        debts: [],
      );
      expect(clinic.single.phones, '0911   0922');
      expect(clinic.single.agg.phone, '0911');
      expect(
        filterClinicPatients(
          clinic,
          query: '٠٩٢٢',
          phoneMode: true,
          sortBy: 'name',
        ),
        hasLength(1),
      );
    });

    test('Arabic/Persian file prefixes retain partial suffix semantics', () {
      for (final q in ['١٥', '۱۵', '١٥٠a', '۱۵۰ab', ' 150a ']) {
        expect(looksLikeFileCodePrefix(q), isTrue, reason: q);
      }
      for (final q in ['٠٩', '۰۹', '١', '15-', 'a15']) {
        expect(looksLikeFileCodePrefix(q), isFalse, reason: q);
      }
    });

    test('same-name search ties use exact known IDs, not input order', () {
      final map = buildPatientMap(
        [visit('r2', 'P2', '0911'), visit('r1', 'P1', '0922')],
        [],
        [],
        collectEntries: false,
      );
      expect(
        landingSearchResults(
          'سالم',
          patientMap: map,
          phoneMode: false,
        ).map((r) => r.agg.identity),
        ['p:922', 'p:911'],
      );
      final clinic = clinicPatients(
        'A',
        patientMap: map,
        records: [],
        prosthetics: [],
        debts: [],
      );
      expect(
        filterClinicPatients(
          clinic,
          query: 'سالم',
          phoneMode: false,
          sortBy: 'name',
        ).map((r) => r.agg.identity),
        ['p:922', 'p:911'],
      );
    });
  });

  group('registry open intent lifetime', () {
    late Directory dir;
    late LocalDb db;
    late Repositories repos;
    late SyncContext context;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('phase4_association_');
      db = LocalDb.open(p.join(dir.path, 'dental.db'));
      db.setOwnerUid('phase4-owner');
      repos = Repositories(db);
      context = SyncContext(db: db, repos: repos, transport: FakeSyncServer());
    });
    tearDown(() {
      db.close();
      dir.deleteSync(recursive: true);
    });

    Future<PatientRegistryOpenResult> open({
      required Future<void> Function(String) searchCold,
      bool Function()? isCurrent,
      SyncContext Function()? currentContext,
      Repositories Function()? currentRepos,
    }) => ensurePatientRegistryIdentity(
      repos: repos,
      contextAtStart: context,
      currentContext: currentContext ?? () => context,
      currentRepos: currentRepos ?? () => repos,
      patientId: 'P1',
      patientName: 'سالم محمود',
      searchCold: searchCold,
      isCurrent: isCurrent,
    );

    for (final failCold in [false, true]) {
      test(
        'unmounted completion calls no ref callbacks, error=$failCold',
        () async {
          final gate = Completer<void>();
          var mounted = true;
          var callbacks = 0;
          final pending = open(
            isCurrent: () => mounted,
            currentContext: () {
              callbacks++;
              throw StateError('disposed WidgetRef');
            },
            currentRepos: () {
              callbacks++;
              throw StateError('disposed WidgetRef');
            },
            searchCold: (_) async {
              await gate.future;
              if (failCold) throw StateError('offline');
            },
          );
          mounted = false;
          gate.complete();
          expect(await pending, PatientRegistryOpenResult.staleContext);
          expect(callbacks, 0);
        },
      );
    }

    test(
      'query intent expiring during await cannot authorize opening',
      () async {
        final gate = Completer<void>();
        var intent = 1;
        final start = intent;
        final pending = open(
          isCurrent: () => intent == start,
          searchCold: (_) async {
            await gate.future;
            repos.patients.upsert(holder('P1', '0911', '150AB'));
          },
        );
        intent++;
        gate.complete();
        expect(await pending, PatientRegistryOpenResult.staleContext);
      },
    );

    test(
      'already expired intent calls no cold/context/repos callbacks',
      () async {
        var callbacks = 0;
        expect(
          await open(
            isCurrent: () => false,
            currentContext: () {
              callbacks++;
              return context;
            },
            currentRepos: () {
              callbacks++;
              return repos;
            },
            searchCold: (_) async {
              callbacks++;
            },
          ),
          PatientRegistryOpenResult.staleContext,
        );
        expect(callbacks, 0);
      },
    );

    test('wrong-ID cold response cannot open a namesake', () async {
      expect(
        await open(
          searchCold: (_) async {
            repos.patients.upsert(holder('P2', '0911', '260CD'));
          },
        ),
        PatientRegistryOpenResult.missing,
      );
      expect(repos.patients.getById('P1'), isNull);
    });

    test(
      'intent is rechecked before currentRepos after currentContext',
      () async {
        var current = true;
        var repoCallbacks = 0;
        final result = await open(
          isCurrent: () => current,
          currentContext: () {
            current = false;
            return context;
          },
          currentRepos: () {
            repoCallbacks++;
            throw StateError('obsolete ref');
          },
          searchCold: (_) async {},
        );
        expect(result, PatientRegistryOpenResult.staleContext);
        expect(repoCallbacks, 0);
      },
    );

    test('repository replacement rejects warm and cold identities', () async {
      final replacement = Repositories(db);
      expect(
        await open(
          currentRepos: () => replacement,
          searchCold: (_) async {
            repos.patients.upsert(holder('P1', '0911', '150AB'));
          },
        ),
        PatientRegistryOpenResult.staleContext,
      );
      expect(
        await open(currentRepos: () => replacement, searchCold: (_) async {}),
        PatientRegistryOpenResult.staleContext,
      );
    });

    test(
      'unchanged cold and warm exact identity opens without history',
      () async {
        var searches = 0;
        Future<void> cold(String _) async {
          searches++;
          repos.patients.upsert(holder('P1', '0911', '150AB'));
        }

        expect(await open(searchCold: cold), PatientRegistryOpenResult.ready);
        expect(await open(searchCold: cold), PatientRegistryOpenResult.ready);
        expect(searches, 1);
        for (final table in ['records', 'prosthetics', 'debts']) {
          expect(db.query('SELECT count(*) AS n FROM $table').single['n'], 0);
        }
      },
    );

    test(
      'context retirement and normalized-name mismatch stay fail-closed',
      () async {
        expect(
          await open(
            searchCold: (_) async {
              repos.patients.upsert(
                holder('P1', '', '150AB')..['name'] = 'شخص آخر',
              );
            },
          ),
          PatientRegistryOpenResult.nameMismatch,
        );
        context.invalidate();
        expect(
          await open(searchCold: (_) async {}),
          PatientRegistryOpenResult.staleContext,
        );
      },
    );
  });
}

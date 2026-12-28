// Explicit opt-in. Synthetic encrypted data, no real login or network.
import 'dart:convert';
import 'dart:io';
import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/repositories/patient_read_repository.dart';
import 'package:dental_clinic_flutter/data/repositories/patient_search_repository.dart';
import 'package:dental_clinic_flutter/data/sync/engine.dart'
    show PatientHistoryOutcome;
import 'package:dental_clinic_flutter/features/patients/patient_visits_list.dart';
import 'package:dental_clinic_flutter/features/patients/patient_profile_screen.dart';
import 'package:dental_clinic_flutter/features/records/record_saver.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import '../../test/support/phase3_patient_fixture.dart';

const n = 30;
const name = 'أحمد عبد الرحمن', clinic = 'A', id = 'target';
final samples = <String, List<int>>{};
void timed(String key, void Function() fn) {
  final sw = Stopwatch()..start();
  fn();
  record(key, sw);
}

void record(String key, Stopwatch sw) {
  (samples[key] ??= []).add(sw.elapsedMicroseconds);
}

void results() {
  for (final e in samples.entries) {
    final s = e.value..sort();
    expect(s.length, n);
    stdout.writeln(
      'P4 ${e.key} n=$n median_us=${(s[14] + s[15]) / 2} p95_us=${s[28]}',
    );
  }
  samples.clear();
}

int ticks() {
  if (!Platform.isLinux) return 0;
  final s = File(
    '/proc/self/stat',
  ).readAsStringSync().split(') ').last.split(' ');
  return int.parse(s[11]) + int.parse(s[12]);
}

void seed(Phase3PatientFixture f) {
  f.db.execute(
    """WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<5000)
  INSERT INTO patients(id,name,clinic_id,file_code,owner_uid,data,_deleted,_dirty)
  SELECT 'p'||i,'سارة عبدالله '||i, 'A','F'||i,?,'{}',0,0 FROM n""",
    [Phase3PatientFixture.owner],
  );
  f.repos.patients.upsert({'id': id, 'name': name, 'clinic_id': clinic});
  f.db.execute(
    """WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<40000),
  entries AS (SELECT i, CASE WHEN i<=10000 THEN 'target' ELSE 'p'||(i%5000+1) END pid,
  CASE WHEN i<=10000 THEN ? ELSE 'سارة عبدالله '||(i%5000+1) END pname FROM n)
  INSERT INTO records(id,patient_id,patient_name,date,amount,clinic,owner_uid,_dirty,_deleted,data)
  SELECT 'v'||i,pid,pname,'2026-01-04',5,'A',?,0,0,
  json_object('id','v'||i,'patient_id',pid,'name',pname,'clinic','A','amount',5,
    'payment','كاش','_activityAt',i,'date','2026-01-04','service','حشو') FROM entries""",
    [name, Phase3PatientFixture.owner],
  );
  f.db.query('PRAGMA wal_checkpoint(TRUNCATE)');
  stdout.writeln(
    'P4 sqlite_bytes=${f.db.queryFirst("SELECT page_count*page_size n FROM pragma_page_count, pragma_page_size")!['n']}',
  );
}

void main() {
  test('local hot paths', () {
    final f = Phase3PatientFixture();
    addTearDown(f.dispose);
    final seedWatch = Stopwatch()..start();
    seed(f);
    stdout.writeln('P4 seed_us=${seedWatch.elapsedMicroseconds}');
    final repo = f.repos.patientReads,
        search = LocalPatientSearchRepository(f.repos);
    PatientReadScope scope() => PatientReadScope(
      databaseIdentity: repo.databaseIdentity,
      ownerUid: Phase3PatientFixture.owner,
      patientId: id,
      name: name,
      clinic: clinic,
      identity: '',
      revision: repo.revision,
      exactRegistry: true,
    );
    final cpu = ticks(), rss = ProcessInfo.currentRss;
    for (int i = 0; i < n; i++) {
      final s = scope();
      timed('header', () {
        final h = repo.readExactHeader(s);
        expect(h.count, 10000);
        expect(h.gross, 5000000);
      });
      late PatientVisitPage page;
      timed('visits20', () {
        page = repo.readVisitPage(s);
        expect(page.items.length, 20);
        expect(page.items.first['id'], 'v10000');
      });
      timed('contexts20', () {
        repo.readVisitContexts(s, [
          for (final item in page.items)
            PatientVisitKey(
              kind: item['_kind'] as String,
              id: item['id'] as String,
            ),
        ]);
      });
      timed('visits40', () {
        final more = repo.readVisitPage(s, cursor: page.cursor);
        expect(more.items.first['id'], 'v9980');
      });
      timed('search5001', () {
        final hit = search.searchPage('احمد عبد الرحمن', clinic: clinic);
        expect(hit.ok, true, reason: hit.detail);
        expect(hit.rows.first.id, id);
      });
      timed('save', () {
        saveNewRecord(
          f.repos,
          const {'doctorPct': 50},
          SaveRecordInput(
            name: 'سارة عبدالله ${i + 1}',
            clinic: clinic,
            service: 'حشو',
            amount: 12.35,
            date: '2026-03-03',
            payment: 'كاش',
            selectedPatientId: 'p${i + 1}',
          ),
        );
      });
    }
    expect(
      f.db.queryFirst(
        "SELECT count(*) n FROM records WHERE date='2026-03-03'",
      )!['n'],
      n,
    );
    stdout.writeln(
      'P4 local cpu_ticks=${ticks() - cpu} rss_start=$rss rss_end=${ProcessInfo.currentRss} rss_peak=${ProcessInfo.maxRss}',
    );
    final trace = PatientReadRepository(
      f.db,
      onQuery: (q) {
        if (q.sql.contains('WITH v AS') || q.sql.contains('context_links AS')) {
          final plan = f.db.query('EXPLAIN QUERY PLAN ${q.sql}', q.parameters);
          stdout.writeln(
            'P4 visit_plan=${jsonEncode(plan.map((e) => e["detail"]).toList())}',
          );
        }
      },
    );
    trace.readVisitPage(scope());
    trace.readVisitContexts(scope(), const [
      PatientVisitKey(kind: 'r', id: 'v10000'),
    ]);
    results();
  }, timeout: const Timeout(Duration(minutes: 8)));
  testWidgets('open and dispose patient on each viewport', (t) async {
    final f = Phase3PatientFixture();
    addTearDown(f.dispose);
    seed(f);
    var history = 0;
    final c = ProviderContainer(
      overrides: [
        dbDirProvider.overrideWithValue(f.directory.path),
        localDbProvider.overrideWithValue(f.db),
        reposProvider.overrideWithValue(f.repos),
        patientProfileHistoryFetcherProvider.overrideWithValue((_, _) async {
          history++;
          return const PatientHistoryOutcome(
            merged: 0,
            ok: true,
            capped: false,
          );
        }),
      ],
    );
    addTearDown(c.dispose);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    for (final size in [const Size(390, 844), const Size(1100, 740)]) {
      final w = size.width.toInt();
      t.view.physicalSize = size;
      final cpu = ticks(), rss = ProcessInfo.currentRss;
      for (int i = 0; i < n; i++) {
        await t.pumpWidget(
          UncontrolledProviderScope(
            container: c,
            child: const MaterialApp(home: SizedBox()),
          ),
        );
        final sw = Stopwatch()..start();
        await t.pumpWidget(
          UncontrolledProviderScope(
            container: c,
            child: const MaterialApp(
              home: PatientProfileScreen(
                patientName: name,
                patientId: id,
                clinic: clinic,
                identity: 'none',
              ),
            ),
          ),
        );
        record('basic$w', sw);
        expect(find.text(name), findsWidgets);
        for (int j = 0; j < 8; j++) {
          await t.pump(const Duration(milliseconds: 20));
          final found = find.byType(PatientVisitsList);
          if (found.evaluate().isNotEmpty &&
              t.widget<PatientVisitsList>(found).items.length == 20) {
            break;
          }
        }
        record('content$w', sw);
        final list = t.widget<PatientVisitsList>(
          find.byType(PatientVisitsList),
        );
        expect(list.fullCount, 10000);
        expect(list.items, hasLength(20));
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
      }
      stdout.writeln(
        'P4 profile$w cpu_ticks=${ticks() - cpu} rss_start=$rss rss_end=${ProcessInfo.currentRss} rss_peak=${ProcessInfo.maxRss}',
      );
    }
    expect(history, n * 2);
    results();
  }, timeout: const Timeout(Duration(minutes: 8)));
}

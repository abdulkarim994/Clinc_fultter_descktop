/// T2 — سجلُّ المرضى الكسول: جهازٌ جديدٌ لا يسحب المرضى كلَّهم، ولا يتكرّر
/// مريضٌ/رقمُ ملفٍّ بسبب غيابِ صفِّه محلياً.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/sync/db_sync.dart' show getMetaValue;
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/data/sync/window_bootstrap.dart';
import 'package:dental_clinic_flutter/features/patients/server_patient_precheck.dart';
import 'package:dental_clinic_flutter/features/records/record_saver.dart';
import 'package:flutter_test/flutter_test.dart';

import 'm164_sync_device.dart' show FakeServerBundle, SyncDevice;

String _ymd(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

final _now = DateTime.now();
final _cur = _ymd(DateTime(_now.year, _now.month, 2));
final _old = _ymd(DateTime(_now.year - 2, _now.month, 10));
final _future = _ymd(_now.add(const Duration(days: 20)));

Future<void> _pushAll(SyncDevice d) async {
  for (var i = 0; i < 50; i++) {
    await d.engine.runCycle('push');
    if (d.engine.getEngineStatus().pending == 0) break;
  }
}

Map<String, Object?> _rec(String id, String date, String pid, String name) => {
      'id': id, 'date': date, 'name': name, 'patient_id': pid, 'clinic': 'ع1',
      'payment': 'كاش', 'amount': 10, 'service': 'حشو'
    };

Future<FakeServerBundle> _bundle() async {
  final b = FakeServerBundle();
  final r = b.a.repos;
  r.patients.upsertLocal({'id': 'p_ref', 'name': 'مرجع', 'file_code': '1200AB'});
  r.patients.upsertLocal({'id': 'p_debt', 'name': 'مدين قديم', 'file_code': '1300AB'});
  r.patients.upsertLocal({'id': 'p_fut', 'name': 'موعد قادم'});
  r.patients.upsertLocal({'id': 'p_old', 'name': 'قديم جدا', 'file_code': '1500AB'});
  r.patients.upsertLocal({'id': 'p_new', 'name': 'مسجل حديثا'});
  r.records.upsertLocal(_rec('r1', _cur, 'p_ref', 'مرجع'));
  r.records.upsertLocal(_rec('r_old', _old, 'p_old', 'قديم جدا'));
  r.debts.upsertLocal({
    'id': 'd1', 'type': 'treatment', 'date': _old, 'clinic': 'ع1',
    'name': 'مدين قديم', 'total': 200, 'paidAmount': 20, 'remaining': 180,
    'status': 'partial', 'installments': [{'id': 'i1', 'amount': 20, 'date': _old}]
  });
  r.appointments.upsertLocal({
    'id': 'a1', 'date': _future, 'name': 'موعد قادم', 'patient_id': 'p_fut', 'time': '10:00'
  });
  await _pushAll(b.a);
  // الصفوفُ القديمةُ على الخادم: updated_at قبل 60 يوماً (ما عدا المسجَّل حديثاً).
  final old = DateTime.now().subtract(const Duration(days: 60));
  for (final id in ['p_ref', 'p_debt', 'p_fut', 'p_old']) {
    b.server.rows['patients']![id]!.updatedAt = old;
  }
  syncFlags.fastFirstSync = true;
  syncFlags.coldNameSearch = true;
  return b;
}

Set<String> _pids(SyncDevice d) =>
    {for (final x in d.repos.patients.getAll()) '${(x as Map)['id']}'};

void main() {
  test('جهازٌ جديد: المرضى المُشار إليهم + الحديثون فقط', () async {
    final b = await _bundle();
    addTearDown(b.dispose);
    final n = await runWindowBootstrap(b.b.ctx);
    expect(n, isNotNull);
    final ids = _pids(b.b);
    expect(ids, containsAll(['p_ref', 'p_debt', 'p_fut', 'p_new']));
    expect(ids, isNot(contains('p_old')));
  });

  test('أرضيّةُ الترقيم: لا رقمَ مأخوذٌ على الخادم يُمنح لمريضٍ جديد', () async {
    final b = await _bundle();
    addTearDown(b.dispose);
    await runWindowBootstrap(b.b.ctx);
    expect(getMetaValue(b.b.db, fileCodeFloorKey), '1500');
    expect(b.b.repos.patients.highestFileCodeSeq(), greaterThanOrEqualTo(1500));
    b.b.repos.patients.upsertLocal({'id': 'p_x', 'name': 'جديد تماما'});
    // بصمةٌ تعطي اللاحقةَ نفسها 'AB' ليست مضمونة؛ يكفي أنّ التسلسل > 1500.
    final code = b.b.repos.patients.assignFileCode('p_x', fingerprint: 'dev-b')!;
    final seq = int.parse(RegExp(r'^[0-9]+').firstMatch(code)!.group(0)!);
    expect(seq, greaterThan(1500));
  });

  test('زيارةٌ لمريضٍ غيرِ محلّيٍّ: يُجلب من الخادم فلا مريضَ ولا رقمَ مكرّر', () async {
    final b = await _bundle();
    addTearDown(b.dispose);
    await runWindowBootstrap(b.b.ctx);
    expect(_pids(b.b), isNot(contains('p_old')));
    final merged = await consultServerForNewPatient(
      b.b.repos,
      name: 'قديم جدا',
      searchServer: b.b.engine.searchColdPatientsNow,
    );
    expect(merged, 1);
    expect(_pids(b.b), contains('p_old'));
    final res = saveNewRecord(
      b.b.repos,
      <String, Object?>{},
      SaveRecordInput(
        name: 'قديم جدا',
        date: _cur,
        amount: 50,
        clinic: 'ع1',
        service: 'حشو',
        payment: 'كاش',
      ),
    );
    expect(res.patientId, 'p_old');
    final same = [
      for (final x in b.b.repos.patients.getAll())
        if ('${(x as Map)['name']}' == 'قديم جدا') x
    ];
    expect(same.length, 1);
    expect((same.single as Map)['file_code'], '1500AB');
  });

  test('البحثُ البارد يجد مرضى الخادم، والاسمُ المحليُّ لا يستدعي الخادم', () async {
    final b = await _bundle();
    addTearDown(b.dispose);
    await runWindowBootstrap(b.b.ctx);
    final found = await b.b.engine.searchColdPatientsNow('قديم');
    expect(found.map((r) => r['id']), contains('p_old'));
    var calls = 0;
    final m = await consultServerForNewPatient(
      b.b.repos,
      name: 'مرجع',
      searchServer: (q) async {
        calls++;
        return const [];
      },
    );
    expect(m, 0);
    expect(calls, 0);
  });

  group('0130 static guard', () {
    String code(String f) => File(f)
        .readAsStringSync()
        .split('\n')
        .where((l) => !l.trimLeft().startsWith('--'))
        .join('\n');
    final up = code('supabase/migrations/0130_bootstrap_registry_scoped.sql');
    final down = code('supabase/rollback/0130_bootstrap_registry_scoped.sql');
    final sig = 'public.bootstrap_window(date, integer, text, text, bigint, integer, date)';

    test('لا anon/public + منحٌ لـauthenticated + INVOKER', () {
      expect(up, contains('revoke all on function $sig'));
      expect(up, contains('from public, anon'));
      expect(up, contains('to authenticated'));
      expect(up, isNot(contains('to anon')));
      expect(up, isNot(contains('to public')));
      expect(up, contains('security invoker'));
      expect(up, isNot(contains('security definer')));
    });

    test('المرحلة 0 مقيّدةٌ بالمراجع وkeyset id باقٍ والعزلُ كما كان', () {
      final ph = up.substring(up.indexOf('with refs as materialized'), up.indexOf('elsif v_phase in (1, 2)'));
      expect(ph, contains('with refs as materialized'));
      expect(ph, contains("s.id > coalesce(\$4, '''')"));
      expect(ph, contains('order by s.id limit \$5'));
      expect(ph, contains('%s'));
      expect(ph, contains('public.debt_is_open'));
      expect(ph, contains("interval ''30 days''"));
      expect(up, contains('v_phase > 12'));
      expect(up, contains('app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload)'));
      // لا مسحَ كاملاً للمرضى بلا مرشِّح.
      expect(ph, isNot(contains("entity = ''patients'' and not s._deleted\n          and s.id > coalesce(\$4, '''') %s")));
    });

    test('التراجع موجودٌ ويعيد 0127 حرفياً', () {
      expect(down, contains('create or replace function public.bootstrap_window('));
      final orig = code('supabase/migrations/0127_bootstrap_window.sql');
      final fn = orig.substring(orig.indexOf('create or replace function public.bootstrap_window'),
          orig.indexOf('comment on function public.bootstrap_window'));
      expect(down, contains(fn.trim()));
      expect(down, isNot(contains('refs as materialized')));
    });
  });
}

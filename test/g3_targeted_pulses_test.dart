/// G3 — نبضاتٌ موجَّهةٌ بالجدول + دمجٌ زمنيٌّ.
library;

import 'package:dental_clinic_flutter/app/data_pulses.dart';
import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/appointments/appointments_tab.dart'
    show apptRevProvider;
import 'package:dental_clinic_flutter/features/expenses/expenses_screen.dart'
    show expensesRefreshProvider;
import 'package:dental_clinic_flutter/features/finance/finance_screen.dart'
    show financeRevProvider;
import 'package:dental_clinic_flutter/features/patients/patients_tab.dart'
    show patientsRevProvider;
import 'package:dental_clinic_flutter/features/queue/queue_screen.dart'
    show queueRevProvider;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'm164_sync_device.dart' show FakeServerBundle;

Future<void> _drain(FakeServerBundle b) async {
  for (var i = 0; i < 50; i++) {
    await b.a.engine.runCycle('push');
    if (b.a.engine.getEngineStatus().pending == 0) break;
  }
}

/// يوصل أحداثَ إسقاط الجهاز ب إلى حاوية عدّادات عبر الدامج الحقيقي.
({ProviderContainer c, PulseCoalescer co, List<Set<String>> events}) _wire(
    FakeServerBundle b) {
  final c = ProviderContainer();
  final events = <Set<String>>[];
  final co = PulseCoalescer((es) {
    events.add(es);
    applySyncPulse(es, (p) => c.read(p.notifier).state++);
  });
  b.b.engine.projectionListeners.add((info) => co.add(info.entities));
  return (c: c, co: co, events: events);
}

void main() {
  test('(a) دمجُ مواعيدَ فقط لا ينبض المالية ولا المرضى', () async {
    final b = FakeServerBundle();
    addTearDown(b.dispose);
    final w = _wire(b);
    addTearDown(w.c.dispose);
    addTearDown(w.co.dispose);
    b.a.repos.appointments.upsertLocal(<String, Object?>{
      'id': 'ap1', 'name': 'س', 'date': '2026-10-12', 'time': '10:00',
    });
    await _drain(b);
    final r = await b.b.engine.runCycle('pull');
    expect(r.merged, greaterThan(0));
    w.co.flush();
    expect(w.events.single, {'appointments'});
    expect(w.c.read(apptRevProvider), 1);
    expect(w.c.read(financeRevProvider), 0);
    expect(w.c.read(patientsRevProvider), 0);
    expect(w.c.read(queueRevProvider), 0);
  });

  test('(b) دمجُ سجلّاتٍ ينبض المالية والمرضى', () async {
    final b = FakeServerBundle();
    addTearDown(b.dispose);
    final w = _wire(b);
    addTearDown(w.c.dispose);
    addTearDown(w.co.dispose);
    b.a.repos.records.upsertLocal(<String, Object?>{
      'id': 'r1', 'name': 'م', 'patient_name': 'م', 'clinic': 'A',
      'date': '2026-10-02', 'service': 'كشف', 'amount': 100,
    });
    await _drain(b);
    await b.b.engine.runCycle('pull');
    w.co.flush();
    expect(w.events.single, contains('records'));
    expect(w.c.read(financeRevProvider), 1);
    expect(w.c.read(patientsRevProvider), 1);
    expect(w.c.read(apptRevProvider), 0);
  });

  test('(c) عشرُ نبضاتِ مزامنةٍ سريعةٍ ⇒ إطلاقٌ واحد (بالمؤقّت الحقيقي)',
      () async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final co = PulseCoalescer(
      (es) => applySyncPulse(es, (p) => c.read(p.notifier).state++),
      window: const Duration(milliseconds: 60),
    );
    addTearDown(co.dispose);
    for (var i = 0; i < 10; i++) {
      co.add({'records'});
    }
    expect(c.read(financeRevProvider), 0, reason: 'لم يُطلق بعد');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(co.flushes, 1);
    expect(c.read(financeRevProvider), 1);
    expect(c.read(patientsRevProvider), 1);
  });

  test('(c2) الاتحادُ: مواعيد ثم سجلّات في النافذة نفسها ⇒ نبضةٌ لكلٍّ', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final co = PulseCoalescer(
        (es) => applySyncPulse(es, (p) => c.read(p.notifier).state++));
    addTearDown(co.dispose);
    co.add({'appointments'});
    co.add({'records'});
    co.flush();
    expect(c.read(apptRevProvider), 1);
    expect(c.read(financeRevProvider), 1);
    expect(c.read(queueRevProvider), 0);
  });

  test('(d) الكتابةُ المحلية فوريةٌ (بلا مؤقّت) وموجَّهة', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    for (final p in revsForLocalTable('records')) {
      c.read(p.notifier).state++;
    }
    expect(c.read(financeRevProvider), 1);
    expect(c.read(patientsRevProvider), 1);
    expect(c.read(apptRevProvider), 0);
    // بلا جدول ⇒ التقليدية الثلاث.
    expect(revsForLocalTable(null).length, 3);
    expect(revsForLocalTable('appointments'), {apptRevProvider});
  });

  test('(e) شاهدٌ سالب: كيانٌ مجهول/فارغ ⇒ الكلّ؛ والتجميعُ لا يُسقط كياناً', () {
    expect(revsForSyncEntities({}).length, allRevProviders.length);
    expect(revsForSyncEntities({'weird'}).length, allRevProviders.length);
    // لو كانت الخريطةُ تُسقط الديون عن المالية لسقط هذا:
    expect(revsForSyncEntities({'debts'}), contains(financeRevProvider));
    expect(revsForSyncEntities({'debts'}), contains(patientsRevProvider));
    expect(revsForSyncEntities({'xrays'}), {xrayVersionProvider});
    expect(revsForSyncEntities({'settings'}),
        contains(configRevProvider));
    // FX2 — patients/settings ⇒ كلُّ المعتمِدين؛ records ⇒ + expensesRefresh.
    for (final e in ['patients', 'settings']) {
      final got = revsForSyncEntities({e});
      for (final r in [
        financeRevProvider,
        apptRevProvider,
        queueRevProvider,
        patientsRevProvider,
        configRevProvider,
        clinicAccessRevProvider,
      ]) {
        expect(got, contains(r), reason: '$e must bump $r');
      }
    }
    expect(revsForSyncEntities({'records'}), contains(expensesRefreshProvider));
    expect(revsForSyncEntities({'xrays'}), isNot(contains(apptRevProvider)));
    // المواعيد وحدها ليست المالية (الاتجاه المعاكس للشاهد).
    expect(revsForSyncEntities({'appointments'}),
        isNot(contains(financeRevProvider)));
  });
}

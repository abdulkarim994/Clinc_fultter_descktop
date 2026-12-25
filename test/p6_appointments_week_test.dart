/// م-مرحلة6 — المواعيد: الأسبوع يبدأ بالسبت · قراءةٌ بنطاق · جلبُ الأسبوع
/// البعيد وحده · «غير محمّل» دون اتصال · شارة «بانتظار الرفع» · حفظٌ لا يُكرَّر.
///
/// كل التواريخ ثابتة (لا `DateTime.now()` في التوقّعات) — لا حساسيةَ لتبدّل
/// اليوم أو المنطقة الزمنية. اختبار الواجهة الوحيد (النقر المزدوج) يعتمد
/// «اليوم» كتاريخٍ افتراضيٍّ للنموذج ويقرأه من نفس `getCurrentDate`.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/utils/week_start.dart';
import 'package:dental_clinic_flutter/data/sync/range_fetch.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/features/appointments/appointments_logic.dart'
    show calendarCells, dayNames;
import 'package:dental_clinic_flutter/features/appointments/appointments_range.dart';
import 'package:dental_clinic_flutter/main.dart';
import 'package:flutter/material.dart' hide Row;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'm164_sync_device.dart' show FakeServerBundle, SyncDevice;
import 'staff_test_session.dart' show staffAdminSession;

/// اليوم «المرجعي» الثابت للاختبارات النقية: الأربعاء 2026-10-28
/// (أسبوعه التقويمي يبدأ السبت 2026-10-24).
const _today = '2026-10-28';

Map<String, Object?> _appt(String id, String date, {String name = 'مريض'}) => {
      'id': id,
      'name': name,
      'date': date,
      'time': '10:00',
      'clinic': 'ع1',
      'status': 'pending',
      '_t': 'a',
    };

Future<void> _pushAll(SyncDevice d) async {
  for (var i = 0; i < 50; i++) {
    await d.engine.runCycle('push');
    if (d.engine.getEngineStatus().pending == 0) break;
  }
}

void main() {
  group('بداية الأسبوع = السبت', () {
    test('كل يومٍ من السبت إلى الجمعة يعود لسبت أسبوعه (تواريخ ثابتة)', () {
      // أسبوع 2026-10-24 (السبت) … 2026-10-30 (الجمعة).
      const days = [
        '2026-10-24', // سبت
        '2026-10-25', // أحد
        '2026-10-26', // اثنين
        '2026-10-27', // ثلاثاء
        '2026-10-28', // أربعاء
        '2026-10-29', // خميس
        '2026-10-30', // جمعة
      ];
      final seenWeekdays = <int>{};
      for (final d in days) {
        final dt = parseYmd(d)!;
        seenWeekdays.add(dt.weekday);
        expect(weekStartYmd(d), '2026-10-24', reason: d);
        expect(ymdOf(weekStartOf(dt)), '2026-10-24', reason: d);
        expect(weekStartOf(dt).weekday, DateTime.saturday);
      }
      expect(seenWeekdays.length, 7, reason: 'الأيام السبعة كلها مغطّاة');
      // السبت التالي يبدأ أسبوعاً جديداً (شاهدٌ سلبي: بداية الأحد كانت
      // ستعيد 2026-10-25 للأحد و2026-10-31 لسبتٍ ضمن أسبوعٍ سابق).
      expect(weekStartYmd('2026-10-31'), '2026-10-31');
      expect(weekStartYmd('2026-10-25'), isNot('2026-10-25'));
      // عبر حدود الشهر والسنة.
      expect(weekStartYmd('2026-11-04'), '2026-10-31');
      expect(weekStartYmd('2027-01-01'), '2026-12-26');
      expect(weekEndYmd('2026-10-24'), '2026-10-30');
    });

    test('الإعداد: الافتراضي سبت، وقيمٌ غير معروفة ⇒ سبت', () {
      expect(kWeekStartDefault, 'sat');
      expect(weekStartWeekday(), DateTime.saturday);
      expect(weekStartWeekdayOf(const {}), DateTime.saturday);
      expect(weekStartWeekdayOf(const {'weekStart': 'xyz'}), DateTime.saturday);
      expect(weekStartWeekdayOf(const {'weekStart': 'sun'}), DateTime.sunday);
      expect(
        weekStartYmd('2026-10-28', startWeekday: DateTime.sunday),
        '2026-10-25',
      );
    });

    test('شبكة الشهر تبدأ بالسبت: يوليو 2026 (غرّته أربعاء) ⇒ 4 خلايا سابقة',
        () {
      final cells = calendarCells(2026, 6, const {});
      expect(dayNames.first, 'سب');
      expect(cells.length % 7, 0);
      final lead = cells.takeWhile((c) => c.other).length;
      // شاهدٌ سلبي: بداية الأحد (القديمة) كانت تعطي 3.
      expect(lead, 4);
      expect(cells[lead].dateStr, '2026-07-01');
    });
  });

  group('قراءة الهاتف بنطاق لا بالجدول كلّه', () {
    test('النافذة الافتراضية: الأسبوع الحالي + أسبوعان (سبت→جمعة)', () {
      final w = apptPhoneWindow(today: _today, stripStart: _today);
      expect(w.from, '2026-10-24');
      expect(w.to, '2026-11-13');
      expect(w.extraFrom, isNull, reason: 'الشريط داخل النافذة');
      final far = apptPhoneWindow(today: _today, stripStart: '2027-03-10');
      expect(far.extraFrom, '2027-03-06');
      expect(far.extraTo, '2027-03-19');
    });

    test('يُحمَّل النطاق وحده — getAll كانت ستضمّ صفوفاً خارجه', () {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      final repo = b.a.repos.appointments;
      repo.upsertLocal(_appt('in-start', '2026-10-24'));
      repo.upsertLocal(_appt('in-end', '2026-11-13'));
      repo.upsertLocal(_appt('out-before', '2026-10-23'));
      repo.upsertLocal(_appt('out-after', '2026-11-14'));
      repo.upsertLocal(_appt('far-strip', '2027-03-12'));
      repo.upsertLocal(_appt('far-out', '2027-03-20'));

      final ids = {
        for (final r in apptRowsForWindow(
          repo,
          apptPhoneWindow(today: _today, stripStart: _today),
        ))
          '${r['id']}',
      };
      expect(ids, {'in-start', 'in-end'});
      // الشاهد السلبي: الجدول كلّه يحوي ما استُبعد.
      final all = {for (final r in repo.getAll()) '${r['id']}'};
      expect(all.containsAll({'out-before', 'out-after', 'far-out'}), isTrue);

      // الانتقال لأسبوعٍ بعيد يضيف نافذة الشريط وحدها.
      final farIds = {
        for (final r in apptRowsForWindow(
          repo,
          apptPhoneWindow(today: _today, stripStart: '2027-03-10'),
        ))
          '${r['id']}',
      };
      expect(farIds, {'in-start', 'in-end', 'far-strip'});
    });
  });

  group('جلب الأسبوع البعيد من الخادم', () {
    // أسابيع بعيدة ثابتة (2030) — أبعد من أي نافذةٍ افتراضية.
    const prevWeek = '2029-12-29';
    const target = '2030-01-05';
    const nextWeek = '2030-01-12';

    Future<FakeServerBundle> seeded() async {
      final b = FakeServerBundle();
      final a = b.a.repos.appointments;
      a.upsertLocal(_appt('t1', '2030-01-05'));
      a.upsertLocal(_appt('t2', '2030-01-11'));
      a.upsertLocal(_appt('p1', '2030-01-01'));
      a.upsertLocal(_appt('n1', '2030-01-13'));
      await _pushAll(b.a);
      return b;
    }

    test('يُسأل الخادم عن ذلك الأسبوع وحده ويُخزَّن محلياً', () async {
      final b = await seeded();
      addTearDown(b.dispose);
      final fetch = FakeEntityRangeFetch(b.server);
      final r = await ensureApptWeekLoaded(
        b.b.ctx,
        fetch,
        weekStart: target,
        today: _today,
      );
      expect(r, RangeLoadResult.loaded);
      expect(fetch.calls.length, 1);
      expect(fetch.calls.single.from, target);
      expect(fetch.calls.single.to, '2030-01-11');
      // الأسابيع بين اليوم والهدف (وما حوله) لم تُطلب.
      expect(fetch.calls.any((c) => c.from == prevWeek || c.from == nextWeek),
          isFalse);
      final local = {
        for (final x in b.b.repos.appointments.getByDateRange(
            '2029-01-01', '2031-01-01'))
          '${x['id']}',
      };
      expect(local, {'t1', 't2'}, reason: 'صفوف الأسبوع وحده دُمجت محلياً');
      expect(isWeekFetched(b.b.ctx, 'appointments', target), isTrue);
    });

    test('sparse session never claims or merges legacy week coverage', () async {
      final b = await seeded();
      addTearDown(b.dispose);
      final legacy = b.b.ctx;
      final sparse = SyncContext(db: legacy.db, repos: legacy.repos,
        transport: legacy.transport, sparseReplication: true);
      addTearDown(sparse.invalidate);
      final fetch = FakeEntityRangeFetch(b.server);
      expect(apptWeekCovered(ctx: sparse, fetcher: fetch,
        weekStart: '2026-10-24', today: _today), isFalse);
      markWeekFetched(sparse, 'appointments', target);
      expect(apptWeekCovered(ctx: sparse, fetcher: null,
        weekStart: target, today: _today), isFalse);
      expect(await ensureApptWeekLoaded(sparse, fetch,
        weekStart: target, today: _today), RangeLoadResult.failed);
      expect(fetch.calls, isEmpty);
      expect(b.b.repos.appointments.getById('t1'), isNull);
    });

    test('لا إعادة جلب: الأسبوع المسجَّل لا يُسأل عنه ثانيةً', () async {
      final b = await seeded();
      addTearDown(b.dispose);
      final fetch = FakeEntityRangeFetch(b.server);
      await ensureApptWeekLoaded(b.b.ctx, fetch,
          weekStart: target, today: _today);
      await ensureApptWeekLoaded(b.b.ctx, fetch,
          weekStart: target, today: _today);
      expect(fetch.calls.length, 1, reason: 'المسجَّل في sync_meta مغطّى');
      // والنافذة الافتراضية لا تُجلب أصلاً.
      await ensureApptWeekLoaded(b.b.ctx, fetch,
          weekStart: '2026-10-31', today: _today);
      expect(fetch.calls.length, 1);
      expect(
        apptWeekCovered(
          ctx: b.b.ctx,
          fetcher: fetch,
          weekStart: nextWeek,
          today: _today,
        ),
        isFalse,
      );
    });

    test('الشواهد تصل: حذفٌ على جهازٍ آخر يُطبَّق عند الجلب', () async {
      final b = await seeded();
      addTearDown(b.dispose);
      final fetch = FakeEntityRangeFetch(b.server);
      final res1 = await loadEntityRange(b.b.ctx, fetch,
          entity: 'appointments', from: target, to: weekEndYmd(target));
      expect(res1.result, RangeLoadResult.loaded);
      expect(b.b.repos.appointments.getById('t2'), isNotNull);
      b.a.repos.appointments.delete('t2');
      await _pushAll(b.a);
      await loadEntityRange(b.b.ctx, fetch,
          entity: 'appointments', from: target, to: weekEndYmd(target));
      final ids = {
        for (final x in b.b.repos.appointments.getByDateRange(
            target, weekEndYmd(target)))
          '${x['id']}',
      };
      expect(ids, {'t1'}, reason: 'شاهد t2 دُمج فاختفى محلياً');
    });

    test('دون اتصال: لا نداء ولا تسجيل ⇒ «غير محمّل — يحتاج اتصال»', () async {
      final b = await seeded();
      addTearDown(b.dispose);
      final fetch = FakeEntityRangeFetch(b.server);
      b.b.ctx.isOnline = () => false;
      final r = await ensureApptWeekLoaded(b.b.ctx, fetch,
          weekStart: target, today: _today);
      expect(r, RangeLoadResult.offline);
      expect(fetch.calls, isEmpty);
      expect(isWeekFetched(b.b.ctx, 'appointments', target), isFalse);
      expect(
        apptWeekCovered(
          ctx: b.b.ctx,
          fetcher: fetch,
          weekStart: target,
          today: _today,
        ),
        isFalse,
        reason: 'يبقى غير مغطّى فيُعاد عند الاتصال',
      );
    });

    test('تعذّر الخادم ≠ أسبوعٌ فارغ: الفشل لا يُسجَّل، والفارغ يُسجَّل',
        () async {
      final b = await seeded();
      addTearDown(b.dispose);
      final fetch = FakeEntityRangeFetch(b.server)..failNext = true;
      final r = await ensureApptWeekLoaded(b.b.ctx, fetch,
          weekStart: target, today: _today);
      expect(r, RangeLoadResult.failed);
      expect(isWeekFetched(b.b.ctx, 'appointments', target), isFalse);
      // أسبوعٌ بلا مواعيد على الخادم: نجاحٌ فارغ يُسجَّل.
      const empty = '2031-06-07';
      final r2 = await ensureApptWeekLoaded(b.b.ctx, fetch,
          weekStart: empty, today: _today);
      expect(r2, RangeLoadResult.loaded);
      expect(isWeekFetched(b.b.ctx, 'appointments', empty), isTrue);
    });

    test('بلا قناة جلب (الوضع المحلي): كل الأسابيع مغطّاة', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      expect(
        apptWeekCovered(
          ctx: b.b.ctx,
          fetcher: null,
          weekStart: target,
          today: _today,
        ),
        isTrue,
      );
    });

    testWidgets('لافتة الأسبوع: النصّ والمفاتيح', (tester) async {
      Future<void> show(ApptWeekStatus s) => tester.pumpWidget(
            MaterialApp(
              home: Scaffold(body: ApptWeekBanner(status: s, onRetry: () {})),
            ),
          );
      await show(ApptWeekStatus.offline);
      expect(find.byKey(const Key('appt-range-offline')), findsOneWidget);
      expect(find.text('غير محمّل — يحتاج اتصال'), findsOneWidget);
      await show(ApptWeekStatus.loading);
      expect(find.byKey(const Key('appt-range-loading')), findsOneWidget);
      await show(ApptWeekStatus.failed);
      expect(find.byKey(const Key('appt-range-retry')), findsOneWidget);
      await show(ApptWeekStatus.idle);
      expect(find.byKey(const Key('appt-range-offline')), findsNothing);
      expect(find.byKey(const Key('appt-range-loading')), findsNothing);
    });
  });

  group('«بانتظار الرفع»', () {
    test('الصف المكتوب محلياً معلَّم حتى يُقِرّه الخادم', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      b.a.repos.appointments.upsertLocal(_appt('d1', '2030-02-02'));
      final before = b.a.repos.appointments.getById('d1')!;
      expect(apptPendingUpload(before), isTrue);
      await _pushAll(b.a);
      final after = b.a.repos.appointments.getById('d1')!;
      // شاهدٌ سلبي: الشارة تزول بالإقرار (لو لم تُقرأ `_dirty` لبقيت).
      expect(apptPendingUpload(after), isFalse);
      // صفٌّ مشتقٌّ من سجل زيارة ليس صفَّ موعد.
      expect(apptPendingUpload({'_src': 'rec', '_dirty': 1}), isFalse);
      expect(apptPendingUpload({'_dirty': '1'}), isTrue);
      expect(apptPendingUpload(const {}), isFalse);
    });

    testWidgets('الشارة تعرض «بانتظار الرفع»', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: ApptPendingBadge())),
      );
      expect(find.text(kApptPendingLabel), findsOneWidget);
      expect(kApptPendingLabel, 'بانتظار الرفع');
    });
  });

  group('لا تكرار عند إعادة الحفظ', () {
    test('المستودع: حفظان بالمعرّف نفسه = صفٌّ واحد', () {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      final repo = b.a.repos.appointments;
      repo.upsertLocal(_appt('same-id', '2030-03-02'));
      repo.upsertLocal(_appt('same-id', '2030-03-02'));
      expect(repo.getAll().where((r) => r['id'] == 'same-id').length, 1);
    });

    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('p6_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    testWidgets('الهاتف: نقرتا «حفظ» متتاليتان تكتبان موعداً واحداً',
        (tester) async {
      ProviderContainer container() => ProviderContainer(overrides: [
            staffAdminSession(),
            dbDirProvider.overrideWithValue(tmp.path),
          ]);
      final s = container();
      final auth = s.read(authServiceProvider);
      await auth.register('doc@clinic.ly', 'secret12');
      await auth.login('doc@clinic.ly', 'secret12', remember: true);
      s.read(reposProvider).settings.set('app.config', {
        'centerName': 'مركز الاختبار',
        'clinics': ['ع1'],
        'services': ['كشف'],
        'payments': ['كاش'],
      });
      s.dispose();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            staffAdminSession(),
            dbDirProvider.overrideWithValue(tmp.path),
          ],
          child: const DentalApp(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      await tester.tap(find.text('الحجوزات'), warnIfMissed: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const Key('appt-add-toggle')),
          warnIfMissed: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.enterText(find.byKey(const Key('appt-name')), 'نقرتان');
      await tester.ensureVisible(find.byKey(const Key('appt-save')));
      await tester.pumpAndSettle();
      // نقرتان متزامنتان قبل أي إطار/مهمة دقيقة — أسوأ حالات النقر المزدوج.
      final save = tester
          .widget<FilledButton>(find.byKey(const Key('appt-save')))
          .onPressed!;
      save();
      save();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      final c = container();
      addTearDown(c.dispose);
      final rows = c
          .read(reposProvider)
          .appointments
          .getAll()
          .where((r) => r['name'] == 'نقرتان')
          .toList();
      // شاهدٌ سلبي: كان المعرّف يُولَّد داخل الحفظ ⇒ صفّان.
      expect(rows.length, 1);
      expect(tester.takeException(), isNull);
    });
  });
}

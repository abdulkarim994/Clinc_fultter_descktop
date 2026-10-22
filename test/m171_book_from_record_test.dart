/// م171 — حجز موعد من سجل المريض + مربع المواعيد في البطاقة:
///   • patientUpcomingAppointments: ترشيح بالاسم (واستبعاد السميّ بهاتفين
///     صريحين مختلفين)، استثناء الاستراحات والنهائية، ترتيب تاريخ/وقت.
///   • بطاقة المريض: تبويب «المواعيد» بين الديون والأشعة بعدّاده، صفوفه
///     تعرض الموعد، والنقر يبذر يوم الهبوط ويفتح تبويب المواعيد.
///   • «حجز موعد» من ورقة إجراءات البطاقة يبذر مسودة الحجز.
///   • الكمبيوتر: مسودة الحجز تفتح نموذج «موعد جديد» معبأً، ويوم الهبوط
///     يبدأ الجدول الأسبوعي منه.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/utils/week_start.dart'
    show weekStartOf;
import 'package:dental_clinic_flutter/features/appointments/appointments_tab.dart'
    show
        BookingFullScreen,
        apptBookDraftProvider,
        apptCopiedAppointmentProvider,
        apptGoDayProvider,
        apptGoFocusProvider,
        apptRevProvider;
import 'package:dental_clinic_flutter/features/appointments/appt_lifecycle.dart'
    show patientUpcomingAppointments;
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart';
import 'package:dental_clinic_flutter/features/desktop/desktop_shell.dart'
    show desktopTabProvider;
import 'package:dental_clinic_flutter/features/queue/queue_screen.dart'
    show queueAddDraftProvider, queueViewProvider;
import 'package:dental_clinic_flutter/features/patients/patient_profile_screen.dart'
    hide JMap;
import 'package:dental_clinic_flutter/main.dart';
import 'package:flutter/material.dart' hide Row;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('m171_'));
  tearDown(() {
    debugForceDesktopUi = null;
    tmp.deleteSync(recursive: true);
  });

  String ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  DateTime day0() {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day);
  }

  group('م171 — patientUpcomingAppointments (نقية)', () {
    test('ترشيح واستبعاد وترتيب', () {
      final rows = <Map<String, Object?>>[
        // موعدا المريض (غير مرتبين عمداً).
        {
          'id': 'b',
          'name': 'سالم',
          'date': '2026-09-01',
          'time': '10:00',
          'status': 'pending',
        },
        {
          'id': 'a',
          'name': 'سالم',
          'date': '2026-08-20',
          'time': '09:00',
          'status': 'upcoming',
        },
        // سميٌّ بهاتفٍ صريحٍ مختلف ⇒ يُستبعد.
        {
          'id': 'x',
          'name': 'سالم',
          'phone': '0999999999',
          'date': '2026-08-25',
          'time': '11:00',
          'status': 'pending',
        },
        // استراحة وحالة نهائية ⇒ تُستبعدان.
        {
          'id': 'brk',
          'name': 'استراحة',
          'date': '2026-08-21',
          'isBreak': 1,
          'status': 'pending',
        },
        {
          'id': 'done',
          'name': 'سالم',
          'date': '2026-08-22',
          'status': 'completed',
        },
        // اسمٌ آخر ⇒ يُستبعد.
        {
          'id': 'other',
          'name': 'هدى',
          'date': '2026-08-23',
          'status': 'pending',
        },
      ];
      final out = patientUpcomingAppointments(
        rows,
        'سالم',
        phone: '0911111111',
      );
      expect(
        [for (final a in out) a['id']],
        ['a', 'b'],
        reason: 'مرتبة تصاعدياً، بلا السميّ والاستراحة والمكتمل',
      );
      // بلا هاتفٍ للملف: صف الهاتف الصريح يدخل (لا استبعاد احتياطياً).
      final all = patientUpcomingAppointments(rows, 'سالم');
      expect(all.length, 3);
    });
  });

  Future<ProviderContainer> bootPatientProfile(
    WidgetTester tester, {
    bool desktop = false,
    String bookingSystem = 'traditional',
  }) async {
    debugForceDesktopUi = desktop;
    tester.view.physicalSize = desktop
        ? const Size(1600, 1000)
        : const Size(420, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final s = ProviderContainer(
      overrides: [
      staffAdminSession(),
      dbDirProvider.overrideWithValue(tmp.path),
      ],
    );
    final auth = s.read(authServiceProvider);
    await auth.register('doc@clinic.ly', 'secret12');
    await auth.login('doc@clinic.ly', 'secret12', remember: true);
    s.read(reposProvider).settings.set('app.config', {
      'centerName': 'م',
      'clinics': ['ع1'],
      'services': ['حشو'],
      'payments': ['كاش', 'تحويل'],
      'bookingSystem': bookingSystem,
    });
    final repos = s.read(reposProvider);
    repos.records.upsertLocal({
      'id': 'r1',
      'name': 'سالم المريض',
      'date': ymd(day0()),
      'amount': 100,
      'paid': 100,
      'payment': 'كاش',
      'clinic': 'ع1',
      '_t': 'r',
    });
    repos.appointments.upsertLocal({
      'id': 'fut1',
      'name': 'سالم المريض',
      'date': ymd(day0().add(const Duration(days: 5))),
      'time': '10:30',
      'clinic': 'ع1',
      'status': 'pending',
      '_t': 'a',
    });
    s.dispose();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          staffAdminSession(),
          dbDirProvider.overrideWithValue(tmp.path),
        ],
        child: const MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: PatientProfileScreen(
              patientName: 'سالم المريض',
              clinic: 'ع1',
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    return ProviderScope.containerOf(
      tester.element(find.byType(PatientProfileScreen)),
      listen: false,
    );
  }

  group('م171 — بطاقة المريض', () {
    testWidgets('تبويب «المواعيد» بعد الديون وقبل الأشعة وبعدّاده', (
      tester,
    ) async {
      await bootPatientProfile(tester);
      // التبويب حاضر بعدّاد (1) — بين الديون والأشعة.
      expect(find.byKey(const Key('psec-appts')), findsOneWidget);
      expect(find.textContaining('المواعيد (1)'), findsOneWidget);
      final debtsX = tester.getCenter(find.byKey(const Key('psec-debts'))).dx;
      final apptsX = tester.getCenter(find.byKey(const Key('psec-appts'))).dx;
      final xraysX = tester.getCenter(find.byKey(const Key('psec-xrays'))).dx;
      // RTL: الديون يمين المواعيد، والمواعيد يمين الأشعة.
      expect(debtsX, greaterThan(apptsX));
      expect(apptsX, greaterThan(xraysX));
      expect(tester.takeException(), isNull);
    });

    testWidgets('فتح التبويب يعرض الموعد والنقر يبذر يوم الهبوط', (
      tester,
    ) async {
      final c = await bootPatientProfile(tester);
      await tester.tap(find.byKey(const Key('psec-appts')));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('pp-appt-fut1')), findsOneWidget);
      // م172 — زر الحجز صار الزر العائم الدائري السفلي.
      expect(find.byKey(const Key('pp-fab-book')), findsOneWidget);
      final target = ymd(day0().add(const Duration(days: 5)));
      expect(find.textContaining(target.replaceAll('-', '/')), findsOneWidget);
      await tester.tap(find.byKey(const Key('pp-appt-fut1')));
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        c.read(apptGoDayProvider),
        target,
        reason: 'النقر يبذر يوم الحجز للهبوط عليه',
      );
      expect(
        c.read(apptGoFocusProvider)?['id'],
        'fut1',
        reason: 'يُبذر أيضاً رقم الموعد لإبرازه لا اليوم وحده',
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    testWidgets('م468 — حجز الهاتف يختار التاريخ قبل أن يفتح المعالج المعبأ', (
      tester,
    ) async {
      final chosen = day0().add(const Duration(days: 7));
      final chosenDate = ymd(chosen);
      await bootPatientProfile(tester);
      await tester.tap(find.byKey(const Key('psec-appts')));
      // حركة تبديل الزر العائم (تكبير) تحتاج استقراراً قبل النقر.
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('pp-fab-book')),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('patient-book-date-picker')), findsOneWidget);
      tester
          .widget<CalendarDatePicker>(
            find.byKey(const Key('patient-book-date-picker')),
          )
          .onDateChanged(chosen);
      await tester.pump();
      await tester.tap(find.byKey(const Key('patient-book-date-confirm')));
      await tester.pumpAndSettle();
      // بعد اختيار التاريخ تُفتح نافذة الحجز كاملةً، معبأةً بالاسم واليوم.
      expect(find.byType(BookingFullScreen), findsOneWidget);
      expect(find.textContaining(chosenDate), findsOneWidget);
      expect(
          tester
              .widget<TextField>(find.byKey(const Key('appt-name')))
              .controller!
              .text,
        'سالم المريض',
      );
      // إغلاق المعالج ثم رجوع الشاشة — يعود لبطاقة المريض نفسها.
      await tester.tap(
        find.byKey(const Key('appt-cancel')),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
      nav.maybePop();
      await tester.pumpAndSettle();
      expect(find.byType(BookingFullScreen), findsNothing);
      expect(find.byType(PatientProfileScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('م171 — الكمبيوتر: المسودة ويوم الهبوط', () {
    Future<void> bootDesk(
      WidgetTester tester, {
      void Function(ProviderContainer c)? beforeCalendar,
    }) async {
      debugForceDesktopUi = true;
      tester.view.physicalSize = const Size(1600, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final s = ProviderContainer(
        overrides: [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(tmp.path),
        ],
      );
      final auth = s.read(authServiceProvider);
      await auth.register('doc@clinic.ly', 'secret12');
      await auth.login('doc@clinic.ly', 'secret12', remember: true);
      s.read(reposProvider).settings.set('app.config', {
        'centerName': 'مركز الاختبار',
        'clinics': ['ع1', 'ع2', 'ع3'],
        'services': ['حشو'],
        'payments': ['كاش', 'تحويل'],
        'workdayStart': '09:00',
        'workdayEnd': '21:00',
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
      await tester.pump(const Duration(milliseconds: 200));
      final ok = find.byKey(const Key('appt-notif-ok'));
      if (ok.evaluate().isNotEmpty) {
        await tester.tap(ok);
        await tester.pump(const Duration(milliseconds: 200));
      }
      final c = ProviderScope.containerOf(
        tester.element(find.byType(DentalApp)),
        listen: false,
      );
      beforeCalendar?.call(c);
      await tester.tap(find.byKey(const Key('desk-tab-calendar')));
      await tester.pump(const Duration(milliseconds: 400));
    }

    testWidgets('م468 — حجز المكتب التقليدي يمرّر التاريخ المختار للجدول', (
      tester,
    ) async {
      final chosen = day0().add(const Duration(days: 9));
      final target = ymd(chosen);
      final container = await bootPatientProfile(tester, desktop: true);
      await tester.tap(find.byKey(const Key('psec-appts')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pp-fab-book')));
      await tester.pumpAndSettle();
      tester
          .widget<CalendarDatePicker>(
            find.byKey(const Key('patient-book-date-picker')),
          )
          .onDateChanged(chosen);
      await tester.pump();
      await tester.tap(find.byKey(const Key('patient-book-date-confirm')));
      await tester.pumpAndSettle();
      expect(container.read(apptBookDraftProvider)?['date'], target);
      expect(container.read(desktopTabProvider), 'calendar');
      expect(tester.takeException(), isNull);
    });

    testWidgets('م468 — حجز المكتب بالدور يختار التاريخ قبل النموذج المعبأ', (
      tester,
    ) async {
      final chosen = day0().add(const Duration(days: 9));
      final target = ymd(chosen);
      final container = await bootPatientProfile(
        tester,
        desktop: true,
        bookingSystem: 'queue',
      );
      await tester.tap(find.byKey(const Key('psec-appts')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pp-fab-book')));
      await tester.pumpAndSettle();
      tester
          .widget<CalendarDatePicker>(
            find.byKey(const Key('patient-book-date-picker')),
          )
          .onDateChanged(chosen);
      await tester.pump();
      await tester.tap(find.byKey(const Key('patient-book-date-confirm')));
      await tester.pumpAndSettle();
      expect(container.read(queueViewProvider).date, target);
      expect(container.read(queueViewProvider).clinic, 'ع1');
      expect(container.read(queueAddDraftProvider)?['name'], 'سالم المريض');
      expect(container.read(desktopTabProvider), 'calendar');
      expect(tester.takeException(), isNull);
    });

    testWidgets('م468 — المكتب يفتح مسودة الموعد على التاريخ المختار', (
      tester,
    ) async {
      final selectedDate = ymd(day0().add(const Duration(days: 8)));
      await bootDesk(
        tester,
        beforeCalendar: (c) {
        c.read(apptBookDraftProvider.notifier).state = {
          'name': 'سالم المريض',
          'phone': '0912345678',
          'clinic': 'ع2',
            'date': selectedDate,
        };
        },
      );
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('موعد جديد'), findsOneWidget);
      // الاسم والهاتف معبآن والعيادة مقفلة على ع2 (قاعدة م169).
      expect(
          tester
            .widget<TextField>(find.byKey(const Key('appt-form-name')))
              .controller!
              .text,
        'سالم المريض',
      );
      expect(find.text('العيادة: ع2'), findsOneWidget);
      expect(
        find.text(selectedDate),
        findsOneWidget,
        reason: 'تُمرّر المسودة تاريخ الاختيار إلى نموذج المكتب',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('يوم الهبوط يبدأ الجدول الأسبوعي منه', (tester) async {
      final target = ymd(day0().add(const Duration(days: 10)));
      await bootDesk(
        tester,
        beforeCalendar: (c) {
        c.read(apptGoDayProvider.notifier).state = target;
        },
      );
      // إتاحة إطاراتٍ كافية: parent postFrame (فرض عرض الأسبوع) ثم بناء
      // WeeklyScheduler الذي يستهلك يوم الهبوط في initState.
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      // م-مرحلة6 — أسبوعُ يوم الهبوط التقويمي (سبت→جمعة) معروض، واليوم
      // الحالي خارجه (اليوم+10 يقع دائماً في أسبوعٍ لاحق).
      expect(find.byKey(Key('appt-week-empty-$target')), findsOneWidget);
      expect(find.byKey(Key('appt-week-empty-${ymd(day0())}')), findsNothing);
      expect(
        c(tester).read(apptGoDayProvider),
        '',
        reason: 'يُستهلك مرةً ثم يُصفَّر',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('م468 — ينقل أسبوع الكمبيوتر إلى بطاقة الموعد ويبرزها', (
      tester,
    ) async {
      final target = ymd(day0().add(const Duration(days: 10)));
      await bootDesk(
        tester,
        beforeCalendar: (container) {
          container.read(reposProvider).appointments.upsertLocal({
            'id': 'jump-select',
            'name': 'الموعد المحدد',
            'date': target,
            'time': '10:15',
            'clinic': 'ع1',
            'status': 'pending',
            '_t': 'a',
          });
          container.read(apptRevProvider.notifier).state++;
          container.read(apptGoDayProvider.notifier).state = target;
          container.read(apptGoFocusProvider.notifier).state = {
            'id': 'jump-select',
            'date': target,
            'time': '10:15',
            'clinic': 'ع1',
          };
        },
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 180));
      }
      expect(
        find.byKey(const Key('appt-week-card-jump-select')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('appt-week-focused-card')), findsOneWidget);
      expect(c(tester).read(apptGoFocusProvider), isNull);
      expect(tester.takeException(), isNull);
    });

    testWidgets('م468 — نسخ بطاقة الجدول ثم لصقها في يوم آخر', (tester) async {
      final sourceDay = ymd(day0());
      // م-مرحلة6 — الأسبوع تقويميٌّ يبدأ بالسبت: «اليوم+3» قد يقع في
      // الأسبوع التالي، فنلصق في ثلاثاء الأسبوع التالي بعد التنقّل إليه
      // (الحافظة تبقى عبر التنقّل) — مستقبلٌ دائماً أيّاً كان اليوم.
      final ws = weekStartOf(day0());
      final targetDay = ymd(DateTime(ws.year, ws.month, ws.day + 10));
      await bootDesk(
        tester,
        beforeCalendar: (container) {
          container.read(reposProvider).appointments.upsertLocal({
            'id': 'copy-source',
            'name': 'مريض النسخ',
            'phone': '0912345678',
            'date': sourceDay,
            'time': '10:00',
            'clinic': 'ع1',
            'service': 'حشو',
            'durationMin': 30,
            'status': 'confirmed',
            '_t': 'a',
          });
          container.read(apptRevProvider.notifier).state++;
        },
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('appt-week-card-copy-source')),
        findsOneWidget,
      );
      c(tester).read(apptCopiedAppointmentProvider.notifier).state = {
        'id': 'copy-source',
        'name': 'مريض النسخ',
        'phone': '0912345678',
        'date': sourceDay,
        'time': '10:00',
        'clinic': 'ع1',
        'service': 'حشو',
        'durationMin': 30,
        'status': 'confirmed',
      };
      await tester.pump();
      expect(find.byKey(const Key('appt-week-paste-banner')), findsOneWidget);
      await tester.tap(find.byKey(const Key('appt-week-next')));
      await tester.pump(const Duration(milliseconds: 300));

      final targetCell = find.byKey(Key('appt-week-empty-$targetDay'));
      await tester.ensureVisible(targetCell);
      await tester.tap(targetCell, warnIfMissed: false);
      await tester.pumpAndSettle();
      final rows = c(tester).read(reposProvider).appointments.getAll();
      final pasted = rows.singleWhere(
        (row) =>
            row['id'] != 'copy-source' &&
            row['name'] == 'مريض النسخ' &&
            row['date'] == targetDay,
      );
      expect(pasted['clinic'], 'ع1');
      expect(pasted['service'], 'حشو');
      expect(pasted['status'], 'pending');
      expect(c(tester).read(apptCopiedAppointmentProvider), isNull);
      expect(tester.takeException(), isNull);
    });
  });
}

/// قارئ الحاوية من شجرة الاختبار (اختصار).
ProviderContainer Function(WidgetTester) get c =>
    (tester) => ProviderScope.containerOf(
      tester.element(find.byType(DentalApp)),
      listen: false,
    );

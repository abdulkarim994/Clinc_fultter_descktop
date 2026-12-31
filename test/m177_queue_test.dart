/// م177 — إعادة تنظيم الحجز بالدور:
///   • ورقة الإضافة المنبثقة بسلسلة Enter (اسم ⇒ هاتف ⇒ ملاحظات ⇒ حفظ)
///     وتبقى مفتوحةً للتالي — وإلغاء زر + ومربع الإضافة العلوي نهائياً.
///   • شاشة اللوحة الكاملة: العيادة وسطاً بخط كبير، صف تاريخٍ بسهمين،
///     تبويبات «صباحاً/مساءً/الأرشيف» بمؤشرٍ منزلق.
///   • الحجز من بطاقة المريض يتحول تلقائياً للدور عند تفعيله.
///   • طبقة البيانات (quickAdd/م56) بلا مساس — الصف يُكتب بالمستودع.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/utils/js_compat.dart';
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart';
import 'package:dental_clinic_flutter/features/queue/queue_screen.dart'
    show
        QueueBoardScreen,
        queueGoFocusIdProvider,
        queueViewProvider,
        queueWeekdayName;
import 'package:dental_clinic_flutter/features/records/record_saver.dart'
    hide JMap;
import 'package:dental_clinic_flutter/main.dart';
import 'package:flutter/material.dart' hide Row;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('m177_'));
  tearDown(() {
    debugForceDesktopUi = null;
    tmp.deleteSync(recursive: true);
  });

  Future<void> settle(WidgetTester t) async {
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
  }

  Future<ProviderContainer> bootShell(
    WidgetTester t, {
    void Function(ProviderContainer c)? seed,
    bool desktop = false,
  }) async {
    debugForceDesktopUi = desktop;
    t.view.physicalSize = desktop
        ? const Size(1600, 1000)
        : const Size(420, 1100);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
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
      'payments': ['كاش'],
      'bookingSystem': 'queue',
      'queueMorningStart': '10:00',
      'queueSlotMin': 20,
    });
    seed?.call(s);
    s.dispose();
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          staffAdminSession(),
          dbDirProvider.overrideWithValue(tmp.path),
        ],
        child: const DentalApp(),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    final ok = find.byKey(const Key('appt-notif-ok'));
    if (ok.evaluate().isNotEmpty) {
      await t.tap(ok);
      await t.pump(const Duration(milliseconds: 200));
    }
    return ProviderScope.containerOf(
      t.element(find.byType(DentalApp)),
      listen: false,
    );
  }

  Future<void> openBoard(WidgetTester t) async {
    await t.tap(find.text('الحجوزات'), warnIfMissed: false);
    await settle(t);
    await t.tap(find.byKey(const Key('clinic-ع1')), warnIfMissed: false);
    await t.pumpAndSettle();
  }

  group('م177 — لوحة الدور الكاملة', () {
    testWidgets(
      'م468 — تاريخ اختيار العيادة والحجز المسبق يعرضان يوم الأسبوع',
      (t) async {
        final future = DateTime.parse(
          getCurrentDate(),
        ).add(const Duration(days: 4));
        final target =
            '${future.year.toString().padLeft(4, '0')}-'
            '${future.month.toString().padLeft(2, '0')}-'
            '${future.day.toString().padLeft(2, '0')}';
        final container = await bootShell(t);
        container.read(queueViewProvider.notifier).setDate(target);
        await t.tap(find.text('الحجوزات'), warnIfMissed: false);
        await settle(t);
        expect(
          t.widget<Text>(find.byKey(const Key('queue-select-date-label'))).data,
          '$target · ${queueWeekdayName(target)}',
        );
        expect(
          find.textContaining('حجز مسبق ليوم ${queueWeekdayName(target)}'),
          findsOneWidget,
        );
        expect(t.takeException(), isNull);
      },
    );

    testWidgets('م461 — إحصاء العيادة يتبع تاريخ الدور ومغادرته تعيده لليوم', (
      t,
    ) async {
      final future = DateTime.parse(
        getCurrentDate(),
      ).add(const Duration(days: 2));
      final date =
          '${future.year.toString().padLeft(4, '0')}-'
          '${future.month.toString().padLeft(2, '0')}-'
          '${future.day.toString().padLeft(2, '0')}';
      final c = await bootShell(
        t,
        seed: (container) {
          container.read(reposProvider).queue.upsertLocal({
            'id': 'queue-future-1',
            'clinic': 'ع1',
            'clinic_id': 'ع1',
            'date': date,
            'period': 'morning',
            'seq': 1,
            'patient_name': 'موعد مستقبلي',
            'state': 'waiting',
            'status': 'new',
          });
        },
      );
      await t.tap(find.text('الحجوزات'), warnIfMissed: false);
      await settle(t);
      expect(find.text('${queueWeekdayName(date)} · $date'), findsOneWidget);
      c.read(queueViewProvider.notifier).setDate(date);
      await settle(t);
      expect(find.textContaining('1 في الانتظار بتاريخ $date'), findsOneWidget);
      await t.tap(find.text('الرئيسية'), warnIfMissed: false);
      await settle(t);
      expect(
        c.read(queueViewProvider).date,
        getCurrentDate(),
        reason: 'مغادرة تبويب الدور تعيد اليوم عند الرجوع',
      );
    });

    testWidgets('م463 — لمس اسم الدور يفتح الموعد الأقرب ويحدده بإطار', (
      t,
    ) async {
      final c = await bootShell(
        t,
        seed: (container) {
          container.read(reposProvider).queue.upsertLocal({
            'id': 'queue-link-1',
            'clinic': 'ع1',
            'clinic_id': 'ع1',
            'patient_id': 'patient-link-1',
            'date': getCurrentDate(),
            'period': 'morning',
            'seq': 1,
            'patient_name': 'عبدالكريم',
            'phone': '0912345678',
            'est_time': '10:00',
            'state': 'waiting',
            'status': 'new',
          });
          container.read(reposProvider).appointments.upsertLocal({
            'id': 'appointment-link-1',
            'patient_id': 'patient-link-1',
            'name': 'عبدالكريم',
            'phone': '0912345678',
            'clinic': 'ع1',
            'clinic_id': 'ع1',
            'date': getCurrentDate(),
            'time': '11:30',
            'service': 'كشف',
            'status': 'pending',
          });
        },
      );
      await openBoard(t);
      await t.tap(find.byKey(const Key('queue-open-appointment-queue-link-1')));
      await t.pumpAndSettle();
      expect(find.text('مواعيد المريض'), findsOneWidget);
      expect(
        find.byKey(const Key('queue-linked-appt-appointment-link-1')),
        findsOneWidget,
      );
      final selected = t.widget<Material>(
        find.byKey(const Key('queue-linked-appt-card-appointment-link-1')),
      );
      expect((selected.shape as RoundedRectangleBorder).side.width, 2);
      expect(find.textContaining('11:30 ص'), findsOneWidget);
      expect(c.read(queueViewProvider).date, getCurrentDate());
    });

    testWidgets('م463 — لم يحضر يميّز الأرشيف ويتيح الاسترجاع والحذف', (
      t,
    ) async {
      final c = await bootShell(
        t,
        seed: (container) {
          container.read(reposProvider).queue.upsertLocal({
            'id': 'queue-no-show-1',
            'clinic': 'ع1',
            'clinic_id': 'ع1',
            'date': getCurrentDate(),
            'period': 'morning',
            'seq': 1,
            'patient_name': 'مريض لم يحضر',
            'state': 'waiting',
            'status': 'new',
            'est_time': '10:00',
          });
        },
      );
      await openBoard(t);
      final row = find.byKey(const Key('qrow-queue-no-show-1'));
      Future<void> expandRow() async {
        await t.tap(
          find.descendant(of: row, matching: find.byType(CircleAvatar)),
        );
        await t.pumpAndSettle();
      }

      await expandRow();
      await t.tap(find.byKey(const Key('no-show-queue-no-show-1')));
      await settle(t);
      await t.tap(find.byKey(const Key('period-archive')));
      await settle(t);
      expect(
        find.byKey(const Key('queue-archive-attendance-queue-no-show-1')),
        findsOneWidget,
      );
      expect(
        t
            .widget<Card>(find.byKey(const Key('queue-card-queue-no-show-1')))
            .color,
        isNotNull,
      );
      await expandRow();
      expect(find.byKey(const Key('restore-queue-no-show-1')), findsOneWidget);
      expect(
        find.byKey(const Key('delete-archive-queue-no-show-1')),
        findsOneWidget,
      );
      await t.tap(find.byKey(const Key('restore-queue-no-show-1')));
      await settle(t);
      expect(
        c
            .read(reposProvider)
            .queue
            .getByClinicDate('ع1', getCurrentDate())
            .single['state'],
        'waiting',
      );
      await t.tap(find.byKey(const Key('period-morning')));
      await settle(t);
      await expandRow();
      await t.tap(find.byKey(const Key('no-show-queue-no-show-1')));
      await settle(t);
      await t.tap(find.byKey(const Key('period-archive')));
      await settle(t);
      await expandRow();
      await t.tap(find.byKey(const Key('delete-archive-queue-no-show-1')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('q-archive-delete-confirm')));
      await settle(t);
      expect(
        c.read(reposProvider).queue.getByClinicDate('ع1', getCurrentDate()),
        isEmpty,
      );
    });

    testWidgets('م461 — سطح المكتب يتبع تاريخ الدور ثم يعيد اليوم عند الخروج', (
      t,
    ) async {
      final future = DateTime.parse(
        getCurrentDate(),
      ).add(const Duration(days: 2));
      final date =
          '${future.year.toString().padLeft(4, '0')}-'
          '${future.month.toString().padLeft(2, '0')}-'
          '${future.day.toString().padLeft(2, '0')}';
      final c = await bootShell(
        t,
        desktop: true,
        seed: (container) {
          container.read(reposProvider).queue.upsertLocal({
            'id': 'queue-future-desktop',
            'clinic': 'ع1',
            'clinic_id': 'ع1',
            'date': date,
            'period': 'morning',
            'seq': 1,
            'patient_name': 'حجز مستقبلي',
            'state': 'waiting',
            'status': 'new',
          });
        },
      );
      await t.tap(find.byKey(const Key('desk-tab-calendar')));
      await settle(t);
      c.read(queueViewProvider.notifier).setDate(date);
      await settle(t);
      final clinicCard = find.byKey(const Key('clinic-ع1'));
      expect(clinicCard, findsOneWidget);
      expect(
        find.descendant(
          of: clinicCard,
          matching: find.textContaining('1 في الانتظار بتاريخ $date'),
        ),
        findsOneWidget,
      );
      await t.tap(find.byKey(const Key('desk-tab-home')));
      await settle(t);
      expect(c.read(queueViewProvider).date, getCurrentDate());
    });

    testWidgets('الترويسة والتبويبات المنزلقة وأسهم التاريخ — بلا مربع +', (
      t,
    ) async {
      final c = await bootShell(t);
      await openBoard(t);

      // الشاشة الكاملة: العيادة وسطاً بخط كبير والتاريخ الكبير بسهمين.
      expect(find.byKey(const Key('queue-clinic-title')), findsOneWidget);
      expect(find.byKey(const Key('queue-date-title')), findsOneWidget);
      expect(find.text('ع1'), findsOneWidget);
      // هيدر الصدفة مغطى (شاشة مستقلة).
      expect(find.text('متصل الآن'), findsNothing);
      // التبويبات الثلاثة الكبيرة.
      expect(find.byKey(const Key('period-morning')), findsOneWidget);
      expect(find.byKey(const Key('period-evening')), findsOneWidget);
      expect(find.byKey(const Key('period-archive')), findsOneWidget);
      // مربع + العلوي أُلغي نهائياً (قرار المالك).
      expect(find.byKey(const Key('queue-add-toggle')), findsNothing);

      // أسهم التاريخ تبدّل اليوم.
      final today = getCurrentDate();
      expect(c.read(queueViewProvider).date, today);
      await t.tap(find.byKey(const Key('queue-day-next')));
      await settle(t);
      expect(c.read(queueViewProvider).date.compareTo(today), 1);
      await t.tap(find.byKey(const Key('queue-day-prev')));
      await settle(t);
      expect(c.read(queueViewProvider).date, today);

      // التبويب ينزلق ويغير الفترة بالمزود.
      await t.tap(find.byKey(const Key('period-evening')));
      await t.pumpAndSettle();
      expect(c.read(queueViewProvider).period, 'evening');
      expect(t.takeException(), isNull);
    });

    testWidgets('سلسلة Enter: اسم ⇒ هاتف ⇒ ملاحظات ⇒ حفظ وتبقى مفتوحة', (
      t,
    ) async {
      final c = await bootShell(t);
      await openBoard(t);

      await t.tap(find.byKey(const Key('queue-fab-add')), warnIfMissed: false);
      await t.pumpAndSettle();
      expect(find.byKey(const Key('queue-add-name')), findsOneWidget);
      expect(
        t
            .widget<TextField>(find.byKey(const Key('queue-add-name')))
            .style
            ?.fontSize,
        t
            .widget<TextField>(find.byKey(const Key('queue-add-phone')))
            .style
            ?.fontSize,
        reason: 'حقل اسم المريض يساوي الهاتف حجماً كما طلب المالك',
      );
      expect(
        t
            .widget<TextField>(find.byKey(const Key('queue-add-name')))
            .style
            ?.fontSize,
        t
            .widget<TextField>(find.byKey(const Key('queue-add-notes')))
            .style
            ?.fontSize,
        reason: 'الاسم والملاحظات متساويان حجماً',
      );

      // الاسم ثم Enter ⇒ التركيز ينتقل للهاتف.
      await t.enterText(find.byKey(const Key('queue-add-name')), 'سالم');
      await t.testTextInput.receiveAction(TextInputAction.next);
      await t.pumpAndSettle();
      expect(
        FocusScope.of(
          t.element(find.byKey(const Key('queue-add-phone'))),
        ).focusedChild?.context?.widget,
        isNotNull,
      );
      await t.enterText(find.byKey(const Key('queue-add-phone')), '0911111111');
      await t.testTextInput.receiveAction(TextInputAction.next);
      await t.pumpAndSettle();
      await t.enterText(
        find.byKey(const Key('queue-add-notes')),
        'حالة مستعجلة',
      );
      // آخر Enter (done) يحفظ — والنموذج يبقى مفتوحاً بحقولٍ مفرغة.
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();

      final rows = c
          .read(reposProvider)
          .queue
          .getByClinicDate('ع1', getCurrentDate());
      expect(rows, hasLength(1));
      expect(rows.single['patient_name'], 'سالم');
      expect(rows.single['phone'], '0911111111');
      expect(rows.single['notes'], 'حالة مستعجلة');
      expect(rows.single['est_time'], '10:00');
      expect(
        rows.single['durationMin'],
        20,
        reason: 'مدة العلاج الافتراضية ترث queueSlotMin',
      );
      // النموذج ما زال مفتوحاً بعدّاد «أُضيف 1».
      expect(find.byKey(const Key('queue-add-name')), findsOneWidget);
      expect(find.byKey(const Key('queue-add-count')), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    testWidgets('م456 — وقت بدء ومدة افتراضيان مع تعديل يدوي للحجز', (t) async {
      final c = await bootShell(t);
      await openBoard(t);
      await t.tap(find.byKey(const Key('queue-fab-add')), warnIfMissed: false);
      await t.pumpAndSettle();
      expect(
        t
            .widget<TextField>(find.byKey(const Key('queue-add-time')))
            .controller!
            .text,
        '10:00 ص',
      );
      expect(
        t
            .widget<TextField>(find.byKey(const Key('queue-add-duration')))
            .controller!
            .text,
        '20',
      );
      await t.enterText(find.byKey(const Key('queue-add-name')), 'مريض مخصص');
      await t.enterText(find.byKey(const Key('queue-add-time')), '10:45');
      await t.enterText(find.byKey(const Key('queue-add-duration')), '40');
      await t.tap(find.byKey(const Key('queue-add-go')));
      await t.pumpAndSettle();
      final rows = c
          .read(reposProvider)
          .queue
          .getByClinicDate('ع1', getCurrentDate());
      final row = rows.singleWhere((r) => r['patient_name'] == 'مريض مخصص');
      expect(row['est_time'], '10:45');
      expect(row['durationMin'], 40);
      expect(row['est_manual'], 1);
    });
  });

  group('م177 — الحجز من بطاقة المريض (تبديل تلقائي)', () {
    testWidgets('نوع الحجز «بالدور» ⇒ اختيار تاريخ ثم لوحةٌ بورقةٍ معبأة', (
      t,
    ) async {
      final chosenDay = DateTime.parse(
        getCurrentDate(),
      ).add(const Duration(days: 5));
      final targetDate =
          '${chosenDay.year.toString().padLeft(4, '0')}-'
          '${chosenDay.month.toString().padLeft(2, '0')}-'
          '${chosenDay.day.toString().padLeft(2, '0')}';
      final container = await bootShell(
        t,
        seed: (s) {
          saveNewRecord(
            s.read(reposProvider),
            {
              'clinics': ['ع1'],
              'services': ['حشو'],
              'payments': ['كاش'],
            },
            SaveRecordInput(
              name: 'هدى',
              date: getCurrentDate(),
              amount: 100,
              clinic: 'ع1',
              service: 'حشو',
              payment: 'كاش',
            ),
          );
        },
      );
      // فتح بطاقة المريضة من السجلات.
      await t.tap(find.text('السجلات'), warnIfMissed: false);
      await settle(t);
      await t.enterText(find.byKey(const Key('patient-search')), 'هدى');
      await settle(t);
      await t.tap(
        find.byKey(const Key('patient-card-هدى')),
        warnIfMissed: false,
      );
      await settle(t);
      await t.tap(find.byKey(const Key('psec-appts')), warnIfMissed: false);
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('pp-fab-book')), warnIfMissed: false);
      await t.pumpAndSettle();
      expect(find.byKey(const Key('patient-book-date-picker')), findsOneWidget);
      t
          .widget<CalendarDatePicker>(
            find.byKey(const Key('patient-book-date-picker')),
          )
          .onDateChanged(chosenDay);
      await t.pump();
      await t.tap(find.byKey(const Key('patient-book-date-confirm')));
      await t.pumpAndSettle();
      expect(container.read(queueViewProvider).date, targetDate);

      // لوحة الدور فُتحت على عيادة المريضة وورقة الإضافة معبأة باسمها.
      expect(find.byType(QueueBoardScreen), findsOneWidget);
      expect(
        t
            .widget<TextField>(find.byKey(const Key('queue-add-name')))
            .controller!
            .text,
        'هدى',
      );
      expect(t.takeException(), isNull);
    });

    testWidgets('م468 — اختيار حجز الدور من الملف يفتح اليوم ويبرز صف المريض', (
      t,
    ) async {
      final date = DateTime.parse(
        getCurrentDate(),
      ).add(const Duration(days: 5));
      final target =
          '${date.year.toString().padLeft(4, '0')}-'
          '${date.month.toString().padLeft(2, '0')}-'
          '${date.day.toString().padLeft(2, '0')}';
      late String queueId;
      final container = await bootShell(
        t,
        seed: (container) {
          saveNewRecord(
            container.read(reposProvider),
            {
              'clinics': ['ع1'],
              'services': ['حشو'],
              'payments': ['كاش'],
            },
            SaveRecordInput(
              name: 'هدى',
              date: getCurrentDate(),
              amount: 100,
              clinic: 'ع1',
              service: 'حشو',
              payment: 'كاش',
            ),
          );
          final queue = container.read(queueViewProvider.notifier);
          queue.openClinic('ع1');
          queue.setDate(target);
          final row = queue.quickAdd(
            patientId: container.read(reposProvider).patients.getAll().single['id'] as String,
            name: 'هدى',
            phone: '0912345678',
            estimatedTime: '10:20',
            durationMin: 20,
          );
          queueId = '${row!['id']}';
        },
      );
      await t.tap(find.text('السجلات'), warnIfMissed: false);
      await settle(t);
      await t.enterText(find.byKey(const Key('patient-search')), 'هدى');
      await settle(t);
      await t.tap(
        find.byKey(const Key('patient-card-هدى')),
        warnIfMissed: false,
      );
      await settle(t);
      await t.tap(find.byKey(const Key('psec-appts')), warnIfMissed: false);
      await t.pumpAndSettle();
      final patientQueueAppointment = find.byKey(Key('pp-appt-queue:$queueId'));
      expect(patientQueueAppointment, findsOneWidget);
      await t.tap(patientQueueAppointment);
      await t.pumpAndSettle();
      expect(find.byType(QueueBoardScreen), findsOneWidget);
      expect(find.byKey(Key('queue-card-$queueId')), findsOneWidget);
      expect(
        container.read(queueGoFocusIdProvider),
        isNull,
        reason: 'يُستهلك التركيز بعد إبراز الصف المحدد',
      );
      expect(container.read(queueViewProvider).date, target);
      expect(t.takeException(), isNull);
    });
  });
}

import 'dart:async';
import 'dart:convert';
import 'package:dental_clinic_flutter/core/utils/js_compat.dart' show getCurrentDate;
import 'package:dental_clinic_flutter/data/push/android_booking_push.dart';

import 'package:dental_clinic_flutter/data/cloud/booking_alerts_transport.dart';
import 'package:dental_clinic_flutter/data/sync/booking_alert_event.dart';
import 'package:dental_clinic_flutter/features/notifications/booking_alerts_screen.dart';
import 'package:dental_clinic_flutter/features/notifications/clinic_delivery_acker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, Object?> _ev(String id, {Object? booking, String? delivered, String? read, String status = 'sent'}) => {
  'event_id': id, 'entity': 'appointments', 'booking_id': 'b$id', 'clinic_id': 'c1',
  'revision': 1, 'status': status, 'event_seq': 1,
  'my_delivered_at': delivered, 'my_read_at': read, 'booking': booking,
};

class _Repo implements BookingAlertsRepository {
  _Repo(this.events);
  final List<BookingAlertEvent> events;
  final acked = <String>[];
  final changes = StreamController<void>.broadcast();
  @override
  Stream<void> clinicInboxChanges() => changes.stream;
  @override
  Future<BookingAlertPage> getClinicInbox({String? after, int limit = 50}) async =>
      BookingAlertPage(events: events);
  @override
  Future<Set<String>> markReceivedMany(List<String> ids) async {
    acked.addAll(ids);
    return ids.toSet();
  }
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('${i.memberName}');
}

void main() {
  // Synthetic output from sealBookingNotice in the deployed Deno sender.
  test('Deno sender to Android, bound to delivery and expiry', () {
    const cipher =
        'cZkfBgnGe1K-Rby89OrbEtgeV8vH47r4TZ9VK5T89ybHvhHzz40Lj_QLvQZM7oQHrxgRkd1XJQ2KpXyYDGgGqEBVnpZTjvsJsmmh82FLBcDPkV2thXM_0rVgmH25A-3CK8WkdryflEugbTAx5eR_bt6eqM0u9aLXHYY';
    final key = base64.encode(utf8.encode('0' * 32));
    final notice = openBookingNotice(cipher, key, 'event', 'device');
    expect(notice?.title, 'تجربة / فحص');
    expect(notice?.body, contains('6:05'));
    expect(openBookingNotice(cipher, key, 'event', 'other'), isNull);
    expect(openBookingNotice(cipher, key, 'other', 'device'), isNull);
    expect(
      openBookingNotice(
        cipher,
        key,
        'event',
        'device',
        now: DateTime.utc(2101),
      ),
      isNull,
    );
  });
  test('subject line: name / service, with graceful fallbacks', () {
    expect(bookingSubjectLine({'patient_name': 'حسن محمد', 'service': 'حشو عصب'}), 'حسن محمد / حشو عصب');
    expect(bookingSubjectLine({'name': 'حسن محمد', 'service': ' '}), 'حسن محمد');
    expect(bookingSubjectLine({'service': 'تنظيف'}), 'تنظيف');
    expect(bookingSubjectLine(null), isNull);
    expect(bookingSubjectLine({'name': '', 'patient_name': ''}), isNull);
  });

  test('event parses subject and owner times/recipients', () {
    final e = BookingAlertEvent.fromJson({
      ..._ev('1', booking: {'patient_name': 'حسن محمد', 'service': 'حشو عصب'}, status: 'read'),
      'first_delivered_at': '2026-12-23T10:00:00Z',
      'first_read_at': '2026-12-23T10:05:00Z',
      'recipients': [
        {'user_id': 'u1', 'label': 'karem', 'delivered_at': '2026-12-23T10:00:00Z', 'read_at': '2026-12-23T10:05:00Z'},
        {'user_id': 'u2', 'label': 'x', 'delivered_at': null, 'read_at': null},
      ],
    });
    expect(e.subject, 'حسن محمد / حشو عصب');
    expect(bookingInboxSubject(e), 'حسن محمد / حشو عصب');
    expect(e.recipients.length, 2);
    expect(e.recipients[1].deliveredAt, isNull); // per-account independence
    expect(e.firstReadAt!.isAfter(e.firstDeliveredAt!), isTrue);
    expect(bookingReceiptTimesLine(e), contains('تم التسليم'));
    expect(bookingReceiptTimesLine(e), contains('تمت القراءة'));
  });

  test('without name/service falls back to booking status', () {
    final e = BookingAlertEvent.fromJson(_ev('2', booking: null));
    expect(bookingInboxSubject(e), contains('الحالة'));
  });

  testWidgets('badge: ✓ grey when not delivered, grey ✓✓ delivered, blue ✓✓ read', (t) async {
    Future<Icon> iconOf(BookingAlertEvent e) async {
      await t.pumpWidget(MaterialApp(home: Scaffold(body: BookingAlertReadBadge(event: e, compact: true))));
      return t.widget<Icon>(find.byType(Icon).first);
    }
    final sent = await iconOf(BookingAlertEvent.fromJson(_ev('a')));
    expect(sent.icon, Icons.done_rounded);
    final del = await iconOf(BookingAlertEvent.fromJson({..._ev('b', status: 'delivered'), 'delivered_count': 1}));
    expect(del.icon, Icons.done_all_rounded);
    expect(del.color, isNot(const Color(0xFF34B7F1)));
    final read = await iconOf(BookingAlertEvent.fromJson(_ev('c', status: 'read')));
    expect(read.icon, Icons.done_all_rounded);
    expect(read.color, const Color(0xFF34B7F1));
  });

  testWidgets('tapping the badge shows delivery and read hours per account', (t) async {
    final e = BookingAlertEvent.fromJson({
      ..._ev('d', status: 'read'),
      'first_delivered_at': '2026-12-23T10:00:00Z',
      'first_read_at': '2026-12-23T10:05:00Z',
      'recipients': [
        {'user_id': 'u1', 'label': 'karem', 'delivered_at': '2026-12-23T10:00:00Z', 'read_at': '2026-12-23T10:05:00Z'},
      ],
    });
    await t.pumpWidget(MaterialApp(home: Scaffold(body: BookingAlertReadBadge(event: e))));
    expect(find.byKey(const Key('booking-receipt-times')), findsOneWidget);
    await t.tap(find.byKey(const Key('booking-receipt-tap')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('booking-receipt-info')), findsOneWidget);
    expect(find.textContaining('karem'), findsOneWidget);
  });

  test('only a newly posted tray alert earns a delivery receipt',()async{
    TestWidgetsFlutterBinding.ensureInitialized();
    BookingAlertEvent event(int seq)=>BookingAlertEvent.fromJson({
      ..._ev('u$seq',booking:{'date':getCurrentDate()}),
      'event_seq':seq,'notify_kind':'created','auto_send':true,
    });
    final repo=_Repo([event(1)]);
    final displayed=<String>[];
    final monitor=ClinicDeliveryAcker(repo,post:(e)async{
      displayed.add(e.eventId);return e.eventId=='u2';
    });
    await monitor.sync();
    expect(repo.acked,isEmpty);
    repo.events.insertAll(0,[event(3),event(2)]);
    await monitor.sync();
    await monitor.sync();
    expect(displayed,['u2','u3']);
    expect(repo.acked,['u2']);
    monitor.dispose();
  });

  test('poll and realtime updates are never delivery on their own',()async{
    TestWidgetsFlutterBinding.ensureInitialized();
    final repo=_Repo([BookingAlertEvent.fromJson(_ev('u1'))]);
    final monitor=ClinicDeliveryAcker(repo)..start();
    repo.changes.add(null);
    await Future<void>.delayed(Duration.zero);
    expect(repo.acked,isEmpty);
    monitor.dispose();
  });

  test('detailed notice has accurate time, distinct cancellation and no stale alerts',(){
    BookingNotice? copy(String time,String status,{bool cancel=false})=>
      bookingNotificationCopy(BookingEventDetails(event:BookingAlertEvent.fromJson({
        ..._ev('1'),'booking_status':cancel?'cancelled':'scheduled'}),
        booking:{'name':'مريض','service':'حشو','time':time,'status':status}));
    expect(copy('18:00','pending'),(title:'مريض / حشو',body:'الساعة 6:00 مساءً'));
    expect(copy('00:05','pending')!.body,'الساعة 12:05 صباحًا');
    expect(copy('','pending')!.body,contains('بانتظارك'));
    expect(copy('','cancelled',cancel:true)!.title,startsWith('إلغاء موعد'));
    expect(copy('18:00','completed'),isNull);
    expect(copy('18:00','cancelled'),isNull);
  });
}

/// تسليم الإشعار (✓✓ رمادية) بمجرد وصوله لجهاز حساب العيادة — لا بفتح الشاشة.
///
/// السبب الجذري لعدم ظهور «تم التسليم»: لم يكن أي مسار يستدعي
/// `ack_booking_events_delivered` إلا عند فتح شاشة التنبيهات يدوياً (وفي
/// الإنتاج: 0 تسليم عبر realtime، و67 من 108 محاولة دفع فاشلة). هذه الخدمة
/// تعمل ما دام تطبيق حساب العيادة مفتوحاً: عند البدء، وعند كل بث
/// `clinic-inbox`، وعند العودة للواجهة، وكل دقيقة كاحتياط، فتجلب الأحداث غير
/// المسلَّمة لهذا الحساب وتؤكّدها. التسليم لكل حساب مستقل (الخادم يكتب صفّ
/// هذا الحساب فقط)، والقراءة لا تتأثر.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../data/cloud/booking_alerts_transport.dart';

class ClinicDeliveryAcker with WidgetsBindingObserver {
  ClinicDeliveryAcker(
    this.repository, {
    this.poll = const Duration(minutes: 1),
    this.onError,
  });

  final BookingAlertsRepository repository;
  final Duration poll;
  final void Function(Object error)? onError;

  StreamSubscription<void>? _sub;
  Timer? _timer;
  bool _running = false;
  bool _again = false;
  bool _disposed = false;
  int acked = 0;

  void start() {
    WidgetsBinding.instance.addObserver(this);
    _sub = repository.clinicInboxChanges().listen(
      (_) => unawaited(sync()),
      onError: (Object e, StackTrace _) => onError?.call(e),
    );
    _timer = Timer.periodic(poll, (_) => unawaited(sync()));
    unawaited(sync());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(sync());
  }

  /// يجلب أحدث صفحة ويؤكّد ما لم يُسلَّم بعد لهذا الحساب. آمن للتكرار.
  Future<void> sync() async {
    if (_disposed) return;
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    try {
      do {
        _again = false;
        final page = await repository.getClinicInbox(limit: 100);
        final pending = [
          for (final e in page.events)
            if (e.myDeliveredAt == null && !e.isReadByMe) e.eventId,
        ];
        if (pending.isNotEmpty && !_disposed) {
          final done = await repository.markReceivedMany(pending);
          acked += done.length;
        }
      } while (_again && !_disposed);
    } catch (e) {
      onError?.call(e);
    } finally {
      _running = false;
    }
  }

  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _sub?.cancel();
    _timer?.cancel();
  }
}

/// يُشاهَد من الـshell؛ يعمل فقط لحساب عيادة فعّال وغير مقفل.
final clinicDeliveryAckerProvider = Provider<void>((ref) {
  final auth = ref.watch(authProvider);
  final membership = ref.watch(membershipProvider);
  final repository = ref.watch(bookingAlertsRepositoryProvider);
  final eligible =
      auth is SignedIn &&
      repository != null &&
      membership.membership?.isClinicScoped == true &&
      membership.membership?.active == true &&
      !membership.locked &&
      !membership.permissionLeaseExpired;
  if (!eligible) return;
  final acker = ClinicDeliveryAcker(repository)..start();
  ref.onDispose(acker.dispose);
});

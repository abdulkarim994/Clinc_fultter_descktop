/// واجهة تنبيهات الحجوزات لحسابات العيادات، مع مكوّن علامة القراءة للمالك.
///
/// هذه الشاشة لا تنشئ قناة مصادقة جديدة؛ تستقبل مستودعاً مرتبطاً بجلسة
/// التطبيق من الطبقة العليا. لذلك يمكن استخدامها في الهاتف والمكتب معاً،
/// وتبقى قابلة للاختبار دون تشغيل Supabase.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../data/cloud/booking_alerts_transport.dart';
import '../../core/widgets/app_toast.dart' show showAppToast;

/// علامتا الصح اللتان تظهران بجانب الموعد عند المالك.
/// الرمادي = لم يقرأه أي حساب عيادة، الأزرق = قرأه حساب واحد على الأقل.

String _hhmm(DateTime? t) {
  if (t == null) return '—';
  final l = t.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  final now = DateTime.now();
  final sameDay =
      l.year == now.year && l.month == now.month && l.day == now.day;
  final time = '${two(l.hour)}:${two(l.minute)}';
  return sameDay ? time : '${l.year}-${two(l.month)}-${two(l.day)} $time';
}

/// «تم التسليم HH:mm · تمت القراءة HH:mm» for the owner (WhatsApp message info).
String bookingReceiptTimesLine(BookingAlertEvent e) {
  final d = e.firstDeliveredAt ?? e.myDeliveredAt;
  final r = e.firstReadAt ?? e.myReadAt;
  final parts = <String>[
    if (d != null) 'تم التسليم ${_hhmm(d)}',
    if (r != null) 'تمت القراءة ${_hhmm(r)}',
  ];
  return parts.join(' · ');
}

Future<void> showBookingReceiptInfo(
  BuildContext context,
  BookingAlertEvent e,
) => showDialog<void>(
  context: context,
  builder: (_) => BookingReceiptInfoDialog(event: e),
);

class BookingReceiptInfoDialog extends StatelessWidget {
  const BookingReceiptInfoDialog({
    super.key,
    required this.event,
    this.onResend,
    this.busy = false,
    this.message,
    this.error = false,
    this.offline = false,
  });
  final BookingAlertEvent event;
  final VoidCallback? onResend;
  final bool busy, error, offline;
  final String? message;

  @override
  Widget build(BuildContext context) {
    final e = event;
    final readers = e.readBy
        .map((r) => r.label.trim().isEmpty ? 'حساب العيادة' : r.label)
        .join('، ');
    final color = Theme.of(context).colorScheme;
    Widget line(
      String text,
      DateTime? time,
      bool confirmed, {
      bool read = false,
    }) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Icon(
            confirmed ? Icons.done_all_rounded : Icons.schedule_rounded,
            color: confirmed && read
                ? const Color(0xFF2084C2)
                : color.onSurfaceVariant,
            size: 20,
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 14))),
          Text(
            _hhmm(time),
            textDirection: TextDirection.ltr,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
    return AlertDialog(
      key: const Key('booking-receipt-info'),
      insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
      scrollable: true,
      title: const Text('حالة تنبيه الحجز'),
      content: SizedBox(
        width: 360,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              e.isRead
                  ? (readers.isEmpty ? 'تمت القراءة' : 'قرأه: $readers')
                  : e.deliveryLabel,
              style: TextStyle(
                color: color.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            line(
              'التسليم',
              e.firstDeliveredAt ?? e.myDeliveredAt,
              e.isDelivered,
            ),
            line('القراءة', e.firstReadAt ?? e.myReadAt, e.isRead, read: true),
            if (e.recipients.isNotEmpty) const Divider(height: 20),
            for (final r in e.recipients)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  '${r.label.trim().isEmpty ? 'حساب عيادة' : r.label} · تسليم ${_hhmm(r.deliveredAt)} · قراءة ${_hhmm(r.readAt)}',
                  style: const TextStyle(fontSize: 13),
                ),
              ),
            if (offline) const Text('آخر حالة مؤكدة · لا يوجد اتصال'),
            if (message != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  message!,
                  key: const Key('booking-alert-resend-status'),
                  style: TextStyle(
                    color: error ? color.error : color.primary,
                    fontSize: 13,
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('إغلاق'),
        ),
        if (onResend != null && !e.isRead)
          FilledButton.icon(
            key: const Key('booking-alert-resend'),
            onPressed: busy ? null : onResend,
            icon: busy
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.notifications_active_outlined, size: 18),
            label: const Text('إعادة إرسال التنبيه'),
          ),
      ],
    );
  }
}

class BookingAlertReadBadge extends StatelessWidget {
  const BookingAlertReadBadge({
    super.key,
    required this.event,
    this.onResend,
    this.resending = false,
    this.compact = false,
    this.interactive = true,
    this.statusMessage,
    this.messageIsError = false,
  });

  final BookingAlertEvent? event;
  final VoidCallback? onResend;
  final bool resending;
  final bool compact;
  final bool interactive;
  final String? statusMessage;
  final bool messageIsError;

  @override
  Widget build(BuildContext context) {
    final read = event?.isRead ?? false;
    // WhatsApp semantics. ✓ sent · grey ✓✓ delivered to any clinic account ·
    // blue ✓✓ read by any account.
    final (IconData icon, Color color) = event == null
        ? (Icons.schedule_rounded, Colors.grey.shade500)
        : read
        ? (Icons.done_all_rounded, const Color(0xFF34B7F1))
        : event!.status == 'no_recipients'
        ? (Icons.error_outline_rounded, Colors.orange)
        : event!.isDelivered
        ? (Icons.done_all_rounded, Colors.grey.shade600)
        : event!.status == 'sent'
        ? (Icons.done_rounded, Colors.grey.shade600)
        : (Icons.done_rounded, Colors.grey.shade500);
    final labels =
        event?.readBy
            .map((receipt) => receipt.label)
            .where((label) => label.trim().isNotEmpty) ??
        const <String>[];
    final label = labels.isEmpty ? '' : labels.join('، ');
    final times = event == null ? '' : bookingReceiptTimesLine(event!);
    final stateLabel =
        (read
            ? (label.isEmpty ? 'تمت القراءة' : 'قرأه: $label')
            : (event?.deliveryLabel ?? 'بانتظار تأكيد التنبيه')) +
        (times.isEmpty ? '' : '\n$times');
    Widget check = Tooltip(
      message: stateLabel,
      child: Semantics(
        label: stateLabel,
        child: Icon(icon, size: compact ? 16 : 18, color: color),
      ),
    );
    final ev = event;
    if (interactive && ev != null && ev.status != '') {
      check = InkWell(
        key: const Key('booking-receipt-tap'),
        onTap: () => showBookingReceiptInfo(context, ev),
        child: Padding(padding: const EdgeInsets.all(4), child: check),
      );
    }
    if (compact) return check;
    final canResend = onResend != null && !read;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (statusMessage != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              statusMessage!,
              key: const Key('booking-alert-resend-status'),
              style: TextStyle(
                color: messageIsError
                    ? Theme.of(context).colorScheme.error
                    : Theme.of(context).colorScheme.onSurfaceVariant,
                fontSize: 12,
              ),
            ),
          ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            check,
            if (times.isNotEmpty) ...[
              const SizedBox(width: 6),
              Text(
                times,
                key: const Key('booking-receipt-times'),
                style: TextStyle(
                  fontSize: 11,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (canResend) ...[
              const SizedBox(width: 6),
              TextButton.icon(
                key: const Key('booking-alert-resend'),
                onPressed: resending ? null : onResend,
                icon: resending
                    ? const SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.notifications_active_outlined, size: 16),
                label: const Text('إرسال تنبيه جديد'),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  minimumSize: const Size(0, 32),
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

class BookingAlertsInboxScreen extends StatefulWidget {
  const BookingAlertsInboxScreen({
    super.key,
    required this.repository,
    this.onBookingOpened,
    this.initialEventId,
    this.canOpenBooking,
  });

  final BookingAlertsRepository repository;
  final ValueChanged<BookingEventDetails>? onBookingOpened;
  final String? initialEventId;
  final bool Function()? canOpenBooking;

  @override
  State<BookingAlertsInboxScreen> createState() =>
      _BookingAlertsInboxScreenState();
}

class _BookingAlertsInboxScreenState extends State<BookingAlertsInboxScreen> {
  final _events = <BookingAlertEvent>[];
  String? _cursor;
  Object? _error;
  bool _loading = false;
  bool _loadingMore = false;
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    _load();
    _listenLive();
    final eventId = widget.initialEventId;
    if (eventId != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _open(eventId);
      });
    }
  }

  StreamSubscription<void>? _live;
  Timer? _liveDebounce;

  /// A new event for this account arrives over `clinic-inbox:<uid>`. Refresh
  /// quietly (no spinner) so the new booking shows immediately and is
  /// acknowledged as delivered by [_recordReceipts].
  void _listenLive() {
    _live = widget.repository.clinicInboxChanges().listen(
      (_) {
        _liveDebounce?.cancel();
        _liveDebounce = Timer(const Duration(milliseconds: 250), () {
          if (mounted) _load(quiet: true);
        });
      },
      onError: (_) {
        // Realtime is best-effort; pull-to-refresh and the refresh button
        // still work and the server keeps the event.
      },
    );
  }

  @override
  void dispose() {
    _liveDebounce?.cancel();
    _live?.cancel();
    super.dispose();
  }

  Future<void> _load({bool more = false, bool quiet = false}) async {
    if (widget.canOpenBooking?.call() == false) return;
    if (more ? _loadingMore : false) return;
    setState(() {
      if (more) {
        _loadingMore = true;
      } else if (!quiet) {
        _loading = true;
        _error = null;
      }
    });
    try {
      final page = await widget.repository.getClinicInbox(
        after: more ? _cursor : null,
      );
      if (!mounted || widget.canOpenBooking?.call() == false) return;
      final loadedEvents = page.events;
      setState(() {
        if (!more) {
          if (quiet) {
            // Merge the newest page without dropping already loaded older ones.
            final fresh = {for (final e in loadedEvents) e.eventId};
            final older = _events.where((e) => !fresh.contains(e.eventId));
            final merged = [...loadedEvents, ...older];
            _events
              ..clear()
              ..addAll(merged);
          } else {
            _events
              ..clear()
              ..addAll(loadedEvents);
          }
          _error = null;
        } else {
          final indices = {
            for (var i = 0; i < _events.length; i++) _events[i].eventId: i,
          };
          for (final event in loadedEvents) {
            final index = indices[event.eventId];
            if (index == null) {
              _events.add(event);
            } else {
              _events[index] = event;
            }
          }
        }
        if (!quiet || more || _cursor == null) _cursor = page.nextCursor;
        _loading = false;
        _loadingMore = false;
      });
    } catch (error) {
      if (!mounted || widget.canOpenBooking?.call() == false) return;
      setState(() {
        _error = error;
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  Future<void> _open(String eventId) async {
    if (_opening || widget.canOpenBooking?.call() == false) return;
    _opening = true;
    try {
      final details = await widget.repository.getEventDetails(eventId);
      if (!mounted || widget.canOpenBooking?.call() == false) return;
      // The RPC is idempotent per recipient. Another clinic user's read must
      // not prevent this recipient's own read receipt from being recorded.
      {
        final receipt = await widget.repository.markRead(
          details.event.eventId,
          details.event.revision,
        );
        if (!mounted || widget.canOpenBooking?.call() == false) return;
        final index = _events.indexWhere((item) => item.eventId == eventId);
        if (index >= 0 && mounted) {
          final current = details.event;
          setState(() {
            _events[index] = current.copyWith(
              status: 'read',
              myReadAt: receipt.readAt,
              myDeliveredAt: _events[index].myDeliveredAt ?? receipt.readAt,
              readBy: [
                ...current.readBy.where((r) => r.userId != receipt.userId),
                receipt,
              ],
            );
          });
        }
      }
      if (!mounted || widget.canOpenBooking?.call() == false) return;
      if (widget.onBookingOpened != null) {
        widget.onBookingOpened!(details);
      } else {
        await showModalBottomSheet<void>(
          context: context,
          showDragHandle: true,
          isScrollControlled: true,
          builder: (_) => BookingAlertDetailSheet(details: details),
        );
      }
    } catch (error) {
      if (!mounted || widget.canOpenBooking?.call() == false) return;
      showAppToast(context, '$error');
    } finally {
      _opening = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('تنبيهات الحجوزات'),
        actions: [
          IconButton(
            key: const Key('booking-alert-refresh'),
            tooltip: 'تحديث',
            onPressed: _loading ? null : () => _load(),
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: _body(),
    );
  }

  Widget _body() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null && _events.isEmpty) {
      return Center(
        child: FilledButton.icon(
          onPressed: () => _load(),
          icon: const Icon(Icons.refresh_rounded),
          label: Text('تعذّر التحميل — حاول مجدداً'),
        ),
      );
    }
    if (_events.isEmpty) {
      return const Center(child: Text('لا توجد تنبيهات حجوزات جديدة'));
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        padding: const EdgeInsets.all(12),
        itemCount: _events.length + (_cursor == null ? 0 : 1),
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (context, index) {
          if (index == _events.length) {
            return Center(
              child: OutlinedButton(
                onPressed: _loadingMore ? null : () => _load(more: true),
                child: Text(_loadingMore ? 'جارٍ التحميل…' : 'تحميل المزيد'),
              ),
            );
          }
          final event = _events[index];
          return Card(
            child: ListTile(
              key: Key('booking-alert-${event.eventId}'),
              onTap: () => _open(event.eventId),
              leading: CircleAvatar(
                child: Icon(
                  event.entity == 'queue_patients'
                      ? Icons.format_list_numbered_rounded
                      : Icons.event_available_rounded,
                ),
              ),
              title: Row(
                children: [
                  Flexible(
                    child: Text(
                      _bookingTitle(event),
                      style: event.isNewForMe
                          ? const TextStyle(fontWeight: FontWeight.w800)
                          : null,
                    ),
                  ),
                  if (event.isNewForMe) ...[
                    const SizedBox(width: 8),
                    Container(
                      key: Key('booking-alert-new-${event.eventId}'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF25D366),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Text(
                        'جديد',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              subtitle: Text(
                '${bookingInboxSubject(event)} · ${event.deliveryLabel}\nالعيادة: ${event.clinicId} · رقم الحجز: ${event.bookingId}',
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: BookingAlertReadBadge(event: event, compact: true),
            ),
          );
        },
      ),
    );
  }
}

String _bookingTitle(BookingAlertEvent event) {
  if (event.entity == 'queue_patients') {
    return event.bookingKind == 'review' ? 'مراجعة في الدور' : 'دور جديد';
  }
  return event.bookingKind == 'review' ? 'موعد متابعة' : 'موعد جديد';
}

/// «اسم المريض / نوع العلاج» بدل «قادم/مكتمل»؛ عند غيابهما نعود للحالة.
String bookingInboxSubject(BookingAlertEvent event) =>
    event.subject ?? _bookingStatus(event);

String _bookingStatus(BookingAlertEvent event) {
  final status = event.bookingStatus.trim();
  final label = switch (status) {
    'pending' => 'قادم',
    'scheduled' => 'مجدول',
    'upcoming' => 'قادم',
    'completed' || 'done' => 'مكتمل',
    'cancelled' => 'ملغى',
    'no_show' => 'لم يحضر',
    'waiting' => 'في الانتظار',
    _ => '',
  };
  return 'الحالة: ${label.isEmpty ? 'غير محددة' : label}';
}

class BookingAlertDetailSheet extends StatelessWidget {
  const BookingAlertDetailSheet({super.key, required this.details});

  final BookingEventDetails details;

  @override
  Widget build(BuildContext context) {
    final booking = details.booking;
    final name = booking['name'] ?? booking['patient_name'] ?? '—';
    final date = booking['date'] ?? booking['appointment_date'] ?? '—';
    final time =
        booking['time'] ??
        booking['appointment_time'] ??
        booking['est_time'] ??
        '—';
    final phone = booking['phone'] ?? booking['mobile'] ?? '';
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(
                  details.event.entity == 'queue_patients'
                      ? 'تفاصيل حجز الدور'
                      : 'تفاصيل الموعد',
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                if (details.event.isNewForMe) ...[
                  const SizedBox(width: 8),
                  Chip(
                    key: const Key('booking-detail-new'),
                    label: const Text('جديد'),
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ],
            ),
            const SizedBox(height: 14),
            _DetailLine(label: 'المريض', value: '$name'),
            _DetailLine(label: 'التاريخ', value: '$date'),
            _DetailLine(label: 'الوقت', value: '$time'),
            if ('$phone'.trim().isNotEmpty)
              _DetailLine(label: 'الهاتف', value: '$phone'),
            _DetailLine(label: 'العيادة', value: details.event.clinicId),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('تم'),
            ),
          ],
        ),
      ),
    );
  }
}

class _DetailLine extends StatelessWidget {
  const _DetailLine({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      children: [
        SizedBox(
          width: 82,
          child: Text(
            label,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
        Expanded(child: Text(value, overflow: TextOverflow.ellipsis)),
      ],
    ),
  );
}

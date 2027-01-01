import 'dart:convert';

import '../../data/db/local_db.dart';
import '../../data/sync/booking_alert_event.dart';
import '../../data/sync/db_sync.dart' show writeMetaValue;

/// A schedule can be disposed, filtered, refreshed with a partial response or
/// opened offline. Keep only confirmed metadata, never patient or reader data.
class BookingReceiptCache {
  BookingReceiptCache(this.uid, this.db);
  final String uid;
  final LocalDb? db;
  final _memory = <(String, String), BookingAlertEvent>{};
  String _key(String entity, String id) => 'booking.owner.v10.$uid.$entity.$id';

  void _remember(BookingAlertEvent e) {
    _memory[(e.entity, e.bookingId)] = e;
    while (_memory.length > 2500) {
      _memory.remove(_memory.keys.first);
    }
  }

  Map<String, BookingAlertEvent> load(String entity, List<String> ids) {
    final result = <String, BookingAlertEvent>{};
    final missing = <String, String>{};
    final store = db;
    if (store != null && store.getOwnerUid() != uid) return result;
    for (final id in ids) {
      final e = _memory[(entity, id)];
      if (e != null) {
        result[id] = e;
      } else {
        missing[_key(entity, id)] = id;
      }
    }
    if (store == null || missing.isEmpty) return result;
    final keys = missing.keys.toList();
    for (var start = 0; start < keys.length; start += 400) {
      final group = keys.sublist(start, (start + 400).clamp(0, keys.length));
      final params = List.filled(group.length, '?').join(',');
      for (final row in store.query(
        'SELECT key,value FROM sync_meta WHERE user_id=? AND key IN ($params)',
        [uid, ...group],
      )) {
        try {
          final e = BookingAlertEvent.fromJson(
            jsonDecode(row['value'] as String) as Map,
          );
          if (e.entity == entity && e.bookingId == missing[row['key']]) {
            _remember(e);
            result[e.bookingId] = e;
          }
        } catch (_) {
          /* A malformed cache entry is repaired by the next RPC. */
        }
      }
    }
    return result;
  }

  static BookingAlertEvent advance(
    BookingAlertEvent? old,
    BookingAlertEvent next,
  ) {
    if (old == null) return next;
    if (old.eventId != next.eventId) {
      // A new cancellation has its own receipt chain. Never transfer the blue
      // check from the creation, or let a late response undo the cancellation.
      final newer = old.eventSeq != null && next.eventSeq != null
          ? next.eventSeq! > old.eventSeq!
          : next.revision > old.revision;
      return newer ? next : old;
    }
    if ((old.isRead && !next.isRead) ||
        (old.isDelivered && !next.isDelivered) ||
        next.readCount < old.readCount ||
        next.deliveredCount < old.deliveredCount) {
      return old;
    }
    return next;
  }

  String _encode(BookingAlertEvent e) => jsonEncode({
    'event_id': e.eventId,
    'event_seq': e.eventSeq,
    'entity': e.entity,
    'booking_id': e.bookingId,
    'clinic_id': e.clinicId,
    'revision': e.revision,
    'booking_status': e.bookingStatus,
    'notify_kind': e.notifyKind,
    'auto_send': e.autoSend,
    'delivery_state': e.deliveryState,
    'status': e.isRead
        ? 'read'
        : e.isDelivered
        ? 'delivered'
        : e.status,
    'read_count': e.readCount,
    'delivered_count': e.deliveredCount,
    'recipients_total': e.recipientsTotal,
    'first_read_at': e.firstReadAt?.toIso8601String(),
    'first_delivered_at': e.firstDeliveredAt?.toIso8601String(),
  });

  void accept(
    Map<String, BookingAlertEvent> snapshot,
    Iterable<BookingAlertEvent> fresh,
  ) {
    final store = db;
    if (store != null && store.getOwnerUid() != uid) return;
    final writes = <String, String>{};
    for (final e in fresh) {
      final old = _memory[(e.entity, e.bookingId)] ?? snapshot[e.bookingId];
      final accepted = advance(old, e);
      _remember(accepted);
      snapshot[e.bookingId] = accepted;
      if (store == null || identical(old, accepted)) continue;
      final json = _encode(accepted);
      if (old == null || json != _encode(old)) {
        writes[_key(e.entity, e.bookingId)] = json;
      }
    }
    if (store == null || writes.isEmpty) return;
    try {
      store.transaction(() {
        for (final e in writes.entries) {
          writeMetaValue(store, e.key, e.value, uid);
        }
      });
    } catch (_) {
      /* Keep the current in-memory snapshot if disk is full. */
    }
  }
}

/// Ephemeral calendar projection for a single exact owner clinic. Never merge
/// these narrow display rows into canonical appointment storage or sync cursors.
library;

import 'dart:convert';

const scopedCalendarLimit = 20;
const scopedCalendarRpc = 'scoped_calendar_week_page_v1';
const scopedCalendarMultiClinicRpc = 'scoped_calendar_week_page_v2';

typedef CalendarCursor = ({String date, String id});
typedef CalendarRow = ({String date, String id, String? name, String? time,
    String? service, String? status});

String calendarDate(DateTime d) => '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

DateTime? _date(String value) {
  final d = DateTime.tryParse(value);
  return d != null && value == calendarDate(d)
      ? DateTime.utc(d.year, d.month, d.day) : null;
}

int _bytesCompare(String a, String b) {
  final left = utf8.encode(a), right = utf8.encode(b);
  for (var i = 0; i < left.length && i < right.length; i++) {
    final c = left[i].compareTo(right[i]);
    if (c != 0) return c;
  }
  return left.length.compareTo(right.length);
}

int _compare(CalendarCursor a, CalendarCursor b) {
  final d = a.date.compareTo(b.date);
  return d != 0 ? d : _bytesCompare(a.id, b.id);
}

class ScopedCalendarRequest {
  ScopedCalendarRequest({required this.owner, required this.clinic,
    required this.from, required this.to, this.after,
    this.multiClinic = false}) {
    final start = _date(from), end = _date(to);
    if (owner.isEmpty || clinic.trim() != clinic || clinic.isEmpty ||
        start == null || end == null ||
        end.difference(start).inDays < 1 || end.difference(start).inDays > 7 ||
        (after != null && (_date(after!.date) == null ||
          after!.date.compareTo(from) < 0 || after!.date.compareTo(to) >= 0 ||
          after!.id.trim().isEmpty))) {
      throw ArgumentError('Invalid scoped calendar request');
    }
  }
  final String owner, clinic, from, to;
  final CalendarCursor? after;
  final bool multiClinic;
  String get rpcName => multiClinic ? scopedCalendarMultiClinicRpc : scopedCalendarRpc;
  Map<String, Object?> get parameters => {
    'p_clinic': clinic, 'p_from': from, 'p_to': to,
    'p_after_date': after?.date, 'p_after_id': after?.id,
    'p_limit': scopedCalendarLimit,
  };
}

class ScopedCalendarPage {
  ScopedCalendarPage._(List<CalendarRow> rows, this.next)
      : rows = List.unmodifiable(rows);
  final List<CalendarRow> rows;
  final CalendarCursor? next;
  // An empty final page never certifies historical/unassigned/local coverage.
  bool get certifiesCompleteCalendar => false;

  static ScopedCalendarPage decode(Object? raw, ScopedCalendarRequest request) {
    Never malformed() => throw const FormatException('Invalid calendar page');
    if (raw is! Map || raw.containsKey('error') || raw['protocol'] != 1 || raw['actor'] != request.owner ||
        raw['clinic'] != request.clinic || raw['from'] != request.from ||
        raw['to'] != request.to || raw['scope'] != 'exact_assigned_server_rows' ||
        raw['has_more'] is! bool || raw['rows'] is! List) {
      malformed();
    }
    final values = raw['rows'] as List;
    if (values.length > scopedCalendarLimit) malformed();
    final rows = <CalendarRow>[];
    var previous = request.after;
    final ids = <String>{};
    for (final v in values) {
      if (v is! Map || v['clinic_id'] != request.clinic ||
          v.keys.any((k) => !const {'id','date','clinic_id','patient_name',
            'time','service','status'}.contains(k)) ||
          v['id'] is! String || v['date'] is! String) {
        malformed();
      }
      final id = v['id'] as String, date = v['date'] as String;
      final cursor = (id: id, date: date);
      if (id.trim().isEmpty || !ids.add(id) || _date(date) == null ||
          date.compareTo(request.from) < 0 || date.compareTo(request.to) >= 0 ||
          (previous != null && _compare(cursor, previous) <= 0)) {
        malformed();
      }
      for (final key in const ['patient_name','time','service','status']) {
        if (v[key] != null && v[key] is! String) malformed();
      }
      rows.add((date: date, id: id, name: v['patient_name'] as String?,
          time: v['time'] as String?, service: v['service'] as String?,
          status: v['status'] as String?));
      previous = cursor;
    }
    final more = raw['has_more'] as bool;
    final next = raw['next'];
    if (more) {
      if (rows.length != scopedCalendarLimit || next is! Map ||
          next['date'] != previous?.date || next['id'] != previous?.id) {
        malformed();
      }
    } else if (next != null) {
      malformed();
    }
    return ScopedCalendarPage._(rows, more ? previous : null);
  }
}

abstract interface class ScopedCalendarTransport {
  Future<ScopedCalendarPage> fetchScopedCalendarPage(ScopedCalendarRequest request);
}

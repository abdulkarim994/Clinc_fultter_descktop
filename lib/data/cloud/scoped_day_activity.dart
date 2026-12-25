/// Exact server row counts, not clinical or financial totals. Nothing is
/// persisted or merged. These counts cannot certify clinical/archive coverage.
library;

import 'dart:convert';

import 'scoped_calendar_page.dart' show calendarDate;

const scopedDayActivityRpc = 'scoped_owner_day_activity_v1';

class ScopedDayActivityRequest {
  ScopedDayActivityRequest({required this.owner, required this.clinic,
    required this.day}) {
    final date = DateTime.tryParse(day);
    if (owner.trim().isEmpty || clinic.trim() != clinic || clinic.isEmpty ||
        utf8.encode(clinic).length > 512 || date == null ||
        date.year < 1 || date.year > 9999 || calendarDate(date) != day) {
      throw ArgumentError('Invalid day activity scope');
    }
  }
  final String owner, clinic, day;
  Map<String, Object?> get parameters => {'p_clinic': clinic, 'p_day': day};
}

class ScopedDayActivity {
  const ScopedDayActivity._(this.appointmentRows, this.recordRows, this.prostheticRows);
  final int appointmentRows, recordRows, prostheticRows;
  bool get certifiesFinancialTotals => false;
  bool get certifiesCompleteDay => false;
  static ScopedDayActivity decode(Object? raw, ScopedDayActivityRequest request) {
    Never malformed() => throw const FormatException('Invalid day activity summary');
    if (raw is! Map || raw.containsKey('error') || raw['protocol'] != 1 ||
        raw['actor'] != request.owner || raw['clinic'] != request.clinic ||
        raw['day'] != request.day || raw['scope'] != 'exact_assigned_live_rows_only' ||
        raw.length != 6 || raw['counts'] is! Map) {
      malformed();
    }
    final counts = raw['counts'] as Map;
    int count(String key) {
      final value = counts[key];
      if (value is! int || value < 0 || value > 9007199254740991) malformed();
      return value;
    }
    if (counts.length != 3) malformed();
    return ScopedDayActivity._(count('appointment_rows'),count('record_rows'),count('prosthetic_rows'));
  }
}

abstract interface class ScopedDayActivityTransport {
  Future<ScopedDayActivity> fetchScopedDayActivity(ScopedDayActivityRequest request);
}

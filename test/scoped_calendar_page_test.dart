import 'package:dental_clinic_flutter/data/cloud/scoped_calendar_page.dart';
import 'package:flutter_test/flutter_test.dart';

const owner = 'synthetic-owner', clinic = 'synthetic-clinic';
ScopedCalendarRequest request({CalendarCursor? after, String from = '2026-12-26',
    String to = '2027-01-02'}) => ScopedCalendarRequest(owner: owner,
    clinic: clinic, from: from, to: to, after: after);

Map<String,Object?> row(int n, {String date = '2026-12-28', String scope = clinic}) => {
  'id': 'a${n.toString().padLeft(3,'0')}', 'date': date, 'clinic_id': scope,
  'patient_name': 'Synthetic patient $n', 'service': 'Synthetic service',
  'time': '09:00', 'status': 'pending',
};

Map<String,Object?> envelope(List<Map<String,Object?>> rows, {bool more = false,
    String actor = owner, String scope = clinic}) => {
  'protocol': 1, 'actor': actor, 'clinic': scope,
  'from': '2026-12-26', 'to': '2027-01-02',
  'scope': 'exact_assigned_server_rows', 'rows': rows, 'has_more': more,
  'next': more ? {'date': rows.last['date'], 'id': rows.last['id']} : null,
};

void main() {
  test('bounded keyset paging crosses month boundary without certifying coverage', () {
    final first = ScopedCalendarPage.decode(envelope([for (var i=0;i<20;i++) row(i)], more:true), request());
    expect(first.rows, hasLength(20));
    expect(first.next, (date:'2026-12-28', id:'a019'));
    final nextRequest = request(after:first.next);
    expect(nextRequest.parameters, {
      'p_clinic': clinic, 'p_from': '2026-12-26', 'p_to': '2027-01-02',
      'p_after_date': '2026-12-28', 'p_after_id': 'a019', 'p_limit': 20,
    });
    final next = ScopedCalendarPage.decode(envelope([row(20),row(21,date:'2027-01-01')]), nextRequest);
    expect(next.rows.map((r)=>r.id), ['a020','a021']);
    expect(next.next, isNull);
    expect(next.certifiesCompleteCalendar, isFalse);
    expect(ScopedCalendarPage.decode(envelope([]), request()).certifiesCompleteCalendar, isFalse);
  });

  test('actor, clinic, stale cursor, excess rows, extra payload and invalid dates fail closed', () {
    for (final bad in [
      envelope([row(1)],actor:'other'),
      envelope([row(1)],scope:'other'),
      envelope([row(1,scope:'other')]),
      envelope([row(1),row(1)]),
      envelope([row(2),row(1)]),
      envelope([row(1,date:'2027-01-02')]),
      envelope([row(1,date:'2026-12-32')]),
      envelope([for(var i=0;i<21;i++) row(i)]),
      envelope([row(1)],more:true),
      envelope([{...row(1),'notes':'not a display field'}]),
      {...envelope([row(1)]), 'next': {'date':'2026-12-28','id':'a001'}},
      {...envelope([row(1)]), 'error':'permission denied','rows':null},
    ]) {
      expect(()=>ScopedCalendarPage.decode(bad,request()), throwsFormatException);
    }
    expect(()=>ScopedCalendarPage.decode(envelope([row(1)]),
        request(after:(date:'2026-12-28', id:'a001'))),throwsFormatException);
    expect(()=>request(to:'2027-01-03'),throwsArgumentError);
  });
}

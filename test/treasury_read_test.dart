import 'dart:convert';
import 'package:dental_clinic_flutter/data/cloud/money_close_transport.dart';
import 'package:dental_clinic_flutter/features/finance/treasury_read.dart';
import 'package:dental_clinic_flutter/features/finance/treasury_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  const key = (month: '2025-11', section: 'c:A');
  const owner = 'owner-1';
  MoneyCloseTransport mock(Object Function(Map) reply) {
    final client = MoneyCloseTransport(
      baseUrl: 'https://example.invalid',
      anonKey: 'test',
      accessToken: () async => 'test',
      httpClient: MockClient((req) async {
        expect(req.url.path, '/rest/v1/rpc/treasury_detail_page');
        final params = jsonDecode(req.body) as Map;
        expect(params['p_month'], key.month);
        expect(params['p_section'], key.section);
        expect(params['p_limit'], 200);
        return http.Response.bytes(utf8.encode(jsonEncode(reply(params))), 200);
      }),
    );
    addTearDown(client.close);
    return client;
  }

  Map page(
    int start,
    int count, {
    String actor = owner,
    String clinic = 'A',
    String date = '2025-11-03',
  }) => {
    'actor': actor,
    'section': key.section,
    'month': key.month,
    'debts': [
      {'id': 'd', 'type': 'prosthetic', 'prostheticId': 'old'},
    ],
    'origins': [
      {'id': 'old', 'labName': 'مخبر'},
    ],
    'rows': [
      for (var i = start; i < start + count; i++)
        {
          'id': 'r$i',
          'entity': 'records',
          'data': {
            'name': 'مثال',
            'amount': 5,
            'date': date,
            'payment': 'كاش',
            'clinic': clinic,
            if (i == 0) ...{'isDebtPayment': true, 'debtId': 'd'},
          },
        },
    ],
  };
  test(
    'two finite pages keep old debt link without double-counting the payment',
    () async {
      var calls = 0;
      final client = mock((params) {
        if (++calls == 1) {
          expect(params['p_after_id'], isNull);
          return page(0, 200);
        }
        expect(params['p_after_entity'], 'records');
        expect(params['p_after_id'], 'r199');
        return page(200, 1);
      });
      final detail = await readTreasuryDetail(client, owner, key, () => true);
      expect(calls, 2);
      expect(detail.tables.records.length, 201);
      expect(detail.tables.debts, hasLength(1));
      expect(detail.origins, hasLength(1));
      final s = TreasurySlice(
        key.month,
        records: detail.tables.records,
        prosthetics: detail.tables.prosthetics,
        debts: detail.tables.debts,
      );
      expect(s.regDebtPays, isEmpty);
      expect(s.pdPays, hasLength(1));
      expect(clinicCash(s, 'A'), 1000);
      expect(clinicProsTotalPaid(s, 'A'), 5);
    },
  );
  test('do not return partial or invalid statements', () async {
    for (final response in [
      page(0, 1, actor: 'other'),
      page(0, 1, date: '2025-10-31'),
      page(0, 1, clinic: 'B'),
      page(0, 200),
    ]) {
      final client = mock((_) => response);
      await expectLater(
        readTreasuryDetail(client, owner, key, () => true),
        throwsFormatException,
      );
    }
  });
  test('do not request another page after cancellation', () async {
    var active = true;
    var calls = 0;
    final client = mock((_) {
      active = false;
      calls++;
      return page(0, 200);
    });
    await expectLater(
      readTreasuryDetail(client, owner, key, () => active),
      throwsStateError,
    );
    expect(calls, 1);
  });
}

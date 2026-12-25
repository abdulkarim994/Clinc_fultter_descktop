import 'dart:async';
import 'dart:convert';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/cloud/money_close_transport.dart';
import 'package:dental_clinic_flutter/features/finance/money_server_close.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

ClosedMonthRow marker(
  String month, {
  bool verified = false,
  bool unclosed = false,
}) => ClosedMonthRow(
  month: month,
  clinicKey: '',
  source: unclosed ? 'unclosed' : 'empty',
  revision: 0,
  pendingReclose: unclosed,
  fields: verified ? const {'empty_verified': true} : const {},
);

class _Transport extends MoneyCloseTransport {
  _Transport()
    : super(
        baseUrl: 'https://test.invalid',
        anonKey: 'test',
        accessToken: () async => 'test',
      );
  final calls = <String>[];
  final requests = <List<String>>[];
  List<ClosedMonthRow> rows = [];
  Completer<List<ClosedMonthRow>>? delayed;
  @override
  Future<List<ClosedMonthRow>> getMonths(List<String> months) async {
    calls.add(months.join(','));
    return delayed == null ? rows : delayed!.future;
  }

  @override
  Future<List<ClosedMonthRow>> getYear(String year) async {
    calls.add('year:$year');
    return rows;
  }

  @override
  Future<int> requestClose(List<String> months) async {
    requests.add(List.of(months));
    return months.length;
  }
}

class _UnexpectedAuth extends AuthController {
  _UnexpectedAuth(this.onBuild);
  final void Function() onBuild;
  @override
  AuthState build() {
    onBuild();
    return const SignedOut();
  }
}

ProviderContainer _setup(_Transport transport) => ProviderContainer(
  overrides: [
    appConfigProvider.overrideWithValue(const {}),
    moneyCloseTransportProvider.overrideWithValue(transport),
  ],
);

String token(String sub) =>
    'header.${base64Url.encode(utf8.encode(jsonEncode({'sub': sub}))).replaceAll('=', '')}.signature';

void main() {
  test('local snapshot mode does not restore auth while discovering close transport', () {
    var restores = 0;
    final c = ProviderContainer(overrides: [
      cloudConfigProvider.overrideWithValue(null),
      authProvider.overrideWith(() => _UnexpectedAuth(() => restores++)),
    ]);
    addTearDown(c.dispose);
    expect(c.read(moneyCloseTransportProvider), isNull);
    expect(restores, 0);
  });

  test(
    'monthly read queries exactly the selected month, never the year',
    () async {
      final t = _Transport()..rows = [marker('2025-03', verified: true)];
      final c = _setup(t);
      addTearDown(() {
        c.dispose();
        t.close();
      });
      final p = serverClosedYearProvider('2025-03');
      c.listen(p, (_, _) {});
      final data = await c.read(p.future);
      expect(t.calls, ['2025-03']);
      expect(data.empty, {'2025-03'});
      expect(t.requests, isEmpty);
    },
  );

  test('unverified empty from old RPC is not a financial zero', () async {
    final t = _Transport()..rows = [marker('2025-03')];
    final c = _setup(t);
    addTearDown(() {
      c.dispose();
      t.close();
    });
    final p = serverClosedYearProvider('2025-03');
    c.listen(p, (_, _) {});
    expect((await c.read(p.future)).empty, isEmpty);
  });

  test(
    'polling cancellation prevents close request after the report is disposed',
    () async {
      final t = _Transport()..delayed = Completer<List<ClosedMonthRow>>();
      final c = _setup(t);
      final p = serverClosedYearProvider('2025-03');
      c.listen(p, (_, _) {});
      await Future<void>.delayed(Duration.zero);
      c.dispose();
      t.delayed!.complete([marker('2025-03', unclosed: true)]);
      await Future<void>.delayed(Duration.zero);
      expect(t.requests, isEmpty);
      t.close();
    },
  );

  test(
    'same period in distinct sessions does not share close-request state',
    () async {
      final a = _Transport()..rows = [marker('2025-03', unclosed: true)];
      final b = _Transport()..rows = [marker('2025-03', unclosed: true)];
      final ca = _setup(a), cb = _setup(b);
      addTearDown(() {
        ca.dispose();
        cb.dispose();
        a.close();
        b.close();
      });
      final p = serverClosedYearProvider('2025-03');
      ca.listen(p, (_, _) {});
      cb.listen(p, (_, _) {});
      await ca.read(p.future);
      await cb.read(p.future);
      expect(a.requests, [
        ['2025-03'],
      ]);
      expect(b.requests, [
        ['2025-03'],
      ]);
    },
  );

  testWidgets(
    'polling keeps one request per period while the report stays open',
    (tester) async {
      final t = _Transport()..rows = [marker('2025-03', unclosed: true)];
      final c = _setup(t);
      final p = serverClosedYearProvider('2025-03');
      c.listen(p, (_, _) {});
      await tester.pump();
      expect(t.requests, [
        ['2025-03'],
      ]);
      await tester.pump(kClosePollEvery);
      await tester.pump();
      expect(t.calls.length, 2);
      expect(t.requests, [
        ['2025-03'],
      ]);
      c.dispose();
      t.close();
    },
  );

  test(
    '401 refresh cannot resend financial RPC under a different account',
    () async {
      var requests = 0;
      final t = MoneyCloseTransport(
        baseUrl: 'https://test.invalid',
        anonKey: 'test',
        accessToken: () async => token('original'),
        expectedUserId: 'original',
        onUnauthorized: () async => token('other'),
        httpClient: MockClient((request) async {
          requests++;
          return http.Response('{}', 401);
        }),
      );
      addTearDown(t.close);
      await expectLater(
        t.getMonths(['2025-03']),
        throwsA(isA<MoneyCloseException>()),
      );
      expect(requests, 1);
    },
  );
}

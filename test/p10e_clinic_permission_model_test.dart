import 'package:dental_clinic_flutter/data/cloud/clinic_accounts_client.dart';
import 'package:dental_clinic_flutter/data/cloud/clinic_permissions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('ClinicPermissions', () {
    test('missing fields default to false and serialize all known flags', () {
      final permissions = ClinicPermissions.fromJson({'finance': true});

      expect(permissions.finance, isTrue);
      expect(permissions.patientsRecords, isFalse);
      expect(permissions.xrays, isFalse);
      expect(permissions.inventory, isFalse);
      expect(permissions.toJson(), {
        'patients_records': false,
        'xrays': false,
        'finance': true,
        'inventory': false,
      });
    });

    test('rejects unknown keys and non-boolean values', () {
      expect(
        () => ClinicPermissions.fromJson({'staff': true}),
        throwsFormatException,
      );
      expect(
        () => ClinicPermissions.fromJson({'finance': 1}),
        throwsFormatException,
      );
    });
  });

  test('clinic account API sends update_permissions body', () async {
    http.Request? captured;
    final api = ClinicAccountsClient(
      baseUrl: 'https://example.test',
      anonKey: 'anon',
      accessToken: () async => 'owner-token',
      httpClient: MockClient((request) async {
        captured = request;
        return http.Response('{"ok":true}', 200);
      }),
    );

    await api.updatePermissions(
      'member-id',
      const ClinicPermissions(finance: true),
    );

    expect(captured!.body, contains('"action":"update_permissions"'));
    expect(captured!.body, contains('"user_id":"member-id"'));
    expect(captured!.body, contains('"finance":true'));
  });
}

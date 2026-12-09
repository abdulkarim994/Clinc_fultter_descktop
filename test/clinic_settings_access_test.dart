import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart';
import 'package:dental_clinic_flutter/features/settings/settings_access.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const owner = Membership(
    tenantId: 'tenant-1',
    role: 'owner',
    clinics: [],
    active: true,
    leaseDays: 30,
    lastRenewedAt: null,
    epoch: 1,
    isOwner: true,
  );
  const clinicMember = Membership(
    tenantId: 'tenant-1',
    role: 'clinic',
    clinics: ['clinic-1'],
    active: true,
    leaseDays: 30,
    lastRenewedAt: null,
    epoch: 1,
    isOwner: false,
  );

  test('a clinic member receives account-only settings', () {
    expect(
      resolveSettingsDestination(
        cloudConfigured: true,
        signedIn: true,
        membership: clinicMember,
      ),
      SettingsDestination.account,
    );
  });

  test('only a confirmed cloud owner receives owner settings', () {
    expect(
      resolveSettingsDestination(
        cloudConfigured: true,
        signedIn: true,
        membership: owner,
      ),
      SettingsDestination.owner,
    );
  });

  test('a signed-in cloud user with unresolved membership fails closed', () {
    expect(
      resolveSettingsDestination(cloudConfigured: true, signedIn: true),
      SettingsDestination.account,
    );
  });

  test(
    'a stale local admin role cannot bypass unresolved cloud membership',
    () {
      expect(
        resolveSettingsDestination(
          cloudConfigured: true,
          signedIn: true,
          staffSession: true,
          staffAdmin: true,
        ),
        SettingsDestination.account,
      );
    },
  );

  test('local owner keeps access to owner settings', () {
    expect(
      resolveSettingsDestination(cloudConfigured: false, signedIn: true),
      SettingsDestination.owner,
    );
  });

  test('local non-admin staff gets the staff account screen', () {
    expect(
      resolveSettingsDestination(
        cloudConfigured: false,
        signedIn: true,
        staffSession: true,
      ),
      SettingsDestination.staffAccount,
    );
  });
}

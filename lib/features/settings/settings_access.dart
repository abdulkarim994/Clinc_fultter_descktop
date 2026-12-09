import '../../data/cloud/membership_transport.dart' show Membership;

/// Settings destination selected from the authenticated account and local
/// staff session. Unknown cloud membership never grants owner settings.
enum SettingsDestination { owner, account, staffAccount }

SettingsDestination resolveSettingsDestination({
  required bool cloudConfigured,
  required bool signedIn,
  bool staffSession = false,
  bool staffAdmin = false,
  Membership? membership,
}) {
  // A signed-in cloud session must prove ownership through the current
  // membership before any local staff role can expose global settings.
  if (cloudConfigured && signedIn) {
    return membership?.isOwner == true
        ? SettingsDestination.owner
        : SettingsDestination.account;
  }

  if (staffAdmin) return SettingsDestination.owner;

  // In local mode the single signed-in/local user remains the owner. A local
  // employee session keeps its existing restricted account destination.
  if (!cloudConfigured) {
    return staffSession
        ? SettingsDestination.staffAccount
        : SettingsDestination.owner;
  }

  if (membership?.isOwner == true) return SettingsDestination.owner;

  return staffSession
      ? SettingsDestination.staffAccount
      : SettingsDestination.account;
}

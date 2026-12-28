#!/usr/bin/env bash
# Synthetic local accounts and SQLite files. Does not connect to Supabase.
set -euo pipefail
cd "$(dirname "$0")/.."
dart analyze lib/app/providers.dart lib/core/error_log.dart \
  lib/features/auth/{account_cleaner,membership_lock,post_login_gate}.dart \
  lib/data/{sync/error_push,cloud/membership_transport}.dart \
  test/{product_stability_access,p10c_membership_controller,p10e_member_permission_session,m77b_error_boundary}_test.dart
flutter test --no-pub --no-track-widget-creation --concurrency=3 -r expanded \
  test/{product_stability_access,p10e_member_permission_session,p10c_membership_controller,p10c_membership_widgets,p10c_membership_model,p10e_clinic_permission_model}_test.dart \
  test/{clinic_session_logout,clinic_settings_access,post_login_fast_resume,m180_staff_session_guard,p10d_staff_clinics,m193_readonly_offline_trap,m35_clinic_isolation}_test.dart \
  test/{phase4_search_scope,clinic_sync_safety,clinic_directory,clinic_read_paths,phase3_patient_export_guard,m272_data_export,m77b_error_boundary,m331_error_reporting}_test.dart \
  test/{m88_sdk_wiring,m211_sync_gate_logout,m95_logout_direct,product_stability_sync,m20_reconnect_kick,phase1_merge_completeness,booking_push_auth_switch,staff_optional_recovery,desktop_security}_test.dart

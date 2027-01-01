#!/usr/bin/env bash
# Synthetic local accounts and SQLite files. Does not connect to Supabase.
set -euo pipefail
cd "$(dirname "$0")/.."
dart analyze lib/app/providers.dart lib/core/error_log.dart \
  lib/data/license/clinic_access.dart \
  lib/data/license/license_state.dart \
  lib/data/repositories/base_repository.dart \
  lib/data/repositories/patient_read_repository.dart \
  lib/data/sync/engine.dart \
  lib/data/sync/push.dart \
  lib/features/auth/license_service.dart \
  lib/features/desktop/desktop_shell.dart \
  lib/features/desktop/screens/records_desktop.dart \
  lib/features/finance/clinic_close_zones.dart \
  lib/features/finance/debts_cloud_search_panel.dart \
  lib/features/finance/money_server_close.dart \
  lib/features/finance/month_reopen_screen.dart \
  lib/features/finance/profits_section.dart \
  lib/features/patients/patient_profile_reads.dart \
  lib/features/patients/patient_profile_screen.dart \
  lib/features/patients/patient_profile_session.dart \
  lib/features/patients/patient_search_factory.dart \
  lib/features/patients/patient_search_scope.dart \
  lib/features/patients/patient_view_only.dart \
  lib/features/patients/unified_search_section.dart \
  lib/features/records/add_record_screen.dart \
  lib/features/records/medical_info_dialog.dart \
  lib/features/settings/clinic_accounts_section.dart \
  lib/features/settings/settings_screen.dart \
  lib/features/settings/subscription_section.dart \
  lib/features/shell/app_shell.dart \
  lib/features/shell/subscription_banner.dart \
  lib/features/staff/staff_gate.dart \
  lib/features/xrays/xray_delete.dart \
  lib/features/xrays/xray_pipeline.dart \
  lib/features/xrays/xray_section.dart \
  test/{phase5_subscription_access,m347_license_realtime,m372_subscription_readonly,p10c_membership_widgets,phase3_patient_export_guard}_test.dart \
  lib/features/auth/{account_cleaner,membership_lock,post_login_gate}.dart \
  lib/data/{sync/error_push,cloud/membership_transport,cloud/session_rpc_client,cloud/supabase_transport,cloud/debts_cloud_transport}.dart \
  test/{product_stability_access,p10c_membership_controller,p10e_member_permission_session,m77b_error_boundary}_test.dart
flutter test --no-pub --no-track-widget-creation --concurrency=3 -r expanded \
  test/{product_stability_access,p10e_member_permission_session,p10c_membership_controller,p10c_membership_widgets,p10c_membership_model,p10e_clinic_permission_model}_test.dart \
  test/{clinic_session_logout,clinic_settings_access,post_login_fast_resume,m180_staff_session_guard,p10d_staff_clinics,m193_readonly_offline_trap,m35_clinic_isolation}_test.dart \
  test/{phase2_startup_flow,phase2_bootstrap_settings_first,phase4_phone_search,startup_logo,m71_retention,m474_tail_and_cold}_test.dart \
  test/{phase4_search_scope,clinic_sync_safety,clinic_directory,clinic_read_paths,phase3_patient_export_guard,m272_data_export,m77b_error_boundary,m331_error_reporting}_test.dart \
  test/{m88_sdk_wiring,m211_sync_gate_logout,m95_logout_direct,product_stability_sync,m20_reconnect_kick,phase1_merge_completeness,booking_push_auth_switch,staff_optional_recovery,desktop_security}_test.dart \
  test/{phase5_subscription_access,m135_license_gate,m139_subscription,m140_subscription_layout,m192_clinic_readonly,m194_session_grace_slots}_test.dart \
  test/{m205_desktop_readonly_styling,m210_readonly_clinic_rename,m212_booking_readonly_clinics,m346_device_seats,m347_license_realtime,m348_xray_gate}_test.dart \
  test/{m371_subscription_warning,m372_subscription_readonly,m373_expenses_readonly,m376_readonly_deadend,p10d_shared_patient_readonly,p10c_engine_revoked}_test.dart \
  test/{p10e_clinic_member_sql_guard,m15_xrays,m276_xray_survives_exit,m355_xray_rows_source,booking_alerts_screen,p10e_booking_alert_contract}_test.dart \
  test/{owner_booking_alerts,m352_xray_explorer,r2_and_sql_0133_guard}_test.dart

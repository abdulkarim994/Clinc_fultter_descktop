#!/usr/bin/env bash
# Flutter, SQLCipher and synthetic HTTP fixtures. No production credentials.
set -euo pipefail
cd "$(dirname "$0")/.."
dart analyze \
  lib/app/providers.dart lib/data/cloud/{membership_transport,supabase_transport}.dart \
  lib/data/repositories/{base_repository,patient_read_repository,patient_read_models}.dart \
  lib/data/sync/{engine,patient_retention,transport}.dart \
  lib/features/patients/{clinic_directory,patient_profile_export_guard,patient_search_scope,patient_profile_reads,patient_profile_session,patient_profile_screen,patient_visits_list,profile_history_review,profile_pages,profile_settings_identity}.dart \
  lib/features/xrays/{xray_explorer_screen,xray_gallery_keys,xray_ingest,xray_pipeline,xray_section,xray_store}.dart \
  test/{clinic_directory,product_stability_profile,phase3_patient_profile_widget,stability_profile_open}_test.dart

tests=(
  test/{product_stability_profile,stability_profile_open,clinic_read_paths,clinic_directory,patient_retention}_test.dart
  test/phase3_patient_*_test.dart
  test/{p10c_membership_controller,p10c_membership_model,p10e_clinic_permission_model}_test.dart
  test/phase4_*search*_test.dart
  test/{m470_entry_suggestions,m391_suggestion_code,phase2_record_save,p1_unified_search_session}_test.dart
  test/{m217_phase2_isolate_thumbs,m355_xray_rows_source,m22_xray_thumb_resilience,m276_xray_survives_exit}_test.dart
  test/{m470_patient_profile_scoped,m90_same_name_same_clinic,medical_scope,m50_treatment_plan_store,m400_profile_header}_test.dart
)
flutter test --no-pub --reporter=expanded --concurrency=3 "${tests[@]}"

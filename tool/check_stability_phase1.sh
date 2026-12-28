#!/usr/bin/env bash
# Run from an already configured Flutter checkout with SQLCipher available.
# All data and RPC replies used in these tests are local fixtures.
set -euo pipefail
cd "$(dirname "$0")/.."

dart analyze \
  lib/data/cloud/supabase_transport.dart \
  lib/data/db/local_db.dart \
  lib/data/sync/{conflict,pull,db_sync,engine,push,transport,merge/shadow_store}.dart \
  test/product_stability_sync_test.dart

suites=(
  product_stability_sync
  clinic_sync_safety
  clinic_session_logout
  clinic_settings_access
  m2_merge_core
  m2b_sync_engine
  m17_sync_projection
  m20_reconnect_kick
  m48_two_device_config_merge
  m49_local_write_merge
  m51_settings_two_device
  m52_rows_two_device
  m65_thumb_not_synced
  m66_transaction_atomicity
  m81_phase4_sync_core
  m84_audit_fixes
  m95_logout_direct
  m164_sync
  m193_readonly_offline_trap
  m204_clinic_rename_sync
  m211_sync_gate_logout
  m215_phase1_data_loss
  m415_sync_revive
  m417_phone_sync_contract
  m472_sync_backlog_bounded
  m472_sync_progress
  m472_sync_progress_chip
  p2_logout_safety
  p10_push_rejections
  phase1_merge_completeness
  phase2_record_save
  phase2_recovery_integration
  phase2_recovery_reset
  sync_activity_status
  sync_and_sqlite_scale_fixes
  sync_name_swap
)
tests=()
for suite in "${suites[@]}"; do
  tests+=("test/${suite}_test.dart")
done
flutter test --no-pub --reporter=expanded --concurrency=3 "${tests[@]}"

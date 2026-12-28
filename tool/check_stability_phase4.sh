#!/usr/bin/env bash
# Opt-in measurements, no production traffic. Use the same SDK for both trees.
set -euo pipefail
cd "$(dirname "$0")/.."
part="${1:-tests}"
flutter_args=(--no-pub --no-track-widget-creation --reporter=expanded)
case "$part" in
  analysis)
    dart analyze lib/main.dart lib/app/payment_revision.dart test/payment_revision_test.dart lib/app/providers.dart lib/features/auth/account_cleaner.dart lib/core/search/normalize.dart lib/data/db/visit_indexes.dart \
      lib/data/cloud/{booking_alerts_transport,supabase_license_pokes}.dart \
      lib/data/repositories/patient_{read,search}_repository.dart \
      lib/data/search/patient_search_session.dart lib/features/patients/patient_search_factory.dart \
      test/{product_stability_performance,m338_size_alert,p10e_booking_alert_contract}_test.dart \
      tool/perf/{stability_local,stability_session,logout_preflight_test}.dart ;;
  tests)
    flutter test "${flutter_args[@]}" --concurrency=3 \
      test/{payment_revision,g3_targeted_pulses,product_stability_performance,product_stability_profile,clinic_read_paths,visit_save_performance}_test.dart \
      test/{p1_unified_search_session,p1_search_normalize_parity,b1_search_top_parity}_test.dart \
      test/phase4_*search*_test.dart \
      test/{m347_license_realtime,booking_push_auth_switch,p10e_booking_alert_contract,owner_booking_alerts}_test.dart \
      test/{p2_logout_safety,clinic_session_logout,m338_size_alert}_test.dart ;;
  perf)
    flutter test "${flutter_args[@]}" --concurrency=1 \
      tool/perf/{stability_local,stability_session,logout_preflight_test}.dart ;;
  pg)
    # PGHOST must point to the socket of an empty, disposable local cluster.
    python3 tool/check_capacity.py
    python3 tool/check_profile_page.py ;;
  *) echo "Usage: $0 [analysis|tests|perf|pg]" >&2; exit 2 ;;
esac

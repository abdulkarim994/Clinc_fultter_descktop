#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Flutter 3.44.8 crashes in _WidgetCallSiteTransformer._computeLocation on
# this application's widget tree. Omit debug source-location metadata only.
part="${1:-all}"
case "$part" in all|analysis|ledger|integration) ;; *) exit 2 ;; esac
if [[ "$part" == all || "$part" == analysis ]]; then
dart analyze lib/core/widgets/money_input.dart lib/data/cloud/money_close_transport.dart lib/features/finance/{clinic_close_zones,month_reopen_screen}.dart lib/app/providers.dart lib/features/print/treatment_tables.dart lib/data/db/local_db.dart lib/data/repositories/expenses_repository.dart \
  lib/features/finance/treasury_balance.dart lib/features/finance/treasury_tables.dart \
  lib/core/utils/js_compat.dart \
  lib/data/sync/fake_money_compute.dart lib/data/sync/local_window.dart \
  lib/features/patients/profile_actions.dart lib/features/patients/patient_profile_screen.dart \
  lib/features/patients/quick_visit_sheet.dart lib/features/records/add_record_screen.dart \
  lib/features/records/mobile_visit_form.dart \
  lib/core/money.dart \
  lib/features/finance/profits_logic.dart \
  lib/features/finance/statement_section.dart \
  lib/data/sync/merge/recompute.dart \
  lib/features/finance/installment_link.dart lib/features/finance/debt_actions.dart \
  lib/features/finance/installment_dialog.dart \
  lib/features/finance/financial_changes.dart \
  lib/features/finance/money_server_close.dart \
  lib/features/finance/treasury_overview.dart \
  lib/features/finance/treasury_section.dart \
  lib/features/desktop/screens/debts_desktop.dart lib/features/finance/debts_section.dart \
  lib/features/desktop/screens/treasury_desktop.dart \
  lib/features/finance/treasury_logic.dart \
  lib/features/archive/month_stats.dart \
  lib/features/finance/statement_logic.dart \
  test/product_stability_finance_test.dart
fi
if [[ "$part" == all || "$part" == ledger ]]; then
  flutter test --no-pub --no-track-widget-creation --reporter=expanded test/product_stability_finance_test.dart
fi
if [[ "$part" == all || "$part" == integration ]]; then
  flutter test --no-pub --no-track-widget-creation --reporter=expanded --concurrency=3 test/finance test/clinic_read_paths_test.dart \
    test/desktop_add_record_dock_test.dart test/mobile_visit_form_test.dart \
    test/m190_year_pnl_test.dart test/m151_home_desktop_test.dart test/analyses_test.dart \
    test/m10_records_section_test.dart test/m29_installment_reorder_test.dart \
    test/m66_debt_payment_no_loss_test.dart test/m85_money_test.dart \
    test/m178_profits_logic_test.dart test/m99_statement_test.dart \
    test/m181_identity_isolation_test.dart test/m58_quick_visit_test.dart \
    test/m236_quick_visit_pay_fallback_test.dart test/m237_quick_visit_tri_hidden_test.dart
fi

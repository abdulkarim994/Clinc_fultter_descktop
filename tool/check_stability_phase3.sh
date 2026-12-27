#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Flutter 3.44.8 crashes in _WidgetCallSiteTransformer._computeLocation on
# this application's widget tree. Omit debug source-location metadata only.
part="${1:-all}"
case "$part" in all|analysis|ledger|integration) ;; *) exit 2 ;; esac
if [[ "$part" == all || "$part" == analysis ]]; then
dart analyze lib/app/providers.dart lib/features/print/treatment_tables.dart lib/data/db/local_db.dart lib/data/repositories/expenses_repository.dart \
  lib/features/finance/treasury_balance.dart lib/features/finance/treasury_tables.dart \
  lib/core/utils/js_compat.dart \
  lib/core/money.dart \
  lib/features/finance/profits_logic.dart \
  lib/features/finance/statement_section.dart \
  lib/data/sync/merge/recompute.dart \
  lib/features/finance/debt_actions.dart \
  lib/features/finance/installment_dialog.dart \
  lib/features/finance/financial_changes.dart \
  lib/features/finance/money_server_close.dart \
  lib/features/finance/treasury_overview.dart \
  lib/features/finance/treasury_section.dart \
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
  flutter test --no-pub --no-track-widget-creation --reporter=expanded --concurrency=3 test/finance test/clinic_read_paths_test.dart
fi

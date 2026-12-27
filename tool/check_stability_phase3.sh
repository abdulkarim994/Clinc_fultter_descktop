#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
dart analyze lib/data/db/local_db.dart lib/data/repositories/expenses_repository.dart \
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
flutter test --no-pub --reporter=expanded --concurrency=3 \
  test/product_stability_finance_test.dart test/finance test/clinic_read_paths_test.dart

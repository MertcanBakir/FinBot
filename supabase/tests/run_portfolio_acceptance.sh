#!/usr/bin/env bash
# Run from the repository root against local Supabase only.
set -u
export PAGER=cat
export PSQL_PAGER=cat
cd "$(dirname "$0")/../.." || exit 1
failed=0
run() {
  printf '\n--- %s ---\n' "$1"
  shift
  if "$@"; then printf 'PASS\n'; else printf 'FAIL\n'; failed=1; fi
}
run 'TypeScript' npm run typecheck
run 'Lint' npm run lint
run 'Portfolio Jest tests' npm test -- --testPathPattern='portfolio|financial-math'
for test_file in supabase/tests/transaction_exchange_rate_test.sql supabase/tests/transaction_exchange_rate_acceptance_test.sql supabase/tests/portfolio_simple_model_test.sql supabase/tests/portfolio_chart_test.sql; do
  run "$test_file" psql 'postgresql://postgres:postgres@127.0.0.1:54322/postgres' -X -v ON_ERROR_STOP=1 -f "$test_file"
done
printf '\nThese checks do not cover every acceptance scenario; review all results before a live migration.\n'
exit "$failed"

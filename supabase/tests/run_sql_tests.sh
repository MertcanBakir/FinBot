#!/usr/bin/env bash
# Run the SQL suite against the local Supabase database only.
set -euo pipefail

cd "$(dirname "$0")/../.."
export PAGER=cat
export PSQL_PAGER=cat
container="${LUCRARI_TEST_DB_CONTAINER:-supabase_db_finbot}"

for test_file in supabase/tests/*.sql; do
  printf '\n--- %s ---\n' "$test_file"
  docker exec -i "$container" psql -X -U postgres -d postgres -v ON_ERROR_STOP=1 < "$test_file"
done

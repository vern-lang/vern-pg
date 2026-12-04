#!/usr/bin/env bash
# Runs the vern-pg tests under ASan (`vern test --asan src/`).
# Without VERN_PG_URL the tests that need a server check nothing; with a connection
# string (e.g. VERN_PG_URL="host=127.0.0.1 port=5432 dbname=postgres user=me") they run
# against that server. Variables: VERN (compiler), JOBS.
set -euo pipefail
cd "$(dirname "$0")"
VERN="${VERN:-$(command -v vern || echo "$HOME/Documents/kern/_build/default/bin/main.exe")}"
if [ -z "${VERN_PG_URL:-}" ]; then
    echo "== VERN_PG_URL not set: server tests are skipped =="
fi
exec "$VERN" test --asan -j "${JOBS:-4}" src/ "$@"

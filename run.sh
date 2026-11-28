#!/usr/bin/env bash
# Runs all the pgnatif tests:
#   - serverless unit tests (tests.kern, tests-sqlscan.kern);
#   - if PGPORT is set: main.kern + tests-copy.kern + tests-notify.kern
#     against that server (trust auth recommended: PGUSER=kern, no password).
#
# Variables: PGPORT, PGUSER, PGPASSWORD, PGDATABASE, PGHOST, PGSSLVERIFY=0
#   (TLS without certificate verification, for a dev self-signed server).
set -euo pipefail
cd "$(dirname "$0")"
KERN="${KERN:-$(command -v kern || echo "$HOME/Documents/kern/_build/default/bin/main.exe")}"
export KERN_LIB="$PWD:$HOME/Documents/kern/lib"
CACHE="${KERN_CACHE_DIR:-$PWD/_build/kern}"
export KERN_CACHE_DIR="$CACHE"

echo "== unit tests (no server) =="
"$KERN" run --asan tests.kern
"$KERN" run --asan tests-sqlscan.kern
"$KERN" run --asan tests-fuzz.kern

if [ "${PGPORT:-}" != "" ]; then
    echo "== server tests (${PGHOST:-127.0.0.1}:${PGPORT}) =="
    export PGPORT PGUSER=${PGUSER:-kern} PGDATABASE=${PGDATABASE:-postgres}
    "$KERN" run --asan main.kern
    "$KERN" run --asan tests-copy.kern
    "$KERN" run --asan tests-notify.kern
else
    echo "== PGPORT not set: server tests skipped =="
fi

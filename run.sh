#!/usr/bin/env bash
# Lance tous les tests de vern-pg sous ASan (`vern test --asan .`).
# Sans VERN_PG_URL, les tests qui ont besoin d'un serveur ne vérifient rien ; avec une
# conninfo (ex. VERN_PG_URL="host=127.0.0.1 port=5441 dbname=postgres user=kern"), ils
# tournent contre ce serveur. Variables : VERN (compilateur), JOBS.
set -euo pipefail
cd "$(dirname "$0")"
VERN="${VERN:-$(command -v vern || echo "$HOME/Documents/kern/_build/default/bin/main.exe")}"
if [ -z "${VERN_PG_URL:-}" ]; then
    echo "== VERN_PG_URL absente : tests serveur sans effet =="
fi
exec "$VERN" test --asan -j "${JOBS:-4}" . "$@"

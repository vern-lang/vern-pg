#!/usr/bin/env bash
# Lance tous les tests de pgnatif sous ASan (`kern test --asan pgnatif/`).
# Sans PGNATIF_URL, les tests qui ont besoin d'un serveur ne vérifient rien ; avec une
# conninfo (ex. PGNATIF_URL="host=127.0.0.1 port=5441 dbname=postgres user=kern"), ils
# tournent contre ce serveur. Variables : KERN (compilateur), KERN_CACHE_DIR, JOBS.
set -euo pipefail
cd "$(dirname "$0")"
KERN="${KERN:-$(command -v kern || echo "$HOME/Documents/kern/_build/default/bin/main.exe")}"
export KERN_LIB="$PWD${KERN_LIB:+:$KERN_LIB}"
export KERN_CACHE_DIR="${KERN_CACHE_DIR:-$PWD/_build/kern}"
if [ -z "${PGNATIF_URL:-}" ]; then
    echo "== PGNATIF_URL absente : tests serveur sans effet =="
fi
exec "$KERN" test --asan -j "${JOBS:-4}" pgnatif/ "$@"

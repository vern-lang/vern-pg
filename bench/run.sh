#!/usr/bin/env bash
# Runs vern-pg benchmarks (micro, single-row TCP, multi-row TCP) and compares
# against Go's github.com/jackc/pgx/v5 over the same loopback PG v3 protocol.
# Usage: ./bench/run.sh [RUNS]   (default: 3 runs)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERN="${VERN:-$(command -v vern)}"
GO="${GO:-$(command -v go || true)}"
RUNS="${1:-3}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "== Building vern-pg benchmarks =="
VERN_LIB="$ROOT/src" "$VERN" build "$ROOT/bench/bench.vern" -o "$TMP/bench_micro"
VERN_LIB="$ROOT/src" "$VERN" build "$ROOT/bench/bench_pg_app.vern" -o "$TMP/bench_single"
VERN_LIB="$ROOT/src" "$VERN" build "$ROOT/bench/bench_rows.vern" -o "$TMP/bench_rows"

echo
echo "== vern-pg micro-benchmarks =="
"$TMP/bench_micro"

echo
echo "== vern-pg TCP single-row (20,000 queries) =="
for r in $(seq 1 "$RUNS"); do
    echo "--- run $r ---"
    "$TMP/bench_single"
done

echo
echo "== vern-pg TCP multi-row (1,000 queries x 100 rows) =="
for r in $(seq 1 "$RUNS"); do
    echo "--- run $r ---"
    "$TMP/bench_rows"
done

if [ -n "$GO" ]; then
    echo
    echo "== Building Go pgx/v5 benchmark =="
    (cd "$ROOT/bench/go" && "$GO" mod tidy >/dev/null 2>&1 && "$GO" build -o "$TMP/bench_go" .)
    echo "== Go pgx/v5 TCP benchmarks =="
    for r in $(seq 1 "$RUNS"); do
        echo "--- run $r ---"
        "$TMP/bench_go"
    done
else
    echo
    echo "== Go not found: skipping pgx/v5 comparison =="
fi

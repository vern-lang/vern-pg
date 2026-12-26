#!/usr/bin/env bash
# Runs vern-pg benchmarks (micro, single-row TCP, multi-row TCP) and compares
# against Go's github.com/jackc/pgx/v5 over the same loopback PG v3 protocol.
# Prints clean aligned summary tables with medians.
# Usage: ./bench/run.sh [RUNS]   (default: 3 runs)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERN="${VERN:-$(command -v vern)}"
GO="${GO:-$(command -v go || true)}"
RUNS="${1:-3}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "Building vern-pg benchmarks..." >&2
VERN_LIB="$ROOT/src" "$VERN" build "$ROOT/bench/bench.vern" -o "$TMP/bench_micro"
VERN_LIB="$ROOT/src" "$VERN" build "$ROOT/bench/bench_pg_app.vern" -o "$TMP/bench_single"
VERN_LIB="$ROOT/src" "$VERN" build "$ROOT/bench/bench_rows.vern" -o "$TMP/bench_rows"

"$TMP/bench_micro" > "$TMP/micro.out"

: > "$TMP/single.out"
for _ in $(seq 1 "$RUNS"); do
    "$TMP/bench_single" >> "$TMP/single.out"
done

: > "$TMP/rows.out"
for _ in $(seq 1 "$RUNS"); do
    "$TMP/bench_rows" >> "$TMP/rows.out"
done

: > "$TMP/go.out"
if [ -n "$GO" ]; then
    echo "Building Go pgx/v5 benchmark..." >&2
    (cd "$ROOT/bench/go" && "$GO" mod tidy >/dev/null 2>&1 && "$GO" build -o "$TMP/bench_go" .)
    for _ in $(seq 1 "$RUNS"); do
        "$TMP/bench_go" >> "$TMP/go.out"
    done
fi

python3 - "$TMP" "$RUNS" <<'PY'
import os, re, statistics, sys

tmp, runs = sys.argv[1], int(sys.argv[2])

def read(name):
    with open(os.path.join(tmp, name)) as f:
        return f.read().splitlines()

def table(title, headers, rows):
    widths = [len(h) for h in headers]
    for r in rows:
        for i, c in enumerate(r):
            widths[i] = max(widths[i], len(c))
    sep = "+-" + "-+-".join("-" * w for w in widths) + "-+"
    def fmt(r):
        cells = []
        for i, c in enumerate(r):
            cells.append(c.ljust(widths[i]) if i == 0 else c.rjust(widths[i]))
        return "| " + " | ".join(cells) + " |"
    print()
    print(title)
    print(sep)
    print(fmt(headers))
    print(sep)
    for r in rows:
        print(fmt(r))
    print(sep)

# 1. Micro-benchmarks
micro_rows = []
for line in read("micro.out"):
    m = re.search(r"\] ([^:]+): (\d+) iters in (\d+) ms \(([^ ]+) ns/op, ([^ ]+) ops/s\)", line)
    if m:
        name, iters, ms, ns_op, ops = m.groups()
        micro_rows.append([name, f"{int(iters):,}".replace(",", " "), f"{ms} ms", f"{float(ns_op):.0f} ns", f"{float(ops):,.0f}".replace(",", " ")])

table("Micro-benchmarks (vern-pg, sans serveur)", ["Benchmark", "Iters", "Temps", "ns/op", "ops/s"], micro_rows)

# 2. Single-row TCP (20,000 queries)
single = {}
for line in read("single.out"):
    m = re.search(r"(db\.pipelineView|db\.forEachView|db\.read|db\.query):\s+(\d+) queries in ([0-9.]+) ms", line)
    if m:
        key = f"vern-pg {m.group(1)}"
        single.setdefault(key, []).append(float(m.group(3)))
for line in read("go.out"):
    m = re.search(r"single-row:\s+(\d+) queries in ([0-9.]+) ms", line)
    if m:
        single.setdefault("Go pgx/v5", []).append(float(m.group(2)))

go_single = statistics.median(single["Go pgx/v5"]) if "Go pgx/v5" in single else None
single_rows = []
for name in ["Go pgx/v5", "vern-pg db.query", "vern-pg db.read", "vern-pg db.forEachView", "vern-pg db.pipelineView"]:
    if name not in single:
        continue
    med = statistics.median(single[name])
    us = (med * 1000.0) / 20000.0
    qps = 20000.0 / (med / 1000.0) if med > 0 else 0
    if go_single is None or name == "Go pgx/v5":
        delta = "-"
    else:
        ratio = go_single / med if med > 0 else 0
        delta = f"{ratio:.1f}x ({(med - go_single) / go_single * 100:+.1f}%)"
    med_s = f"{med:.2f} ms" if med < 20 else f"{med:.0f} ms"
    single_rows.append([name, med_s, f"{us:.2f} us", f"{qps:,.0f}".replace(",", " "), delta])

table(f"TCP single-row : 20 000 requetes (mediane sur {runs} runs)", ["Driver / API", "Mediane", "us/req", "req/s", "vs pgx/v5"], single_rows)

# 3. Multi-row TCP (1,000 queries x 100 rows = 100,000 rows)
multi = {}
for line in read("rows.out"):
    m = re.search(r"(db\.pipelineView|db\.forEachView|db\.forEachRow|db\.readInto|db\.read|db\.query):\s+(\d+) q \(\d+ rows\) in ([0-9.]+) ms", line)
    if m:
        key = f"vern-pg {m.group(1)}"
        multi.setdefault(key, []).append(float(m.group(3)))
for line in read("go.out"):
    m = re.search(r"100 rows/q:\s+(\d+) q \(\d+ rows\) in ([0-9.]+) ms", line)
    if m:
        multi.setdefault("Go pgx/v5", []).append(float(m.group(2)))

go_multi = statistics.median(multi["Go pgx/v5"]) if "Go pgx/v5" in multi else None
multi_rows = []
for name in ["Go pgx/v5", "vern-pg db.pipelineView", "vern-pg db.forEachView", "vern-pg db.forEachRow", "vern-pg db.readInto", "vern-pg db.read", "vern-pg db.query"]:
    if name not in multi:
        continue
    med = statistics.median(multi[name])
    rps = 100000.0 / (med / 1000.0) if med > 0 else 0
    if go_multi is None or name == "Go pgx/v5":
        delta = "-"
    else:
        ratio = go_multi / med if med > 0 else 0
        delta = f"{ratio:.1f}x ({(med - go_multi) / go_multi * 100:+.1f}%)"
    med_s = f"{med:.2f} ms" if med < 20 else f"{med:.0f} ms"
    multi_rows.append([name, med_s, f"{rps / 1e6:.2f} M/s", delta])

table(f"TCP multi-row : 1 000 x 100 lignes = 100 000 lignes (mediane sur {runs} runs)", ["Driver / API", "Mediane", "Lignes/s", "vs pgx/v5"], multi_rows)
PY

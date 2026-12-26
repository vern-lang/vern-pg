# vern-pg Documentation

`vern-pg` is a native PostgreSQL driver for [Vern](https://github.com/vern-lang/vern),
implemented directly over PostgreSQL wire protocol v3 (`net` and `net.tls`), with no
dependency on `libpq`.

- [1. Installation & Quick Start](#1-installation--quick-start)
- [2. Connecting (`conninfo`, TLS, Authentication)](#2-connecting-conninfo-tls-authentication)
- [3. Queries & Result Representations](#3-queries--result-representations)
- [4. Zero-Copy Streaming (`RowView` & `CellView`)](#4-zero-copy-streaming-rowview--cellview)
- [5. Pipelining (`Pipeline`)](#5-pipelining-pipeline)
- [6. Choosing the Right Query API](#6-choosing-the-right-query-api)
- [7. Prepared Statements](#7-prepared-statements)
- [8. Transactions](#8-transactions)
- [9. Bulk Transfer (`COPY`)](#9-bulk-transfer-copy)
- [10. Asynchronous Notifications (`LISTEN` / `NOTIFY`)](#10-asynchronous-notifications-listen--notify)
- [11. Error Handling, NULLs, `bytea` & Limits](#11-error-handling-nulls-bytea--limits)
- [12. Benchmarks & Testing](#12-benchmarks--testing)

---

## 1. Installation & Quick Start

Add `vern-pg` to your `vern.toml`:

```toml
[dependencies]
pg = "github.com/vern-lang/vern-pg@0.1"
```

Minimal example:

```vern
import pg

fun main(): Unit ! String {
    val db = pg.connect("host=127.0.0.1 port=5432 dbname=app user=app")?
    db.exec("CREATE TEMP TABLE users (id int, name text)")?

    db.transaction({ tx ->
        tx.exec("INSERT INTO users VALUES ($1, $2)", listOf<String?>("1", "Ada"))?
        tx.exec("INSERT INTO users VALUES ($1, $2)", listOf<String?>("2", null))
    })?

    for (row in db.query("SELECT id, name FROM users ORDER BY id")?) {
        println("${row.get(0)}: ${row.column("name")? ?: "(null)"}")
    }
} // `Connection` implements `Droppable`: Terminate ('X') is sent and resources are freed here.
```

### Version

```vern
pub fun version(): String
```

Returns the driver version string (e.g. `"vern-pg 0.1.1"`).

---

## 2. Connecting (`conninfo`, TLS, Authentication)

### `pg.connect`

```vern
pub unsafe fun connect(info: String): Connection ! String
```

Opens a connection described by a `libpq`-compatible connection string (either `key=value`
pairs or a `postgresql://` / `postgres://` URI). Missing parameters fall back to standard
`PG*` environment variables, `~/.pgpass`, and `libpq` defaults.

```vern
// Key-value syntax (single-quoted values support \' and \\ escapes)
val db1 = pg.connect("host=127.0.0.1 port=5432 dbname=app user=ada password='s3cr3t' sslmode=require")?

// URI syntax (percent-encoded components, IPv6 in brackets)
val db2 = pg.connect("postgresql://ada:p%40ss@db.example:5432/app?sslmode=verify-full&application_name=api")?

// Unix domain socket (host starting with '/'; connects to <host>/.s.PGSQL.<port>, never TLS)
val db3 = pg.connect("host=/var/run/postgresql dbname=postgres")?

// Empty string: resolved entirely from PG* environment variables and defaults
val db4 = pg.connect("")?
```

A legacy positional overload is also available:

```vern
pub unsafe fun connect(
    host: String,
    port: Int,
    user: String,
    password: String?,
    database: String,
    verify: Bool = true,
    certFile: String = "",
    keyFile: String = ""
): Connection ! String
```

### Supported `conninfo` Options

| Option | Env Variable | Default | Description |
|---|---|---|---|
| `host` | `PGHOST` | `/var/run/postgresql` (else `/tmp`) | Hostname, IP, or Unix socket directory (starting with `/`) |
| `hostaddr` | `PGHOSTADDR` | — | Numeric IP address used when `host` is omitted |
| `port` | `PGPORT` | `5432` | TCP port or Unix socket suffix (`1..65535`) |
| `dbname` | `PGDATABASE` | resolved `user` | Database name |
| `user` | `PGUSER` | `$USER` | PostgreSQL role name (required) |
| `password` | `PGPASSWORD` | `~/.pgpass` | Password; explicit `password=''` overrides `.pgpass` |
| `passfile` | `PGPASSFILE` | `$HOME/.pgpass` | Path to a libpq password file (`host:port:db:user:pass`) |
| `sslmode` | `PGSSLMODE` | `prefer` | TLS policy (see table below) |
| `sslrootcert` | `PGSSLROOTCERT` | system CA store | CA bundle PEM file |
| `sslcert` | `PGSSLCERT` | — | Client certificate PEM file |
| `sslkey` | `PGSSLKEY` | — | Client private key PEM file |
| `connect_timeout` | `PGCONNECT_TIMEOUT` | `0` (none) | TCP connect timeout in seconds |
| `application_name` | `PGAPPNAME` | — | Sent in StartupMessage |
| `options` | `PGOPTIONS` | — | Server startup options |

Other standard `libpq` keys (such as `keepalives*`, `target_session_attrs`, `client_encoding`,
etc.) are accepted and ignored for connection-string compatibility. Unknown keys return an error.

### TLS Modes (`sslmode`)

| `sslmode` | Probes TLS (`SSLRequest`) | Fails if server refuses TLS | Verifies CA chain | Verifies hostname |
|---|---|---|---|---|
| `disable` | No | — | No | No |
| `allow` / `prefer` | Yes | No (falls back to plaintext) | No | No |
| `require` | Yes | Yes | Only if `sslrootcert` is set | No |
| `verify-ca` | Yes | Yes | Yes | No |
| `verify-full` | Yes | Yes | Yes | Yes |

### Authentication Methods

Supported automatically during the startup handshake:
- `trust` (AuthenticationOk)
- `password` (cleartext password)
- `md5` (salted MD5)
- `scram-sha-256` (full RFC 5802 client proof + constant-time server signature verification;
  PBKDF2-HMAC-SHA-256 accelerated via OpenSSL `libcrypto`)

GSSAPI, SSPI, and Kerberos are explicitly rejected with an error.

### Closing & Timeouts

```vern
// Close early before end of scope (otherwise automatic via Droppable).
pub fun close(own c: Connection): Unit ! String

// Set a per-read timeout on server replies (null removes the limit).
pub unsafe fun Connection.setReadTimeout(timeout: Duration?): Unit ! String
```

`Connection` sets `TCP_NODELAY` automatically on TCP sockets to avoid Nagle delayed-ACK
stalls.

---

## 3. Queries & Result Representations

Statements without parameters use the PostgreSQL **simple query protocol** (`'Q'`).
Statements with `params: List<String?>` use the **extended query protocol**
(`Parse` + `Bind` + `Describe` + `Execute` + `Sync` in a single network send), so parameter
values are never interpolated into SQL text.

> **Parameter count validation:** `vern-pg` scans the SQL string (ignoring `'...'` string
> literals, `"..."` quoted identifiers, `$tag$...$tag$` dollar-quoted blocks, `--` line
> comments, and `/* ... */` block comments) and **panics** if the number of `$n` references
> does not match `params.size()`, treating a mismatch as a programming bug.

### Statements Without Result Rows (`exec`)

```vern
pub unsafe fun Connection.exec(sql: String): Unit ! String
pub unsafe fun Connection.exec(sql: String, params: List<String?>): Unit ! String
```

Use `exec` for `INSERT`, `UPDATE`, `DELETE`, `CREATE`, etc. The simple overload accepts
multiple semicolon-separated statements.

### Row-Oriented Results (`query` -> `List<Row>`)

```vern
pub unsafe fun Connection.query(sql: String): List<Row> ! String
pub unsafe fun Connection.query(sql: String, params: List<String?>): List<Row> ! String
```

Each `Row` holds its own column values, column names, and NULL flags:

```vern
pub struct Row {
    pub val values: List<String>   // cell text (SQL NULL -> "")
    pub val names: List<String>    // column names
    pub val nulls: List<Bool>      // true when the cell is SQL NULL
}

pub panic fun Row.get(i: Int): String             // text of column i ("" if NULL)
pub fun Row.size(): Int                           // number of columns
pub panic fun Row.name(i: Int): String            // name of column i
pub fun Row.column(name: String): String? ! String // Ok(null) if SQL NULL; Err if column absent
pub fun Row.columnIsNull(name: String): Bool ! String
pub fun Row.getBytes(i: Int): Bytes ! String      // decodes bytea "\x..." text cell
```

### Flat Columnar/Matrix Results (`read` / `readInto` -> `Table`)

`Table` stores column names once and stores all cell values and NULL flags in flat
row-major lists (`cell(i, j)` at index `i * columnCount + j`). This avoids allocating
three lists per row and is ~2× faster than `query` on multi-row results.

```vern
pub struct Table {
    pub var columns: List<String>
    pub var values: List<String>
    pub var nulls: List<Bool>
    pub var rowCount: Int
}

pub static fun Table.empty(): Table
pub fun mut Table.clear(): Unit
pub fun Table.columnCount(): Int
pub fun Table.get(i: Int, j: Int): String
pub fun Table.isNull(i: Int, j: Int): Bool
pub fun Table.getBytes(i: Int, j: Int): Bytes ! String
pub fun Table.columnIndex(name: String): Int ! String
```

```vern
// Allocates a fresh Table
pub unsafe fun Connection.read(sql: String): Table ! String
pub unsafe fun Connection.read(sql: String, params: List<String?>): Table ! String

// Reuses [out]'s underlying buffers across repeated queries (zero List reallocation)
pub unsafe fun Connection.readInto(sql: String, mut out: Table): Unit ! String
```

Example with `readInto`:

```vern
var buf = pg.Table.empty()
while (hasWork) {
    db.readInto("SELECT id, name FROM users LIMIT 100", buf)?
    for (r in 0..buf.rowCount - 1) {
        val id = buf.get(r, 0)
        val name = buf.get(r, 1)
    }
}
```

### Streaming With Reused Row Buffers (`forEachRow`)

```vern
pub unsafe fun Connection.forEachRow(sql: String, onRow: (List<String>, List<Bool>) -> Unit): Int ! String
```

Streams one row at a time into a single pair of reused `List<String>` / `List<Bool>`
buffers without retaining the entire result set in memory. Returns the total number of
rows processed.

---

## 4. Zero-Copy Streaming (`RowView` & `CellView`)

For maximum single-query throughput with **zero heap allocations per row**, use
`forEachView`:

```vern
pub unsafe fun Connection.forEachView(sql: String, onRow: (RowView) -> Unit): Int ! String
pub unsafe fun Connection.forEachView(sql: String, params: List<String?>, onRow: (RowView) -> Unit): Int ! String
```

### Why It Is Fast and Safe

`RowView` and `CellView` are Vern **`transient struct`** types (second-class borrowed
values):
- They point directly into the connection's 64 KB receive buffer.
- Column offsets and lengths are indexed into a stack-allocated array (up to 64 columns;
  automatic heap fallback for wider rows) while validating frame bounds once.
- The Vern compiler **statically forbids** storing or returning a `RowView` or `CellView`
  beyond the callback, guaranteeing memory safety at compile time with no garbage
  collector and no lifetime annotations.
- Cells are only materialized into owned `String` values if you explicitly call `.text()`
  (and strings of 0–7 UTF-8 bytes use Vern's inline SSO representation with zero heap
  allocation).

### `RowView` API

```vern
pub transient struct RowView {
    pub val columnCount: Int
}

pub fun RowView.size(): Int
pub fun RowView.isNull(i: Int): Bool
pub fun RowView.byteLen(i: Int): Long
pub fun RowView.text(i: Int): String                    // owned String ("" if NULL; SSO <= 7B)
pub fun RowView.equalsText(i: Int, s: String): Bool     // zero-alloc memcmp in wire buffer
pub fun RowView.int(i: Int): Int ! String               // zero-alloc ASCII base-10 parse
pub fun RowView.long(i: Int): Long ! String             // zero-alloc ASCII base-10 parse
pub fun <T> RowView.withCell(i: Int, f: (CellView) -> T): T
pub unsafe fun RowView.rawCell(i: Int): Address
```

### `CellView` API

```vern
pub transient struct CellView {
    pub val len: Long
    pub val isNull: Bool
}

pub fun CellView.size(): Int
pub fun CellView.isEmpty(): Bool
pub fun CellView.byteAt(i: Int): UByte
pub fun CellView.text(): String
pub fun CellView.equalsText(s: String): Bool
pub fun CellView.toInt(): Int ! String
pub fun CellView.toLong(): Long ! String
pub unsafe fun CellView.rawData(): Address
```

Example:

```vern
var totalAge = 0L
var matched = 0
val count = db.forEachView("SELECT id, name, age FROM users", { row ->
    if (!row.isNull(2) && row.equalsText(1, "Alice")) {
        totalAge += row.long(2).orElse(0L)
        matched += 1
    }
})?
```

---

## 5. Pipelining (`Pipeline`)

Sequential request/response queries are bounded by TCP round-trip latency (`1 / RTT`).
PostgreSQL wire protocol v3 supports **pipelining**: queuing multiple queries into the
connection's write buffer, sending them in a single syscall, and draining all responses in
one continuous buffered read stream.

```vern
// Explicit pipeline block (flushes remaining queued queries on exit)
pub unsafe fun Connection.pipeline(
    body: (Pipeline) -> Unit ! String,
    window: Int = 256
): Int ! String

// Pipeline block that flushes any remaining queued queries into [onRow] on exit
pub unsafe fun Connection.pipelineView(
    onRow: (RowView) -> Unit,
    body: (Pipeline) -> Unit ! String,
    window: Int = 256
): Int ! String
```

### `Pipeline` API

`Pipeline` is a `transient struct` scoped to the `pipeline` / `pipelineView` block:

```vern
pub fun Pipeline.pending(): Int
pub fun Pipeline.rowCount(): Int
pub unsafe fun Pipeline.shouldFlush(): Bool

pub unsafe fun Pipeline.queue(sql: String): Unit
pub unsafe fun Pipeline.queue(sql: String, params: List<String?>): Unit
pub unsafe fun Pipeline.queuePrepared(name: String, params: List<String?>, describe: Bool = false): Unit

pub unsafe fun Pipeline.flush(): Int ! String
pub unsafe fun Pipeline.flushView(onRow: (RowView) -> Unit): Int ! String
pub unsafe fun Pipeline.sendView(sql: String, onRow: (RowView) -> Unit): Unit ! String
```

### Deadlock-Free Windowed Flushing

Queuing an unbounded number of queries without draining replies can fill both client and
server TCP socket buffers and deadlock. `Pipeline` solves this with **bounded windows**:
- `p.sendView(sql, onRow)` queues `sql` and automatically calls `p.flushView(onRow)` as
  soon as `p.pending() >= window` or the write buffer reaches **32 KB**.
- When using `p.queue(...)` directly, check `if (p.shouldFlush()) { p.flushView(onRow)? }`
  for arbitrarily large batches.
- On error, `vern-pg` drains all remaining in-flight `ReadyForQuery` (`'Z'`) frames so
  the connection stays synchronized and immediately reusable.

Example (pipelining 20,000 queries with zero-copy decoding):

```vern
var sum = 0L
val rows = db.pipelineView({ row ->
    sum += row.long(0).orElse(0L)
}, { p ->
    var i = 0
    while (i < 20000) {
        p.sendView("SELECT id, name FROM users WHERE id = 42", { row ->
            sum += row.long(0).orElse(0L)
        })?
        i += 1
    }
}, window = 256)?
```

---

## 6. Choosing the Right Query API

| API | Result Type | Heap Alloc / Row | Best Use Case |
|---|---|---|---|
| `db.query` | `List<Row>` | High (3 lists/row) | Small results, convenient lookup by column name (`row.column("name")`) |
| `db.read` | `Table` | Low (3 flat lists total) | Medium/large results retained in memory |
| `db.readInto` | `Table` (reused) | Minimal (reuses lists) | Repeated queries in a loop retaining rows |
| `db.forEachRow` | `(List<String>, List<Bool>)` | Low (strings > 7B only) | Streaming large results when owned `String` values are needed |
| `db.forEachView` | `RowView` (`transient`) | **Zero** | High-throughput streaming, filtering, aggregation, numeric parsing |
| `db.pipelineView` | `RowView` (`transient`) | **Zero** | Batches of many queries (eliminates per-query TCP RTT: up to **>100×** faster) |

---

## 7. Prepared Statements

```vern
pub unsafe fun Connection.prepare(name: String, sql: String): Unit ! String
pub unsafe fun Connection.execPrepared(name: String, params: List<String?>): Unit ! String
pub unsafe fun Connection.readPrepared(name: String, params: List<String?>): Table ! String
```

`prepare` sends `Parse` + `Sync` once on the server. Subsequent `execPrepared` /
`readPrepared` (or `p.queuePrepared` inside a pipeline) skip SQL parsing on the server.

```vern
db.prepare("user_by_id", "SELECT id, name FROM users WHERE id = $1")?
val t = db.readPrepared("user_by_id", listOf<String?>("42"))?
```

---

## 8. Transactions

```vern
pub unsafe fun Connection.transaction(body: (Transaction) -> Unit ! String): Unit ! String
```

`Transaction` is a `transient struct` that borrows the connection for the duration of
`body`:
- Sends `BEGIN` before running `body`.
- If `body` succeeds and the connection is not in an aborted transaction state (`'E'`),
  sends `COMMIT`.
- If `body` fails (e.g. via `?` or `fail`), sends `ROLLBACK` and returns the original error.
- If a query inside `body` failed and the caller swallowed the error (leaving PostgreSQL
  in transaction status `'E'`), `transaction` detects it, executes `ROLLBACK`, and returns
  an error rather than silently committing a failed transaction.
- Nested calls to `transaction` fail with an explicit error (savepoints are not yet
  implemented).

`Transaction` exposes the query and transfer methods:
- `tx.exec(sql[, params])`
- `tx.query(sql[, params])`
- `tx.read(sql[, params])`, `tx.readInto(sql, mut out)`
- `tx.forEachRow(sql, onRow)`
- `tx.forEachView(sql[, params], onRow)`
- `tx.execPrepared(name, params)`, `tx.readPrepared(name, params)`
- `tx.copyFrom(sql, data)`

---

## 9. Bulk Transfer (`COPY`)

```vern
pub unsafe fun Connection.copyTo(sql: String): List<String> ! String
pub unsafe fun Connection.copyFrom(sql: String, data: String): String ! String
```

- `copyTo` executes `COPY ... TO STDOUT` and returns the lines of the stream (without
  trailing `\n`).
- `copyFrom` executes `COPY ... FROM STDIN`, streams `data` in 32 KB `CopyData` (`'d'`)
  chunks followed by `CopyDone` (`'c'`), and returns the server's `CommandComplete` tag
  (e.g. `"COPY 100"`).

---

## 10. Asynchronous Notifications (`LISTEN` / `NOTIFY`)

```vern
pub struct Notification {
    pub val channel: String
    pub val payload: String
    pub val pid: Int
}

pub unsafe fun Connection.listen(channel: String): Unit ! String
pub unsafe fun Connection.unlisten(channel: String): Unit ! String
pub unsafe fun Connection.waitNotification(): notify.Notification ! String
```

- Channel names passed to `listen` / `unlisten` are safely double-quoted.
- Notifications (`'A'` frames) arriving asynchronously while a query is running are
  automatically queued on the connection (matching `libpq` behavior) and returned first by
  the next `waitNotification()` call.
- Combine with `db.setReadTimeout(timeout)` if you want `waitNotification()` to fail with
  a timeout error instead of blocking indefinitely.

---

## 11. Error Handling, NULLs, `bytea` & Limits

### Errors
- All fallible operations return `T ! String`.
- Server `ErrorResponse` frames are formatted as `"<message> (code <SQLSTATE>)"` (e.g.
  `"relation \"users\" does not exist (code 42P01)"`).
- After any SQL error, `vern-pg` drains frames up to `ReadyForQuery` (`'Z'`), so the
  connection remains valid and ready for the next query.

### NULLs
- Outgoing parameters: pass `null` in `List<String?>` (encoded as length `-1` in `Bind`).
- Incoming values:
  - `Row.column(name)` returns `String? ! String` (`null` for SQL NULL).
  - `Row.get(i)`, `Table.get(i, j)`, and `RowView.text(i)` return `""` for SQL NULL; check
    `Row.columnIsNull(name)` / `Row.nulls.get(i)`, `Table.isNull(i, j)`, or
    `RowView.isNull(i)` to distinguish NULL from an empty string.

### `bytea`
PostgreSQL's text protocol encodes `bytea` as `\x<hex>`. Decode it with:
- `row.getBytes(i)` -> `Bytes ! String`
- `table.getBytes(row, col)` -> `Bytes ! String`

### Current Limitations
- Text wire format only (no binary parameter/result OID encoding).
- Single host per connection string (multi-host failover `host=a,b` is rejected).
- No GSSAPI / SSPI / Kerberos authentication.
- A single `Connection` is not thread/task-safe for concurrent use: use one connection per
  task or synchronize access externally (e.g. with a pool or `Mutex`).

---

## 12. Benchmarks & Testing

### Running Tests (under AddressSanitizer)

```bash
# Unit & mock-protocol tests (no PostgreSQL server required)
./run.sh

# Full integration suite against a live PostgreSQL server
VERN_PG_URL="host=/var/run/postgresql dbname=postgres" ./run.sh
```

### Running Benchmarks vs Go `pgx/v5`

```bash
./bench/run.sh        # default: median of 3 runs
./bench/run.sh 5      # median of 5 runs
```

Reference medians over 5 runs on loopback PostgreSQL v3 TCP:

| Scenario | Go `pgx/v5` | `vern-pg` (`db.read` / `readInto`) | `vern-pg` (`db.forEachView`) | `vern-pg` (`db.pipelineView`) |
|---|---:|---:|---:|---:|
| 20,000 × 1 row | 451 ms (44k q/s) | 259 ms (1.7×) | 253 ms (1.8×) | **2.41 ms (8.3M q/s, 187×)** |
| 1,000 × 100 rows | 42 ms (2.4M r/s) | 19 ms (2.2×) | 16.4 ms (2.6×) | **4.85 ms (20.6M r/s, 8.7×)** |

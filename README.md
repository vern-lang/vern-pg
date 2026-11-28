# pgnatif — native PostgreSQL driver in pure Kern

PostgreSQL driver written entirely in **Kern**, without libpq or any external
library: the v3 protocol is implemented on top of the `net` module (blocking TCP).
The cryptography (MD5, SHA-256, HMAC, PBKDF2, base64, random nonce) comes from the Kern
standard library (`crypto`, `crypto.rand`, `encoding.base64`, also written in Kern).

## Layout

```
pgnatif/
  wire.kern     v3 protocol: frames, read buffer (Reader), queries
                (simple 'Q' protocol and extended Parse/Bind/Describe/Execute/Sync),
                named prepared statements
  auth.kern     startup: SSLRequest probe, StartupMessage, trust / password /
                md5 / scram-sha-256 auth
  framing.kern  framing self-tests (no server)
  sqlscan.kern  SQL scanner ($n outside literals/comments/dollar-quoting) + bytea hex
  pgcopy.kern   COPY TO STDOUT / FROM STDIN (CopyOut/CopyIn protocol)
  notify.kern   LISTEN / UNLISTEN / waitNotification ('A' messages)
  tlsio.kern    TLS client (OpenSSL via @extern), enabled if the server replies 'S'
  api.kern      public API: Connection (linear resource), Row, Table
main.kern       example + crypto self-tests, then real queries against a server
tests.kern      unit tests crypto+framing; tests-sqlscan.kern: scanner/bytea
tests-copy.kern / tests-notify.kern: server tests for COPY and LISTEN/NOTIFY; tests-fuzz.kern: robustness (fake server, truncated/corrupted frames)
run.sh          runs all the tests (unit tests, then server tests if PGPORT is set)
```

## Usage

```kern
import pgnatif.api

@unsafe
fun main(): Result<Unit, String> {
    val db = api.connect("127.0.0.1", 5432, "kern", "password", "postgres")?
    // ...
    api.close(own db)?   // Connection is linear: explicit close mandatory
    return Ok(())
}
```

Compilation (from this directory, the Kern compiler finds `pgnatif.*` and `lib/`):

```bash
KERN_LIB=$PWD:/path/to/kern/lib kern run main.kern
# or: ./run.sh            (unit tests)
#     PGPORT=5432 PGUSER=postgres ./run.sh   (tests + example against a server)
```

## API

- `api.connect(host, port, user, password: String?, database, verify: Bool = true, certFile: String = "", keyFile: String = ""): Result<Connection, String>`
  — automatic TLS if the server asks for it (sslmode=prefer); `verify = true`
  verifies the server certificate (verify-full), `false` = no verification (require, dev);
  `certFile`/`keyFile` = client certificate + PEM key for **mutual TLS**.
- `db.setReadTimeout(ms: Long): Unit` — read timeout (−1 = infinite, default); beyond it,
  the read returns `Err("read timeout exceeded")` and the connection remains usable.
- `api.close(own c): Result<Unit, String>` — sends `Terminate` then closes the socket.
- `db.exec(sql)` / `db.exec(sql, params)` — `params: List<String?>` (`null` = SQL NULL,
  sent as length −1 in the Bind); parameters separate from the SQL, no injection.
- `db.query(sql[, params]): Result<List<Row>, String>` — `Row.get(i)`, `Row.size()`,
  `Row.name(i)`, `Row.column(name): Result<String?, String>`, `Row.columnIsNull(name)`.
- `db.read(sql[, params]): Result<Table, String>` — `Table.get(i, j)`, `Table.isNull(i, j)`,
  `Table.columnCount()`, `Table.columnIndex(name)`, `rowCount`; the `values`/`nulls`
  fields are public for a copy-free traversal.
- `db.prepare(name, sql)` + `db.execPrepared(name, params)` / `db.readPrepared(name, params)`
  — named statement parsed once server-side, Bind/Execute afterwards.
- Manual transactions: `db.exec("BEGIN")` / `db.exec("COMMIT")` / `db.exec("ROLLBACK")`.
- COPY: `db.copyTo("COPY ... TO STDOUT"): Result<List<String>, String>` (stream lines),
  `db.copyFrom("COPY ... FROM STDIN", data): Result<String, String>` (tag "COPY n").
- Notifications: `db.listen(chan)` / `db.unlisten(chan)` / `db.waitNotification(): Result<Notification, String>`
  (blocking; call it when no query is in progress).
- bytea: `Row.getBytes(i)` / `Table.getBytes(i, j)` decode the text `\x...` into `Bytes`.
- `api.version(): String`.

## Performance

Benchmark `kern-analyse-pg` (table of 10⁶ rows × 6 columns, local server, median of 5):
pgnatif reads **~360 ms** vs **~611 ms** for libpq (`analyse.kern`), total
**~1 857 ms** vs **~1 941 ms** — the native driver is faster than libpq on this
benchmark, with bit-for-bit identical output. (Read buffer in 64 KB blocks, a single
`recv` per block, zero allocation per message frame, simple protocol when there
are no parameters.)

## v1 limitations

- Everything is in **text** (`client_encoding=UTF8`, format 0 on both sides): `bytea`
  arrives escaped in hexadecimal (like libpq in text mode), decodable via `getBytes`;
  large binaries go through `COPY` just fine.
- No named cursors declared outside `exec("DECLARE ...")`; no multi-threading
  (one connection = one thread; `spawn` exists for parallelism between connections).
- Auth: `trust`, `password` (cleartext), `md5`, `scram-sha-256`, all **with or without TLS**,
  mutual TLS included (client certificate). GSS/SSPI: refused (v1).
- `waitNotification` is blocking and must not be called during a query
  (use `setReadTimeout` to bound the wait).
- Measured TLS cost (10⁶×6 benchmark, see `kern-analyse-pg/bench-tls.md`): +16 % on reads,
  +13 % overall, identical output.

## Tests

- `tests.kern`: the std crypto as used by the driver — RFC 1321 vectors (MD5),
  FIPS 180-4 (SHA-256), RFC 4231 (HMAC), PBKDF2, RFC 4648 (base64) — protocol framing,
  `stringFrom` — no server. (The std modules have their own tests in the Kern repo.)
- `main.kern` end to end against a real server: trust, password, md5,
  scram-sha-256, **TLS** (server ssl=on); simple queries, parameters (incl. incoming NULL),
  outgoing NULL, `$n` in literals, bytea, COPY TO/FROM, LISTEN/NOTIFY,
  BEGIN/COMMIT/ROLLBACK transactions, SQL error then reuse, named prepared
  statement. Run it under ASan: `kern run --asan main.kern` (or `./run.sh`).
- Local test servers: 5441 trust, 5442 scram-sha-256, 5443 md5, 5444 self-signed TLS
  (`PGSSLVERIFY=0 PGHOST=localhost PGPORT=5444`).

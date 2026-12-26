# vern-pg

Native PostgreSQL driver for [Vern](https://github.com/vern-lang/vern), written in pure
Vern: protocol v3 over `net` and `net.tls`, no `libpq`.

- `libpq`-compatible connection strings (`key=value` or `postgresql://` URI), `PG*`
  variables, `~/.pgpass`, TCP or Unix sockets
- TLS with every `sslmode`, from `disable` to `verify-full`
- `trust`, `password`, `md5` and `scram-sha-256` authentication
- Parameterized and prepared queries, transactions, `COPY`, `LISTEN`/`NOTIFY`
- High-throughput zero-copy streaming (`transient struct RowView`) and PostgreSQL v3
  bounded pipelining (`Pipeline`)

Full reference documentation: **[docs/api.md](docs/api.md)**.

## Install

```toml
[dependencies]
pg = "github.com/vern-lang/vern-pg@0.1"
```

## Example

```vern
import pg

fun main(): Unit ! String {
    val db = pg.connect("host=localhost dbname=app user=app")?
    db.exec("CREATE TEMP TABLE users (id int, name text)")?

    db.transaction({ tx ->
        tx.exec("INSERT INTO users VALUES ($1, $2)", listOf<String?>("1", "Ada"))?
        tx.exec("INSERT INTO users VALUES ($1, $2)", listOf<String?>("2", null))
    })?

    for (row in db.query("SELECT id, name FROM users ORDER BY id")?) {
        println("${row.get(0)}: ${row.column("name")? ?: "(null)"}")
    }
}   // the connection is closed when `db` goes out of scope
```

A runnable version is in [`examples/`](examples).

## API Overview

| Call | Returns |
|---|---|
| `pg.connect(conninfo)` | `Connection`, closed automatically at the end of its scope |
| `db.exec(sql[, params])` | `Unit` |
| `db.query(sql[, params])` | `List<Row>`: `get(i)`, `column(name)`, `getBytes(i)` |
| `db.read(sql[, params])` / `db.readInto(sql, out)` | `Table`: `get(row, col)`, `isNull`, `columnIndex` |
| `db.forEachRow(sql, onRow)` | `Int` — streams rows into reused buffers |
| `db.forEachView(sql[, params], onRow)` | `Int` — zero-copy `RowView` borrowing the wire buffer (0 alloc/row) |
| `db.pipeline(body)` / `db.pipelineView(onRow, body)` | `Int` — PG v3 bounded pipelining + zero-copy `RowView` |
| `db.transaction({ tx -> ... })` | `COMMIT` if the body succeeds, `ROLLBACK` otherwise |
| `db.prepare(name, sql)`, `db.execPrepared`, `db.readPrepared` | prepared statements |
| `db.copyTo(sql)`, `db.copyFrom(sql, data)` | `COPY ... TO STDOUT` / `FROM STDIN` |
| `db.listen(ch)`, `db.unlisten(ch)`, `db.waitNotification()` | `LISTEN` / `NOTIFY` |

See **[docs/api.md](docs/api.md)** for complete signatures, `conninfo` options, TLS
policies, `RowView`/`CellView`, `Pipeline`, error semantics, and limitations.

## Development & Benchmarks

```bash
./run.sh                                                         # tests under ASan
VERN_PG_URL="host=/var/run/postgresql dbname=postgres" ./run.sh  # with a live server
./bench/run.sh 5                                                 # benchmarks vs Go pgx/v5
```

To release a version, set the same number in `vern.toml` and in `version()`
(`src/vern_pg.vern`), push the `v<version>` tag, then run `vern publish`.

## License

MIT

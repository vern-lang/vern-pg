# vern-pg

Native PostgreSQL driver for [Vern](https://github.com/vern-lang/vern), written in pure
Vern: protocol v3 over `net` and `net.tls`, no libpq.

- libpq-compatible connection strings (`key=value` or `postgresql://` URI), `PG*`
  variables, `~/.pgpass`, TCP or Unix sockets
- TLS with every `sslmode`, from `disable` to `verify-full`
- `trust`, `password`, `md5` and `scram-sha-256` authentication
- Parameterized and prepared queries, transactions, `COPY`, `LISTEN`/`NOTIFY`

## Install

```toml
[dependencies]
pg = "github.com/vern-lang/vern-pg@0.1"
```

Until `vern` ships with a default registry, set
`VERN_REGISTRY=https://packages.vern-lang.org`.

## Example

```vern
import pg

fun main(): Result<Unit, String> {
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

## API

| Call | Returns |
|---|---|
| `pg.connect(conninfo)` | `Connection`, closed automatically at the end of its scope |
| `db.exec(sql)`, `db.exec(sql, params)` | `Unit` |
| `db.query(sql[, params])` | `List<Row>`: `get(i)`, `column(name)`, `getBytes(i)` |
| `db.read(sql[, params])` | `Table`: `get(row, col)`, `isNull`, `columnIndex` |
| `db.transaction({ tx -> ... })` | `COMMIT` if the body returns `Ok`, `ROLLBACK` otherwise |
| `db.prepare(name, sql)`, `db.execPrepared`, `db.readPrepared` | prepared statements |
| `db.copyTo(sql)`, `db.copyFrom(sql, data)` | `COPY ... TO STDOUT` / `FROM STDIN` |
| `db.listen(ch)`, `db.waitNotification()` | `LISTEN` / `NOTIFY` |

Parameters are `List<String?>` (`null` is SQL `NULL`), and values are returned as text.
Every error is an `Err` with the server message and its SQLSTATE code. After an SQL
error the connection can still be used.

Limits: text format only, a single host per connection string, no GSS/SSPI, and one
connection must be used by one task at a time.

## Development

```bash
./run.sh                                                  # tests under ASan
VERN_PG_URL="host=/var/run/postgresql dbname=postgres" ./run.sh   # with a server
```

To release a version, set the same number in `vern.toml` and in `version()`
(`src/vern_pg.vern`), push the `v<version>` tag, then run
`vern publish --registry https://packages.vern-lang.org`.

## License

MIT

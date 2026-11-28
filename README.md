# pgnatif — pilote PostgreSQL natif en Kern

Pilote PostgreSQL écrit entièrement en **Kern** (protocole v3), sans libpq : il repose
sur les modules `net` et `net.tls` de la bibliothèque standard de Kern (TLS par libssl),
et sur sa cryptographie (`crypto`, `crypto.rand`, `encoding.base64`, écrites en Kern).
Il remplace l'ancien module `db.pg` (libpq) de Kern, retiré de la bibliothèque standard :
tout ce qui est propre à PostgreSQL vit ici.

## Organisation

```
pgnatif/
  api.kern        API publique : connect, Connection (@drop), Row, Table, Transaction
  conninfo.kern   chaîne de connexion libpq (clé=valeur ou URI), variables PG*, ~/.pgpass
  session.kern    canal TCP ou socket Unix, sondage SSL, TLS (net.tls), politique sslmode
  auth.kern       StartupMessage ; trust, password, md5, scram-sha-256
  wire.kern       bloc de connexion, trames, tampon de lecture, file des notifications
  query.kern      protocole simple et étendu, instructions préparées, lecture des réponses
  pgcopy.kern     COPY TO STDOUT / FROM STDIN
  notify.kern     LISTEN / UNLISTEN / waitNotification
  sqlscan.kern    références $n hors littéraux, décodage bytea
  *_test.kern     tests (@test, module `testing`) : un fichier par module
exemple.kern      exemple d'utilisation
run.sh            lance les tests sous ASan
```

Les modules autres que `api` sont internes : leur API peut changer.

## Utilisation

```kern
import pgnatif.api

fun main(): Result<Unit, String> {
    val db = api.connect("host=127.0.0.1 dbname=kern user=kern")?
    db.exec("CREATE TEMP TABLE t (id int, nom text)")?
    db.transaction({ tx ->
        tx.exec("INSERT INTO t VALUES ($1, $2)", listOf<String?>("1", "Ada"))?
        Ok(Unit)
    })?
    for (r in db.query("SELECT id, nom FROM t")?) {
        println("${r.get(0)} ${r.column("nom")? ?: "(NULL)"}")
    }
    return Ok(())   // la connexion se ferme ici (Terminate puis fermeture)
}
```

Compilation : le compilateur doit trouver `pgnatif.*`, donc `KERN_LIB=<ce dossier>` :

```bash
KERN_LIB=$HOME/Documents/pgnatif kern run exemple.kern "host=/var/run/postgresql dbname=kern"
```

## API (`pgnatif.api`)

- `connect(conninfo): Result<Connection, String>` — chaîne libpq : `host=... port=...
  dbname=... user=... password=... sslmode=...` (valeurs entre apostrophes admises) ou
  URI `postgresql://user:motdepasse@hôte:port/base?sslmode=...`. Clés : `host` (nom,
  adresse, ou dossier de socket Unix commençant par `/`), `hostaddr`, `port`, `dbname`,
  `user`, `password`, `passfile`, `sslmode`, `sslrootcert`, `sslcert`, `sslkey`,
  `connect_timeout`, `application_name`, `options` ; les autres clés de libpq sont admises
  sans effet, une clé inconnue est une erreur. Valeurs absentes : `PGHOST`, `PGPORT`,
  `PGDATABASE`, `PGUSER`, `PGPASSWORD`, `PGPASSFILE`, `PGSSLMODE`, `PGSSLROOTCERT`,
  `PGSSLCERT`, `PGSSLKEY`, `PGCONNECT_TIMEOUT`, `PGAPPNAME`, `PGOPTIONS`, puis socket Unix
  de `/var/run/postgresql` (ou `/tmp`), port 5432, utilisateur `$USER`, base du nom de
  l'utilisateur, `~/.pgpass`.
- `sslmode` comme libpq : `disable` (pas de TLS), `allow`/`prefer` (TLS si le serveur
  l'accepte, sans vérification ; défaut), `require` (TLS exigé, chaîne vérifiée seulement
  si `sslrootcert` est donné), `verify-ca` (chaîne vérifiée), `verify-full` (chaîne et nom).
  `sslrootcert` vide = autorités du système. Jamais de TLS sur un socket Unix.
- `connect(host, port, user, password, database, verify = true, certFile = "", keyFile = "")`
  — forme historique (TCP, TLS si le serveur l'accepte, vérifié si `verify`).
- `Connection` se ferme automatiquement en fin de portée (`@drop`) ; `api.close(own db)`
  la ferme plus tôt.
- `db.exec(sql)` / `db.exec(sql, params)`, `db.query(...)`: `List<Row>`, `db.read(...)`:
  `Table` — `params: List<String?>` (`null` = NULL SQL ; écrire `listOf<String?>(...)`) ;
  le nombre de `$n` (hors littéraux et commentaires) doit égaler la taille de la liste,
  sinon panique.
- `Row` : `get(i)` (NULL lu comme ""), `size()`, `name(i)`, `column(nom): Result<String?, String>`
  (« colonne inconnue : nom »), `columnIsNull(nom)`, `getBytes(i)` (bytea).
- `Table` : `get(i, j)`, `isNull(i, j)`, `columnCount()`, `columnIndex(nom)`, `getBytes(i, j)`,
  champs publics `columns`, `values`, `nulls`, `rowCount`.
- `db.transaction({ tx -> ... })` : BEGIN, COMMIT si le corps rend `Ok`, ROLLBACK s'il
  rend `Err` (ou si `?` propage). Une erreur ignorée dans le corps : ROLLBACK et `Err`
  « transaction annulée … ». Transaction imbriquée : `Err` à l'exécution.
  `Transaction` (`@transient`) : `exec`, `query`, `read`, `execPrepared`, `readPrepared`,
  `copyFrom`.
- `db.prepare(nom, sql)`, `db.execPrepared(nom, params)`, `db.readPrepared(nom, params)`.
- `db.copyTo("COPY ... TO STDOUT"): Result<List<String>, String>`,
  `db.copyFrom("COPY ... FROM STDIN", données): Result<String, String>` (« COPY n »).
- `db.listen(canal)`, `db.unlisten(canal)`, `db.waitNotification()` ; une notification
  reçue pendant une requête est gardée en file.
- `db.setReadTimeout(d: Duration?)` : délai de lecture (null = sans limite).
- `api.version()`.

Erreurs du serveur : « message (code SQLSTATE) ». La connexion reste utilisable après une
erreur SQL.

## Limites

- Tout est en **texte** (`client_encoding=UTF8`, format 0) ; `bytea` arrive en `\x...`.
- Un seul hôte par conninfo ; pas de `service`, GSS ni SSPI ; les notices du serveur
  (`NOTICE`) sont ignorées (libpq les écrit sur la sortie d'erreur).
- Une connexion = un fil d'exécution.

## Tests

```bash
./run.sh                                               # sans serveur
PGNATIF_URL="host=127.0.0.1 port=5441 dbname=postgres user=kern" ./run.sh
```

Sans serveur : analyse SQL, trames, md5/SCRAM, conninfo et `.pgpass`, politique
`sslmode`, connexion refusée, et un **faux serveur** local qui envoie des trames tronquées
ou corrompues (longueurs absurdes ou négatives, DataRow tronqué, texte sans zéro, coupure
en plein échange). Avec `PGNATIF_URL` : requêtes, NULL, paramètres, `Table`, lignes vers
structs, préparées, bytea, transactions, COPY, LISTEN/NOTIFY, fuites (ASan). Validés en
clair, par socket Unix, en TLS (`require`, `verify-full`) et avec les authentifications
trust, password, md5 et scram-sha-256.

## Performances

Banc `kern-analyse-pg` (10⁶ lignes × 6 colonnes, serveur local en clair, médiane de 5,
exécutions alternées) : lecture **381 ms** (394 ms avant la réécriture de novembre 2026),
total 1646 ms (1648 ms) ; rapport identique.

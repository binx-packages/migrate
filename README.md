# migrate

Database migrations for [BinX](https://github.com/binx-lang/compiler), on PostgreSQL, MySQL (or MariaDB) and SQLite, written in BinX.

```sh
binx add github.com/binx-packages/migrate
```

```
import migrate

fn main() -> ! {
  let db = migrate.connect("postgres://binx:secret@localhost:5432/shop")
  let m = migrate.new(db, migrate.files("migrations"))

  m.up()
}
```

with one SQL file per change, numbered:

```sql
-- migrations/0001_create_cities.sql

-- migrate: up
create table cities (name varchar(100) primary key, population int not null);
insert into cities values ('Montreal', 1762949), ('Quebec', 549459);

-- migrate: down
drop table cities;
```

What it does, in short:

- **Numbered SQL files** run in order, each **once**: a table records what ran, with a **checksum** that notices a file edited after it ran.
- **A lock on the server** (PostgreSQL's advisory lock, MySQL's `GET_LOCK`, SQLite's write lock), so ten servers starting at the same moment run each migration once, not ten times.
- **Each migration in a transaction**, with a way out for the statements that can't run in one (`CREATE INDEX CONCURRENTLY`).
- **A check** that warns before a change that would lock a busy table: an index without `CONCURRENTLY`, a `NOT NULL` column without a default, a column's type changed, and [eleven more](#the-check).
- **Every command** of goose and of Laravel's migrations: up, up-by-one, up-to, down, down-to, redo, rollback by batch or by step, reset, refresh, fresh, status, version, create, fix, validate, and pretend to see the SQL without running it.
- **Safe in production**: the commands that undo migrations refuse to run there without `force`.
- **Migrations in the program** (no files to ship) and **migrations in BinX** (for changes SQL alone can't make).
- **A whole command line in one call**, for a project's `db.bx`: `binx run db.bx up`.
- Tested against **PostgreSQL 14, 15, 16, 17 and 18**, **MySQL 8.0, 8.4 and 9** and **MariaDB 10.6, 10.11, 11.4 and 11.8**, and SQLite (built into BinX), with every line of the package run by the tests.

An example that uses most of it: [examples/cities.bx](examples/cities.bx), and the command a project keeps beside its migrations: [examples/db.bx](examples/db.bx).

## Contents

- [Connecting](#connecting)
- [Migration files](#migration-files)
- [Migrations without files](#migrations-without-files)
- [Running them](#running-them)
- [Settings](#settings)
- [Status and version](#status-and-version)
- [The lock](#the-lock)
- [Transactions](#transactions)
- [The check](#the-check)
- [Production](#production)
- [Edited and out-of-order migrations](#edited-and-out-of-order-migrations)
- [Making files: create and fix](#making-files-create-and-fix)
- [The schema dump: squashing](#the-schema-dump-squashing)
- [Seeders](#seeders)
- [The command line](#the-command-line)
- [Failures](#failures)
- [The migrations table](#the-migrations-table)
- [Databases](#databases)
- [Compared with goose and Laravel](#compared-with-goose-and-laravel)
- [Tests](#tests)
- [License](#license)

## Connecting

A `migrate.Db` is a connection of the [postgres](https://github.com/binx-packages/postgres) or [mysql](https://github.com/binx-packages/mysql) package, or of BinX's own [`sqlite`](https://binx-lang.org/docs/sqlite) module:

| Function | Gives |
|---|---|
| `migrate.connect(url) -> migrate.Db!` | A connection, by the address's scheme: `postgres://` or `postgresql://`, `mysql://` or `mariadb://`, or `sqlite:` followed by the file (`sqlite:shop.db`, `sqlite:/var/lib/shop.db?busy_timeout=10000`). Every setting of those works in the address (TLS, time limits, `search_path`, SQLite's `mode` and `journal_mode`...). |
| `migrate.Postgres(conn)` | One you already have: `migrate.Postgres(postgres.pool(url, 4)?)`. |
| `migrate.Mysql(conn)` | The same for MySQL and MariaDB. |
| `migrate.Sqlite(conn)` | The same for SQLite: `migrate.Sqlite(sqlite.open("shop.db")?)`. |

For PostgreSQL and MySQL, add the package you pass to your `binx.json` too (`binx add github.com/binx-packages/postgres`), to import it.

A pool works too: for a run, one of its connections is borrowed, since the lock belongs to one session, and given back at the end.

`db` has the calls a [migration written in BinX](#migrations-in-binx) needs:

| Method | Gives |
|---|---|
| `db.run(sql) -> Int!` | Runs SQL without values: one statement, or several separated by `;`. |
| `db.exec(sql, values) -> Int!` | Runs one statement with values (`$1` on PostgreSQL, `?` on MySQL and SQLite: `db.dialect().param(1)` writes the right one). How many rows it changed. |
| `db.rows(sql, values) -> List[List[String?]]!` | The rows, each a list of its columns as text, `none` for NULL. |
| `db.value(sql, values) -> String!` | The first column of the first row ("" for none or NULL). |
| `db.dialect()` | `migrate.PostgreSQL`, `migrate.MySQL` or `migrate.SQLite` (`.text()` gives its name). |
| `db.close()` | Closes it. |

## Migration files

`migrate.files(dir) -> List[migrate.Migration]!` reads every migration of a folder:

- A migration is a file named **`<version>_<name>.sql`**: `0001_create_cities.sql`, or `20261220143000_create_cities.sql` (a time, as goose and Laravel name them). The version is the number before the first `_`.
- They're sorted by version, as numbers: `10_x` comes after `9_y`.
- Other files are left alone (`README.md`, `.hidden.sql`), except a `.sql` file without a version, which is a mistake: `Invalid`. Two files with the same version: `Conflict`. No folder: `NotFound`.

Inside a file, **directives** are comment lines starting with `-- migrate:` (in any case), so the file is still plain SQL that any tool can read:

| Directive | Means |
|---|---|
| `-- migrate: up` | The SQL that applies it, until the next section. **Required**, once. |
| `-- migrate: down` | The SQL that undoes it. Without it, the migration [can't be rolled back](#failures); with an empty one, rolling back runs nothing. |
| `-- migrate: no transaction` | Run it [outside a transaction](#transactions), anywhere in the file. |
| `-- migrate: begin` ... `-- migrate: end` | One statement that contains `;` the splitter can't see through, like a MySQL procedure. (A trigger's `BEGIN ... END` body needs none: it's kept whole.) |
| `-- migrate: allow <rules>` | Silence [the check](#the-check)'s rules, by name, for this file: `-- migrate: allow drop-column, rename`, or `allow all`. |
| `-- migrate: envsub on` ... `off` | Between them, `${NAME}` is the environment variable `NAME`: see [environment variables](#environment-variables-in-sql). |

Anything before `-- migrate: up` other than comments is a mistake, and so is an unknown directive or rule: each says its file and line.

**Statements** are split at each `;` outside strings (`'...'`, with `''` or `\'` inside), quoted names (`"..."`, `` `...` ``), comments and dollar-quoted bodies (`$$...$$`, `$body$...$body$`), so PostgreSQL functions need nothing special. They run one at a time, so a failure says which one. A statement keeps its comments; one with nothing but comments is dropped.

```sql
-- migrate: up
create function add_taxes(cents int) returns int as $$
begin
  return cents + cents * 14975 / 100000;   -- Quebec: GST + QST
end;
$$ language plpgsql;

-- migrate: down
drop function add_taxes(int);
```

On MySQL, a procedure's body is plain SQL with `;` inside, so it goes between `begin` and `end` (where the `mysql` command line would need `DELIMITER`):

```sql
-- migrate: up
-- migrate: begin
create procedure city_count() begin
  select count(*) from cities;
end;
-- migrate: end

-- migrate: down
drop procedure city_count;
```

**goose's files work as they are**: `-- +goose Up`, `-- +goose Down`, `-- +goose StatementBegin`, `-- +goose StatementEnd`, `-- +goose NO TRANSACTION` and `-- +goose ENVSUB ON` / `OFF` read the same as ours.

### Environment variables in SQL

Between `-- migrate: envsub on` and `-- migrate: envsub off` (or the end of the file), `${NAME}` is replaced by the environment variable `NAME` when the migration runs, for what the deploy decides: a schema, a role, a tablespace.

```sql
-- migrate: up
-- migrate: envsub on
create role ${APP_ROLE} login;
grant select on all tables in schema ${APP_SCHEMA:-public} to ${APP_ROLE};
-- migrate: envsub off

-- migrate: down
drop role ${APP_ROLE};
```

| Written | Gives |
|---|---|
| `${NAME}` | The variable. **Unset is a failure** (`Invalid`, naming it) before anything runs, never an empty string: a migration doesn't run with a hole in it. |
| `${NAME:-word}` | The word when `NAME` is unset or empty. |
| `${NAME-word}` | The word when `NAME` is unset. |

- A `${` outside an envsub section stays as written, and so does each migration's checksum: changing a variable isn't editing the file.
- They're replaced inside each statement after the file is split, so a value can't add a statement. A value is still SQL, as written: for names and settings chosen by whoever deploys, **never for values from users**.
- `status`, `lint` and `up_statements()` show them as written; `pretend()` shows the values.

In a string, a backslash keeps the next character inside (MySQL's strings, and PostgreSQL's `E'...'`). A PostgreSQL string that ends with a backslash (`'C:\'`) reads as unfinished: write it `E'C:\\'`.

## Migrations without files

**In the program** (goose's embedded migrations): the same text, inside the code, so a program carries its migrations and ships alone.

```
let list = [
  migrate.inline(1, "create_cities", """
    -- migrate: up
    create table cities (name varchar(100) primary key, population int);

    -- migrate: down
    drop table cities;
    """)?,
]

migrate.new(db, list)?.up()
```

### Migrations in BinX

For a change SQL alone can't make (goose's Go migrations): two functions that get the database, inside the migration's transaction. A failure rolls it back like a failing statement.

```
fn add_trois_rivieres(db: migrate.Db) -> ! {
  let p = db.dialect()
  db.exec("insert into cities (name, population) values ({p.param(1)}, {p.param(2)})", ["Trois-Rivieres", "139163"])
}

fn remove_trois_rivieres(db: migrate.Db) -> ! {
  db.exec("delete from cities where name = 'Trois-Rivieres'", [])
}

var list = migrate.files("migrations")
list.push(migrate.code(4, "add_trois_rivieres", add_trois_rivieres, remove_trois_rivieres))
```

| Function | Gives |
|---|---|
| `migrate.inline(version, name, text) -> Migration!` | A migration from its text, read like a file. |
| `migrate.code(version, name, up, down) -> Migration` | A migration in BinX: `up` and `down` are `fn(migrate.Db) -> !`. Give a `down` that does nothing when there's nothing to undo. |

Files, inline and code migrations mix freely in one list: they're sorted by version, and two with the same version are a `Conflict`.

A `Migration` has `version`, `name`, `label` (its file's name without `.sql`, or `<version>_<name>`), `path` ("" without a file), `reversible`, `transaction`, `checksum` and `allowed`, and `up_statements()` and `down_statements()`.

## Running them

`migrate.new(db, migrations) -> migrate.Migrator!` puts them together. Each command takes the [lock](#the-lock), creates the [migrations table](#the-migrations-table) if needed, runs, and gives what it ran (a `List[migrate.Done]`), printing each as it goes:

```
migrate: up 0001_create_cities (14 ms)
migrate: up 0002_add_region (6 ms)
```

| Command | Does | goose | Laravel |
|---|---|---|---|
| `m.up()` | Applies every pending migration. | `up` | `migrate` |
| `m.up_by_one()` | Applies the next one only. | `up-by-one` | |
| `m.up_to(version)` | Applies the pending ones up to that version. | `up-to` | |
| `m.down()` | Rolls back the newest applied migration. | `down` | |
| `m.down_to(version)` | Rolls back every migration newer than that version (`0`: all). | `down-to` | |
| `m.redo()` | Rolls back the newest and applies it again. | `redo` | |
| `m.rollback()` | Rolls back the last **batch**: everything the last command that applied migrations applied. | | `migrate:rollback` |
| `m.rollback_steps(n)` | Rolls back the last `n` migrations, newest batch first. | | `migrate:rollback --step` |
| `m.reset()` | Rolls back every migration. | `reset` | `migrate:reset` |
| `m.refresh()` | Rolls back everything, then applies everything. | | `migrate:refresh` |
| `m.refresh_steps(n)` | Rolls back the last `n`, then applies everything pending. | | `migrate:refresh --step` |
| `m.fresh()` | **Drops** everything in the schema, without any down section, then applies everything. | | `migrate:fresh` |
| `m.install()` | Creates the migrations table (the others do it when they need it). | | `migrate:install` |
| `m.status()` | [Where each migration stands](#status-and-version). | `status` | `migrate:status` |
| `m.version()` | The newest applied version, 0 for none. | `version` | |
| `m.check()` | [The check](#the-check), on the pending migrations. | | |

A **batch** is what one command applied: `up` applies three, they're batch 1; the next `up` applies two more, batch 2; `rollback` undoes those two. After `refresh`, batches start again at 1.

**Every rollback is checked before it starts:** if one of the migrations it would undo has no down section, or its file is gone, nothing runs.

`fresh` drops every table, view, materialized view, sequence, type, domain, function and procedure of the current schema (PostgreSQL, the first of `search_path`) or of the database (MySQL, with foreign keys off while it drops). What belongs to an extension, like PostGIS's tables, stays. It's for development and tests: it deletes all the data. `pretend()` shows the `drop` statements first.

A `Done` has `version`, `name`, `label`, `direction` (`migrate.Up`, `migrate.Down`, or `migrate.Drop` for what `fresh` empties), `ms` and `statements`.

## Settings

Each gives a changed copy, so they chain:

```
let m = migrate.new(db, migrate.files("migrations"))?
  .with_table("schema_migrations")
  .with_lock_timeout(5_000)
```

| Setting | Does | Default |
|---|---|---|
| `.with_table(name)` | The table that records the migrations: letters, digits and `_`. | `binx_migrations` |
| `.pretend()` | Prints the SQL each command would run, and runs nothing: no lock, no table. | off |
| `.quiet()` | Prints nothing; the commands still give what they ran. | off |
| `.with_lock_wait(ms)` | How long to wait for another server's migrations before failing with `Unavailable`. | 10 minutes |
| `.with_lock_timeout(ms)` | How long a schema change may wait for its table's lock: PostgreSQL's `lock_timeout`, MySQL's `lock_wait_timeout` (in whole seconds). See [the check](#a-limit-on-waiting-for-a-table). | the server's |
| `.strict()` | Refuses to apply migrations the check warns about. | off |
| `.environment(name)` | `"production"` or `"prod"` makes the commands that undo migrations need `force`. | `APP_ENV`, else `BINX_ENV` |
| `.force()` | Lets those commands run in production. | off |
| `.allow_out_of_order()` | Applies migrations older than the newest applied one (goose's `-allow-missing`). | off |
| `.allow_changed()` | Goes on when an applied migration's file was edited since. | off |
| `.with_schema(path)` | A [schema dump](#the-schema-dump-squashing) to start an empty database from. | none (`migrate.cli`: `schema.sql` in the folder) |
| `.without_recording()` | Runs without reading or writing the record (goose's `-no-versioning`): `up` applies every migration, `down` undoes the last, and nothing remembers it. For SQL meant to run again, like seed data on a test database; only `up`, `up-by-one`, `up-to`, `down`, `down-to` and `redo`. | off |

## Status and version

`m.status() -> List[migrate.Status]!` lists every migration by version, then the applied ones whose file is gone. It only reads: no lock, and no table created.

| Field | |
|---|---|
| `version`, `name`, `label` | |
| `state` | `migrate.Applied`, `migrate.Pending`, `migrate.OutOfOrder` (pending, and older than the newest applied), `migrate.Changed` (applied, and its file was edited since), `migrate.Gone` (applied, and its file is no longer there) or `migrate.Squashed` (applied, and its file was pruned: [the schema dump](#the-schema-dump-squashing) holds it). Its text (`s.state.text()`) is what the table below shows |
| `batch` | Its batch; 0 when it isn't applied |
| `applied_at` | When, in UTC: `"2026-12-20T14:30:00Z"`; "" when it isn't applied |

`migrate.status_table(m.status())` writes them as the command line shows them:

```
applied at            batch  state         migration
2026-12-20T14:51:51Z  1      applied       0001_create_cities
2026-12-20T14:51:51Z  1      changed       0002_add_region
-                     -      pending       0003_create_trips
```

## The lock

Every command that changes something takes a lock on the server first, and holds it until it ends, so servers starting at the same moment (a deploy to ten machines, Kubernetes starting replicas) never run a migration twice: the first one runs them, and the others wait, then find nothing left to do.

- **PostgreSQL:** `pg_try_advisory_lock`, with a key made from the schema and the migrations table's names. Advisory locks belong to a database, so two schemas or two databases never wait for each other.
- **MySQL and MariaDB:** `GET_LOCK`, named after the database and the table (`GET_LOCK` names are shared by the whole server).
- **SQLite:** the database's write lock: the whole run is one `begin immediate` transaction, and each migration a savepoint in it. Other programs keep reading meanwhile (in WAL mode, the default of `sqlite.open`); writers wait.
- They belong to the connection: if the process dies, the server lets go of the lock by itself. The table is created under the lock too, so two servers never race to create it.
- A server that finds the lock taken says `migrate: waiting for another server's migrations to finish`, tries again every 100 ms, and gives up after `with_lock_wait` with `Unavailable`.

## Transactions

Each migration runs in a transaction, with its row in the migrations table: on PostgreSQL and SQLite, a migration either happens entirely and is recorded, or doesn't happen at all. (On SQLite it's a savepoint inside the run's transaction: the migrations before a failing one stay applied.)

**MySQL and MariaDB can't undo schema changes:** each `CREATE`, `ALTER` or `DROP` is committed at once (Laravel and goose live with the same). A migration that fails halfway leaves the statements before it done, unrecorded, and the failure says so: `(statements 1 to 2 stay done: MySQL commits each schema change at once)`. Keep each MySQL migration to one schema change, so a failure leaves nothing to clean up. Changes to rows are still undone.

**`-- migrate: no transaction`** runs a migration's statements one by one without a transaction, for those PostgreSQL refuses inside one:

```sql
-- migrate: no transaction

-- migrate: up
create index concurrently cities_by_population on cities (population);

-- migrate: down
drop index concurrently cities_by_population;
```

Its row is recorded after the last statement; when one fails, those before it stay done, and the failure says so. (A `CREATE INDEX CONCURRENTLY` that fails leaves an invalid index behind, as PostgreSQL always does: drop it (`drop index concurrently ...`) before running the migration again. `if not exists` wouldn't help: the invalid index exists.)

## The check

Before `up` (and `up-by-one`, `up-to`, `refresh`, `fresh`) applies migrations, it reads their up sections and warns about changes that would lock a busy table, or break the version of the program still running while a deploy goes out:

```
migrate: warning: 0004_add_mayor: a NOT NULL column without a DEFAULT: PostgreSQL refuses it on a table with rows, and MySQL fills them with 0 or ''. Give it a default, or add it nullable, fill it, then make it NOT NULL [not-null-without-default]
    alter table cities add column mayor varchar(100) not null
```

The migrations still run; `strict()` (`--strict`) makes a warning a failure instead (`Invalid`), for CI. A table created in the same migration is never warned about: nobody uses it yet.

| Rule | Warns about | On |
|---|---|---|
| `index-not-concurrent` | `CREATE INDEX` without `CONCURRENTLY`: blocks every write until the index is built | PostgreSQL |
| `drop-index-not-concurrent` | `DROP INDEX` without `CONCURRENTLY` | PostgreSQL |
| `concurrently-in-transaction` | `CONCURRENTLY` in a migration with a transaction, which PostgreSQL refuses | PostgreSQL |
| `not-null-without-default` | `ADD COLUMN ... NOT NULL` without `DEFAULT` | both |
| `volatile-default` | A default that changes on every row (`random()`, `clock_timestamp()`, a uuid, `nextval`): rewrites the table | PostgreSQL |
| `unique-constraint` | `UNIQUE` or `PRIMARY KEY` added to a table, without `USING INDEX` | PostgreSQL |
| `foreign-key-validation` | A foreign key added without `NOT VALID`: reads every row while blocking both tables | both |
| `check-validation` | A `CHECK` added without `NOT VALID` | PostgreSQL |
| `column-type-change` | `ALTER COLUMN ... TYPE` (PostgreSQL), `MODIFY` or `CHANGE` (MySQL): rewrites the table | both |
| `set-not-null` | `SET NOT NULL`: reads every row while blocking the table | PostgreSQL |
| `drop-column` | `DROP COLUMN`: the running program may still read it | both |
| `rename` | A table or column renamed: the running program still uses the old name | both |
| `refresh-not-concurrent` | `REFRESH MATERIALIZED VIEW` without `CONCURRENTLY` | PostgreSQL |
| `table-rewrite` | `VACUUM FULL`, `CLUSTER`, `OPTIMIZE TABLE` | both |

MySQL 8 and MariaDB build indexes without blocking writes by default, so the index rules are PostgreSQL's. Each warning's message says what to do instead. When a change is fine (a small table, a quiet hour), allow its rule in that file: `-- migrate: allow index-not-concurrent`.

| Function | Gives |
|---|---|
| `migrate.lint(migrations, dialect) -> List[migrate.Warning]` | The check on any migrations, without a database: `migrate.lint(migrate.files("migrations")?, migrate.PostgreSQL)`. |
| `m.check() -> List[migrate.Warning]!` | The check on the migrations not applied yet. |

A `Warning` has `version`, `label`, `rule` (`migrate.DropColumn`, `migrate.Rename`...: the names above, as an enum), `message`, `statement`, and `text()`, the two lines above.

### A limit on waiting for a table

A schema change waits for every query already using its table, and every query that comes after waits behind it: on a busy table, one `ALTER` can stop the whole program for as long as the longest query. `with_lock_timeout(ms)` (`--lock-timeout`) makes it give up instead, failing the migration (rolled back) so it can run again at a quieter moment. The connection's setting is put back afterwards.

## Production

The commands that undo migrations (`down`, `down-to`, `redo`, `rollback`, `reset`, `refresh`, `fresh`) refuse to run in production, with `Forbidden`, unless forced:

```
migrate: `rollback` undoes migrations, and this is production (production): run it with force() (--force) if you mean it, or pretend() (--pretend) to see what it would do
```

Production is `APP_ENV` (Laravel's) or `BINX_ENV` set to `production` or `prod`, or `.environment("production")`. `pretend()` always works: it changes nothing. `up` needs no force: applying migrations is what a deploy does.

## Edited and out-of-order migrations

**Edited:** each applied migration's row keeps a SHA-256 of its file (the same whatever the line endings and the spaces at the ends of lines). When an applied file changes, `status` says `changed`, and `up` refuses to go on, with `Conflict`:

```
migrate: applied migrations were edited since: 0002_add_region. Put them back as they were and make a new migration for the change, or allow it with allow_changed() (--allow-changed)
```

The database already has the old version of the change, so editing the file changes nothing there: a new migration does. Migrations in BinX have no checksum.

**Out of order:** a migration older than the newest applied one that never ran (two branches merged in another order) is `out of order` in `status`, and `up` refuses with `Conflict`, naming them. `allow_out_of_order()` (`--allow-out-of-order`) applies them; [fix](#making-files-create-and-fix) avoids them.

**Gone:** an applied migration whose file is no longer there is `gone` in `status`. Rolling it back fails with `NotFound` (its down section went with it), before anything runs.

## Making files: create and fix

| Function | Does |
|---|---|
| `migrate.create(dir, name) -> String!` | Makes `dir/<time>_<name>.sql` (the folder too, if needed), the time now in UTC: `20261220143000_add_region.sql`. Gives its path. The name is cleaned up: `"Add region"` becomes `add_region`. |
| `migrate.create_sequential(dir, name) -> String!` | The same, numbered after the newest numbered migration, with as many digits (at least 4): `0004_add_region.sql`. |
| `migrate.fix(dir) -> List[String]!` | Renumbers the migrations named by a time to follow the numbered ones, oldest first, and gives each renaming as `"old -> new"`. The files get new names and are never written again, so a full disk does them no harm. |

A new file holds the two sections, empty:

```sql
-- migrate: up


-- migrate: down

```

**Times or numbers?** Numbers can't collide in order (0004 always runs after 0003), but two branches can both take 0004. Times never collide, but a branch merged late runs out of order. goose's answer works here too: name them by time while working (`create`), and run `fix` before merging, so the versions that reach production are 0001, 0002... in the order they were merged. Never renumber a migration that already ran somewhere.

## The schema dump: squashing

After a few years a project has hundreds of migrations, and every new database (each test run, each new developer) replays them all. Laravel's `schema:dump` answers that, and so does this:

```sh
binx run db.bx dump --prune
```

writes `migrations/schema.sql`, the database's whole schema with the record of the migrations that made it, then removes those migration files. From then on, a new database loads `schema.sql` first and runs only the migrations that came after; a database that has the migrations already doesn't notice.

| Call | Does |
|---|---|
| `m.dump() -> String!` | The schema as a file's text. |
| `m.dump_to(path) -> Int!` | Writes it, and gives how many applied migrations it holds. |
| `m.with_schema(path)` | Starts from that file whenever the record is empty: a new database, or after `fresh`. A path that doesn't exist is no dump. `migrate.cli` always uses `schema.sql` in the folder. |
| `migrate.prune(dir, migrations, path) -> List[String]!` | Removes the files of the migrations the dump holds, and gives their paths. |

The file is itself a migration file, so it's plain SQL you can read and review in a pull request:

```sql
-- The schema of this PostgreSQL database, made by migrate's dump on
-- 2026-12-20T15:37:57Z. ...
--
-- applied: 1 1 3f2a9c... 2026-12-01T14:03:11Z create_cities
-- applied: 2 1 81bb07... 2026-12-01T14:03:11Z add_population

-- migrate: up

create table cities (id bigint generated always as identity (...) not null, name text not null, population integer);

alter table only cities add constraint cities_pkey PRIMARY KEY (id);
```

- **Read from the database itself**, not with `pg_dump` or `mysqldump`: nothing to install, and the same on every machine. Owners and privileges are left out (as `pg_dump --no-owner --no-acl` does), and so are the rows of every table but the record.
- **PostgreSQL:** extensions (`create extension if not exists`), enums, domains, composite types, sequences, functions and procedures, tables (identity, generated, collations, unlogged, partitioned and their partitions), views and materialized views (without their rows, as `pg_dump --schema-only`), defaults, constraints, indexes, sequence ownership, triggers, row level security and its policies, extended statistics, and comments on all of these. Each object comes after the ones it's built on, read from PostgreSQL's own dependencies. Function bodies aren't checked while loading (`check_function_bodies`), as `pg_dump` does.
- **MySQL and MariaDB:** tables (with their foreign keys, off while loading), sequences (MariaDB), functions, procedures, views (each after the views it reads), triggers and events, as the server writes them (`SHOW CREATE`), without `DEFINER` and without each table's next `AUTO_INCREMENT`.
- **SQLite:** every table, index, view, trigger and virtual table, as written, in creation order.
- **What it can't write yet is a failure that names it**, never a file that silently misses it: on PostgreSQL, inherited tables (other than partitions), rules, range types, aggregates, operators, collations and text search configurations, and a cycle of objects each built on the other (which `pg_dump` breaks with a placeholder view).
- **Loading** happens in one transaction where the database can undo schema changes (PostgreSQL, SQLite): a dump that fails halfway leaves nothing, record included, and says which statement failed. The record comes back with its batches and the times each migration was applied.
- In `status`, a migration the dump holds whose file was pruned is `squashed`; rolling it back says it's in the dump. `fresh` drops everything and starts over from the dump.
- Tested by the servers' own tools: the tests make a schema with everything above through migrations, dump it, load it into an empty schema, and `pg_dump` and `mysqldump` must find the two the same.

## Seeders

Data a database starts with (the cities of a development database, the accounts a test needs), written in BinX, like Laravel's seeders:

```
import migrate

fn cities(db: migrate.Db) -> ! {
  db.exec("insert into cities (name, population) values ($1, $2)", ["Montréal", "1762949"])
  db.exec("insert into cities (name, population) values ($1, $2)", ["Québec", "549459"])
}

fn main() -> ! {
  let db = migrate.connect(env.get("DATABASE_URL") ?? "")
  migrate.cli_with_seeders(db, "migrations", [migrate.seeder("cities", cities)], os.args())
}
```

```sh
binx run db.bx seed            # every seeder, in order
binx run db.bx seed cities     # one
binx run db.bx fresh --seed    # start over, then seed (also up --seed, refresh --seed)
```

| Call | Does |
|---|---|
| `migrate.seeder(name, run)` | A seeder: a name and a `fn(migrate.Db) -> !`. |
| `migrate.seed(db, seeders) -> !` | Runs them in order. |
| `migrate.seed_one(db, seeders, name) -> !` | Runs the one named so (`NotFound`, listing the names, when none is). |
| `migrate.cli_with_seeders(db, dir, seeders, args) -> !` | `migrate.cli` with `seed` and `--seed`. |

- **Each seeder runs in a transaction of its own:** one that fails leaves nothing behind (`migrate: seeder cities failed: ...`), and the ones before it stay.
- **In production**, `seed` needs `--force`, as Laravel's `db:seed` does.
- `--seed` with any other command than up, migrate, fresh or refresh is refused before anything runs; with `--pretend`, nothing is seeded.
- SQL that should run again and again can also be migrations run [without the record](#settings) (`--no-versioning`).

## The command line

`migrate.cli(db, dir, args) -> !` is a whole migration command, so a project's own is four lines ([examples/db.bx](examples/db.bx)):

```
import env
import migrate
import os

fn main() -> ! {
  let db = migrate.connect(env.get("DATABASE_URL") ?? "")
  migrate.cli(db, "migrations", os.args())
}
```

```sh
binx run db.bx status
binx run db.bx up
binx run db.bx rollback --step 2
binx run db.bx create add_mayor
```

Or build it once (`binx build db.bx -o migrate`) and ship it with the program, to run before the new version starts. Don't name the file `migrate.bx`: it would hide the package.

| Command | Does |
|---|---|
| `up`, `migrate` | Applies every pending migration. |
| `up-by-one` | The next one. |
| `up-to <version>` | Up to that version. |
| `down` | Rolls back the newest. |
| `down-to <version>` | Rolls back every one newer than that version. |
| `redo` | Rolls back the newest and applies it again. |
| `rollback [--step N]` | Rolls back the last batch, or the last N. |
| `reset` | Rolls back every one. |
| `refresh [--step N]` | Rolls back every one (or the last N), then applies every one. |
| `fresh` | Drops everything, then applies every one. |
| `status` | The table [above](#status-and-version). |
| `version` | The newest applied version. |
| `install` | Creates the migrations table. |
| `lint` | The check, on the pending migrations. |
| `validate` | Reads every file and says what's wrong, without the database. |
| `create <name> [--sequential, -s]` | A new file, named by the time (or numbered). |
| `fix` | Renumbers the migrations named by a time. |
| `dump [--prune]` | Writes the [schema dump](#the-schema-dump-squashing) to `schema.sql` in the folder; `--prune` then removes the files it holds. |
| `seed [name]` | Runs the [seeders](#seeders) (with `migrate.cli_with_seeders`). |
| `help` | The commands and options. |

| Option | Does |
|---|---|
| `--pretend` | Prints the SQL instead of running it. |
| `--force` | Allows commands that undo migrations in production. |
| `--allow-out-of-order` | Applies migrations older than the newest applied one. |
| `--allow-changed` | Goes on when an applied migration's file was edited. |
| `--strict` | Refuses migrations the check warns about. |
| `--quiet` | Prints nothing but failures. |
| `--no-versioning` | Runs without reading or writing the record (`without_recording()`). |
| `--seed` | Runs the seeders after up, migrate, fresh or refresh. |
| `--table <name>` | The migrations table. |
| `--lock-wait <ms>` | How long to wait for another server's migrations. |
| `--lock-timeout <ms>` | How long a schema change may wait for a table's lock. |

Options can go anywhere, and `--step=2` works as `--step 2`. An unknown command or option is refused with the list. A failure ends the program with its message and an exit code for its kind (`Invalid` 65, `Conflict` 75, `Forbidden` 77...), so a deploy script stops.

## Failures

Every failure starts with `migrate: ` and has a kind:

| Kind | When |
|---|---|
| `Invalid` | A file that can't be read as a migration (with its line), a bad table name, a bad address, the check's warnings under `strict`, a mistake on the command line |
| `NotFound` | No migrations folder; rolling back a migration whose file is gone |
| `Conflict` | Two migrations with one version; an applied file edited; migrations out of order; rolling back one without a down section; `create` in a second that already has a file |
| `Forbidden` | Undoing migrations in production without `force` |
| `Unavailable` | Another server's migrations didn't finish within `with_lock_wait`; the database is out of reach |
| the database's own | A statement that fails keeps its kind (`Conflict` for a duplicate, `Failed` for a syntax error...), with the migration and the statement added |

A failing statement says which migration, which way, and which statement:

```
migrate: 0003_create_trips (up) failed at statement 2 of 3: postgres: relation "towns" does not exist [42P01]
```

and its `fields` hold the database's (`code`, `constraint`...), plus `migration` (`0003_create_trips`) and `statement` (the SQL).

## The migrations table

`binx_migrations` (or `with_table`'s), in the current schema (PostgreSQL) or database (MySQL), created by the first command that needs it:

| Column | |
|---|---|
| `version` | the migration's version (primary key) |
| `name` | its name |
| `batch` | the batch it was applied in |
| `checksum` | SHA-256 of its file, in hex ("" for one in BinX) |
| `applied_at` | when, in UTC |

Moving from goose or Laravel: keep their table, and fill this one once with the versions already applied (`insert into binx_migrations (version, name, batch, checksum) values (...)`, with `''` as the checksum so the files aren't reported as edited).

## Databases

Everything that differs between databases lives in one place: the `migrate.Dialect` enum at the top of [migrate.bx](migrate.bx) (placeholders, quoting, the lock, the migrations table, what `fresh` drops, and whether a transaction can undo a schema change), plus a case of `migrate.Db`. A new database is one more case in each, and the compiler lists every place still missing it.

| | PostgreSQL | MySQL, MariaDB | SQLite |
|---|---|---|---|
| Placeholders | `$1`, `$2` | `?` | `?` |
| Lock | `pg_try_advisory_lock`, per database | `GET_LOCK`, named after the database | the write lock (`begin immediate`) |
| Schema changes in a transaction | undone on failure | committed one by one | undone on failure |
| Lock timeout | `lock_timeout` (ms) | `lock_wait_timeout` (seconds) | `busy_timeout` (ms) |
| `fresh` drops | tables, views, materialized views, sequences, types, domains, functions, procedures of the current schema | tables, views, sequences, functions, procedures of the database | tables, views and triggers |

On SQLite the check's rules about locking busy tables don't apply (one writer at a time, and no concurrent index builds to ask for); the rules about deploys (`not-null-without-default`, `drop-column`, `rename`) do.

## Compared with goose and Laravel

| | goose | Laravel | this package |
|---|---|---|---|
| Numbered SQL files, run in order, recorded in a table | ✅ | ✅ (PHP files) | ✅ |
| Up and down in one file | ✅ | ✅ | ✅ |
| up, up-by-one, up-to | ✅ | `migrate` only | ✅ |
| down, down-to, redo | ✅ | ❌ | ✅ |
| rollback by batch, and by `--step` | ❌ | ✅ | ✅ |
| reset, refresh (with `--step`), fresh | reset only | ✅ | ✅ |
| status, version | ✅ | status | ✅ |
| pretend: print the SQL without running it | ❌ | ✅ | ✅ |
| Production guard (`--force`) | ❌ | ✅ | ✅ |
| create (time or sequential), fix (renumber) | ✅ | create | ✅ |
| validate the files | ✅ | ❌ | ✅ |
| Out-of-order (missing) migrations: refused, or allowed | ✅ | applied silently | ✅ |
| A migration outside a transaction | ✅ | ✅ | ✅ |
| Statements with `;` inside (blocks) | ✅ | n/a | ✅, and dollar quotes need none |
| Migrations embedded in the program | ✅ | ❌ | ✅ |
| Migrations written in the language | ✅ (Go) | ✅ (PHP) | ✅ (BinX) |
| A lock so two servers never run them twice | ✅ (PostgreSQL only, opt-in) | `--isolated` (needs a cache) | ✅ always, on every database |
| Each migration in a transaction with its record | ✅ | ✅ | ✅ |
| Checksums: an edited applied file is reported | ❌ | ❌ | ✅ |
| A check for changes that lock busy tables | ❌ | ❌ | ✅ |
| A time limit on waiting for a table's lock | ❌ | ❌ | ✅ |
| Failures say which statement, and keep the database's kind | ❌ | ❌ | ✅ |
| A command line in one call, for the project's own | ✅ (`goose` binary) | ✅ (`artisan`) | ✅ (`migrate.cli`) |
| Reads goose's files | ✅ | ❌ | ✅ |
| SQLite | ✅ | ✅ | ✅ |
| Environment variables in SQL (`ENVSUB`) | ✅ | ❌ | ✅, and unset is a failure |
| Running without recording (`-no-versioning`) | ✅ | ❌ | ✅ |
| Schema dump and squash (`schema:dump --prune`) | ❌ | ✅ (with `pg_dump`/`mysqldump` installed) | ✅, from the database's own catalogs |
| Seeders (`db:seed`, `--seed`) | ❌ | ✅ | ✅ |

## Tests

```sh
./test.sh                                         # PostgreSQL 17 and MySQL 8.4
PG_VERSION=15 DB_IMAGE=mariadb:11.4 ./test.sh     # others
./test.sh --all                                   # every supported version, paired up
```

`test.sh` starts PostgreSQL and MySQL (or MariaDB) in Docker, their data in memory, runs every test with coverage, then runs [examples/cities.bx](examples/cities.bx) and `examples/db.bx status` against both. Less than 100% of the package's lines run is a failure. `--all` pairs each PostgreSQL (14 to 18) with each MySQL and MariaDB (MySQL 8.0, 8.4 and 9, MariaDB 10.6, 10.11, 11.4 and 11.8), so each runs at least once.

Every test that touches a database runs on both, each in a schema (PostgreSQL) or database (MySQL) of its own, so they run in parallel. They cover every command, both ways, the batches, `fresh` with objects no migration made, edited, gone and out-of-order migrations, failures halfway on each database (undone on PostgreSQL, reported on MySQL), migrations outside a transaction (`CREATE INDEX CONCURRENTLY`), functions (dollar-quoted on PostgreSQL, a `begin`...`end` block on MySQL), migrations in BinX, pretend, production, pools, a table held by another connection until the lock timeout gives up, the lock held by another server, and six processes migrating the same database at once (each migration runs once). Reading files and the check are tested without a database: every directive and its mistakes, the splitter's strings, comments and dollar quotes, and every rule of the check on both databases.

## License

Apache License, Version 2.0: see [LICENSE](LICENSE) and [NOTICE](NOTICE).

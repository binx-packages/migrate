#!/bin/sh
# Runs the package's tests against a real PostgreSQL and a real MySQL (or
# MariaDB) in Docker, with coverage: ./test.sh [binx test arguments]
#
# PostgreSQL 17 and MySQL 8.4 by default; others with
# PG_VERSION=15 DB_IMAGE=mariadb:11.4 ./test.sh, and every supported
# version with ./test.sh --all (each PostgreSQL and each MySQL or MariaDB at
# least once, paired up).
#
# PostgreSQL listens on 127.0.0.1:57432 and MySQL on 127.0.0.1:57406. Their
# data lives in memory (tmpfs): nothing is written to the disk, and nothing
# is left behind.
set -eu
cd "$(dirname "$0")"

if [ "${1:-}" = "--all" ]; then
  shift
  for pair in 14:mysql:8.0 15:mysql:8.4 16:mysql:9 17:mariadb:10.6 18:mariadb:10.11 17:mariadb:11.4 18:mariadb:11.8; do
    pg=${pair%%:*}
    image=${pair#*:}
    echo "== PostgreSQL $pg and $image"
    PG_VERSION=$pg DB_IMAGE=$image ./test.sh "$@" || exit 1
  done
  exit 0
fi

pg_version=${PG_VERSION:-17}
image=${DB_IMAGE:-mysql:8.4}
pg=binx-migrate-postgres
my=binx-migrate-mysql
docker rm -fv "$pg" "$my" >/dev/null 2>&1 || true
trap 'docker rm -fv "$pg" "$my" >/dev/null 2>&1; rm -rf .test-dbs' EXIT

docker run -d --name "$pg" -p 127.0.0.1:57432:5432 --tmpfs /var/lib/postgresql \
  -e POSTGRES_PASSWORD=secret -e POSTGRES_DB=shop "postgres:$pg_version-alpine" >/dev/null

docker run -d --name "$my" -p 127.0.0.1:57406:3306 --tmpfs /var/lib/mysql \
  -e MYSQL_ROOT_PASSWORD=secret -e MARIADB_ROOT_PASSWORD=secret \
  -e MYSQL_DATABASE=shop -e MARIADB_DATABASE=shop "$image" >/dev/null

# Ready when each answers over TCP (the first start runs its setup, then
# restarts the server).
i=0
until docker exec "$pg" psql -qtA -h 127.0.0.1 -U postgres -d shop -c "select 1" >/dev/null 2>&1; do
  i=$((i + 1)); [ "$i" -gt 240 ] && { docker logs "$pg"; exit 1; }
  sleep 0.5
done
i=0
until docker exec "$my" sh -c 'command -v mysql >/dev/null && c=mysql || c=mariadb; $c -h127.0.0.1 -uroot -psecret -e "use shop" 2>/dev/null'; do
  i=$((i + 1)); [ "$i" -gt 240 ] && { docker logs "$my"; exit 1; }
  sleep 0.5
done

export PG_VERSION=$pg_version DB_IMAGE=$image
binx test --coverage --min 100 "$@"

# The schema dump, checked by the servers' own tools: what a dump loaded
# into t_dump_b (by test_dump_and_load) is what the migrations made in
# t_dump_a. Session settings (the client's character set, the time zone a
# routine was made in) are the only lines left out.
if [ "$#" -eq 0 ]; then
  for n in a b; do
    docker exec "$pg" pg_dump -U postgres -d shop -s -n "t_dump_$n" --no-owner --no-acl \
      | grep -v '^--' | grep -v 'restrict' | perl -pe "s/\\bt_dump_$n\\b/SCHEMA/g" > ".test-dbs/pg_dump_$n.sql"
    docker exec "$my" sh -c 'command -v mysqldump >/dev/null && c=mysqldump || c=mariadb-dump; $c -uroot -psecret --no-data --routines --triggers --events --skip-dump-date '"t_dump_$n"' 2>/dev/null' \
      | grep -v '^--' | grep -v 'SET character_set_\|SET collation_\|SET time_zone\|SET sql_mode\|SET @saved_\|SET @@\|^/\*!40' \
      | perl -pe 's/ AUTO_INCREMENT=\d+//; s/DEFINER=\S+ //g; s/STARTS .\d{4}-[^ ]+ [^ ]+. //' > ".test-dbs/mysqldump_$n.sql"
  done
  diff .test-dbs/pg_dump_a.sql .test-dbs/pg_dump_b.sql
  diff .test-dbs/mysqldump_a.sql .test-dbs/mysqldump_b.sql
  echo "schema dump: pg_dump and mysqldump find the loaded copy the same as the original"
fi

# The examples run too, against both servers: the tour, then the command
# a project keeps beside its migrations.
if [ "$#" -eq 0 ]; then
  for url in "postgres://postgres:secret@127.0.0.1:57432/shop?sslmode=disable" \
             "mysql://root:secret@127.0.0.1:57406/shop?ssl_mode=disable&allow_public_key_retrieval=yes"; do
    echo "examples/cities.bx (${url%%:*})"
    out=$(cd examples && DATABASE_URL="$url" binx run cities.bx)
    echo "$out" | sed 's/^/  /'
    echo "$out" | tail -1 | grep -qx "done"

    echo "examples/db.bx status (${url%%:*})"
    out=$(cd examples && DATABASE_URL="$url" binx run db.bx status)
    echo "$out" | sed 's/^/  /'
  done
fi

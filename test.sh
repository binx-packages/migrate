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

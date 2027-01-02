#!/bin/sh
# 실행: sql_test.sh [시나리오...]  (없으면 전부)
# 임시 Postgres 컨테이너에서 SQL을 시험하고, 이 스크립트가 띄운 것만 지운다. 이미지는 새로 받지 않는다.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
name="infowash-delete-account-test-$$"
image=${PG_IMAGE:-postgres:17-alpine}
trap 'docker rm -f "$name" >/dev/null 2>&1 || true' EXIT INT TERM
docker run -d --pull never --name "$name" --network none --memory 512m --cpus 1 --tmpfs /var/lib/postgresql/data \
  -e POSTGRES_HOST_AUTH_METHOD=trust -v "$here/../..:/repo:ro" "$image" >/dev/null
i=0
until docker exec "$name" pg_isready -q -h 127.0.0.1 -U postgres; do
  i=$((i + 1)); [ "$i" -lt 60 ] || { docker logs "$name"; exit 1; }
  sleep 1
done
for scenario in ${*:-photos shared kakao}; do
  case $scenario in photos) file=owned_photos_test.sql ;; shared) file=shared_login_test.sql ;; kakao) file=kakao_in_use_test.sql ;; *) echo "모르는 시나리오: $scenario"; exit 2 ;; esac
  docker exec "$name" psql -q -U postgres -c "create database t_$scenario"
  docker exec "$name" psql -qAt -U postgres -d "t_$scenario" -f "/repo/tests/delete-account/$file"
  docker exec "$name" psql -q -U postgres -c "set client_min_messages = warning" -c "drop database t_$scenario with (force)" \
    -c "drop role if exists anon, authenticated, service_role, sb_postgres"
done

#!/usr/bin/env bash
set -euo pipefail

. "$(dirname "${BASH_SOURCE[0]}")/env.sh"

DUMP="$WORK/immich.sql.gz"
OLD_CONTAINERS=(immich_server immich_machine_learning immich_redis immich_postgres)
COUNTED_TABLES=(asset asset_exif '"user"' album asset_face face_search smart_search)

old_docker() {
  on_ct "$DOCKER_CT" docker "$@"
}

old_psql() {
  old_docker exec immich_postgres psql -U postgres -d immich -At -c "$1"
}

primary() {
  kubectl -n home-services get clusters.postgresql.cnpg.io postgres -o jsonpath='{.status.currentPrimary}'
}

new_psql() {
  kubectl -n home-services exec -i "$(primary)" -c postgres -- psql -At -v ON_ERROR_STOP=1 "$@"
}

start_old_database() {
  old_docker start immich_postgres > /dev/null
  for _ in $(seq 30); do
    old_docker exec immich_postgres pg_isready -U postgres > /dev/null && return
    sleep 2
  done
  die "immich: the database in CT $DOCKER_CT did not start"
}

require_same_version() {
  local running wanted
  running=$(old_docker inspect immich_server --format '{{.Config.Image}}' | cut -d: -f2)
  wanted=$(manifest_tag apps/photos/immich.yaml ghcr.io/immich-app/immich-server)
  [ "$running" = "$wanted" ] || die "immich: CT $DOCKER_CT runs $running but apps/photos runs $wanted"
}

require_ready_cluster() {
  kubectl -n home-services wait clusters.postgresql.cnpg.io/postgres --for=condition=Ready --timeout=15m > /dev/null
}

require_extensions() {
  local wanted missing
  wanted=$(old_psql "select string_agg(quote_literal(extname), ',') from pg_extension")
  missing=$(new_psql -d immich -c "select string_agg(extension, ' ') from unnest(array[$wanted]) wanted(extension) where extension not in (select name from pg_available_extensions)")
  [ -z "$missing" ] || die "immich: the cluster's postgres image lacks $missing"
}

table_count() {
  new_psql -d immich -c "select count(*) from pg_tables where schemaname not in ('pg_catalog', 'information_schema')"
}

empty_database() {
  [ "$(table_count)" = 0 ] && return
  [ "${REPLACE_DATABASE:-}" = 1 ] || die "immich: the cluster's immich database has tables; rerun with REPLACE_DATABASE=1 to drop them"
  new_psql -d postgres << 'SQL'
drop database immich with (force);
select 'create database immich owner immich' where not exists (select from pg_database where datname = 'immich') \gexec
SQL
}

stop_old_app() {
  old_docker update --restart=no "${OLD_CONTAINERS[@]}" > /dev/null
  old_docker stop immich_server immich_machine_learning > /dev/null
}

dump_old_database() {
  old_docker exec immich_postgres pg_dump -U postgres -d immich --no-owner --no-privileges | gzip > "$DUMP"
  gzip -dc "$DUMP" | tail -n 5 | grep -q 'PostgreSQL database dump complete' || die "immich: $DUMP is incomplete"
}

drop_restrict_commands() {
  sed -E '/^\\(un)?restrict /d'
}

keep_search_path() {
  sed "s/SELECT pg_catalog.set_config('search_path', '', false);/SELECT pg_catalog.set_config('search_path', 'public, pg_catalog', true);/"
}

restore_dump() {
  { echo 'set role immich;'; gzip -dc "$DUMP" | drop_restrict_commands | keep_search_path; } |
    new_psql -d immich -q --single-transaction > /dev/null
}

old_database_settings() {
  old_psql "select unnest(setconfig) from pg_db_role_setting where setrole = 0 and setdatabase = (select oid from pg_database where datname = 'immich')"
}

copy_database_settings() {
  local settings setting
  mapfile -t settings < <(old_database_settings)
  for setting in "${settings[@]}"; do
    new_psql -d immich -c "alter database immich set ${setting%%=*} to ${setting#*=}" > /dev/null
  done
}

update_system_config() {
  new_psql -d immich "$@" > /dev/null
}

transcode_on_cpu() {
  update_system_config << 'SQL'
update system_metadata set value = jsonb_set(value, '{ffmpeg,accel}', '"disabled"') where key = 'system-config';
SQL
}

set_external_domain() {
  update_system_config -v domain="https://photos.$(home_zone)" << 'SQL'
update system_metadata set value = jsonb_set(value, '{server,externalDomain}', to_jsonb(:'domain'::text)) where key = 'system-config';
SQL
}

analyze_database() {
  new_psql -d immich -c analyze > /dev/null
}

require_same_rows() {
  local table old new
  for table in "${COUNTED_TABLES[@]}"; do
    old=$(old_psql "select count(*) from $table")
    new=$(new_psql -d immich -c "select count(*) from $table")
    [ "$old" = "$new" ] || die "immich: $table has $old rows in CT $DOCKER_CT but $new in the cluster"
    echo "immich: $table has $new rows"
  done
}

stop_old_database() {
  old_docker stop immich_postgres immich_redis > /dev/null
}

remove_dump() {
  rm -f "$DUMP"
}

start_old_database
require_same_version
require_ready_cluster
require_extensions
empty_database
stop_old_app
dump_old_database
restore_dump
copy_database_settings
transcode_on_cpu
set_external_domain
analyze_database
require_same_rows
stop_old_database
remove_dump
echo "immich: the cluster has the database"

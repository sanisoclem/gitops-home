#!/usr/bin/env bash
set -euo pipefail

. "$(dirname "${BASH_SOURCE[0]}")/env.sh"

CONFIG="$WORK/overseerr"
SETTINGS="$CONFIG/settings.json"

old_docker() {
  on_ct "$DOCKER_CT" docker "$@"
}

require_same_version() {
  local running wanted
  running=$(old_docker cp overseerr:/app/package.json - | tar -xOf - | jq -r .version)
  wanted=$(manifest_tag apps/media/overseerr.yaml ghcr.io/sct/overseerr)
  [ "$running" = "$wanted" ] || die "overseerr: CT $DOCKER_CT runs $running but apps/media runs $wanted"
}

stop_old_overseerr() {
  old_docker update --restart=no overseerr > /dev/null
  old_docker stop overseerr > /dev/null
}

copy_old_config() {
  rm -rf "$CONFIG"
  mkdir -p "$CONFIG"
  old_docker cp overseerr:/app/config - | tar -C "$CONFIG" --strip-components=1 --exclude='config/logs' -xf -
}

update_settings() {
  jq "$@" "$SETTINGS" > "$SETTINGS.new"
  mv "$SETTINGS.new" "$SETTINGS"
}

use_cluster_plex() {
  update_settings '.plex.ip = "plex" | .plex.port = 32400 | .plex.useSsl = false'
}

set_application_url() {
  update_settings --arg url "https://overseerr.$(home_zone)" '.main.applicationUrl = $url'
}

remove_copy() {
  rm -rf "$CONFIG"
}

require_same_version
stop_old_overseerr
copy_old_config
use_cluster_plex
set_application_url
"$RUNBOOK_DIR/seed-directory.sh" home-media overseerr "$CONFIG"
remove_copy
echo "overseerr: home-media/overseerr will start with CT $DOCKER_CT's requests and users"

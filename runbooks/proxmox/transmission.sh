#!/usr/bin/env bash
set -euo pipefail
shopt -s nullglob

. "$(dirname "${BASH_SOURCE[0]}")/env.sh"

CONFIG="$WORK/transmission"
SETTINGS="$CONFIG/settings.json"
OLD_DOWNLOADS=/downloads/plex
NEW_DOWNLOADS=/nfs/plex

old_docker() {
  on_ct "$TRANSMISSION_CT" docker "$@"
}

require_same_version() {
  local running wanted
  running=$(old_docker inspect transmission --format '{{index .Config.Labels "org.opencontainers.image.version"}}')
  wanted=$(manifest_tag apps/media/transmission.yaml lscr.io/linuxserver/transmission)
  [ "$running" = "$wanted" ] || die "transmission: CT $TRANSMISSION_CT runs $running but apps/media runs $wanted"
}

stop_old_transmission() {
  old_docker update --restart=no transmission > /dev/null
  old_docker stop transmission > /dev/null
}

copy_old_config() {
  rm -rf "$CONFIG"
  mkdir -p "$CONFIG"
  old_docker cp transmission:/config - | tar -C "$CONFIG" --strip-components=1 -xf -
}

use_cluster_paths() {
  move_settings_paths
  move_resume_paths
  require_no_old_paths
}

move_settings_paths() {
  jq --arg old "^$OLD_DOWNLOADS" --arg new "$NEW_DOWNLOADS" \
    '.["download-dir", "incomplete-dir"] |= sub($old; $new)' "$SETTINGS" > "$SETTINGS.new"
  mv "$SETTINGS.new" "$SETTINGS"
}

move_resume_paths() {
  local file
  for file in "$CONFIG"/resume/*.resume; do
    move_bencoded_path "$file" destination
    move_bencoded_path "$file" incomplete-dir
  done
}

move_bencoded_path() {
  local file="$1" key="$2" length
  for length in $(bencoded_lengths "$file" "$key"); do
    LC_ALL=C sed -i "s|$(bencoded_entry "$key" "$length" "$OLD_DOWNLOADS")|$(bencoded_entry "$key" "$(moved_length "$length")" "$NEW_DOWNLOADS")|g" "$file"
  done
}

bencoded_lengths() {
  local file="$1" key="$2"
  LC_ALL=C grep -a -o -E "${#key}:$key[0-9]+:$OLD_DOWNLOADS" "$file" | sed -E "s/^[0-9]+:$key([0-9]+):.*/\1/" | sort -u
}

bencoded_entry() {
  local key="$1" length="$2" prefix="$3"
  echo "${#key}:$key$length:$prefix"
}

moved_length() {
  echo "$(($1 - ${#OLD_DOWNLOADS} + ${#NEW_DOWNLOADS}))"
}

require_no_old_paths() {
  if LC_ALL=C grep -a -q -r -F "$OLD_DOWNLOADS" "$CONFIG/resume" "$SETTINGS"; then
    die "transmission: $CONFIG still refers to $OLD_DOWNLOADS"
  fi
}

remove_copy() {
  rm -rf "$CONFIG"
}

require_same_version
stop_old_transmission
copy_old_config
use_cluster_paths
"$RUNBOOK_DIR/seed-apps-share.sh" home-media media/transmission "$CONFIG"
remove_copy
echo "transmission: home-media/transmission will start with CT $TRANSMISSION_CT's torrents"

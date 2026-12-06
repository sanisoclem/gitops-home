#!/usr/bin/env bash
set -euo pipefail

. "$(dirname "${BASH_SOURCE[0]}")/env.sh"

OLD_SUPPORT_DIR="/var/lib/plexmediaserver/Library/Application Support"
CONFIG="$WORK/plex"
SUPPORT_DIR="$CONFIG/Library/Application Support"
PREFERENCES="$SUPPORT_DIR/Plex Media Server/Preferences.xml"
REBUILT_ON_START=(
  --exclude='Plex Media Server/Cache'
  --exclude='Plex Media Server/Codecs'
  --exclude='Plex Media Server/Crash Reports'
  --exclude='Plex Media Server/Diagnostics'
  --exclude='Plex Media Server/Logs'
  --exclude='Plex Media Server/Updates'
  --exclude='Plex Media Server/plexmediaserver.pid'
  --exclude='Plex Media Server/.LocalAdminToken'
)

old_plex() {
  on_ct "$PLEX_CT" "$@"
}

require_same_version() {
  local running wanted
  running=$(old_plex dpkg-query -W -f '${Version}' plexmediaserver)
  wanted=$(manifest_tag apps/media/plex.yaml lscr.io/linuxserver/plex)
  [ "$running" = "${wanted%-ls*}" ] || die "plex: CT $PLEX_CT runs $running but apps/media runs $wanted"
}

stop_old_plex() {
  old_plex systemctl disable --now plexmediaserver
}

copy_old_config() {
  rm -rf "$CONFIG"
  mkdir -p "$SUPPORT_DIR"
  old_plex tar -C "$OLD_SUPPORT_DIR" "${REBUILT_ON_START[@]}" -cf - 'Plex Media Server' | tar -C "$SUPPORT_DIR" -xf -
}

set_preference() {
  if grep -q " $1=\"" "$PREFERENCES"; then
    sed -i "s| $1=\"[^\"]*\"| $1=\"$2\"|" "$PREFERENCES"
  else
    sed -i "s|/>| $1=\"$2\"/>|" "$PREFERENCES"
  fi
}

remove_preferences() {
  sed -i -E "s| $1=\"[^\"]*\"||g" "$PREFERENCES"
}

advertise_cluster_address() {
  set_preference customConnections "https://plex.$(home_zone):443"
}

transcode_on_cpu() {
  set_preference TranscoderTempDirectory /transcode
  set_preference HardwareAcceleratedCodecs 0
  remove_preferences HardwareDevicePath
  remove_preferences '[^ ]*-TranscodeCountLimit'
}

remove_copy() {
  rm -rf "$CONFIG"
}

require_same_version
stop_old_plex
copy_old_config
advertise_cluster_address
transcode_on_cpu
"$RUNBOOK_DIR/seed-directory.sh" home-media plex "$CONFIG"
remove_copy
echo "plex: home-media/plex will start with CT $PLEX_CT's library"

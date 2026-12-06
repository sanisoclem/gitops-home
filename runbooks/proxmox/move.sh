#!/usr/bin/env bash
set -euo pipefail

. "$(dirname "${BASH_SOURCE[0]}")/env.sh"

DONE="$WORK/done"
SERVICES=(runbooks apps/services staged/services)
PHOTOS=(apps/photos staged/photos)
MEDIA=(apps/media staged/media config CLAUDE.md)
MEDIA_APPS=(plex overseerr sonarr radarr bazarr transmission)

repo() {
  git -C "$REPO_DIR" "$@"
}

require_media_path() {
  local wanted
  wanted=$(sed -n 's/^  NAS_MEDIA_PATH: //p' "$REPO_DIR/config/cluster-config.yaml")
  [ "$(homelab_env NAS_MEDIA_PATH)" = "$wanted" ] ||
    die "move: set NAS_MEDIA_PATH=$wanted in $HOMELAB_DIR/.env first, or the next gitops:sync points the media apps at a share that does not exist"
}

require_egress_worker() {
  [ -n "$(kubectl get nodes -l egress=vpn -o name)" ] ||
    die "move: no node is labelled egress=vpn; run task up in $HOMELAB_DIR first"
}

require_current_main() {
  [ "$(repo symbolic-ref --short HEAD)" = main ] || die "move: check out main in $REPO_DIR"
  repo fetch -q origin main
  repo merge-base --is-ancestor origin/main HEAD || die "move: main is behind origin/main; pull first"
}

confirm() {
  local answer
  cat << EOF
This moves Immich, Plex, Overseerr and Transmission from $PROXMOX into the cluster. It:
  - stops Immich and Overseerr in CT $DOCKER_CT, Plex in CT $PLEX_CT and Transmission in CT $TRANSMISSION_CT
  - commits three changes in $REPO_DIR and pushes each to origin/main
  - records finished steps in $DONE, so running it again carries on where it stopped
EOF
  read -r -p "Type 'move' to start: " answer || answer=
  [ "$answer" = move ] || die "move: not started"
}

staged_files() {
  repo diff --cached --no-renames --name-only -- "$@"
}

commit() {
  local message="$1" files
  shift
  repo add -A -- "$@"
  mapfile -t files < <(staged_files "$@")
  [ "${#files[@]}" -eq 0 ] || repo commit -q -m "$message" -- "${files[@]}"
}

publish() {
  commit "$@"
  repo push -q origin main
}

once() {
  local step="$1"
  shift
  if [ -e "$DONE/$step" ]; then
    echo "move: $step is already done"
    return
  fi
  "$@"
  touch "$DONE/$step"
}

wait_until_created() {
  local namespace="$1" resource="$2"
  for _ in $(seq 90); do
    kubectl -n "$namespace" get "$resource" > /dev/null 2>&1 && return
    sleep 10
  done
  die "move: Argo CD has not created $namespace/$resource after 15 minutes"
}

wait_for_postgres() {
  wait_until_created home-services clusters.postgresql.cnpg.io/postgres
  kubectl -n home-services wait clusters.postgresql.cnpg.io/postgres --for=condition=Ready --timeout=30m
}

wait_for_rollouts() {
  local namespace="$1" deployment
  shift
  for deployment in "$@"; do
    wait_until_created "$namespace" "deployment/$deployment"
    kubectl -n "$namespace" rollout status "deployment/$deployment" --timeout=30m
  done
}

mkdir -p "$DONE"
require_media_path
require_egress_worker
require_current_main
confirm
publish "Bring back home Postgres and Valkey" "${SERVICES[@]}"
wait_for_postgres
once immich "$RUNBOOK_DIR/immich.sh"
publish "Move Immich into the cluster" "${PHOTOS[@]}"
wait_for_rollouts home-photos immich immich-machine-learning
once plex "$RUNBOOK_DIR/plex.sh"
once overseerr "$RUNBOOK_DIR/overseerr.sh"
once transmission "$RUNBOOK_DIR/transmission.sh"
publish "Move Plex, Overseerr and Transmission into the cluster; add Sonarr, Radarr and Bazarr" "${MEDIA[@]}"
wait_for_rollouts home-media "${MEDIA_APPS[@]}"
echo "move: done; run the checks in $RUNBOOK_DIR/README.md"

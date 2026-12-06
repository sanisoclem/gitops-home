#!/usr/bin/env bash
set -euo pipefail

. "$(dirname "${BASH_SOURCE[0]}")/env.sh"

USAGE="usage: seed-apps-share.sh NAMESPACE SUBPATH DIRECTORY"
NAMESPACE="${1:?$USAGE}"
SUBPATH="${2:?$USAGE}"
DIRECTORY="${3:?$USAGE}"
LOADER=apps-share-import
TARGET="/apps/$SUBPATH"
IMPORT="$TARGET.import"
OWNER=1000:1000

home_config() {
  kubectl -n "$NAMESPACE" get configmap home-config -o jsonpath="{.data.$1}"
}

start_loader() {
  kubectl apply -f - << EOF
apiVersion: v1
kind: Pod
metadata:
  name: $LOADER
  namespace: $NAMESPACE
spec:
  restartPolicy: Never
  securityContext:
    runAsUser: 0
  containers:
    - name: loader
      image: debian:12-slim
      command: ["sleep", "infinity"]
      volumeMounts:
        - name: apps
          mountPath: /apps
  volumes:
    - name: apps
      nfs:
        server: $(home_config NAS_HOST)
        path: $(home_config NAS_APPS_PATH)
EOF
  kubectl -n "$NAMESPACE" wait "pod/$LOADER" --for=condition=Ready --timeout=10m
}

stop_loader() {
  kubectl -n "$NAMESPACE" delete pod "$LOADER" --wait
}

loader() {
  kubectl -n "$NAMESPACE" exec "$LOADER" -- "$@"
}

require_new_target() {
  if loader test -e "$TARGET"; then
    die "seed: $SUBPATH already exists on the apps share"
  fi
}

upload_directory() {
  loader rm -rf "$IMPORT"
  loader mkdir -p "$IMPORT"
  tar -C "$DIRECTORY" -cf - . | kubectl -n "$NAMESPACE" exec -i "$LOADER" -- tar -C "$IMPORT" -xf -
  loader chown -R "$OWNER" "$IMPORT"
}

require_every_file() {
  local expected actual
  expected=$(find "$DIRECTORY" -type f | wc -l)
  actual=$(loader find "$IMPORT" -type f | wc -l)
  [ "$expected" = "$actual" ] || die "seed: $IMPORT has $actual of $expected files"
}

move_into_place() {
  loader mv "$IMPORT" "$TARGET"
}

trap stop_loader EXIT
start_loader
require_new_target
upload_directory
require_every_file
move_into_place

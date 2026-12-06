#!/usr/bin/env bash
set -euo pipefail

. "$(dirname "${BASH_SOURCE[0]}")/env.sh"

NAMESPACE="${1:?usage: seed-directory.sh NAMESPACE TARGET_PVC DIRECTORY}"
TARGET="${2:?usage: seed-directory.sh NAMESPACE TARGET_PVC DIRECTORY}"
DIRECTORY="${3:?usage: seed-directory.sh NAMESPACE TARGET_PVC DIRECTORY}"
SOURCE="$TARGET-import"
OWNER=1000:1000

require_new_target() {
  if kubectl -n "$NAMESPACE" get pvc "$TARGET" > /dev/null 2>&1; then
    die "seed: $NAMESPACE/$TARGET exists, so it would not restore from the seed"
  fi
}

source_size() {
  echo "$(($(du -sm "$DIRECTORY" | cut -f1) / 512 + 1))Gi"
}

create_source() {
  kubectl apply -f - << EOF
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: $SOURCE
  namespace: $NAMESPACE
spec:
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: $(source_size)
EOF
}

start_loader() {
  kubectl apply -f - << EOF
apiVersion: v1
kind: Pod
metadata:
  name: $SOURCE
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
        - name: volume
          mountPath: /volume
  volumes:
    - name: volume
      persistentVolumeClaim:
        claimName: $SOURCE
EOF
  kubectl -n "$NAMESPACE" wait "pod/$SOURCE" --for=condition=Ready --timeout=10m
}

loader() {
  kubectl -n "$NAMESPACE" exec "$SOURCE" -- "$@"
}

upload_directory() {
  tar -C "$DIRECTORY" -cf - . | kubectl -n "$NAMESPACE" exec -i "$SOURCE" -- tar -C /volume -xf -
  loader chown -R "$OWNER" /volume
}

require_every_file() {
  local expected actual
  expected=$(find "$DIRECTORY" -type f | wc -l)
  actual=$(loader find /volume -type f | wc -l)
  [ "$expected" = "$actual" ] || die "seed: $NAMESPACE/$SOURCE has $actual of $expected files"
}

stop_loader() {
  kubectl -n "$NAMESPACE" delete pod "$SOURCE" --wait
}

seed_target() {
  "$HOMELAB_DIR/scripts/seed-volume.sh" "$NAMESPACE" "$SOURCE" "$TARGET"
}

remove_source() {
  kubectl -n "$NAMESPACE" delete pvc "$SOURCE"
}

require_new_target
create_source
start_loader
upload_directory
require_every_file
stop_loader
seed_target
remove_source

RUNBOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$RUNBOOK_DIR/../.." && pwd)"
HOMELAB_DIR="${HOMELAB_DIR:-$REPO_DIR/../homelab}"
PROXMOX="${PROXMOX:?PROXMOX is not set; it is the old Proxmox host, e.g. root@pve}"
DOCKER_CT="${DOCKER_CT:-504}"
PLEX_CT="${PLEX_CT:-501}"
TRANSMISSION_CT="${TRANSMISSION_CT:-503}"
WORK="${WORK:-$HOME/proxmox-move}"

die() {
  echo "$*" >&2
  exit 1
}

homelab_env() {
  sed -n "s/^$1=//p" "$HOMELAB_DIR/.env" | tail -n 1
}

on_ct() {
  local ct="$1"
  shift
  ssh -n -o BatchMode=yes "$PROXMOX" "pct exec $ct -- $(printf '%q ' "$@")"
}

home_zone() {
  kubectl -n home-media get configmap home-config -o jsonpath='{.data.HOME_ZONE}'
}

manifest_tag() {
  grep -o "image: $2:[^[:space:]]*" "$REPO_DIR/$1" | cut -d: -f3
}

export TF_VAR_kubeconfig_path="${TF_VAR_kubeconfig_path:-$(homelab_env TF_VAR_kubeconfig_path)}"
export TF_VAR_s3_endpoint="${TF_VAR_s3_endpoint:-$(homelab_env TF_VAR_s3_endpoint)}"
export S3_BACKUP_BUCKET="${S3_BACKUP_BUCKET:-$(homelab_env S3_BACKUP_BUCKET)}"
export KUBECONFIG="${TF_VAR_kubeconfig_path/#\~/$HOME}"
[ -f "$KUBECONFIG" ] || die "the homelab kubeconfig ($KUBECONFIG) is missing; set HOMELAB_DIR"

mkdir -p "$WORK"
chmod 700 "$WORK"

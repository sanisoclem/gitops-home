# Storage

- App config, documents and libraries: NFS. Mount the `apps` volume with `subPath: <namespace>/<app>/<dir>` and label the Deployment `nas-apps: "true"` so `components/cluster-values` fills in the server and path.
- SQLite or CouchDB state: a PVC with `storageClassName: block-backed`. It is backed up hourly, Monday to Saturday, and restores itself on a new cluster (see the platform repo's `volsync-block-backed` policy).
- Logs, caches, indexes you can rebuild: a PVC with no `storageClassName` (the `block-transient` default).
- A deleted `block-backed` PVC leaves its ReplicationDestination behind, and a new PVC of the same name restores that object's old snapshot, not the latest backup; the snapshot's NAS dataset may be gone, so the PVC stays Pending ("dataset does not exists"). Before bringing back an app from `staged/`, delete its leftover ReplicationDestination and VolumeSnapshots; the new PVC then gets a fresh one that restores the latest backup.
- Moving an existing volume to `block-backed` means a new PVC name: list the move in homelab's `scripts/migrate-volumes.sh`, run `task up` there, then push the manifest that switches to the new name.
- The arr apps keep `/config` on a `block-backed` PVC, since SQLite on NFS corrupts.
- Media apps mount the media share at `/nfs/plex`: Plex's library records that path, and the arr apps must see the same paths to drive Plex scans.
- A block volume whose mount shows `emergency_ro` in `/proc/mounts` (an app can't write after a NAS outage) needs a fresh mount. Cordon the worker, `kubectl rollout restart` its Deployment, wait until no mount in the democratic-csi node pods shows `emergency_ro`, then uncordon. Without the cordon, the new pod can land before kubelet unmounts the volume and inherit the read-only mount, even with `Recreate`.

# Scheduling

- Pods that need the VPN select `egress: vpn` and attach to `vpn-egress`. The media kustomization gives every `egress: vpn` Deployment a `route-through-vpn` init container that moves the default route to the VLAN gateway, so everything outside the pod network goes through the tunnel and they cannot reach Services or cluster DNS. Multus' `default-route` can't do this: v4.3 never deletes flannel's default route, because netlink ≥1.3 reports its destination as `0.0.0.0/0`, not nil. Homelab gives the one worker that interface without tainting it (`TF_VAR_egress_workers_dedicated=false`).
- VPN pods that call other apps use their gateway hostnames (`https://sonarr.PARENT_ZONE`), and an init container routes `HOME_GATEWAY_IP` through the pod network (see Prowlarr). Routing it through the VPN VLAN fails: the worker's own address on that VLAN sends replies straight to the macvlan, which Linux doesn't deliver.
- FlareSolverr runs in Prowlarr's pod, which Prowlarr reaches at `localhost:8191`: it shares Prowlarr's VPN routes, Prowlarr couldn't reach it through a Service, and it is an open proxy that must not sit behind the gateway.
- Transmission attaches to `transmission-egress` instead, which pins it to `EGRESS_TRANSMISSION_ADDRESS`: the router's Destination NAT on its Proton interface sends incoming peers there. Its `port-forward` container renews Proton's NAT-PMP port at `EGRESS_NATPMP_GATEWAY` through the router's tunnel and sets it as Transmission's peer port.
- Transmission caps its TCP buffers at 1 MiB per socket (`net.ipv4.tcp_rmem`/`tcp_wmem`): the worker allows 32 MiB, the pod's memory limit counts socket buffers, and peers fill them whenever slow NAS writes stall Transmission.
- One worker carries every home app: set memory requests from measured usage, not guesses.

# Postgres

`apps/services/postgres.yaml` bootstraps from its own backup and keeps archiving to it (`cnpg.io/skipEmptyWalArchiveCheck`). Never run a second cluster against its backup path with `serverName: postgres`, and never change that `serverName`.

# Backups

Sunday belongs to the NAS scrub (00:00 NAS time, America/Los_Angeles); no backup runs that day. The NAS cloud backups run Monday to Saturday at 2–4 AM NAS time, Postgres at 10:00 UTC. Cluster schedules are UTC, so the hourly volume backups pause from 4 PM Saturday to 4 PM Sunday NAS time.

# Cluster values

Addresses, names and paths come from homelab's `.env` through `config/cluster-config.yaml`, which `gitops:sync` writes; manifests carry `placeholder` and `components/cluster-values` fills it in. Never write an address into a manifest.

# Hostnames

Every route answers on `<name>.HOME_ZONE`, which homelab's wildcard record covers. To add a short name, label the route `parent-zone: "true"` and give it a second hostname, which becomes `<short>.PARENT_ZONE`. The platform's external-dns publishes that name as a CNAME to the home gateway. Both names resolve to a private address, so they work on the LAN only.

# Versions

Every version is in `versions/versions.env`: images, including `staged/` and the runbooks, CI tools and Node. A `# renovate:` line above each one tells Renovate where to look it up. Manifests carry `<image>:placeholder`, and `versions/kustomization.yaml` fills in the tag, so a new image needs a replacement there. Container matchers are anchored (`[name=^plex$]`): kustomize reads `[name=plex]` as a pattern, which also sets a `plex-exporter` sidecar. A container added by a kustomization's own patch needs its replacement in that kustomization (see `apps/media`), because components run before the parent's patches. A replacement that matches nothing is silent, so `ci/render` fails on any placeholder left. `KUBERNETES` follows the cluster, which homelab upgrades, so it has no `# renovate:` line. Nor does `FINANCE_ASSISTANT`: it is a Shokugami/finance-assistant commit, whose private images the bot's token can't see. That repo's CI sets it after each build and pushes here with the "finance-assistant CI" deploy key. GitHub Actions versions stay in the workflow, since `uses:` takes no variables.

# Updates

`.github/workflows/update-bot.yml` runs weekly. Renovate reports in local mode, an opencode agent on DeepSeek applies the updates to `versions/versions.env`, and one PR labelled `update-bot` comes out; no new run starts while one is open. gitops-platform runs the same bot. Scripts the agent runs live in `ci/`, not `.github/`: its shell denies any command containing `.git`.

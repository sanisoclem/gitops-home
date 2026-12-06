# Moving Immich, Plex, Overseerr and Transmission off Proxmox

| App | From | To |
|---|---|---|
| Immich + its Postgres | CT 504 (`portainer2`), Postgres 14 | `home-photos`, CNPG `postgres` (17) in `home-services` |
| Plex | CT 501 (`plex`), GPU transcoding | `home-media`, CPU transcoding |
| Overseerr | CT 504 | `home-media` |
| Transmission | CT 503 (`portainer-stealth`) on VLAN 123 | `home-media`, on VLAN 123 through `vpn-egress` |
| Sonarr, Radarr, Bazarr | new | `home-media` |

Photos (`/mnt/main/usr/immich/upload`) and media (`/mnt/main/usr/plex`) stay where they are on the NAS. Plex mounts media at `/nfs/plex`, the path its library already records, so nothing is rescanned. Transmission's torrents move from `/downloads/plex` to the same `/nfs/plex`. Versions match the old hosts: Immich v2.3.1, Plex 1.42.2.10156, Overseerr 1.34.0, Transmission 4.0.6.

New addresses, with `<zone>` the cluster's `HOME_ZONE`: `photos.<zone>`, `plex.<zone>`, `overseerr.<zone>`, `transmission.<zone>`, `sonarr.<zone>`, `radarr.<zone>`, `bazarr.<zone>`. Short names in `shokugami.place`, which external-dns publishes as CNAMEs: `photos`, `plex`, `request` (Overseerr), `download` (Transmission), `sonarr`, `radarr`, `bazarr`.

## Before you start

1. In homelab's `.env`, set `NAS_MEDIA_PATH=/mnt/main/usr/plex` (`/mnt/main/media` does not exist) and update the copy in the password manager. `move.sh` refuses to start until you do.
2. In homelab, run `task up`. The egress settings in `.env` give `shokugami-worker-1` a second network card on VLAN 123 (`10.11.123.60`) and label it `egress=vpn` without tainting it. `task cluster:plan` should show only that card and the worker's Talos config. The worker may restart. `move.sh` refuses to start until a node has the label.
3. Be on `main`, up to date with `origin/main`.

## Run

```bash
PROXMOX=root@<proxmox host> runbooks/proxmox/move.sh
```

The scripts read the kubeconfig, S3 endpoint and bucket from `../homelab/.env` (override with `HOMELAB_DIR`) and keep their working files in `~/proxmox-move` (override with `WORK`).

`move.sh` asks once, then:

1. Commits and pushes `apps/services` and this runbook, and waits for Postgres. It recovers from its last backup (10 October), bringing back the Paperless database and an `immich` database. No downtime yet.
2. Runs `immich.sh`: stops Immich in CT 504 and turns off its restart policies, copies the database into the cluster as the `immich` role along with its settings (`search_path`, `vchordrq.probes`), turns off NVENC transcoding, points `externalDomain` at `photos.<zone>`, and compares row counts. **Downtime starts here.**
3. Commits and pushes `apps/photos`, and waits for Immich.
4. Runs `plex.sh`: stops and disables Plex in CT 501, copies its library database and metadata (not caches or logs), points `customConnections` at `https://plex.<zone>:443`, drops the GPU settings and transcodes in `/transcode`.
5. Runs `overseerr.sh`: stops Overseerr in CT 504, copies its database and settings, and points it at Plex at `plex:32400`.
6. Commits and pushes `apps/media`, and waits for Plex, Overseerr, Sonarr, Radarr and Bazarr.

Steps 4 and 5 must come before the push in step 6. Plex's and Overseerr's copies go into each PVC's VolSync repository through homelab's `seed-volume.sh`, and a `block-backed` PVC restores only once, when it is created. Each script deletes its local copy (the Immich dump, Plex's config with its account token) once it is in the cluster.

If it stops, fix the cause and run it again: commits and pushes are skipped when there is nothing new, and finished data steps are recorded in `~/proxmox-move/done`. To redo one, delete its file there.

`immich.sh` refuses to restore over an `immich` database that already has tables, such as one left from an earlier trial in the cluster. Rerun with `REPLACE_DATABASE=1` to drop it first.

## Move Transmission

`vpn-egress` needs the `macvlan` CNI plugin, which the platform's Multus installs on each node.

1. Check that the node has it: `talosctl -n <worker-1 address> ls /opt/cni/bin` lists `macvlan`.
2. Run `PROXMOX=root@<proxmox host> runbooks/proxmox/transmission.sh`. It stops Transmission in CT 503, copies its settings and torrents, moves their paths from `/downloads/plex` to `/nfs/plex`, and writes them to `media/transmission` on the NAS apps share. **Downtime starts here.**
3. Add `transmission.yaml` to `apps/media/kustomization.yaml`, then commit and push it. Transmission must find its config on the apps share the first time it starts, so push only after step 2.

## Check

- Immich: `https://photos.<zone>` logs in, old photos show thumbnails, a video plays, an upload from the phone works. On each phone, log out of the app and log in against the new address.
- Plex: the same server name (`broadway`), libraries and watch state; something that needs transcoding plays.
- Overseerr: existing requests are there, and Settings → Plex syncs libraries.
- Transmission: `https://download.shokugami.place` lists the 18 torrents at their old progress, and `kubectl -n home-media exec deploy/transmission -- curl -s https://ifconfig.me` prints the tunnel's address, not your home one.

## Set up Sonarr, Radarr and Bazarr

They start empty. In each UI:

- Sonarr and Radarr: root folders `/nfs/plex/tv` and `/nfs/plex/movies`. Download client: Transmission at `transmission`, port 9091, user `tx` with its existing password; it saves under `/nfs/plex`, so no remote path mapping is needed. Connect → Plex Media Server at `plex`, port 32400. Prowlarr stays in `staged/` (see `CLAUDE.md`), so add indexers directly for now.
- Bazarr: Sonarr at `sonarr:8989`, Radarr at `radarr:7878`.
- Overseerr → Services: the same two.

## Rolling back

- Immich: move `apps/photos` back to `staged/` and push, then in CT 504 run `docker update --restart=unless-stopped immich_server immich_machine_learning immich_redis immich_postgres` and `docker start` the same four. The old database is untouched; photos uploaded meanwhile are on the NAS but not in it.
- Plex: move `plex.yaml` back and push, then `pct exec 501 -- systemctl enable --now plexmediaserver`.
- Overseerr: move `overseerr.yaml` back and push, then in CT 504 `docker update --restart=unless-stopped overseerr` and `docker start overseerr`.
- Transmission: move `transmission.yaml` and `vpn-egress.yaml` back and push, then in CT 503 `docker update --restart=always transmission` and `docker start transmission`. Torrents added meanwhile are only in the cluster's copy.

## Afterwards

- Remove the `photos`, `plex` and `request` hosts from Nginx Proxy Manager in CT 504, and shut CTs 501, 503 and 504 down.
- Delete the `photos`, `plex` and `request` A records in Cloudflare. external-dns leaves records it did not create alone, so it publishes their CNAMEs only once they are gone.
- Remove `10.11.123.50` (CT 503) from the NAS's NFS share for `/mnt/main/usr/plex`.
- If the router forwards a peer port to `10.11.123.50`, point it at Transmission's pod address, which `vpn-egress` picks from `10.11.123.80`–`90`.
- Plex is reachable only on the LAN through the gateway; outside it, clients fall back to Plex's relay.
- The old Immich database stays in `/mnt/main/usr/immich/db` until you remove it.
- Delete `runbooks/proxmox` and `~/proxmox-move`.

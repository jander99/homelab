# qBittorrent K3s Application

qBittorrent running in K3s with Gluetun WireGuard VPN sidecar, replacing the Docker-based
Transmission deployment.

## Architecture

```
qbittorrent namespace
├── gluetun          (native sidecar init container — NordVPN WireGuard; startupProbe gates the other containers)
├── dht-watchdog     (restarts qBittorrent if DHT stays 0 while the VPN is up, #621)
├── qbittorrent      (lscr.io/linuxserver/qbittorrent)
├── qbt-exporter     (ghcr.io/esanchezm/prometheus-qbittorrent-exporter)
└── gluetun-exporter (ghcr.io/crstian19/gluetun-exporter)
```

## VPN server pinning

`gluetun` is pinned to a verified list of US WireGuard P2P servers via
`SERVER_HOSTNAMES` (multi-server since #621; the single pin was #622; the random
P2P server BitTorrent failure was #480). Gluetun picks randomly among the
matching hostnames, so one hostname disappearing from its servers data
(`UPDATER_PERIOD=24h`) does not take the tunnel down.

- Verify a candidate server:
  `KUBECONFIG=~/.kube/k3s-testbed.yaml ./scripts/gluetun/verify-server.sh <hostname> --profile both --cycles 3`
- Alert: `QbittorrentNoDHTNodes` (`qbittorrent_dht_nodes == 0` for 30m while
  `qbittorrent_up == 1`) in
  `k3s/infrastructure/configs/monitoring/prometheusrule-apps.yaml`.
- Refresh procedure: `docs/runbooks/refresh-gluetun-servers.md`.

## Storage / Directory Layout

| Mount | PVC | NAS path | Purpose |
|-------|-----|----------|---------|
| `/config` | qbittorrent-config (5Gi longhorn) | Longhorn | qBittorrent config DB |
| `/gluetun` | gluetun-config (1Gi longhorn) | Longhorn | Gluetun config |
| `/data` | qbittorrent-media (10Ti smb-media) | `//192.168.1.20/data` = NAS `/volume1/data` | All media + downloads |

qBittorrent downloads go to `/data/torrents/`. The NAS directory layout:

```
/volume1/data/
├── torrents/       ← qBittorrent save path (set in WebUI)
│   ├── movies/     ← category path for movies
│   └── tv/         ← category path for TV
├── movies/         ← Radarr library root
└── tv/             ← Sonarr library root
```

## *arr Download Client Integration

qBittorrent and the *arr apps mount the **same NAS SMB share** at different container paths:

| App | SMB mount point | NAS torrents path |
|-----|-----------------|-------------------|
| qBittorrent | `/data` | `/data/torrents/` = NAS `/volume1/data/torrents/` |
| Radarr | `/data/media` | `/data/media/torrents/` = NAS `/volume1/data/torrents/` |
| Sonarr | `/data/media` | `/data/media/torrents/` = NAS `/volume1/data/torrents/` |

Both paths resolve to the **same physical directory** on the NAS. Use **Remote Path Mapping** in
Radarr/Sonarr to bridge the two container views.

### 1. Add qBittorrent as Download Client

In Radarr and Sonarr: `Settings → Download Clients → +`

- **Host**: `qbittorrent.qbittorrent.svc.cluster.local`
- **Port**: `8080`
- **Username / Password**: match the `qbittorrent-credentials` secret values
- **Category (Radarr)**: `movies` — saves to `/data/torrents/movies/`
- **Category (Sonarr)**: `tv` — saves to `/data/torrents/tv/`

### 2. Configure Remote Path Mapping

In Radarr: `Settings → Download Clients → Remote Path Mappings → +`

| Field | Value |
|-------|-------|
| Host | `qbittorrent.qbittorrent.svc.cluster.local` |
| Remote Path | `/data/torrents/` |
| Local Path | `/data/media/torrents/` |

Add the same mapping in Sonarr.

This maps qBittorrent's view (`/data/torrents/`) to Radarr/Sonarr's view (`/data/media/torrents/`),
both pointing to NAS `/volume1/data/torrents/`.

## WebUI Authentication Design

### The qBittorrent 5.x Credential Chicken-and-Egg Problem

qBittorrent 5.x changed credential handling: if no `WebUI\Username` / `WebUI\Password_PBKDF2` is set
in `qBittorrent.conf`, it generates a **random temporary password on every startup** and prints it to
stdout only:

```
The WebUI administrator username is: admin
The WebUI administrator password was not set. A temporary password is provided for this session: TmGfbZjLk
```

This creates a chicken-and-egg loop for the `qbt-exporter` sidecar:

1. Pod starts → qBittorrent picks a new random password
2. `qbt-exporter` authenticates with the (wrong) stored credentials
3. After repeated failures, qBittorrent bans `127.0.0.1`
4. The `qbittorrent-api` Python library hits 403 → enters infinite recursion → `RecursionError`
5. Exporter crashes → liveness probe fails → CrashLoopBackOff

Setting persistent credentials via API requires knowing the current password — which is random and
unknown at automation time. Computing a PBKDF2 hash in an init container (for baking credentials
directly into `qBittorrent.conf`) requires a Python/openssl init container and is fragile.

### Solution: Disable Localhost Auth

The `qbt-exporter` always connects from `127.0.0.1` (same pod network namespace). qBittorrent has a
built-in setting to skip auth for localhost connections:

```ini
[Preferences]
WebUI\LocalHostAuth=false
```

This setting is enforced on every pod start by the `seed-config` init container:

- **Config missing**: copies the full seed file from the `qbittorrent-config-seed` ConfigMap
- **Config exists**: checks for `WebUI\LocalHostAuth`; adds `WebUI\LocalHostAuth=false` if absent,
  or updates the value if it was set to `true`

This ensures `LocalHostAuth=false` survives pod restarts even after qBittorrent modifies its own
config on shutdown.

- **WebUI external access**: still password-protected (only localhost connections bypass auth)
- **`qbt-exporter`**: no credentials needed; `QBITTORRENT_USER`/`QBITTORRENT_PASS` env vars removed
- **Config source of truth**: `configmap.yaml` in git

> **Note**: The `qbittorrent-credentials` secret is no longer referenced in the Deployment env vars.
> It is still applied to the cluster via `kustomization.yaml` and serves as the source of truth for
> the WebUI password used when configuring Radarr/Sonarr download clients.

## SOPS Secrets Required

Before Flux can reconcile this app, two encrypted secrets must exist:

### 1. nordvpn-credentials

```bash
cp nordvpn-credentials.sops.yaml.example nordvpn-credentials.sops.yaml
# Edit: set wireguard-private-key
SOPS_AGE_KEY_FILE=~/.kube/k3s-homelab-age.agekey sops --encrypt --in-place nordvpn-credentials.sops.yaml
```

> **Note**: The `nordvpn-credentials` secret uses the same WireGuard key as sabnzbd.
> You may reuse the same key value, but the secret must exist in the `qbittorrent` namespace.

### 2. qbittorrent-credentials

```bash
cp qbittorrent-credentials.sops.yaml.example qbittorrent-credentials.sops.yaml
# Edit: set username and password to match qBittorrent WebUI credentials
SOPS_AGE_KEY_FILE=~/.kube/k3s-homelab-age.agekey sops --encrypt --in-place qbittorrent-credentials.sops.yaml
```

Set matching credentials in qBittorrent WebUI: `Tools → Options → Web UI → Authentication`.

## Ingress

- URL: `https://qbittorrent.homelab.properties`
- TLS: cert-manager letsencrypt-prod

## Ports

| Port | Name | Purpose |
|------|------|---------|
| 8080 | http | qBittorrent WebUI |
| 6881 | bittorrent | BitTorrent TCP traffic (through VPN) |
| 9090 | qbt-metrics | prometheus-qbittorrent-exporter metrics |
| 9586 | gluetun-metrics | gluetun-exporter metrics |

# sabnzbd K3s Application

Usenet client running in K3s with a Gluetun WireGuard VPN sidecar (NordVPN), an
`exportarr` metrics sidecar and a `gluetun-exporter` metrics sidecar.

## Architecture

```
sabnzbd namespace
├── fix-host-whitelist (initContainer, busybox — keeps sabnzbd.homelab.properties in host_whitelist)
├── install-ffprobe     (initContainer, busybox — copies static ffprobe out of the ffmpeg image)
├── gluetun            (qmcgaw/gluetun — NordVPN WireGuard; regular container, not a native sidecar)
├── sabnzbd            (lscr.io/linuxserver/sabnzbd)
├── exportarr          (ghcr.io/onedr0p/exportarr, :9711)
└── gluetun-exporter   (ghcr.io/crstian19/gluetun-exporter, :9586)
```

Usenet server: `news-us.usenetserver.com:563` (TLS).

## Storage

| PVC | StorageClass | Purpose |
|-----|--------------|---------|
| `sabnzbd-config` | longhorn (2Gi) | `/config` |
| `sabnzbd-downloads` | local-path (200Gi) | `/downloads` |
| `sabnzbd-media` | smb-media (10Ti) | `/data` (NAS `/volume1/data`) |
| `gluetun-config` | longhorn (1Gi) | `/gluetun` (gluetun servers data) |

## Networking / metrics

- Service `sabnzbd`: `http` 8080, `metrics` 9711, `gluetun-metrics` 9586.
- ServiceMonitors: `sabnzbd-exportarr` (`metrics`) and `sabnzbd-gluetun`
  (`gluetun-metrics`), both `interval: 4m`, `scrapeTimeout: 90s`.
- Ingress: `https://sabnzbd.homelab.properties`.

## VPN server pinning

`gluetun` is pinned to a verified list of US WireGuard servers via
`SERVER_HOSTNAMES` (multi-server since #621). Gluetun picks randomly among the
matching hostnames, so one hostname disappearing from its servers data
(`UPDATER_PERIOD=24h`) does not take the tunnel down.

- Verify a candidate server:
  `KUBECONFIG=~/.kube/k3s-testbed.yaml ./scripts/gluetun/verify-server.sh <hostname> --profile both --cycles 3`
- Refresh procedure: `docs/runbooks/refresh-gluetun-servers.md`.
- The `QbittorrentNoDHTNodes` alert currently covers qbittorrent only.

## Seeds

`sabnzbd-apikey.sops.yaml` (API key for exportarr) and
`nordvpn-credentials.sops.yaml` (WireGuard private key) are SOPS-encrypted.

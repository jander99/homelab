# Refresh the pinned gluetun VPN servers

Use when the pinned NordVPN server list for qbittorrent or sabnzbd needs
re-verification or replacement (issue #621).

## Why pins exist

- A random P2P-tagged NordVPN WireGuard server is not guaranteed to pass
  BitTorrent, which caused the qBittorrent outage in #480. #622 pinned a single
  hostname (`us12594.nordvpn.com`).
- A single pin is a single point of failure: Gluetun's own docs warn that if the
  only listed `SERVER_HOSTNAMES` entry disappears from its servers data (the
  deployment has `UPDATER_PERIOD=24h`), the container stops connecting. #621
  switches both deployments to a short list of verified servers.
- `SERVER_HOSTNAMES` is a comma-separated list and Gluetun picks randomly among
  the matching servers. A hostname that is no longer in the servers data is
  ignored as long as another listed hostname still matches (verified 2026-12-30
  with a deliberately bogus hostname plus one valid hostname).
- #623 already made qbittorrent's gluetun a native sidecar (qBittorrent starts
  only after the tunnel is healthy) and added `dht-watchdog`, which restarts
  qBittorrent when `dht_nodes` stays 0 for 5 minutes while the VPN reports
  running (10 minute cooldown).

## Where the pins live

| Deployment | Env | Filters |
|---|---|---|
| `k3s/applications/qbittorrent/deployment.yaml` | `SERVER_HOSTNAMES` | `SERVER_COUNTRIES=United States`, `SERVER_CATEGORIES=P2P` |
| `k3s/applications/sabnzbd/deployment.yaml` | `SERVER_HOSTNAMES` | `SERVER_COUNTRIES=United States` |

`sense-exporter` runs a third gluetun (OpenVPN, no pin). It is out of scope
unless it proves unreliable.

## Current verified list (2026-12-30)

All six passed 3 VPN cycles each with `scripts/gluetun/verify-server.sh`
(`--profile both --cycles 3`): BitTorrent DHT ping replies 3/3 on every cycle,
TLS to `news-us.usenetserver.com:563`, and a 50 MB HTTPS download.

| Hostname | City (servers data) | WireGuard endpoint | Public IP | 50 MB download |
|---|---|---|---|---|
| `us12594.nordvpn.com` | Minneapolis | `216.183.105.52:51820` | `216.183.105.56` | 20.1-22.9 MiB/s |
| `us5341.nordvpn.com` | New York | `212.102.33.104:51820` | `87.249.138.100` | 22.1-26.1 MiB/s |
| `us11516.nordvpn.com` | Chicago | `193.228.206.2:51820` | `193.228.206.6` | 18.4-22.9 MiB/s |
| `us5848.nordvpn.com` | Los Angeles | `152.89.204.150:51820` | `187.13.176.172` | 9.1-10.7 MiB/s |
| `us12938.nordvpn.com` | Seattle | `187.15.89.153:51820` | `187.15.88.164` | 16.5-18.2 MiB/s |
| `us9143.nordvpn.com` | Dallas | `2.56.190.6:51820` | `2.56.190.7` | 3.5-20.1 MiB/s |

Note: the public IP geolocation is not a reliable server identifier.
`us12594.nordvpn.com` is listed as Minneapolis in the servers data but its
public IP geo-locates to Chicago. Identify the server by the
`[wireguard] Connecting to <ip>:51820` line in the gluetun logs (matching an
entry in `/gluetun/servers.json`), not by the city in `/v1/publicip/ip`.

## When to refresh

- `QbittorrentNoDHTNodes` alert fires (`qbittorrent_dht_nodes == 0` for 30m
  while qBittorrent is reachable), or `qbittorrent_dht_nodes` stays low/zero.
- Gluetun logs show `no server found` or
  `the hostname specified is not valid` for a pinned name.
- After a gluetun image bump (Renovate) or a NordVPN server change.
- Periodically, since NordVPN retires and renumbers servers.

## Step 1: list candidates

The servers data used by the live deployment is `/gluetun/servers.json` on its
`gluetun-config` PVC. Copy it out and filter for US WireGuard servers:

```bash
KUBECONFIG=~/.kube/k3s-testbed.yaml kubectl cp \
  "qbittorrent/$(KUBECONFIG=~/.kube/k3s-testbed.yaml kubectl get pod -n qbittorrent -l app=qbittorrent -o jsonpath='{.items[0].metadata.name}'):/gluetun/servers.json" \
  -c gluetun /tmp/gluetun-servers.json

python3 - <<'EOF'
import json
d = json.load(open('/tmp/gluetun-servers.json'))
for s in d['nordvpn']['servers']:
    if (s.get('vpn') == 'wireguard'
        and s.get('country') == 'United States'
        and 'P2P' in (s.get('categories') or [])):
        print(s['city'], s['hostname'], s['ips'])
EOF
```

On 2026-12-30 this yielded 1,585 US WireGuard P2P hostnames across 55 cities
(New York 257, Seattle 115, Los Angeles 113, Chicago 110, San Francisco 104,
Miami 86, Dallas 83, ...). Pick one hostname per city from different regions.

Check that the currently pinned hostnames are still present in the data:

```bash
python3 - <<'EOF'
import json
d = json.load(open('/tmp/gluetun-servers.json'))
hosts = {s['hostname'] for s in d['nordvpn']['servers']
         if s.get('vpn') == 'wireguard'}
pinned = [
    'us12594.nordvpn.com', 'us5341.nordvpn.com', 'us11516.nordvpn.com',
    'us5848.nordvpn.com', 'us12938.nordvpn.com', 'us9143.nordvpn.com',
]
print([h for h in pinned if h not in hosts])
EOF
```

## Step 2: verify each candidate

Run `scripts/gluetun/verify-server.sh` from the repo root. It creates an
ephemeral pod in the `qbittorrent` namespace that mounts the namespace's
`gluetun-config` PVC **read-only** (so it uses the same servers data as the live
deployment), sets `UPDATER_PERIOD=0`, reads the WireGuard key from the existing
`nordvpn-credentials` secret, pins `SERVER_HOSTNAMES` to the candidate, and
always deletes the pod on exit. It does not touch the live deployment.

```bash
cd <repo root>
KUBECONFIG=~/.kube/k3s-testbed.yaml \
  ./scripts/gluetun/verify-server.sh us5341.nordvpn.com --profile both --cycles 3
```

Options:

- `--profile qbittorrent|sabnzbd|both` (default `both`)
- `--cycles N` (default `3`)
- `--namespace NS` (default `qbittorrent`; must have `gluetun-config` PVC and
  `nordvpn-credentials` secret)
- `--min-mbps N` (default `0`; fail if the 50 MB download is slower)
- Environment overrides: `GLUETUN_IMAGE` (default: the image tag found in the
  namespace's `deployment.yaml`), `USENET_HOST`, `USENET_PORT`, `DOWNLOAD_URL`,
  `DOWNLOAD_BYTES`.

What each cycle checks:

1. `GET /v1/vpn/status` on gluetun returns `{"status":"running"}`.
2. The `[wireguard] Connecting to <ip>:51820` log line identifies the landing
   server and `GET /v1/publicip/ip` reports the exit.
3. **qbittorrent profile:** BitTorrent DHT `ping` to `router.bittorrent.com:6881`,
   `dht.transmissionbt.com:6881`, `router.utorrent.com:6881` (up to 3 attempts;
   at least one reply required).
4. **sabnzbd profile:** TLS connection to `news-us.usenetserver.com:563` plus a
   50 MB HTTPS download, with throughput printed.
5. `PUT /v1/vpn/status` `{"status":"stopped"}` then `{"status":"running"}` and
   repeat for the next cycle.

Pass criteria: every cycle reports `PASS`, at least one DHT reply per cycle, TLS
ok, and a reasonable throughput (compare against the table above; 3.5 MiB/s was
a one-off slow sample for Dallas, the other cycles were ~20 MiB/s).

A quick single-cycle resilience check of the comma-separated list itself:

```bash
KUBECONFIG=~/.kube/k3s-testbed.yaml \
  ./scripts/gluetun/verify-server.sh "bogus.invalid.nordvpn.com,us5341.nordvpn.com" \
  --profile qbittorrent --cycles 1
```

It should print `PASS` and connect to `us5341`.

## Step 3: update the deployment manifests

Edit `SERVER_HOSTNAMES` in both deployment files to the verified comma-separated
list and update the comment above it with:

- the verification date and the command used,
- the city for each hostname,
- the runbook path.

Keep 4-6 hostnames across different cities. Do not remove
`SERVER_COUNTRIES=United States` / `SERVER_CATEGORIES=P2P` from qbittorrent.
Do not touch `sense-exporter` unless it has been shown to be unreliable.

## Step 4: validate locally

```bash
cd <repo root>
yamllint -c .yamllint.yaml k3s/applications k3s/infrastructure k3s/platform k3s/clusters/homelab .github/workflows
flux-local test --path k3s/clusters/homelab --skip-invalid-kustomization-paths --enable-helm
flux-local diff ks --path k3s/clusters/homelab --skip-invalid-kustomization-paths --branch-orig origin/master
flux-local diff hr --path k3s/clusters/homelab --all-namespaces --skip-invalid-kustomization-paths --branch-orig origin/master
k3s/infrastructure/configs/monitoring/tests/run-promtool-tests.sh
```

`run-promtool-tests.sh` extracts each `prometheusrule-*.yaml` body into a temp
dir and runs `promtool check rules` plus every `tests/*.test.yaml`. The
`QbittorrentNoDHTNodes` rule is covered by
`k3s/infrastructure/configs/monitoring/tests/apps-rules.test.yaml`.

## Step 5: after merge / rollout

Flux applies `apps` from `master`; there is no imperative deploy.

```bash
KUBECONFIG=~/.kube/k3s-testbed.yaml kubectl rollout status -n qbittorrent deploy/qbittorrent
KUBECONFIG=~/.kube/k3s-testbed.yaml kubectl rollout status -n sabnzbd deploy/sabnzbd

# Show the applied list
KUBECONFIG=~/.kube/k3s-testbed.yaml kubectl get pod -n qbittorrent -l app=qbittorrent \
  -o jsonpath='{range .items[0].spec.initContainers[*]}{.name}{"\\n"}{range .env[*]}{.name}{"="}{.value}{"\\n"}{end}{end}' |
  grep SERVER_HOSTNAMES
```

### qbittorrent

Repeat a pod restart several times and confirm each one lands on a working
server with no manual action:

```bash
for i in 1 2 3 4 5 6; do
  KUBECONFIG=~/.kube/k3s-testbed.yaml kubectl delete pod -n qbittorrent -l app=qbittorrent --wait=true
  KUBECONFIG=~/.kube/k3s-testbed.yaml kubectl rollout status -n qbittorrent deploy/qbittorrent
  KUBECONFIG=~/.kube/k3s-testbed.yaml kubectl logs -n qbittorrent deploy/qbittorrent -c gluetun |
    grep -m1 '\[wireguard\] Connecting to'
  KUBECONFIG=~/.kube/k3s-testbed.yaml kubectl exec -n qbittorrent deploy/qbittorrent -c dht-watchdog -- \
    wget -qO- http://127.0.0.1:8080/api/v2/transfer/info
done
```

Expected: `dht_nodes` becomes > 0 within a few minutes on every restart, and
`dht-watchdog` logs show no `restarting qBittorrent` line. Also check the
exporter value:

```bash
KUBECONFIG=~/.kube/k3s-testbed.yaml kubectl exec -n qbittorrent deploy/qbittorrent -c dht-watchdog -- \
  wget -qO- http://127.0.0.1:9090/metrics | grep '^qbittorrent_dht_nodes'
```

Test a tunnel reconnect / VPN cycle on the live pod (it should recover with no
manual action):

```bash
KUBECONFIG=~/.kube/k3s-testbed.yaml kubectl exec -n qbittorrent deploy/qbittorrent -c gluetun -- \
  wget -qO- -T 10 --method=PUT --header='Content-Type: application/json' \
  --body-data='{"status":"stopped"}' http://127.0.0.1:8000/v1/vpn/status
sleep 5
KUBECONFIG=~/.kube/k3s-testbed.yaml kubectl exec -n qbittorrent deploy/qbittorrent -c gluetun -- \
  wget -qO- -T 10 --method=PUT --header='Content-Type: application/json' \
  --body-data='{"status":"running"}' http://127.0.0.1:8000/v1/vpn/status
```

If `dht_nodes` was 0, `dht-watchdog` restarts qBittorrent after 5 checks of 60s
and DHT recovers. To confirm an actual download works, add a small legal torrent
to qBittorrent (save path under `/data/torrents/`), wait for downloaded bytes
and `state=downloading`, then remove it.

### sabnzbd

```bash
KUBECONFIG=~/.kube/k3s-testbed.yaml kubectl exec -n sabnzbd deploy/sabnzbd -c gluetun -- \
  wget -qO- http://127.0.0.1:8000/v1/publicip/ip
KUBECONFIG=~/.kube/k3s-testbed.yaml kubectl logs -n sabnzbd deploy/sabnzbd -c gluetun |
  grep -m1 '\[wireguard\] Connecting to'
```

Restart the sabnzbd pod a few times, confirm gluetun connects to a listed server
and a small NZB completes without manual intervention.

## Alert: `QbittorrentNoDHTNodes`

In `k3s/infrastructure/configs/monitoring/prometheusrule-apps.yaml`, group
`vpn.rules`:

```promql
(qbittorrent_dht_nodes == 0) and on(server) (qbittorrent_up == 1)
```

- `for: 30m`, `severity: warning`.
- 30m is chosen because `dht-watchdog` retries every 5 checks of 60s with a 10m
  cooldown, so 30m of zeros means the watchdog could not recover it.
- The `on(server)` match is required because `qbittorrent_up` also has a
  `version` label; a plain `and` would never match.
- Missing metrics (exporter down) are covered by `AppDown` in the same file.
- The ServiceMonitor scrape interval is 4m, so the alert fires about 30-34m
  after `dht_nodes` drops to 0.

To check the rule is loaded in Prometheus after rollout:

```bash
KUBECONFIG=~/.kube/k3s-testbed.yaml kubectl port-forward -n monitoring \
  svc/prometheus-kube-prometheus-prometheus 9090:9090 &
curl -s http://127.0.0.1:9090/api/v1/rules |
  jq '.data.groups[].rules[] | select(.name=="QbittorrentNoDHTNodes")'
```

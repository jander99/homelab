#!/usr/bin/env bash
# Verify one NordVPN server hostname before adding it to SERVER_HOSTNAMES in
# k3s/applications/qbittorrent/deployment.yaml or
# k3s/applications/sabnzbd/deployment.yaml.
#
# Creates an ephemeral pod (gluetun + python probe) in the given namespace,
# mounting the namespace's gluetun-config PVC read-only (so it uses the same
# servers data as the live deployment) and pinned to the candidate hostname.
# The pod has UPDATER_PERIOD=0 and cannot write to the PVC. Then for each cycle:
#   1. waits for GET /v1/vpn/status to report "running"
#   2. prints the WireGuard endpoint from gluetun's logs and the public IP info
#      from GET /v1/publicip/ip
#   3. qbittorrent profile: BitTorrent DHT ping to the public bootstrap nodes
#   4. sabnzbd profile: TLS connect to the Usenet server + a timed download
#   5. cycles the VPN (PUT /v1/vpn/status stopped -> running) for the next cycle
#
# The pod is always deleted on exit. Nothing is changed in the live deployment.
#
# Usage:
#   scripts/gluetun/verify-server.sh <hostname>
#       [--profile qbittorrent|sabnzbd|both]   (default: both)
#       [--cycles N]                           (default: 3)
#       [--namespace NS]                       (default: qbittorrent)
#       [--min-mbps N]                         (default: 0, sabnzbd profile only)
#
# Exit code 0 only if every cycle passed.
#
# See docs/runbooks/refresh-gluetun-servers.md for the full procedure.

set -euo pipefail

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
KUBECONFIG=${KUBECONFIG:-$HOME/.kube/k3s-testbed.yaml}
export KUBECONFIG

hostname=${1:-}
if [[ -z "$hostname" ]]; then
  echo "usage: $0 <hostname> [--profile qbittorrent|sabnzbd|both] [--cycles N] [--namespace NS] [--min-mbps N]" >&2
  exit 2
fi
shift

profile=both
cycles=3
namespace=qbittorrent
min_mbps=0

while (($# > 0)); do
  case "$1" in
    --profile) profile=$2; shift 2 ;;
    --cycles) cycles=$2; shift 2 ;;
    --namespace) namespace=$2; shift 2 ;;
    --min-mbps) min_mbps=$2; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

case "$profile" in
  qbittorrent|sabnzbd|both) ;;
  *) echo "invalid --profile: $profile" >&2; exit 2 ;;
esac

USENET_HOST=${USENET_HOST:-news-us.usenetserver.com}
USENET_PORT=${USENET_PORT:-563}
DOWNLOAD_URL=${DOWNLOAD_URL:-https://proof.ovh.net/files/100Mb.dat}
DOWNLOAD_BYTES=${DOWNLOAD_BYTES:-50000000}

# Use the same gluetun image the deployment uses so Renovate bumps stay in sync.
GLUETUN_IMAGE=${GLUETUN_IMAGE:-}
if [[ -z "$GLUETUN_IMAGE" ]]; then
  deployment_file="$script_dir/../../k3s/applications/$namespace/deployment.yaml"
  if [[ -f "$deployment_file" ]]; then
    GLUETUN_IMAGE=$(grep -m1 -E '^[[:space:]]*image: qmcgaw/gluetun' "$deployment_file" | awk '{print $2}' || true)
  fi
  GLUETUN_IMAGE=${GLUETUN_IMAGE:-qmcgaw/gluetun:v3.41.4}
fi

safe_name=$(printf '%s' "$hostname" | tr '[:upper:].' '[:lower:]-' | tr -cd 'a-z0-9-')
pod="gluetun-verify-${safe_name:0:30}-$RANDOM"

cleanup() {
  kubectl delete pod "$pod" -n "$namespace" --ignore-not-found --grace-period=1 --wait=false >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "Creating verification pod $namespace/$pod for $hostname (gluetun image: $GLUETUN_IMAGE)"
kubectl apply -n "$namespace" -f - <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: ${pod}
  namespace: ${namespace}
  labels:
    app.kubernetes.io/name: gluetun-verify
spec:
  restartPolicy: Never
  automountServiceAccountToken: false
  volumes:
    - name: tun-device
      hostPath:
        path: /dev/net/tun
        type: CharDevice
    - name: gluetun-config
      persistentVolumeClaim:
        claimName: gluetun-config
        readOnly: true
  containers:
    - name: gluetun
      image: ${GLUETUN_IMAGE}
      imagePullPolicy: IfNotPresent
      securityContext:
        capabilities:
          add:
            - NET_ADMIN
      env:
        - name: VPN_SERVICE_PROVIDER
          value: "nordvpn"
        - name: VPN_TYPE
          value: "wireguard"
        - name: WIREGUARD_PRIVATE_KEY
          valueFrom:
            secretKeyRef:
              name: nordvpn-credentials
              key: wireguard-private-key
        - name: WIREGUARD_ADDRESSES
          value: "10.5.0.2/32"
        - name: SERVER_COUNTRIES
          value: "United States"
        - name: SERVER_CATEGORIES
          value: "P2P"
        - name: SERVER_HOSTNAMES
          value: "${hostname}"
        - name: HEALTH_SERVER_ADDRESS
          value: "0.0.0.0:9999"
        - name: HTTP_CONTROL_SERVER_ADDRESS
          value: "0.0.0.0:8000"
        - name: FIREWALL_INPUT_PORTS
          value: "8080,6881,9090,9586,9999"
        - name: FIREWALL_OUTBOUND_SUBNETS
          value: "10.42.0.0/16,10.43.0.0/16,192.168.1.0/24"
        - name: DNS_KEEP_NAMESERVER
          value: "on"
        - name: DOT
          value: "off"
        - name: TZ
          value: "America/New_York"
        - name: UPDATER_PERIOD
          value: "0"
      volumeMounts:
        - name: tun-device
          mountPath: /dev/net/tun
        - name: gluetun-config
          mountPath: /gluetun
          readOnly: true
      resources:
        requests:
          cpu: 100m
          memory: 128Mi
        limits:
          cpu: 500m
          memory: 256Mi
    - name: probe
      image: python:3.12-alpine
      imagePullPolicy: IfNotPresent
      command: ["sleep", "3600"]
      resources:
        requests:
          cpu: 10m
          memory: 16Mi
        limits:
          cpu: 200m
          memory: 128Mi
EOF

vpn_status() {
  kubectl exec -n "$namespace" "$pod" -c gluetun -- \
    wget -qO- -T 5 http://127.0.0.1:8000/v1/vpn/status 2>/dev/null || true
}

wait_vpn_status() {
  local wanted=$1 timeout=$2 start=$SECONDS
  while ((SECONDS - start < timeout)); do
    if [[ "$(vpn_status)" == *"\"$wanted\""* ]]; then
      return 0
    fi
    sleep 2
  done
  return 1
}

set_vpn_status() {
  local status=$1
  kubectl exec -n "$namespace" "$pod" -c gluetun -- \
    wget -qO- -T 10 --method=PUT --header='Content-Type: application/json' \
    --body-data="{\"status\":\"$status\"}" \
    http://127.0.0.1:8000/v1/vpn/status >/dev/null
}

public_ip() {
  kubectl exec -n "$namespace" "$pod" -c gluetun -- \
    wget -qO- -T 10 http://127.0.0.1:8000/v1/publicip/ip 2>/dev/null | tr -d '\n' || true
}

wait_public_ip() {
  local timeout=$1 start=$SECONDS out=''
  while ((SECONDS - start < timeout)); do
    out=$(public_ip)
    if [[ -n "$out" && "$out" != *'"public_ip":""'* ]]; then
      printf '%s\n' "$out"
      return 0
    fi
    sleep 2
  done
  printf '%s\n' "${out:-<none>}"
  return 1
}

wireguard_endpoint() {
  kubectl logs -n "$namespace" "$pod" -c gluetun 2>/dev/null |
    grep '\[wireguard\] Connecting to' | tail -1 || true
}

check_dht() {
  kubectl exec -i -n "$namespace" "$pod" -c probe -- python3 - <"$script_dir/dht_ping.py"
}

check_sabnzbd() {
  kubectl exec -i -n "$namespace" "$pod" -c probe -- \
    python3 - "$USENET_HOST" "$USENET_PORT" "$DOWNLOAD_URL" "$DOWNLOAD_BYTES" "$min_mbps" <<'PY'
import socket
import ssl
import sys
import time
import urllib.request

host, port = sys.argv[1], int(sys.argv[2])
url, download_bytes, min_mbps = sys.argv[3], int(sys.argv[4]), float(sys.argv[5])

try:
    ctx = ssl.create_default_context()
    with socket.create_connection((host, port), timeout=15) as raw:
        with ctx.wrap_socket(raw, server_hostname=host) as tls:
            print(f"TLS ok: {host}:{port} {tls.version()} {tls.cipher()[0]}")
except Exception as exc:  # noqa: BLE001
    print(f"TLS failed: {host}:{port}: {exc}")
    sys.exit(1)

start = time.monotonic()
total = 0
try:
    with urllib.request.urlopen(url, timeout=60) as resp:
        while total < download_bytes:
            chunk = resp.read(min(1 << 20, download_bytes - total))
            if not chunk:
                break
            total += len(chunk)
except Exception as exc:  # noqa: BLE001
    print(f"download failed: {url}: {exc}")
    sys.exit(1)
elapsed = time.monotonic() - start
mbps = (total / (1024 * 1024)) / elapsed if elapsed > 0 else 0.0
print(f"download: {total / (1024 * 1024):.1f} MiB in {elapsed:.1f}s = {mbps:.1f} MiB/s")
if mbps < min_mbps:
    print(f"FAIL: {mbps:.1f} MiB/s is below --min-mbps {min_mbps}")
    sys.exit(1)
PY
}

# Wait for both containers to be running.
for _ in $(seq 1 90); do
  phase=$(kubectl get pod "$pod" -n "$namespace" -o jsonpath='{.status.phase}' 2>/dev/null || true)
  if [[ "$phase" == "Running" ]]; then
    break
  fi
  if [[ "$phase" == "Failed" ]]; then
    echo "FAIL: verification pod failed"
    kubectl describe pod "$pod" -n "$namespace" | tail -30
    exit 1
  fi
  sleep 2
done

overall=0
for cycle in $(seq 1 "$cycles"); do
  echo "=== $hostname cycle $cycle/$cycles ==="
  if ! wait_vpn_status running 180; then
    echo "FAIL: VPN did not reach 'running'"
    kubectl logs -n "$namespace" "$pod" -c gluetun 2>/dev/null | grep -v '\[http server\]' | tail -30 || true
    overall=1
    break
  fi
  echo "server: $(wireguard_endpoint)"
  echo "public ip: $(wait_public_ip 60 || true)"
  case "$profile" in
    qbittorrent) check_dht || overall=1 ;;
    sabnzbd) check_sabnzbd || overall=1 ;;
    both)
      check_dht || overall=1
      check_sabnzbd || overall=1
      ;;
  esac
  if ((cycle < cycles)); then
    echo "cycling VPN (stopped -> running)..."
    if ! set_vpn_status stopped || ! wait_vpn_status stopped 60; then
      echo "FAIL: could not stop VPN"
      overall=1
      break
    fi
    sleep 3
    if ! set_vpn_status running; then
      echo "FAIL: could not start VPN"
      overall=1
      break
    fi
  fi
done

if ((overall == 0)); then
  echo "PASS: $hostname ($profile, $cycles cycles)"
else
  echo "FAIL: $hostname ($profile)"
fi
exit "$overall"

# PROJECT KNOWLEDGE BASE

**Updated:** 2026-06-07 · **Branch:** master

## OVERVIEW

Single repo, two production stacks:

- **Docker** — 9 services on a Synology NAS (macvlan networking): media automation, monitoring, networking, utilities. Operational; not migrating.
- **K3s** — single-node testbed (192.168.1.128, SQLite datastore), managed by **Flux CD v2** rooted at `k3s/clusters/homelab/`. Target is 3-node HA on Dell Optiplexes (.40/.41/.42) with embedded etcd; hardware acquired, not yet provisioned.

Flux-managed layers:

```
platform  →  infra-controllers  →  infra-configs  →  apps
(namespaces)  (CRD-bearing HelmReleases)  (configs that need those CRDs)  (workloads)
```

- **platform/namespaces/**: authentik, cert-manager, external-dns, flux-system, gatus, goldilocks, headlamp, kopiur-system, media, monitoring, pihole, portainer, qbittorrent, sabnzbd, sense-exporter, tailscale, tdarr, telemetry, unpoller, claude-mem
- **infra-controllers/**: alloy, cert-manager, csi-driver-smb, dcgm-exporter, external-dns, flux2, goldilocks, kopiur, loki, longhorn, metallb, node-feature-discovery, nvidia-device-plugin, opentelemetry-collector, snapshot-controller, system-upgrade-controller, tailscale-operator, tempo
- **infra-configs/**: authentik, cert-manager ClusterIssuers, coredns, kopiur + kopiur-policies (separate Kustomization, `dependsOn: infra-configs`), longhorn-storageclasses, metallb IPAddressPool/L2Advertisement, kube-prometheus-stack + Grafana datasources (`configs/monitoring/`), smb-storage, snapshot-storage, system-upgrade-controller Plan, tailscale (subnet-router `Connector`)
- **apps/**: authentik, gatus, headlamp, monitoring, pihole, portainer, prowlarr, qbittorrent, radarr, recyclarr, sabnzbd, sense-exporter, sonarr, tdarr, unpoller, claude-mem

**k3s upgrades are in-cluster, not Ansible.** system-upgrade-controller applies `k3s/infrastructure/configs/system-upgrade-controller/plan.yaml`. Renovate bumps the Plan `version` (and the Ansible pin) in one PR; after merge the controller upgrades the node during the Sunday 04:00–05:00 UTC window. Ansible is for bootstrap only. Check with `kubectl get plans.upgrade.cattle.io -A`.

**Remote access is Tailscale.** The Kubernetes operator (`infra-controllers/tailscale-operator/`) runs a `Connector` (`infra-configs/tailscale/connector.yaml`) that advertises `192.168.1.0/24` to the tailnet, so remote clients (laptop, iPhone) reach LAN services. The laptop must run `tailscale set --accept-routes`; the iPhone needs "Use Tailscale subnets". Tailnet settings live **outside this repo** — see `k3s/infrastructure/AGENTS.md` (tailscale-operator) for the ACL, OAuth, and DNS prerequisites. Pi-hole DNS is set as the global nameserver tailnet-wide (see Notes).

Subdirectory deep-dives: `docker/AGENTS.md`, `docker/media/AGENTS.md`, `docker/prometheus/AGENTS.md`, `k3s/AGENTS.md`, `k3s/infrastructure/AGENTS.md`, `k3s/bootstrap/ansible/AGENTS.md`, `applications/cdk8s/AGENTS.md`. This file is the entry point only.

## DIRECTORY OWNERSHIP

| Path | What lives there | Pointer |
|------|-----------------|---------|
| `docker/<svc>/<svc>-compose.yml` | Compose for one Docker service (one file per service) | `docker/AGENTS.md` |
| `docker/prometheus/etc/{prometheus,alerts}.yml` | Prometheus scrape targets + alerts | `docker/prometheus/AGENTS.md` |
| `docker/scripts/network-setup.sh` | Creates the macvlan network (bridge is created by compose) | — |
| `k3s/bootstrap/ansible/` | Single-node K3s server role; `provision-nodes` + `bootstrap-k3s` | `k3s/bootstrap/ansible/AGENTS.md` |
| `k3s/clusters/homelab/` | Flux Kustomization root (5 Kustomizations + flux-system/) | `k3s/AGENTS.md` |
| `k3s/platform/namespaces/` | All namespaces (do not put namespaces in `configs/`) | — |
| `k3s/infrastructure/controllers/<name>/` | One chart per dir: `helmrelease.yaml` + `helmrepository.yaml` + `kustomization.yaml` | `k3s/infrastructure/AGENTS.md` |
| `k3s/infrastructure/configs/` | ClusterIssuers, IPAddressPools, kube-prometheus-stack, Grafana datasources | same |
| `k3s/applications/<name>/` | Per-app workload manifests (consumed by Flux `apps` Kustomization) | — |
| `applications/cdk8s/` | CDK8s TypeScript stub (HelloChart only). Nx workspace initialized, `synth` target configured. `dist/` is gitignored; promotion to `k3s/applications/` is not yet designed. | `applications/cdk8s/AGENTS.md` |
| `.sops.yaml` | SOPS age rules — `k3s/.*\.sops\.yaml$` is encrypted under the homelab age key | `k3s/AGENTS.md` for the key fingerprint |
| `docs/media-stack-integration-guide.md` | Long-form media-stack reference (12.9K) | — |

## CI / VALIDATION

`flux-validate.yaml` runs on every PR touching `k3s/**`, `applications/cdk8s/**`, or workflow files. Pipeline:

1. `yamllint -c .yamllint.yaml` on `k3s/applications/`, `k3s/infrastructure/`, `k3s/platform/`, `k3s/clusters/homelab/`, `.github/workflows/` (NOT on `docker/**` — pre-existing trailing-space issues are tracked separately)
2. `flux-local test --path k3s/clusters/homelab --enable-helm` (builds every Kustomization and renders every HelmRelease with its values; `postRenderers` are not applied)
3. `flux-local diff ks` + `flux-local diff hr --all-namespaces` against `origin/master` (post-comments on PR). `diff ks` shows Kustomization output (HelmRelease values, ConfigMaps); `diff hr` additionally runs `helm template` for every HelmRelease whose inputs changed and diffs the rendered cluster objects. `--all-namespaces` is required on `diff hr` or releases outside `flux-system` are silently skipped.
4. `kubeconform` validates the fully rendered manifests (`flux-local build all --enable-helm`) against the Kubernetes schemas plus the `datreeio/CRDs-catalog` pinned to the `CRDS_CATALOG_REF` commit (bumped by hand). The kubeconform summary is also posted in the PR comment. Missing-schema policy: resources whose CRD is not in the catalog (currently the `kopiur.home-operations.com` SnapshotPolicy / SnapshotSchedule / ClusterRepository) are listed in the step summary but do not fail the job, because their API group is in `KUBECONFORM_MISSING_SCHEMA_GROUPS`; a missing schema in any other group (including built-in kinds, e.g. after a `KUBERNETES_VERSION` bump with no published schemas) fails the job, as do invalid manifests and schema fetch errors. Only the `cdk8s synth` step is still an `if: false` placeholder.

Tool versions (flux-local, kustomize, flux CLI, yamllint, kubeconform) are pinned in the `env:` block of `flux-validate.yaml`, maintained by Renovate, and setup-python uses 3.15. The `flux-local test` step sets `PYTEST_ADDOPTS` to silence the pytest-asyncio fixture-loop-scope deprecation warning. See "Local toolchain" under COMMANDS to keep your machine in sync.

Two supporting workflows guard the Renovate surface: `workflow-lint.yaml` runs `actionlint` and `zizmor` on workflow changes (Renovate edits action pins, so the workflows themselves need validation), and `dependency-review.yaml` runs GitHub's dependency review on `package.json` / `yarn.lock` changes. Actions are pinned to commit SHAs; Renovate maintains the pins via `pinDigests`.

`prometheus-rules.yaml` runs on PRs touching `k3s/infrastructure/configs/monitoring/**`: it installs a pinned Prometheus release (`PROMETHEUS_VERSION`, sha256 verified against the release's `sha256sums.txt`) and runs `k3s/infrastructure/configs/monitoring/tests/run-promtool-tests.sh` — `promtool check rules` on every `prometheusrule-*.yaml` (`.spec` extracted with yq) plus `promtool test rules` on every `tests/*.test.yaml`.

`.pre-commit-config.yaml` mirrors the yamllint rules at commit time so the same indentation / duplicate-key / trailing-space checks fire before push.

**.yamllint.yaml** disables `line-length`, `document-start`, `truthy`, `octal-values` (K8s/Helm YAML frequently trips them by design). Indentation (2 spaces, consistent) and `key-duplicates` are the headline rules. `*.sops.yaml` is excluded everywhere (base64 padding, intentional trailing whitespace).

Renovate upgrade PRs also get an AI review (`jander99/ai-review-action`): the reviewer prompt is `.ai-review/renovate-upgrade.md` and the repo's upgrade invariants are `.ai-review/policy.md`. Update both when an invariant moves (CRD-bearing chart, never-automerge list, chart-version-vs-appVersion quirk).

## CONVENTIONS

**Docker** (`docker/AGENTS.md` for the full list):
- Compose files named `<service>-compose.yml`, never `docker-compose.yml`. Exception: `docker/sense-exporter/sense-exporter.yml`.
- External networks only; both `homelab_physical_network` (macvlan) and `homelab_bridge_network` (bridge) are referenced as `external:`. Run `docker/scripts/network-setup.sh` once on a fresh host.
- LinuxServer.io containers: `PUID=1027`, `PGID=100`, `TZ=America/New_York`. Persistent data on `/volume1/data/<service>` and `/volume1/config/<service>`.
- Secrets via `${VAR}` referencing `.env` (gitignored by `**/*.env`).

**K3s** (`k3s/AGENTS.md` for the full list):
- Flux layering is load-bearing: `infra-configs` `dependsOn: [infra-controllers]`. Do not add a new chart that introduces CRDs without also adding the configs Kustomization entry in the right order.
- Namespaces go in `k3s/platform/namespaces/`, never in `k3s/infrastructure/configs/`.
- SOPS-encrypted secrets end in `.sops.yaml`. Encrypt with `sops` CLI; the age private key is at `~/.kube/k3s-homelab-age.agekey` (also deployed as `flux-system/sops-age` Secret in-cluster).

## ANTI-PATTERNS (THIS PROJECT)

- Do not name a compose file `docker-compose.yml` — breaks the convention other tooling (Renovate, scripts) assumes.
- Do not hand-edit `docker/prometheus/snmp_exporter/snmp.yml` — auto-generated; banner says so.
- Do not "fix" the typo `WATHCTOWER_REVIVE_STOPPED` in the watchtower compose — leaving it as-is is intentional.
- Do not enable `kubeScheduler` / `kubeControllerManager` / `kubeProxy` scrapers in kube-prometheus-stack — K3s binds them to 127.0.0.1; they always fail to scrape. `kubeEtcd` IS enabled: the cluster runs embedded etcd and the `k3s-server` role sets `etcd-expose-metrics: true` (:2381 on the node IP). Run the playbook before merging changes that scrape it, or `etcd*` alerts fire on `up==0`.
- Do not treat `k3s/k3s.md` as current state — it describes the target, not reality. `k3s/AGENTS.md` and sub-AGENTS.md files are the verified-now sources.
- Do not add real workloads to `applications/cdk8s/src/main.ts` until the `dist/` → `k3s/applications/` promotion workflow is designed and documented.
- Do not force-push to a merged branch. Once a PR is merged, the next fix goes on a **new** branch off current master with a new PR. Editing the merged PR's body is pointless.
- Do not skip the existing branch / worktree / PR workflow (see `.claude/AGENTS.md` and the user-supplied system instructions at session start).

## VERIFICATION GOTCHAS (hard-earned)

The repo's CI validates **structure**, not **semantics**. Recent failure mode:

- `yamllint` and `flux-local diff` will pass on a syntactically valid Helm release that the running chart binary refuses to start. The OTel collector bring-up in #190-#196 took seven PRs because the actual config-schema validation lives inside the running `otelcol-k8s` binary at startup, and there was no CI step that exercised it. The chart preset, the k8s_cluster receiver's `distribution` default, the kubeletstats receiver's `node:` requirement, the `k8snode` (not `k8s_api`) detector name — all rejected by the binary, none of them caught by yamllint or kustomize build.

Rules of thumb for any chart that ships its own config schema (OTel, Prometheus, Grafana dashboards, etc.):

1. **Read the source at the exact git tag the chart uses**, not the README on `main`. README-on-main described a future detector rename that didn't exist in `v0.151.0` (the binary actually running).
2. **Chart version ≠ image tag.** OTel chart `v0.155.0` ships `appVersion: 0.151.0`; pulling `:0.155.0` fails. Pin the image tag explicitly when the chart version and appVersion diverge.
3. **Use the chart's presets as the default, not the fallback.** OTel's `presets.clusterMetrics` / `hostMetrics` / `kubeletMetrics` / `resourceDetection` exist precisely because hand-rolling the same config (ClusterRole, host mounts, leader election) is where bugs creep in. Extend the preset; don't duplicate it.
4. **The right validation step that is missing today:** render the chart with `helm template`, then run the resulting ConfigMap through the real binary's `validate` command (`otelcol-k8s validate --config=...`). Add this as a CI step before adding another chart with custom config.

## COMMANDS

```bash
# Docker stack (one-time + per service)
./docker/scripts/network-setup.sh
cd docker/<service>/ && docker-compose -f <service>-compose.yml up -d

# K3s cluster bootstrap (run on Ansible controller)
cd k3s/bootstrap/ansible/
ansible-playbook -i inventory/hosts.yml playbooks/provision-nodes.yml
ansible-playbook -i inventory/hosts.yml playbooks/bootstrap-k3s.yml
ansible-playbook -i inventory/hosts.yml playbooks/bootstrap-flux.yml

# CDK8s synth
yarn nx run cdk8s:synth

# Local toolchain (user-level, no sudo; versions match the env block in
# .github/workflows/flux-validate.yaml, which Renovate bumps - re-sync after a bump)
uv tool install --force flux-local==8.4.0      # needs Python >= 3.13
brew install yamllint helm                      # yamllint 1.38.0 (pinned in CI); helm is not pinned in CI
# Binaries go in ~/.local/bin; verify each tarball against the release checksums file:
#   flux v2.10.2 (fluxcd/flux2), kustomize v5.8.3 (kubernetes-sigs/kustomize),
#   kubeconform v0.8.0 (yannh/kubeconform), actionlint v1.7.12 (rhysd/actionlint),
#   promtool from prometheus v3.17.0 (prometheus/prometheus)
export PYTEST_ADDOPTS="-o asyncio_default_fixture_loop_scope=function"  # silences the pytest-asyncio warning, as CI does

# Lint + validate (matches CI)
yamllint -c .yamllint.yaml k3s/applications k3s/infrastructure k3s/platform k3s/clusters/homelab .github/workflows
flux-local test --path k3s/clusters/homelab --skip-invalid-kustomization-paths --enable-helm
flux-local diff ks --path k3s/clusters/homelab --skip-invalid-kustomization-paths --branch-orig origin/master
flux-local diff hr --path k3s/clusters/homelab --all-namespaces --skip-invalid-kustomization-paths --branch-orig origin/master
flux-local build all k3s/clusters/homelab --enable-helm --skip-invalid-kustomization-paths --skip-secrets --output-file /tmp/rendered.yaml

# SOPS
sops k3s/infrastructure/configs/<file>.sops.yaml     # edit
sops -e -i k3s/infrastructure/configs/<file>.sops.yaml  # encrypt in place

# Cluster inspection (testbed)
KUBECONFIG=~/.kube/k3s-testbed.yaml kubectl get hr,pods -A
```

## NOTES

- **Testbed kubeconfig**: `~/.kube/k3s-testbed.yaml` (fetched by `bootstrap-k3s.yml`). The K3s API is reachable from the LAN.
- **Grafana**: https://grafana.homelab.properties — credentials in BitWarden; SOPS secret at `k3s/infrastructure/configs/monitoring/grafana-secret.sops.yaml`.
- **Tailscale DNS**: global nameservers are `192.168.1.2` (Docker Pi-hole, first) and `192.168.1.201` (K3s Pi-hole, `pihole-dns` LoadBalancer, backup) with *Override DNS servers* on. Tailscale does not guarantee nameserver order, so both Pi-holes must serve identical blocklists and local records; sync is manual today (#487). `pihole.homelab.properties` resolves to the Traefik ingress `192.168.1.200` (web UI only, not a DNS server). If the subnet router or both Pi-holes are down, tailnet devices lose DNS — turn Override off in the Tailscale admin DNS page to fall back.
- **Watchtower metrics** require `Bearer` token auth at `/v1/metrics` (every other exporter uses plain `/metrics`). Sense and Netgear CM1000 exporters use `/` as the metrics path. Pi-hole DNS chain: pihole → `cloudflared:172.20.1.1:5053` (DoH to 1.1.1.1).
- **`.worktrees/`, `.sisyphus/`, `.omo/`, `.claude/`, `.agents/`** are local tooling state (gitignored) and not authoritative. Don't read project structure from there.
- **Worktrees** go in `../homelab-<branch-suffix>` (siblings of the main repo, per the user-supplied session-start instructions). Use `git worktree list` to audit before starting new work.

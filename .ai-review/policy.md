# Homelab upgrade policy

Repo knowledge an AI reviewer needs for a Renovate upgrade PR in `jander99/homelab`.
Verified against the tree when written; re-check when the structure moves.

## Deployment model

- Flux CD v2 reconciles `k3s/clusters/homelab/` from git. There is no imperative
  path: a merged PR is the deployment, and a revert is the rollback.
- Layer order (`dependsOn`, from `k3s/clusters/homelab/*.yaml`):
  `platform` (namespaces) -> `infra-controllers` (CRD-bearing charts) ->
  `infra-configs` (resources that need those CRDs) -> `apps`.
  `kopiur-policies` additionally depends on `infra-configs`.
- Consequence: a chart that adds or renames a CRD belongs in
  `infra-controllers`, and anything in `infra-configs` that uses the new version
  lands after it. A bump that changes a CRD surface must keep that ordering.

## Charts that carry CRDs

Explicit `crds: CreateReplace` or `installCRDs: true` (grep-verified):
cert-manager, flux2, goldilocks, kopiur, node-feature-discovery,
snapshot-controller, tailscale-operator, and kube-prometheus-stack
(`k3s/infrastructure/configs/monitoring/helmrelease.yaml`, which bundles the
prometheus-operator CRDs). `system-upgrade-controller` vendors its Plan CRD as
raw YAML (`k3s/infrastructure/controllers/system-upgrade-controller/crd.yaml`).
A CRD version bump needs the CRDs applied before the controller rolls, and a
removed or renamed served version can orphan existing objects.

## Chart version is not image version

- OTel collector: chart `0.185.0`, image tag pinned to `0.167.0`. Root
  `AGENTS.md` records that chart `v0.155.0` shipped `appVersion: 0.151.0`, so
  pulling the chart version as an image tag fails.
- Alloy: chart `1.17.0`, image pinned `v1.18.1`.
- Loki: chart `22.1.1`; the chart's `appVersion` decides which Loki image
  runs. Never assume chart version and binary version move together.
- A one-line chart bump can therefore change the running binary, its config
  schema and its CLI flags.

## Config that changes semantics silently

- Grafana datasources:
  `k3s/infrastructure/configs/monitoring/grafanadatasource-*.yaml` (ConfigMaps
  read by the Grafana sidecar; URL, `X-Scope-OrgID`, serviceMap UIDs).
- OTel collector and Alloy configs live inside their HelmRelease `values`. The
  OTel binary validates its own config at startup (AGENTS.md "VERIFICATION
  GOTCHAS"); a chart bump can invalidate a config that CI happily renders.
- Pi-hole (`k3s/applications/pihole/helmrelease.yaml`): DNS LoadBalancer IP
  `192.168.1.201`, `podDnsConfig` nameservers, `FTLCONF_dns_listeningMode`, and a
  `postRenderers` patch.
- Tailscale operator (`k3s/infrastructure/configs/tailscale/connector.yaml`):
  advertised subnet `192.168.1.0/24` and exit node. Changing them cuts remote
  access to the whole homelab.
- kube-prometheus-stack values: Prometheus retention and size cap, plus the
  `kubeEtcd` / `kubeScheduler` / `kubeControllerManager` / `kubeProxy` scrape
  switches. Do not enable the last three: K3s binds them to 127.0.0.1.

A chart with a `values.schema.json` rejects unknown keys (loud); one without it
ignores them, so the setting silently stops applying - the harder failure.

## postRenderers are invisible to CI

`flux-local test` and `helm template` do not apply `postRenderers` (AGENTS.md
and the flux-validate workflow both say so). pihole, portainer, dcgm-exporter
and flux2 use them. A chart bump that renames the patched kind, workload or
container turns the patch into a silent no-op that no CI step catches.

## Never auto-merge

From `renovate.json`:

- `k3s-io/k3s` (group `k3s`, `automerge: false`): bumps
  `k3s/infrastructure/configs/system-upgrade-controller/plan.yaml` and
  `k3s_version` in `k3s/bootstrap/ansible/inventory/group_vars/all.yml` together.
  Merging makes system-upgrade-controller replace the node's k3s binary in the
  next Sunday 04:00-05:00 UTC window. Ansible is bootstrap only.
- Group `ansible` (`ansible-core`, `ansible-lint`, `community.general`,
  `ansible.posix`; `automerge: false`).
- `docker/**` is in `ignorePaths`: that is the Synology Docker stack, not
  deployed by Flux.
- Group `npm-dependencies` (`package.json` / `yarn.lock`): not auto-merged today
  (no automerge rule); keep excluded when #571 enables automerge.

Everything else arrives as `k3s-workloads` (one branch per k3s folder) or
`github-actions`.

## Major bumps have bitten before

Verified in history: Loki chart v20 needed a values fix (#476) and
kube-prometheus-stack v92 left the Grafana sidecar OOMKilled (#455). A clean
render is not proof a major is safe.

## What CI proves, and what it does not

`flux-validate` runs yamllint and `flux-local test`/`diff`: the manifests build
and the charts render with these values. It does not run kubeconform (#566), a
server-side dry-run (#567), per-chart config validators (#568), or values-drift
detection (#569). Semantic safety is the gap this review fills.

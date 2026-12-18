# K3S DIRECTORY
**Generated:** 2026-05-06  
## OVERVIEW
**K3s bootstrap is implemented; Flux CD v2 GitOps is active with real infrastructure and applications deployed to the testbed node.** Ansible provisions OS and installs K3s single-node. Flux manages: cert-manager + metallb (controllers), kube-prometheus-stack + pihole (configs/apps), and headlamp (application). CDK8s/Nx workspace is initialized but contains only a stub chart; manifest promotion workflow is not yet designed.

## WHAT EXISTS
```
k3s/
├── k3s.md                    # Architecture docs: Flux graph, CDK8s/Nx blueprint, networking
├── BOOTSTRAP.md              # Step-by-step bootstrap guide
├── bootstrap/ansible/        # ✓ Implemented — see bootstrap/ansible/AGENTS.md
├── clusters/homelab/         # ✓ Flux Kustomization manifests committed
│   ├── flux-system/            # gotk-components, gotk-sync, kustomization.yaml
│   └── *.yaml                  # 5x Kustomization CRs (platform → infra-controllers → infra-configs → apps)
├── platform/                 # ✓ kustomization.yaml + namespaces/ (cert-manager, headlamp, monitoring, pihole)
├── infrastructure/
│   ├── controllers/            # ✓ cert-manager + metallb HelmReleases — see infrastructure/AGENTS.md
│   └── configs/                # ✓ ClusterIssuers + IPAddressPool + SOPS secrets + kube-prometheus-stack
└── applications/             # ✓ headlamp + pihole HelmReleases deployed

> Last verified: 2026-05-06

## LAYER STATUS
| Component | Location | Status |
|-----------|----------|---------|
| Ansible playbooks | `k3s/bootstrap/ansible/` | ✓ provision-nodes + bootstrap-k3s runnable |
| Flux cluster root | `k3s/clusters/homelab/` | ✓ Kustomizations committed (Flux v2.3.0) |
| Platform manifests | `k3s/platform/` | ✓ Namespace manifests (cert-manager, headlamp, monitoring, pihole) |
| Infrastructure manifests | `k3s/infrastructure/` | ✓ Implemented — cert-manager + metallb controllers + configs |
| Monitoring stack | `k3s/infrastructure/configs/monitoring/` | ✓ kube-prometheus-stack@84.5.0; grafana/prometheus/alertmanager.homelab.properties |
| CDK8s TypeScript | `applications/cdk8s/src/` | ✓ HelloChart stub (creates hello-cdk8s namespace only) |
| Application manifests | `k3s/applications/` | ✓ Headlamp + pihole deployed via Flux |
| Nx orchestration | `nx.json`, `project.json` | ✓ Workspace initialized; synth target configured (Yarn 4.14.1) |
| SOPS secrets | `.sops.yaml` | ✓ Created (age key encryption) |

## TARGET CLUSTER
- **Nodes**: 3x Dell Optiplex at 192.168.1.40, 192.168.1.41, 192.168.1.42
- **Datastore**: embedded etcd after the HA rebuild
- **GitOps**: Flux CD v2 watching this repo (`master` branch) via `k3s/clusters/homelab/`
- **Authoring**: Nx + CDK8s render workload manifests into `k3s/applications/`
- **Ingress**: Traefik + cert-manager (Let's Encrypt)
- **Secrets**: SOPS + age key encryption
- **Storage**: keep manifests storage-class-light until a real CSI decision is made

## ANTI-PATTERNS
- **Do not treat `k3s.md` as current state** — it describes the target, not reality.
- **Do not describe CDK8s as unimplemented** — HelloChart stub exists at `applications/cdk8s/src/main.ts`. Nx workspace is initialized. What's missing is real workloads and the dist/ → k3s/applications/ promotion workflow.
- **Do not hardcode a speculative storage vendor into new planning docs unless the repo actually adopts one.**
- **Do not run `ansible-playbook` commands from `BOOTSTRAP.md`** without verifying nodes are provisioned.
- **Do not add namespaces inside `k3s/infrastructure/configs/`** — namespaces belong in `k3s/platform/namespaces/` (established pattern; all existing namespaces follow this).
## ROLLBACK
- **Upgrade failures roll back per HelmRelease**: a single central policy in `k3s/clusters/homelab/kustomization.yaml` injects `upgrade.remediation` (`retries: 3`, `strategy: rollback`, `remediateLastFailure: true`) into the `spec.patches` of the `apps`, `infra-configs` and `infra-controllers` Flux Kustomizations, and they run `wait: true`, so a broken upgrade keeps the Kustomization not-ready instead of letting dependents apply. `install.remediation` is deliberately not part of the policy.
- **Procedure**: `docs/runbooks/flux-rollback.md` (suspend → revert PR → resume → recover a stuck HelmRelease).
- **Alerting**: `FluxReconciliationFailed` in `k3s/infrastructure/configs/monitoring/prometheusrule-flux.yaml` reads `gotk_resource_info` from kube-state-metrics custom resource state (Flux 2.x removed `gotk_reconcile_condition`).
- **Rule tests**: `k3s/infrastructure/configs/monitoring/tests/run-promtool-tests.sh` extracts `.spec` from every `prometheusrule-*.yaml` with yq, runs `promtool check rules` on each and `promtool test rules` on every `tests/*.test.yaml`. `.github/workflows/prometheus-rules.yaml` runs it in CI with a checksum-verified, pinned Prometheus release (`PROMETHEUS_VERSION`, kept current by Renovate).
## NOTES
- `BOOTSTRAP.md` is the authoritative guide for standing up the cluster when ready.
- `k3s.md` contains the concrete repo blueprint, Flux kustomization graph, and Nx/CDK8s workflow.
- Current Docker services on Synology NAS are the live production environment — K3s migration is future work.
- **Testbed node** (i7-4770k) at 192.168.1.128 is the current active single-node cluster. Target architecture is 3x Dell Optiplex (k3s-mini-01/02/03, 192.168.1.40-42) with embedded etcd — hardware acquired, not yet provisioned. See `k3s/k3s.md` § "Node Hardware" for full per-node specs.
- `provision-nodes.yml` is runnable — runs `common` + `k3s-prereqs` roles.
- `bootstrap-k3s.yml` is runnable — runs `k3s-server` role to install and configure a single K3s server node.
- `bootstrap-flux.yml` is implemented and uses the `flux-bootstrap` role. It requires `GITHUB_TOKEN`, the kubeconfig fetched by `bootstrap-k3s.yml`, and Flux GitHub settings in `inventory/group_vars/all.yml`.
- `group_vars/` lives at `inventory/group_vars/all.yml` (not at the ansible root) — required for `ansible-playbook` variable loading to work correctly.
- **SOPS age key**: `~/.kube/k3s-homelab-age.agekey` on the Ansible controller. Required to decrypt/edit any `*.sops.yaml` file. Set `SOPS_AGE_KEY_FILE=~/.kube/k3s-homelab-age.agekey` in shell profile. Recoverable from cluster: `kubectl get secret sops-age -n flux-system`.
- **Grafana credentials**: stored in BitWarden; Grafana accessible at https://grafana.homelab.properties.
- **infra-configs.yaml timeout** is 20m (raised from 5m for kube-prometheus-stack). This affects all infra-configs reconciliation; dedicated Kustomization is the proper long-term fix.

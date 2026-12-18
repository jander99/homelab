# Flux rollback runbook

Use when an upgrade (auto-merged Renovate PR or manual) broke a Flux-managed
layer. Detection: `FluxReconciliationFailed` alert, or

```bash
flux get ks -A            # Ready=False on a Kustomization
flux get hr -A            # Ready=False on a HelmRelease
```

The Flux Kustomizations run `wait: true`, so a broken HelmRelease keeps its
Kustomization (and everything depending on it) not-ready instead of silently
half-applying the next layer. Every HelmRelease also gets
`upgrade.remediation: {retries: 3, strategy: rollback, remediateLastFailure: true}`
from the single central policy in `k3s/clusters/homelab/kustomization.yaml`
(injected into the `apps`, `infra-configs` and `infra-controllers` Flux
Kustomizations' `spec.patches`),
so a failed upgrade is rolled back to the last good release. `install.remediation`
is intentionally not part of the policy (helm-controller uninstalls between
install retries), so releases that want install retries keep their own block.

## 1. Freeze the bad revision

Suspend dependents first (reverse dependency order), otherwise a parent
Kustomization keeps re-applying the broken child. `kopiur-policies` depends on
`infra-configs`, so it is suspended too and resumed last (step 3):

```bash
flux suspend ks kopiur-policies apps infra-configs infra-controllers -n flux-system
```

## 2. Revert the merge commit through a PR

Never push to `master` and never force-push. Git is the source of truth; the
Helm rollback in step 4 only stops the bleeding.

```bash
git fetch origin master
git switch -c revert/<what> origin/master
git revert <sha>          # add -m 1 if <sha> is a merge commit
git push -u origin HEAD
gh pr create --base master --title "revert: <what>" --body "Reverts <sha>"
```

Let CI run and merge the PR normally.

## 3. Resume

Before resuming, make Flux fetch the revert merge commit. Otherwise the
GitRepository still points at the bad commit and resuming re-applies it.

```bash
git fetch origin master
MERGE=$(git rev-parse origin/master)     # the revert merge commit
flux reconcile source git flux-system -n flux-system
flux get sources git flux-system -n flux-system
```

Confirm the REVISION column ends with `$MERGE` (it has the form
`master@sha1:<sha>`). If it does not match, stop and wait; do not resume.

```bash
flux get sources git flux-system -n flux-system | grep -q "$MERGE" \
  && echo "source at revert commit" || echo "MISMATCH: do not resume"
```

Then resume in dependency order; `flux resume ks` waits for the apply to finish.
`kopiur-policies` goes last because it depends on `infra-configs`:

```bash
flux resume ks platform infra-controllers infra-configs apps kopiur-policies -n flux-system
flux get ks -A
```

## 4. Recover a HelmRelease stuck in a failed state

```bash
flux get hr -A                                  # Released/Ready False
flux reconcile hr <name> -n <namespace> --reset  # clear the failure counter
flux reconcile hr <name> -n <namespace> --force  # force a one-off install/upgrade
```

`--reset` resets the failure count, `--force` forces an install or upgrade even
when the release is in a failed state (both verified with
`flux reconcile hr --help` on flux CLI 2.9.4; CI pins `FLUX_VERSION: 2.8.7`
in `.github/workflows/flux-validate.yaml`, and both flags exist there too).

If the Helm release itself is wedged in `pending-upgrade` / `pending-rollback`:

```bash
helm -n <namespace> history <release>
helm -n <namespace> rollback <release> <good-revision>
flux reconcile hr <name> -n <namespace> --reset
```

## What rollback does not restore

- **CRDs.** Helm never downgrades or deletes CRDs on rollback. Charts using
  `crds: CreateReplace` (kube-prometheus-stack, cert-manager, flux2,
  goldilocks, kopiur, node-feature-discovery, snapshot-controller,
  tailscale-operator) need a manual check after a CRD-changing upgrade.
- **Data.** StatefulSet PVCs are kept, but a rollback will not restore data
  deleted or migrated by the bad revision. Check kopiur snapshots
  (`docs/runbooks/restore-namespace-from-kopiur.md`).
- **The Git revision.** Until step 2 merges, Flux re-applies the bad commit on
  the next interval.

## Drill (manual, needs a live cluster)
Proves "a deliberately broken HelmRelease stops at the Kustomization":

1. On a branch, set an impossible image tag or a bogus value on a non-critical
   HelmRelease in `k3s/applications/` (e.g. `gatus`), open a PR, merge.
2. Within one interval expect: `flux get hr -n gatus` → `Ready=False`,
   `flux get ks apps` → `Ready=False`, and `apps`-dependent resources not
   pruned. The Helm release should roll back to the previous revision
   (`helm -n gatus history gatus`).
3. Expect `FluxReconciliationFailed` after 10m.
4. Run steps 1-3 above and confirm everything returns to `Ready=True`.

## Validating the alert rules

The `FluxReconciliationFailed` expression reads `gotk_resource_info` from
kube-state-metrics (Flux 2.x removed `gotk_reconcile_condition`). The rule has
promtool unit tests next to it:

```bash
PROMTOOL=/path/to/promtool \
  k3s/infrastructure/configs/monitoring/tests/run-promtool-tests.sh
```

The script extracts the rule body from
`k3s/infrastructure/configs/monitoring/prometheusrule-flux.yaml` (so the test
cannot drift from the rule) and runs `promtool check rules` + `promtool test
rules` against `tests/flux-rules.test.yaml`. The test series have **no**
`suspended` label for normal resources (KSM drops a label whose path is nil),
`suspended="true"` for a suspended one, and a `Progressing` case; the test
asserts the alert fires for a failed unsuspended HelmRelease and Kustomization
and stays silent for the suspended and in-progress ones.

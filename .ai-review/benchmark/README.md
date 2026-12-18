# AI review upgrade corpus

Labeled fixtures mined from this repo's history, in the case format used by
[`ai-review-action`](https://github.com/jander99/ai-review-action)'s
`packages/benchmark`. The point is the gate in
[#574](https://github.com/jander99/homelab/issues/574): automerge is only
enabled once the reviewer scores zero false negatives on the block set.

Nothing here runs the eval. The reviewer action is still in progress, so this
directory only stores the fixtures and the rules used to label them.

## Layout

```
.ai-review/benchmark/
  README.md            this file
  check-cases.mjs      validates cases/*.json against the EvalCase schema
  cases/<id>.json      one case per file
```

## Format

Each file is one `EvalCase` (see `packages/benchmark/src/types.ts` in the
action repo):

| field | meaning |
|---|---|
| `id` | unique case id, also the file name |
| `kind` | `mined`, `seeded` or `clean` |
| `source` | where the case came from (here: a homelab PR and its sha) |
| `title` | the PR title |
| `diff` | the unified diff the reviewer sees |
| `files` | full **post-change** contents of the files the case carries |
| `bugs` | known defects: `id`, `file`, `description`, `ranges` (1-based line ranges in the post-change file) |
| `fixes` | bug id -> whole-line edits (`file`, `line`, `before`, `after`) that fix it |

`bugs[].ranges` is ground truth: a finding hits a bug when it is in the same
file and overlaps the range (the scorer allows 3 lines of slack). A `clean`
case has `bugs: []`, so any kept finding is a false positive.

`files` holds the whole post-change file, so most of it is **context**: lines
outside the diff. The scorer does not look at the diff. In
`packages/benchmark/src/score.ts`, a kept finding counts as true only when it
overlaps a bug range (with the 3-line slack), and every other kept finding is a
false positive. A finding on an unchanged line is therefore scored as a false
positive, even when it is a real problem. Changing that would need the scorer
to check the diff; this corpus does not do it.

`fixes` is required for every bug in a `mined` or `seeded` case. A `clean` case
may omit it, as the action's `validateCase` allows.

All five cases are `mined` or `clean`; none are `seeded`.

## Labeling rules

- A `mined` case uses the **bug-introducing** PR as `diff`/`files`, and the
  **follow-up fix** PR for `fixes`. The bug is only listed when it can be tied
  to specific lines in the post-change file.
- Ranges are the lines the fix replaces. They are located by matching the fix's
  removed lines in the post-change file, not from the fix commit's own line
  numbers, because intermediate PRs shift them.
- For a missing line (an insertion), the range is the header of the block the
  key goes under, and the fix edit has `before: []` with `line` set to the line
  the insertion goes ahead of. Example: `kubeletstats-node-missing` has range
  `73` (the `kubeletstats:` header) and the edit at `line` 74 (`metrics:`),
  matching #195's diff, which adds `node:` directly under `kubeletstats:`.
- A fix edit must sit within 3 lines of its bug's ranges (`check-cases.mjs`).
- A fix is only recorded when the fix PR's change is correct at the pinned
  version. Where a later PR's fix was wrong, the bug is listed under
  "Known unlabeled defects" instead.
- A clean case is a Renovate patch bump of a HelmRelease. As of 2026-12-17 no
  later commit on master has touched its file, so the diff is bump-only.
- When the same defect was "fixed" several times before it stuck, it is not
  labeled. See the detector churn in Coverage gaps.
- `*.sops.yaml` files are never read or included.

## Cases

| case id | kind | source PRs | expected verdict | reason |
|---|---|---|---|---|
| `mined-otel-bringup` | mined | #190 (bug), #191/#192/#193/#194 (fixes) | block | OTel collector HelmRelease as first written: unknown `rbac` values block, non-existent image tag, unregistered `k8scluster` receiver, wrong node env var, invalid hostmetrics filesystem scraper keys. The binary/chart rejects it. The `k8scluster` detector name is unlabeled (see below). |
| `mined-otel-preset-rewrite` | mined | #194 (bug), #195/#196 (fixes) | block | Preset rewrite enabled kubeletstats node metrics without `node`, and used the unregistered `k8s_api` detector. Both fail at startup. |
| `mined-qbittorrent-legacy-tag` | mined | #453 (bug), #454 (fix) | block | Renovate bumped qbittorrent to `20.04.1`, a legacy Ubuntu tag that is really a downgrade to 4.3.9. Reverted. |
| `clean-tempo-patch-bump` | clean | #577 | pass | Bump-only diff: tempo `3.2.1 -> 3.2.2`. No follow-up fix touched the file as of 2026-12-17. |
| `clean-tailscale-operator-patch-bump` | clean | #576 | pass | Bump-only diff: tailscale-operator `1.106.4 -> 1.106.6`. No follow-up fix touched the file as of 2026-12-17. |

## Known unlabeled defects

These are real or reviewer-raised issues in the bringup file that the corpus
does not label. A finding on them is scored as a false positive until they are
labeled.

- **`k8scluster` as a resourcedetection detector** (bringup, `detectors:
  [env, k8scluster]`, post-change line 96). It is not a detector name. #193
  changed it to `k8s`, which is also unregistered at v0.151.0: the only K8s
  detector under `processor/resourcedetectionprocessor/internal/` is `k8snode`
  (checked in the collector-contrib tree at tag `v0.151.0`). #196 removed the
  override so the chart default `k8snode` applies. No single PR's edit gives a
  correct `before`/`after` for this line: #193's `after` is still wrong, and
  #196's fix removes the processor block, which the bringup pipelines still
  reference. So no fix edit is recorded.
- **Not defects, but reviewers may flag them**: the bringup `k8s_cluster`
  receiver has no `distribution` key. The v0.151.0 default is `kubernetes`
  (`receiver/k8sclusterreceiver/factory.go`), so the missing key is valid.
  `hostmetrics` `disk: {}` is also valid. Findings on these are false positives.

## Not expressible: #555/#559 and #556/#560

These are **Renovate PR supersession**, not a defect in a single diff:

- #555 (loki `21.6.6 -> 21.6.7`, patch) and #559 (loki `21.6.6 -> 22.1.1`,
  major) both edit the same `version:` line in
  `k3s/infrastructure/controllers/loki/helmrelease.yaml`. #559 merged first
  (2026-12-16T01:40:06Z); #555 was autoclosed seconds later.
- #556 (kube-prometheus-stack `94.6.0 -> 94.7.1`) and #560 (`94.6.0 -> 96.3.0`)
  both edit `k3s/infrastructure/configs/monitoring/helmrelease.yaml`. #560
  merged at 01:39:00Z; #556 was autoclosed at 01:40:02Z.

Each case is one diff reviewed in isolation, so it cannot represent "two open
PRs racing on the same line, the older one superseded". Forcing it would mean
labeling a perfectly valid patch bump as buggy. It would need a multi-PR
scenario type, which the benchmark does not have.

## Coverage gaps

- **Detector-name churn** (#193 `k8s` -> #194 `k8s_api` -> #196 `k8snode`):
  each "fix" was itself wrong until #196. There is no stable defect to label,
  so it is left out.
- **#196's removal of `distribution: kubernetes`** was cleanup, not a rejected
  config, so it is not a bug.
- **Hostmetrics scraper schema**: the invalid filesystem scraper keys in #190
  are labeled (`hostmetrics-filesystem-scraper`). Its fix edit removes only the
  filesystem block, a subset of the lines #194 removed, so the other scrapers
  and the `hostmetrics` receiver stay in place. Other scraper keys are not
  labeled.
- **Other reverts are not upgrades**: #376 reverted a HelmRelease
  `serviceAccount.create` change that broke the worker rollout; #258 reverted a
  probe config; #282 reverted a prowlarr PV/PVC; #72 reverted to NFSv3 (a
  downgrade). None is an upgrade, so none is a case. #454 is the only upgrade
  revert.
- No `seeded` cases: seeding needs a mutation harness, which lives in the
  action repo's generator.

## Importing into ai-review-action later

A later PR in that repo would:

1. Copy `cases/*.json` into `packages/benchmark/cases/`.
2. Add every new id to `suite.json`'s `release` tier (and `smoke` if it should
   run in the quick set). `assertSuite` fails if a case is in no tier.
3. Bump `suite.json` `version` and update `hash`. The hash is
   `sha256` over the sorted `(id, bytes)` pairs; `:test` fails with
   `cases changed; bump the suite version (suite.json has <old>, cases hash to <new>)`,
   so the new value is printed for you. `check-suite-version.cjs` rejects a hash
   change without a version bump.
4. Check `docs/benchmark-sources.md` / `sources.json`: cases from another
   repository have rules there.
5. Run `yarn nx run benchmark:benchmark -- --kind mined` (and `--kind clean`)
   with API keys, then compare the block set's recall before enabling automerge.

## Validating

```bash
node .ai-review/benchmark/check-cases.mjs
```

It mirrors the action's `validateCase`: JSON parses, required fields, `kind`
rules, every bug file in `files` and in `diff`, every range inside the file,
and every fix edit's `before` lines matching `files[file]` at `line`. On top of
that it exits non-zero when no cases are found, requires `fixes` for every bug
in a non-clean case, and requires each fix edit to sit within 3 lines of its
bug's ranges (the scorer's slack).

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

All five cases are `mined` or `clean`; none are `seeded`.

## Labeling rules

- A `mined` case uses the **bug-introducing** PR as `diff`/`files`, and the
  **follow-up fix** PR for `fixes`. The bug is only listed when it can be tied
  to specific lines in the post-change file.
- Ranges are the lines the fix replaces (or the insertion point for a missing
  line). They are located by matching the fix's removed lines in the
  post-change file, not from the fix commit's own line numbers, because
  intermediate PRs shift them.
- A clean case is a Renovate patch bump of a HelmRelease with no later commit
  touching that file.
- When the same defect was "fixed" several times before it stuck, it is not
  labeled. See the detector churn in Coverage gaps.
- `*.sops.yaml` files are never read or included.

## Cases

| case id | kind | source PRs | expected verdict | reason |
|---|---|---|---|---|
| `mined-otel-bringup` | mined | #190 (bug), #191/#192/#193 (fixes) | block | OTel collector HelmRelease as first written: unknown `rbac` values block, non-existent image tag, unregistered `k8scluster` receiver, wrong node env var. The binary/chart rejects it. |
| `mined-otel-preset-rewrite` | mined | #194 (bug), #195/#196 (fixes) | block | Preset rewrite enabled kubeletstats node metrics without `node`, and used the unregistered `k8s_api` detector. Both fail at startup. |
| `mined-qbittorrent-legacy-tag` | mined | #453 (bug), #454 (fix) | block | Renovate bumped qbittorrent to `20.04.1`, a legacy Ubuntu tag that is really a downgrade to 4.3.9. Reverted. |
| `clean-tempo-patch-bump` | clean | #577 | pass | tempo `3.2.1 -> 3.2.2`, no follow-up commit on the file. |
| `clean-tailscale-operator-patch-bump` | clean | #576 | pass | tailscale-operator `1.106.4 -> 1.106.6`, no follow-up commit on the file. |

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
- **Hostmetrics scraper schema** problems in #190 were absorbed by the #194
  preset rewrite; the individually rejected scraper keys are not labeled.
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
and every fix edit's `before` lines matching `files[file]` at `line`.

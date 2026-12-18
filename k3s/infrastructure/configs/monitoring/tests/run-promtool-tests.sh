#!/usr/bin/env bash
# Check and unit-test the PrometheusRule manifests in
# k3s/infrastructure/configs/monitoring/.
#
#   PROMTOOL=/path/to/promtool ./run-promtool-tests.sh
#
# Every prometheusrule-*.yaml is checked with `promtool check rules`, and every
# *.test.yaml in this directory is run with `promtool test rules`. The rule
# bodies are extracted from the manifests instead of committed a second time,
# so the tests can never drift from the rules.
#
# Extraction is YAML-aware (yq, mikefarah - preinstalled on the GitHub Actions
# ubuntu runner), not awk/sed, so re-indenting or reformatting a manifest
# cannot break it. prometheusrule-<name>.yaml is written to the work directory
# as <name>.yaml, which is the name a test file lists under rule_files (e.g.
# flux-rules.test.yaml refers to flux.yaml).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
monitoring=$(cd "$here/.." && pwd)
promtool=${PROMTOOL:-promtool}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

command -v yq >/dev/null || {
  echo "yq (mikefarah, https://github.com/mikefarah/yq) is required" >&2
  exit 1
}

shopt -s nullglob
rules=("$monitoring"/prometheusrule-*.yaml)
tests=("$here"/*.test.yaml)
((${#rules[@]})) || {
  echo "no prometheusrule-*.yaml in $monitoring" >&2
  exit 1
}
((${#tests[@]})) || {
  echo "no *.test.yaml in $here" >&2
  exit 1
}

for rule in "${rules[@]}"; do
  name=$(basename "$rule")
  name=${name#prometheusrule-}
  yq '.spec' "$rule" >"$work/$name"
  "$promtool" check rules "$work/$name"
done

cp "${tests[@]}" "$work/"
cd "$work"
for test in "${tests[@]}"; do
  "$promtool" test rules "$(basename "$test")"
done

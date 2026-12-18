#!/usr/bin/env bash
# Run the promtool unit tests for prometheusrule-flux.yaml.
#
#   PROMTOOL=/path/to/promtool ./run-promtool-tests.sh
#
# The PrometheusRule body is extracted instead of committed a second time, so
# the tests can never drift from the rule. No yq/PyYAML dependency: the rule
# file is one `spec: groups:` document, so everything after the `spec:` line
# is the rule file, dedented by two spaces.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
promtool=${PROMTOOL:-promtool}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

awk 'found { print } /^spec:$/ { found = 1 }' \
  "$here/../prometheusrule-flux.yaml" | sed 's/^  //' >"$work/flux-rules.yaml"
cp "$here/flux-rules.test.yaml" "$work/"
cd "$work"

"$promtool" check rules flux-rules.yaml
"$promtool" test rules flux-rules.test.yaml

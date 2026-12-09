#!/usr/bin/env bash
set -euo pipefail

# Rendered assertions for redis-onprem.resolvePodIDs, against the current library source.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../../.." && pwd)"
cd "$REPO_ROOT"

failures=0
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }
assert_contains() { grep -qF -- "$2" <<<"$1" || fail "$3 (expected to find: $2)"; }
assert_absent() { ! grep -qF -- "$2" <<<"$1" || fail "$3 (expected NOT to find: $2)"; }
assert_count() { # <output> <needle> <count> <description>
  local n
  n=$(grep -cF -- "$2" <<<"$1" || true)
  [[ "$n" == "$3" ]] || fail "$4 (expected $3 x '$2', found $n)"
}

fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
cp -R common/helm/lib/onprem/tests/fixtures/pod-ids/. "$fixture/"
mkdir -p "$fixture/charts/redis-iris-onprem-lib"
cp common/helm/lib/onprem/Chart.yaml "$fixture/charts/redis-iris-onprem-lib/"
cp -R common/helm/lib/onprem/templates "$fixture/charts/redis-iris-onprem-lib/"

openshift=(--api-versions security.openshift.io/v1)
anyuid=(--set global.openshiftUseNamespaceIDs=false)
overrides=(--set podSecurityContext.runAsUser=1234 --set podSecurityContext.fsGroup=2345 --set securityContext.runAsGroup=3456)

echo "== Kubernetes: auto IDs become 65532 =="
out=$(helm template fixture "$fixture")
assert_count "$out" "runAsUser: 65532" 2 "both contexts get the default user"
assert_count "$out" "runAsGroup: 65532" 2 "both contexts get the default group"
assert_count "$out" "fsGroup: 65532" 1 "the pod context gets the default fsGroup"
assert_absent "$out" "auto" "no auto value may reach the manifest"

echo "== Kubernetes: a chart default ID replaces 65532 =="
out=$(helm template fixture "$fixture" --set defaultID=101)
assert_count "$out" "runAsUser: 101" 2 "both contexts get the chart default user"
assert_absent "$out" "65532" "the chart default replaces 65532"

echo "== OpenShift restricted-v2: auto IDs are left to the namespace =="
for out in "$(helm template fixture "$fixture" "${openshift[@]}")" \
  "$(helm template fixture "$fixture" "${openshift[@]}" --set global.openshiftUseNamespaceIDs=true)"; do
  assert_absent "$out" "runAsUser" "OpenShift must not set runAsUser"
  assert_absent "$out" "runAsGroup" "OpenShift must not set runAsGroup"
  assert_absent "$out" "fsGroup" "OpenShift must not set fsGroup"
  assert_count "$out" "runAsNonRoot: true" 2 "OpenShift keeps runAsNonRoot"
done

echo "== OpenShift anyuid: openshiftUseNamespaceIDs=false keeps the fixed IDs =="
out=$(helm template fixture "$fixture" "${openshift[@]}" "${anyuid[@]}")
assert_count "$out" "runAsUser: 65532" 2 "anyuid releases keep the default user"
assert_count "$out" "fsGroup: 65532" 1 "anyuid releases keep the default fsGroup"

echo "== Numeric overrides are kept on every platform =="
for out in "$(helm template fixture "$fixture" "${overrides[@]}")" \
  "$(helm template fixture "$fixture" "${openshift[@]}" "${overrides[@]}")" \
  "$(helm template fixture "$fixture" "${openshift[@]}" "${anyuid[@]}" "${overrides[@]}")"; do
  assert_contains "$out" "runAsUser: 1234" "a numeric runAsUser is kept"
  assert_contains "$out" "fsGroup: 2345" "a numeric fsGroup is kept"
  assert_contains "$out" "runAsGroup: 3456" "a numeric runAsGroup is kept"
done

if ((failures > 0)); then
  echo "$failures assertion(s) failed" >&2
  exit 1
fi
echo "All pod ID assertions passed"

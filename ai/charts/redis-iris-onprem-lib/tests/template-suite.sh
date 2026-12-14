#!/usr/bin/env bash
set -euo pipefail

# Rendered assertions for the redis-iris suite helpers (redis-onprem.suite.*): precedence with
# global.iris set, unset, and only the local value set; conflicts naming <prefix><path>; and the
# role-binding translations of the TDD authorization table. Renders the current library source.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../../.." && pwd)"
cd "$REPO_ROOT"

failures=0
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }

fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
cp -R common/helm/lib/onprem/tests/fixtures/suite/. "$fixture/"
mkdir -p "$fixture/charts/redis-iris-onprem-lib"
cp common/helm/lib/onprem/Chart.yaml "$fixture/charts/redis-iris-onprem-lib/"
cp -R common/helm/lib/onprem/templates "$fixture/charts/redis-iris-onprem-lib/"

render() { helm template t "$fixture" --namespace ns "$@"; }

# expect <rendered> <data key> <exact value> <description>; values render through `quote`
expect() {
  local want got
  want="  $2: \"$(sed 's/["\\]/\\&/g' <<<"$3")\""
  grep -qxF -- "$want" <<<"$1" || {
    got=$(grep -F -- "  $2: " <<<"$1" || true)
    fail "$4: got [$got], want [$want]"
  }
}

# expect_fail <message fragment> <description> <helm flags...>
expect_fail() {
  local needle=$1 description=$2 out
  shift 2
  if out=$(render "$@" 2>&1); then
    fail "$description: render succeeded"
  elif ! grep -qF -- "$needle" <<<"$out"; then
    fail "$description: error lacks '$needle': $out"
  fi
}

UMBRELLA=(--set global.iris.renderMode=helm)

echo "== Standalone, nothing set: chart defaults =="
out=$(render)
expect "$out" enabled "" "standalone is not the suite"
expect "$out" tenantId "standalone-tenant" "standalone tenant default"
expect "$out" clusterDomain "cluster.local" "standalone cluster domain default"
expect "$out" fqdn "svc-a.ns.svc.cluster.local" "standalone FQDN"
expect "$out" license '{"existingSecret":"","secretKey":"license"}' "standalone license defaults"
expect "$out" oidc '{"accessTokenIssuer":"","allowInsecureTransport":false,"audience":"api://standalone","issuer":"","jwksURI":"","roleClaims":["roles"]}' "standalone OIDC defaults"
expect "$out" imagePullSecrets '[]' "no pull secrets"
expect "$out" credential.dataplane '{}' "standalone credential is empty"
expect "$out" roleMappings.agent_memory '{}' "standalone has no bindings"

echo "== Standalone, local values set: local wins; explicit [] is kept =="
out=$(render --set tenantId=t1 --set clusterDomain=corp.local --set license.secretKey=k \
  --set oidc.audience=aud --set oidc.issuer=https://idp --set-json 'oidc.roleClaims=[]' \
  --set tls.caCertSecret=local-ca --set global.tls.caCertSecret=global-ca)
expect "$out" tenantId "t1" "local tenant"
expect "$out" fqdn "svc-a.ns.svc.corp.local" "local cluster domain"
expect "$out" license '{"existingSecret":"","secretKey":"k"}' "local license key"
expect "$out" oidc '{"accessTokenIssuer":"https://idp","allowInsecureTransport":false,"audience":"aud","issuer":"https://idp","jwksURI":"","roleClaims":[]}' "local OIDC, explicit [] kept"
expect "$out" caCertSecret "local-ca" "local CA wins over global.tls"

echo "== Standalone global.* fallbacks =="
out=$(render --set global.tls.caCertSecret=global-ca --set global.security.profile=fips --set-json 'global.imagePullSecrets=[{"name":"reg"}]')
expect "$out" caCertSecret "global-ca" "global CA fallback"
expect "$out" securityProfile "fips" "global profile fallback"
expect "$out" imagePullSecrets '[{"name":"reg"}]' "global pull secrets fallback"

echo "== Umbrella, globals unset: contract defaults =="
out=$(render "${UMBRELLA[@]}")
expect "$out" enabled "true" "umbrella detected"
expect "$out" tenantId "default" "umbrella tenant default"
expect "$out" fqdn "svc-a.ns.svc.cluster.local" "umbrella FQDN default"
expect "$out" license '{"existingSecret":"iris-license","secretKey":"license.key"}' "umbrella license defaults"
expect "$out" oidc '{"accessTokenIssuer":"","allowInsecureTransport":false,"audience":"api://redis-iris","issuer":"","jwksURI":"","roleClaims":["groups"]}' "umbrella OIDC defaults"
expect "$out" workloadIdentity.legacy '{"issuer":"https://kubernetes.default.svc.cluster.local","jwksURI":"https://kubernetes.default.svc.cluster.local/openid/v1/jwks"}' "legacy workload identity defaults"
expect "$out" credential.dataplane '{"existingSecret":"iris-memory-dataplane-credential","secretKey":"memory-dp"}' "generated data-plane credential"
expect "$out" credential.controlplane '{"existingSecret":"iris-playbook-internal-token","secretKey":"playbook"}' "generated control-plane credential"
expect "$out" identityService '{"allowInsecureTransport":true,"baseURL":"http://iris-identity-service.ns.svc.cluster.local:9200"}' "suite Identity Service"

echo "== Umbrella, globals set: global wins; an equal local value is accepted =="
out=$(render "${UMBRELLA[@]}" --set global.iris.tenantId=acme --set tenantId=acme \
  --set global.iris.clusterDomain=corp.local --set global.iris.license.secretKey=lic \
  --set global.iris.auth.oidc.issuer=https://idp --set global.iris.auth.oidc.accessTokenIssuer=http://adfs \
  --set global.iris.auth.oidc.jwksURI=https://idp/jwks --set global.iris.auth.oidc.audience=aud \
  --set-json 'global.iris.auth.oidc.roleClaims=["teams"]' \
  --set global.iris.secrets.dataplaneServiceCredentials.existingSecret=dp-agg)
expect "$out" tenantId "acme" "global tenant"
expect "$out" fqdn "svc-a.ns.svc.corp.local" "global cluster domain"
expect "$out" license '{"existingSecret":"iris-license","secretKey":"lic"}' "global license key"
expect "$out" oidc '{"accessTokenIssuer":"http://adfs","allowInsecureTransport":false,"audience":"aud","issuer":"https://idp","jwksURI":"https://idp/jwks","roleClaims":["teams"]}' "global OIDC, an http access-token issuer is never fetched"
expect "$out" workloadIdentity.legacy '{"issuer":"https://kubernetes.default.svc.corp.local","jwksURI":"https://kubernetes.default.svc.corp.local/openid/v1/jwks"}' "legacy workload identity follows clusterDomain"
expect "$out" credential.dataplane '{"existingSecret":"dp-agg","secretKey":"memory-dp"}' "aggregate data-plane credential"

# The token validators fetch only the JWKS URI, so only an http one needs insecure transport; an
# http discovery issuer is the UI's concern (Identity Service profile=prod refuses the flag).
out=$(render "${UMBRELLA[@]}" --set global.iris.auth.oidc.issuer=https://idp --set global.iris.auth.oidc.jwksURI=http://idp/jwks)
grep -qF 'allowInsecureTransport\":true' <<<"$out" || fail "global OIDC, an http JWKS URI is insecure"
out=$(render "${UMBRELLA[@]}" --set global.iris.auth.oidc.issuer=http://idp --set global.iris.auth.oidc.jwksURI=https://idp/jwks)
grep -qF 'allowInsecureTransport\":false' <<<"$out" || fail "global OIDC, an http discovery issuer with an https JWKS URI stays secure"

out=$(render "${UMBRELLA[@]}" --set global.iris.workloadIdentity.issuer=https://oidc.eks/id/1)
expect "$out" workloadIdentity '{"issuer":"https://oidc.eks/id/1","jwksURI":"https://oidc.eks/id/1/openid/v1/jwks"}' "custom workload identity issuer"
expect "$out" workloadIdentity.legacy '{"issuer":"https://oidc.eks/id/1","jwksURI":"https://oidc.eks/id/1/openid/v1/jwks"}' "legacy custom workload identity issuer"

echo "== Umbrella, tenant claim: no fixed tenant =="
out=$(render "${UMBRELLA[@]}" --set global.iris.auth.oidc.tenantIdClaim=tenant_id)
expect "$out" tenantId "" "the claim gives no fixed tenant"
expect "$out" tenantIdClaim "tenant_id" "the claim reaches the product"
out=$(render "${UMBRELLA[@]}")
expect "$out" tenantIdClaim "" "no claim by default"
out=$(render)
expect "$out" tenantIdClaim "" "standalone has no claim"
expect_fail 'global.iris.tenantId ("acme") gives one tenant, and global.iris.auth.oidc.tenantIdClaim ("tenant_id") gives more than one tenant' \
  "a tenant and a claim together" "${UMBRELLA[@]}" --set global.iris.tenantId=acme --set global.iris.auth.oidc.tenantIdClaim=tenant_id
expect_fail 'fixture.tenantId ("t1") gives one tenant, and global.iris.auth.oidc.tenantIdClaim ("tenant_id") gives more than one tenant' \
  "a product tenant in the claim mode" "${UMBRELLA[@]}" --set global.iris.auth.oidc.tenantIdClaim=tenant_id --set tenantId=t1
out=$(render "${UMBRELLA[@]}" --set-string global.iris.tenantId= --set global.iris.auth.oidc.tenantIdClaim=tenant_id)
expect "$out" tenantId "" "an empty global tenant is unset, so the claim applies"
out=$(render "${UMBRELLA[@]}" --set-string 'global.iris.auth.oidc.tenantIdClaim=  ')
expect "$out" tenantId "default" "a claim of spaces is no claim"
expect "$out" tenantIdClaim "" "a claim of spaces is trimmed"
for unset in 'global.iris.auth.oidc.tenantIdClaim=null' 'global.iris.auth.oidc=null'; do
  out=$(render "${UMBRELLA[@]}" --set "$unset")
  expect "$out" tenantId "default" "$unset is no claim"
  expect "$out" tenantIdClaim "" "$unset gives no claim"
done

echo "== Umbrella conflicts name the product field =="
expect_fail 'fixture.tenantId ("other") conflicts with global.iris.tenantId ("acme")' "tenant conflict" \
  "${UMBRELLA[@]}" --set global.iris.tenantId=acme --set tenantId=other
expect_fail 'fixture.tenantId ("other") conflicts with global.iris.tenantId ("default")' "tenant conflicts with the contract default" \
  "${UMBRELLA[@]}" --set tenantId=other
expect_fail 'fixture.clusterDomain ("a.local") conflicts with global.iris.clusterDomain' "cluster domain conflict" \
  "${UMBRELLA[@]}" --set clusterDomain=a.local
expect_fail 'fixture.license.secretKey ("k") conflicts with global.iris.license.secretKey ("license.key")' "license key conflict" \
  "${UMBRELLA[@]}" --set license.secretKey=k
expect_fail 'fixture.auth.oidc.audience ("aud") conflicts with global.iris.auth.oidc.audience' "audience conflict uses the chart path" \
  "${UMBRELLA[@]}" --set oidc.audience=aud
expect_fail 'fixture.roleClaims (["roles"]) conflicts with global.iris.auth.oidc.roleClaims (["groups"])' "role claims conflict" \
  "${UMBRELLA[@]}" --set-json 'oidc.roleClaims=["roles"]'
expect_fail 'fixture.issuer ("https://other") conflicts with global.iris.auth.oidc.issuer' "issuer conflict" \
  "${UMBRELLA[@]}" --set global.iris.auth.oidc.issuer=https://idp --set oidc.issuer=https://other
expect_fail 'fixture.credential.existingSecret ("mine") conflicts with the suite' "credential conflict" \
  "${UMBRELLA[@]}" --set credential.existingSecret=mine
expect_fail 'global.security.profile: fips is not supported by redis-iris' "fips fails in the product chart" \
  "${UMBRELLA[@]}" --set global.security.profile=fips

echo "== Derived (owned) values: unset or equal local accepted, differing local fails =="
expect "$(render)" owned '{"value":["a"]}' "unset local takes the derived value"
expect "$(render --set-json 'owned=["a"]')" owned '{"value":["a"]}' "equal local accepted"
expect_fail 'fixture.owned ([]) conflicts with the value redis-iris derives from global.iris (["a"])' "explicit [] is a value, so it conflicts" \
  --set-json 'owned=[]'
for empty in false '[]' '{}'; do
  expect "$(render --set-json "ownedOff=$empty")" ownedOff '{"value":null}' "empty local $empty agrees with a derived nil (the field is off)"
done
expect_fail 'fixture.ownedOff (true) conflicts with the value redis-iris derives from global.iris, which leaves it unset' "set local against a derived nil names it unset" \
  --set-json 'ownedOff=true'

echo "== Role-binding translations (TDD authorization table) =="
BINDINGS='[{"group":"admins","role":"suite_admin"},{"group":"mops","role":"operator","product":"agent_memory"},{"group":"keys","role":"viewer","product":"identity"},{"group":"pb","role":"viewer","product":"playbook"},{"group":"cg","role":"viewer","product":"context_gateway"},{"group":"ir","role":"viewer","product":"intent"}]'
out=$(render "${UMBRELLA[@]}" --set global.iris.products.memory.enabled=true --set global.iris.products.playbook.enabled=false \
  --set global.iris.products.contextGateway.enabled=true --set-json "global.iris.auth.roleBindings=$BINDINGS")
expect "$out" memoryEnabled "true" "canonical id maps to products.memory"
expect "$out" roleMappings.agent_memory '{"admins":"suite_admin","mops":"operator"}' "Memory: own bindings plus suite scope"
expect "$out" roleMappings.playbook '{"admins":"suite_admin","pb":"viewer"}' "Playbook mapping ignores enablement"
expect "$out" ui.roleMappings '{"agent_memory":{"admins":"suite_admin","mops":"operator"},"context_gateway":{"admins":"suite_admin","cg":"viewer"},"identity":{"admins":"suite_admin","keys":"viewer"}}' "UI: enabled products and identity; disabled Playbook and Intent Router dropped"
expect "$out" ids.roleBindings '[{"claim_value":"admins","role":"suite_admin","scope":"global"},{"claim_value":"mops","product":"memory","role":"operator","scope":"product"},{"claim_value":"cg","product":"context-gateway","role":"viewer","scope":"product"}]' "IdS: mapped ids, identity and disabled Playbook and Intent Router dropped"

out=$(render "${UMBRELLA[@]}" --set global.iris.products.memory.enabled=true --set global.iris.products.playbook.enabled=true \
  --set global.iris.products.intent.enabled=true --set-json "global.iris.auth.roleBindings=$BINDINGS")
expect "$out" ui.roleMappings '{"agent_memory":{"admins":"suite_admin","mops":"operator"},"identity":{"admins":"suite_admin","keys":"viewer"},"intent":{"admins":"suite_admin","ir":"viewer"},"playbook":{"admins":"suite_admin","pb":"viewer"}}' "UI: re-enabled Playbook and Intent Router restored"
expect "$out" ids.roleBindings '[{"claim_value":"admins","role":"suite_admin","scope":"global"},{"claim_value":"mops","product":"memory","role":"operator","scope":"product"},{"claim_value":"pb","product":"playbook","role":"viewer","scope":"product"},{"claim_value":"ir","product":"intent","role":"viewer","scope":"product"}]' "IdS: re-enabled Playbook and Intent Router restored"

expect_fail 'group "admins" is bound to both "suite_admin" and "viewer" for agent_memory' "duplicate group per product" \
  "${UMBRELLA[@]}" --set-json 'global.iris.auth.roleBindings=[{"group":"admins","role":"suite_admin"},{"group":"admins","role":"viewer","product":"agent_memory"}]'

echo "== redis-onprem.deployment strategy and redis-onprem.pdb =="
has() { grep -qxF -- "$2" <<<"$1" || fail "$3: missing [$2]"; }
lacks() { ! grep -qF -- "$2" <<<"$1" || fail "$3: unexpected [$2]"; }
workload() { render -s templates/workloads.yaml --set workload.replicas=2 "$@"; }
STRATEGY='workload.strategy={"type":"RollingUpdate","rollingUpdate":{"maxUnavailable":0,"maxSurge":1}}'
out=$(workload)
lacks "$out" "strategy:" "strategy unset renders no strategy key"
lacks "$out" "kind: PodDisruptionBudget" "PDB disabled renders nothing"
out=$(workload --set-json "$STRATEGY")
has "$out" "  strategy:" "strategy set renders a strategy key"
has "$out" "    type: RollingUpdate" "strategy type verbatim"
has "$out" "      maxUnavailable: 0" "strategy maxUnavailable verbatim"
has "$out" "      maxSurge: 1" "strategy maxSurge verbatim"
out=$(workload --set workload.pdbEnabled=true --set workload.replicas=1)
lacks "$out" "kind: PodDisruptionBudget" "PDB enabled with one replica renders nothing"
out=$(workload --set workload.pdbEnabled=true)
has "$out" "kind: PodDisruptionBudget" "PDB enabled with two replicas"
has "$out" "  maxUnavailable: 1" "PDB allows one unavailable Pod"
has "$out" "      app.kubernetes.io/component: server" "PDB selects the Deployment component"
out=$(workload --set workload.pdbEnabled=true --set workload.autoscalingEnabled=true --set workload.minReplicas=2 --set workload.replicas=1)
has "$out" "kind: PodDisruptionBudget" "autoscaling minReplicas 2 renders a PDB"
out=$(workload --set workload.pdbEnabled=true --set workload.autoscalingEnabled=true --set workload.minReplicas=1)
lacks "$out" "kind: PodDisruptionBudget" "autoscaling minReplicas 1 renders nothing, whatever replicas says"

echo "== redis-onprem.deployment config revision (global.iris.configRevision) =="
out=$(workload)
lacks "$out" "iris.redis.io/config-revision" "configRevision unset renders no annotation"
out=$(workload --set global.iris.configRevision=7)
has "$out" '        iris.redis.io/config-revision: "7"' "configRevision lands on the pod template"
printf 'global:\n  iris:\n    configRevision: 20261119\n' >"$fixture/revision.yaml"
out=$(workload -f "$fixture/revision.yaml")
has "$out" '        iris.redis.io/config-revision: "20261119"' "a values-file integer renders without an exponent"
out=$(workload --set-json global.iris.configRevision=1.5)
has "$out" '        iris.redis.io/config-revision: "1.5"' "a fractional number keeps its digits"
out=$(workload --set global.iris.configRevision=7 --set workload.wrapRoot=true)
has "$out" '        iris.redis.io/config-revision: "7"' "configRevision found through a caller context holding the root"
out=$(workload --set global.iris.configRevision=7 --set-json 'workload.podAnnotations={"iris.redis.io/config-revision":"local","a":"b"}')
has "$out" "        iris.redis.io/config-revision: local" "a local annotation on the same key wins"
has "$out" "        a: b" "other local annotations kept beside the revision"
out=$(workload --set-json 'workload.podAnnotations={"a":"b"}')
has "$out" "        a: b" "standalone renders the local annotations unchanged"
lacks "$out" "iris.redis.io/config-revision" "standalone renders no revision"

echo "== redis-onprem.securityProfileTest security contexts =="
assert_hook_context() {
  has "$1" '    "helm.sh/hook": test' "the security-profile Pod is a Helm test"
  has "$1" "    runAsNonRoot: true" "the hook requires non-root execution"
  has "$1" "      type: RuntimeDefault" "the hook uses the runtime seccomp profile"
  has "$1" "        allowPrivilegeEscalation: false" "the hook cannot escalate privileges"
  has "$1" "            - ALL" "the hook drops all capabilities"
}
out=$(render --show-only templates/workloads.yaml --set securityProfileTest=true)
assert_hook_context "$out"
has "$out" "    runAsUser: 65532" "Kubernetes uses a numeric non-root user"
has "$out" "    runAsGroup: 65532" "Kubernetes uses a numeric non-root group"
out=$(render --show-only templates/workloads.yaml --set securityProfileTest=true --api-versions security.openshift.io/v1)
assert_hook_context "$out"
lacks "$out" "runAsUser:" "OpenShift assigns the user ID"
lacks "$out" "runAsGroup:" "OpenShift uses namespace defaults for group IDs"
out=$(render --show-only templates/workloads.yaml --set securityProfileTest=true --api-versions security.openshift.io/v1 \
  --set global.openshiftUseNamespaceIDs=false)
assert_hook_context "$out"
has "$out" "    runAsUser: 65532" "OpenShift anyuid keeps the numeric non-root user"
has "$out" "    runAsGroup: 65532" "OpenShift anyuid keeps the numeric group"

echo "== redis-onprem.serverTLS.* through redis-onprem.deployment (MOD-20903) =="
PROBE='workload.livenessProbe={"httpGet":{"path":"/health/liveness","port":"http"}}'
out=$(workload --set-json "$PROBE")
lacks "$out" "scheme: HTTPS" "no serverTLS keeps the HTTP probe"
lacks "$out" "server-tls" "no serverTLS mounts nothing"
out=$(workload --set-json "$PROBE" --set workload.serverTLS.certSecret=svc-tls)
has "$out" "              scheme: HTTPS" "certSecret switches the probe to HTTPS"
has "$out" "              mountPath: /etc/iris/server-tls" "certSecret mounts the certificate"
has "$out" '            secretName: "svc-tls"' "certSecret is the Secret of the volume"
lacks "$out" "client-ca" "no clientCASecret mounts no client CA"
has "$out" 'config: {"cert_file":"/etc/iris/server-tls/tls.crt","key_file":"/etc/iris/server-tls/tls.key"}' "config without a client CA"
has "$out" "scheme: https" "scheme helper"
out=$(workload --set-json "$PROBE" --set-string workload.serverTLS.certSecret=false --set-string workload.serverTLS.clientCASecret=0 --set-string workload.serverTLS.clientCAKey=123)
has "$out" '            secretName: "false"' "boolean-looking server Secret name remains a string"
has "$out" '            secretName: "0"' "numeric client CA Secret name remains a string"
has "$out" '              - key: "123"' "clientCAKey selects a string key"
has "$out" '                path: "123"' "the client CA mount uses a string path"
has "$out" 'config: {"cert_file":"/etc/iris/server-tls/tls.crt","client_ca_file":"/etc/iris/client-ca/123","key_file":"/etc/iris/server-tls/tls.key"}' "config with a client CA"
expect_fail "tls.server.clientCASecret needs tls.server.certSecret" "client CA without a certificate" \
  -s templates/workloads.yaml --set workload.replicas=1 --set workload.serverTLS.clientCASecret=agents-ca
expect_fail "tls.server.certSecret must be a string" "boolean certificate name without --set-string" \
  -s templates/workloads.yaml --set workload.replicas=1 --set workload.serverTLS.certSecret=false
expect_fail "tls.server.clientCASecret must be a string" "numeric client CA Secret name without --set-string" \
  -s templates/workloads.yaml --set workload.replicas=1 --set workload.serverTLS.certSecret=svc-tls --set workload.serverTLS.clientCASecret=0
expect_fail "tls.server.clientCAKey must be a string" "numeric client CA key without --set-string" \
  -s templates/workloads.yaml --set workload.replicas=1 --set workload.serverTLS.certSecret=svc-tls --set workload.serverTLS.clientCASecret=agents-ca --set workload.serverTLS.clientCAKey=123

echo "== redis-onprem.suite.workloadIdentity: OpenShift issuer default (MOD-19344 A8) =="
OPENSHIFT=(--api-versions security.openshift.io/v1)
SHORT_JWKS=https://kubernetes.default.svc/openid/v1/jwks
out=$(render "${UMBRELLA[@]}")
expect "$out" workloadIdentity "{\"issuer\":\"https://kubernetes.default.svc.cluster.local\",\"jwksURI\":\"$SHORT_JWKS\"}" "without the OpenShift API: long issuer, short JWKS host"
out=$(render "${UMBRELLA[@]}" --set global.iris.clusterDomain=corp.example)
expect "$out" workloadIdentity "{\"issuer\":\"https://kubernetes.default.svc.corp.example\",\"jwksURI\":\"$SHORT_JWKS\"}" "issuer follows clusterDomain, the JWKS host does not"
out=$(render "${UMBRELLA[@]}" "${OPENSHIFT[@]}")
expect "$out" workloadIdentity "{\"issuer\":\"https://kubernetes.default.svc\",\"jwksURI\":\"$SHORT_JWKS\"}" "with the OpenShift API: short form"
expect "$out" workloadIdentity.legacy '{"issuer":"https://kubernetes.default.svc.cluster.local","jwksURI":"https://kubernetes.default.svc.cluster.local/openid/v1/jwks"}' "legacy ignores the OpenShift API"
for api in "" "${OPENSHIFT[*]}"; do
  # shellcheck disable=SC2086 # $api is empty or one flag and its value
  out=$(render "${UMBRELLA[@]}" $api --set global.iris.workloadIdentity.issuer=https://oidc.eks/id/1)
  expect "$out" workloadIdentity '{"issuer":"https://oidc.eks/id/1","jwksURI":"https://oidc.eks/id/1/openid/v1/jwks"}' "explicit issuer wins [$api]"
  # shellcheck disable=SC2086
  out=$(render "${UMBRELLA[@]}" $api --set global.iris.workloadIdentity.issuer=https://kubernetes.default.svc.cluster.local)
  expect "$out" workloadIdentity "{\"issuer\":\"https://kubernetes.default.svc.cluster.local\",\"jwksURI\":\"$SHORT_JWKS\"}" "explicit in-cluster issuer keeps the short JWKS host [$api]"
  # shellcheck disable=SC2086
  out=$(render "${UMBRELLA[@]}" $api --set global.iris.workloadIdentity.issuer=https://kubernetes.default.svc.other.example)
  expect "$out" workloadIdentity '{"issuer":"https://kubernetes.default.svc.other.example","jwksURI":"https://kubernetes.default.svc.other.example/openid/v1/jwks"}' "issuer outside clusterDomain is not mapped [$api]"
  # shellcheck disable=SC2086
  out=$(render "${UMBRELLA[@]}" $api --set global.iris.workloadIdentity.jwksURI=https://jwks.example/keys)
  issuer=https://kubernetes.default.svc.cluster.local
  [[ -n $api ]] && issuer=https://kubernetes.default.svc
  expect "$out" workloadIdentity "{\"issuer\":\"$issuer\",\"jwksURI\":\"https://jwks.example/keys\"}" "explicit jwksURI wins [$api]"
done
# A product's own issuer: either in-cluster form gets the short JWKS host; another issuer its own
# default, without the global jwksURI; the derived issuer keeps the global jwksURI.
for issuer in https://kubernetes.default.svc https://kubernetes.default.svc.cluster.local; do
  expect "$(render "${OPENSHIFT[@]}" --set issuer=$issuer)" workloadIdentity.issuer "{\"issuer\":\"$issuer\",\"jwksURI\":\"$SHORT_JWKS\"}" "own in-cluster issuer $issuer"
done
out=$(render "${UMBRELLA[@]}" --set global.iris.workloadIdentity.jwksURI=https://jwks.example/keys --set issuer=https://oidc.eks/id/1)
expect "$out" workloadIdentity.issuer '{"issuer":"https://oidc.eks/id/1","jwksURI":"https://oidc.eks/id/1/openid/v1/jwks"}' "own issuer ignores the global jwksURI"
out=$(render "${UMBRELLA[@]}" --set global.iris.workloadIdentity.jwksURI=https://jwks.example/keys --set issuer=https://kubernetes.default.svc.cluster.local)
expect "$out" workloadIdentity.issuer '{"issuer":"https://kubernetes.default.svc.cluster.local","jwksURI":"https://jwks.example/keys"}' "own issuer equal to the derived one keeps the global jwksURI"

echo "== redis-onprem.jwksCredential.enabled: only the fixed in-cluster service name (MOD-19344 A2) =="
for uri in \
  "$SHORT_JWKS" \
  https://kubernetes.default.svc:443/openid/v1/jwks \
  https://kubernetes.default.svc:/openid/v1/jwks; do
  expect "$(render --set jwksURI="$uri")" jwksCredential "true" "credential for $uri"
done
expect "$(render "${UMBRELLA[@]}" --set global.iris.clusterDomain=corp.example --set jwksURI=https://kubernetes.default.svc.corp.example/openid/v1/jwks)" jwksCredential "" "no credential for the long host of the configured clusterDomain"
for uri in \
  "" \
  https://kubernetes.default.svc.cluster.local/openid/v1/jwks \
  https://kubernetes.default.svc.cluster.local:443/openid/v1/jwks \
  https://oidc.eks.us-east-1.amazonaws.com/id/ABC/keys \
  https://container.googleapis.com/v1/projects/p/locations/l/clusters/c/jwks \
  https://jwks.example/openid/v1/jwks \
  http://kubernetes.default.svc/openid/v1/jwks \
  https://kubernetes.default.svc:6443/openid/v1/jwks \
  https://kubernetes.default.svc/openid/v1/jwks/ \
  https://kubernetes.default.svc/keys \
  "https://kubernetes.default.svc/openid/v1/jwks?a=b" \
  "https://kubernetes.default.svc/openid/v1/jwks?" \
  "https://kubernetes.default.svc/openid/v1/jwks#f" \
  https://user@kubernetes.default.svc/openid/v1/jwks \
  https://@kubernetes.default.svc/openid/v1/jwks \
  https://kubernetes.default.svc/openid%2Fv1%2Fjwks \
  https://kubernetes.default.svc/openid/v1/%6Awks \
  https://kubernetes.default.svc.evil.example/openid/v1/jwks \
  https://KUBERNETES.default.svc/openid/v1/jwks; do
  expect "$(render --set-string jwksURI="$uri")" jwksCredential "" "no credential for [$uri]"
done

echo "== redis-onprem.jwksCredential volume, mount and config =="
out=$(render -s templates/jwks-credential.yaml --set jwksCredentialPod=true)
# Parse the output: the Go yq (GitHub runners) needs -o=json; the Python yq (Nix dev shell) prints JSON.
if yq --version 2>&1 | grep -q mikefarah; then json=$(yq -o=json . <<<"$out"); else json=$(yq . <<<"$out"); fi
# Exact objects, so a missing projected.sources, an audience or a subPath fails.
want='[{"name":"jwks-credential","projected":{"sources":[{"serviceAccountToken":{"path":"token","expirationSeconds":3600}},{"configMap":{"name":"kube-root-ca.crt","items":[{"key":"ca.crt","path":"ca.crt"}]}}]}}]'
jq -e --argjson want "$want" '.volumes == $want' <<<"$json" >/dev/null ||
  fail "volumes: got [$(jq -c .volumes <<<"$json")], want [$want]"
want='[{"name":"jwks-credential","mountPath":"/var/run/iris/jwks","readOnly":true}]'
jq -e --argjson want "$want" '.volumeMounts == $want' <<<"$json" >/dev/null ||
  fail "volumeMounts: got [$(jq -c .volumeMounts <<<"$json")], want [$want]"
want='{"jwks_ca_file":"/var/run/iris/jwks/ca.crt","jwks_token_file":"/var/run/iris/jwks/token"}'
jq -e --argjson want "$want" '.config == $want' <<<"$json" >/dev/null ||
  fail "config: got [$(jq -c .config <<<"$json")], want [$want]"

if (( failures > 0 )); then
  echo "$failures suite helper assertion(s) failed" >&2
  exit 1
fi
echo "All suite helper assertions passed."

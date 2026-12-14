{{/*
redis-iris suite helpers (TDD MOD-19479 "Values precedence"). A product chart resolves every
suite-wide field through these so one global.iris block configures the whole suite while a
standalone install renders exactly as before.

Precedence:
  standalone (no global.iris)  the local value when set, else the per-call default
  umbrella (global.iris set)   the global value, else its contract default; a set local value
                               that differs fails the render, naming <prefix><path>
Unset markers: nil (absent or null) and "" mean unset. An explicit [] / {} / false is a value.

Every helper takes a dict with root (the chart root) and, where a local value can conflict,
prefix (the umbrella alias with a trailing dot, e.g. "memory."). Lists and maps come back as
JSON; read them with fromJson / fromJsonArray (both in Helm v3.10).
*/}}

{{- define "redis-onprem.suite.iris" -}}
{{- toJson (default (dict) (default (dict) .Values.global).iris) -}}
{{- end }}

{{/* "true" under the redis-iris umbrella, else "". Call with the chart root. */}}
{{- define "redis-onprem.suite.enabled" -}}
{{- if (default (dict) .Values.global).iris -}}true{{- end -}}
{{- end }}

{{/*
Core resolution. Returns JSON {"value": <resolved>}.
  root, prefix
  path           local field path, relative to the chart (e.g. tenantId)
  local          the chart's local value
  globalPath     list of keys under global.iris (e.g. (list "auth" "oidc" "audience"))
  globalDefault  contract default under the umbrella when the global key is unset
  default        standalone default when the local value is unset
*/}}
{{- define "redis-onprem.suite.value" -}}
{{- if include "redis-onprem.suite.enabled" .root -}}
{{- $g := include "redis-onprem.suite.iris" .root | fromJson -}}
{{- range $k := .globalPath -}}
{{- $g = index ((kindIs "map" $g) | ternary $g (dict)) $k -}}
{{- end -}}
{{- if or (kindIs "invalid" $g) (and (kindIs "string" $g) (eq $g "")) -}}
{{- $g = .globalDefault -}}
{{- end -}}
{{- include "redis-onprem.suite.owned" (dict "prefix" .prefix "path" .path "local" .local "derived" $g "source" (printf "global.iris.%s" (join "." .globalPath))) -}}
{{- else -}}
{{- $set := not (or (kindIs "invalid" .local) (and (kindIs "string" .local) (eq .local ""))) -}}
{{- toJson (dict "value" ($set | ternary .local .default)) -}}
{{- end -}}
{{- end }}

{{/*
A value the suite owns under the umbrella: returns JSON {"value": derived}, and fails, naming
<prefix><path>, when the local value is set and differs. Call it only under the umbrella.
A nil derived value means the suite leaves the field off (no IdP, say), so an empty local value
(false, [], {}, the old chart defaults) agrees with it.
  prefix, path, local, derived
  source  what derived comes from (default "the value redis-iris derives from global.iris")
*/}}
{{- define "redis-onprem.suite.owned" -}}
{{- $set := not (or (kindIs "invalid" .local) (and (kindIs "string" .local) (eq .local ""))) -}}
{{- $off := kindIs "invalid" .derived -}}
{{- if and $set (not (and $off (empty .local))) (ne (toJson .local) (toJson .derived)) -}}
{{- $source := default "the value redis-iris derives from global.iris" .source -}}
{{- fail (printf "%s%s (%s) conflicts with %s; remove the product value" (default "" .prefix) .path (toJson .local) ($off | ternary (printf "%s, which leaves it unset" $source) (printf "%s (%s)" $source (toJson .derived)))) -}}
{{- end -}}
{{- toJson (dict "value" .derived) -}}
{{- end }}

{{/*
Tenant. Takes root, prefix, path (default tenantId), local, default (standalone).
With global.iris.auth.oidc.tenantIdClaim (the multi-tenant mode) there is no fixed tenant: the
tenant is "" and each operator token names its tenant in that claim.
*/}}
{{- define "redis-onprem.suite.tenantId" -}}
{{- $claim := include "redis-onprem.suite.tenantIdClaim" (dict "root" .root) -}}
{{- if $claim -}}
{{- $tenant := (include "redis-onprem.suite.value" (dict "root" .root "path" "tenantId" "globalPath" (list "tenantId") "globalDefault" "" "default" "") | fromJson).value -}}
{{- if $tenant -}}
{{- fail (printf "global.iris.tenantId (%q) gives one tenant, and global.iris.auth.oidc.tenantIdClaim (%q) gives more than one tenant; set only one of them" (toString $tenant) $claim) -}}
{{- end -}}
{{- if not (or (kindIs "invalid" .local) (eq (toString .local) "")) -}}
{{- fail (printf "%s%s (%q) gives one tenant, and global.iris.auth.oidc.tenantIdClaim (%q) gives more than one tenant; remove the product value" (default "" .prefix) (default "tenantId" .path) (toString .local) $claim) -}}
{{- end -}}
{{- end -}}
{{- (include "redis-onprem.suite.value" (dict "root" .root "prefix" .prefix "path" (default "tenantId" .path) "local" .local "globalPath" (list "tenantId") "globalDefault" (ternary "" "default" (ne $claim "")) "default" (default "" .default)) | fromJson).value -}}
{{- end }}

{{/*
The token claim that names the tenant in the multi-tenant mode: global.iris.auth.oidc.tenantIdClaim
under the umbrella, else "". Takes root. Unset markers and a missing auth or oidc block mean no claim.
*/}}
{{- define "redis-onprem.suite.tenantIdClaim" -}}
{{- trim (toString (include "redis-onprem.suite.value" (dict "root" .root "path" "tenantIdClaim" "globalPath" (list "auth" "oidc" "tenantIdClaim") "globalDefault" "" "default" "") | fromJson).value) -}}
{{- end }}

{{/* Cluster DNS domain. Takes root, prefix, path (default clusterDomain), local. */}}
{{- define "redis-onprem.suite.clusterDomain" -}}
{{- (include "redis-onprem.suite.value" (dict "root" .root "prefix" .prefix "path" (default "clusterDomain" .path) "local" .local "globalPath" (list "clusterDomain") "globalDefault" "cluster.local" "default" "cluster.local") | fromJson).value -}}
{{- end }}

{{/* <name>.<namespace>.svc.<clusterDomain>. Takes root, name, and the clusterDomain args. */}}
{{- define "redis-onprem.suite.fqdn" -}}
{{- printf "%s.%s.svc.%s" .name .root.Release.Namespace (include "redis-onprem.suite.clusterDomain" .) -}}
{{- end }}

{{/*
License Secret reference as JSON {existingSecret, secretKey}. Takes root, prefix, path (default
license), local (the chart's license map), defaultSecretKey (standalone).
*/}}
{{- define "redis-onprem.suite.license" -}}
{{- $local := default (dict) .local -}}
{{- $path := default "license" .path -}}
{{- $secret := include "redis-onprem.suite.value" (dict "root" .root "prefix" .prefix "path" (printf "%s.existingSecret" $path) "local" $local.existingSecret "globalPath" (list "license" "existingSecret") "globalDefault" "iris-license" "default" "") | fromJson -}}
{{- $key := include "redis-onprem.suite.value" (dict "root" .root "prefix" .prefix "path" (printf "%s.secretKey" $path) "local" $local.secretKey "globalPath" (list "license" "secretKey") "globalDefault" "license.key" "default" (default "" .defaultSecretKey)) | fromJson -}}
{{- toJson (dict "existingSecret" $secret.value "secretKey" $key.value) -}}
{{- end }}

{{/*
global.* fallbacks outside global.iris, unchanged from the per-chart helpers they replace: the
local value wins, then global.<field>. Call with the chart root.
*/}}
{{- define "redis-onprem.suite.securityProfile" -}}
{{- $global := default (dict) (default (dict) .Values.global).security -}}
{{- default (default "" $global.profile) (default (dict) .Values.security).profile -}}
{{- end }}

{{- define "redis-onprem.suite.caCertSecret" -}}
{{- $global := default (dict) (default (dict) .Values.global).tls -}}
{{- default (default "" $global.caCertSecret) (default (dict) .Values.tls).caCertSecret -}}
{{- end }}

{{- define "redis-onprem.suite.imagePullSecrets" -}}
{{- toJson (default (default (list) (default (dict) .Values.global).imagePullSecrets) .Values.imagePullSecrets) -}}
{{- end }}

{{/*
OIDC validation inputs as JSON {issuer, accessTokenIssuer, jwksURI, audience, roleClaims,
allowInsecureTransport}. Takes root, prefix,
  local     map of the chart's local values keyed by the names above (any subset)
  paths     map of their local field paths, same keys
  defaults  standalone defaults, same keys (audience and roleClaims typically)
accessTokenIssuer falls back to issuer. allowInsecureTransport is the token validators' flag: true
when jwksURI, the only URL they fetch, is http:// and the security profile is not fips. They only
compare issuer / accessTokenIssuer with a token's iss, so an http:// one (AD FS) needs no insecure
transport; the UI, which also fetches the discovery issuer, adds that itself.
*/}}
{{- define "redis-onprem.suite.oidc" -}}
{{- $local := default (dict) .local -}}
{{- $paths := default (dict) .paths -}}
{{- $defaults := mergeOverwrite (dict "issuer" "" "accessTokenIssuer" "" "jwksURI" "" "audience" "") (default (dict) .defaults) -}}
{{- $globalDefaults := dict "issuer" "" "accessTokenIssuer" "" "jwksURI" "" "audience" "api://redis-iris" "roleClaims" (list "groups") -}}
{{- $out := dict -}}
{{- range $f := list "issuer" "accessTokenIssuer" "jwksURI" "audience" "roleClaims" -}}
{{- $r := include "redis-onprem.suite.value" (dict "root" $.root "prefix" $.prefix "path" (default $f (index $paths $f)) "local" (index $local $f) "globalPath" (list "auth" "oidc" $f) "globalDefault" (index $globalDefaults $f) "default" (index $defaults $f)) | fromJson -}}
{{- $_ := set $out $f $r.value -}}
{{- end -}}
{{- $_ := set $out "accessTokenIssuer" (default (default "" $out.issuer) $out.accessTokenIssuer) -}}
{{- $_ := set $out "allowInsecureTransport" (and (hasPrefix "http://" $out.jwksURI) (ne (include "redis-onprem.suite.securityProfile" .root) "fips")) -}}
{{- toJson $out -}}
{{- end }}

{{/*
ServiceAccount token issuer for workload identity as JSON {issuer, jwksURI}. The issuer defaults
to https://kubernetes.default.svc when the cluster serves security.openshift.io/v1 (the OpenShift
issuer, MOD-19344 A8), else to https://kubernetes.default.svc.<clusterDomain>. An offline render
without --api-versions gets the long form. When the issuer is the in-cluster API server
(https://kubernetes.default.svc or https://kubernetes.default.svc.<clusterDomain>), the default
jwksURI is https://kubernetes.default.svc/openid/v1/jwks: the key-set download, which carries the
plane's token (redis-onprem.jwksCredential.enabled), goes to the fixed service name and never to a
host in the operator's clusterDomain zone; otherwise it is <issuer>/openid/v1/jwks. Takes root and,
optionally, issuer: a product's own issuer (a standalone chart value); when it differs from the
derived one, the result is that issuer and its default jwksURI by the same rule, and
global.iris.workloadIdentity.jwksURI does not apply. With legacy true, returns the block the 1.1
charts derived instead (the long issuer, <issuer>/openid/v1/jwks, no OpenShift default), so a
chart can accept a local value that restates it on upgrade.
*/}}
{{- define "redis-onprem.suite.workloadIdentity" -}}
{{- $wi := default (dict) (include "redis-onprem.suite.iris" .root | fromJson).workloadIdentity -}}
{{- $long := printf "https://kubernetes.default.svc.%s" (include "redis-onprem.suite.clusterDomain" (dict "root" .root)) -}}
{{- if .legacy -}}
{{- $issuer := default $long $wi.issuer -}}
{{- toJson (dict "issuer" $issuer "jwksURI" (default (printf "%s/openid/v1/jwks" $issuer) $wi.jwksURI)) -}}
{{- else -}}
{{- $default := $long -}}
{{- if .root.Capabilities.APIVersions.Has "security.openshift.io/v1" -}}
{{- $default = "https://kubernetes.default.svc" -}}
{{- end -}}
{{- $issuer := default $default $wi.issuer -}}
{{- $jwksURI := $wi.jwksURI -}}
{{- if and .issuer (ne .issuer $issuer) -}}
{{- $issuer = .issuer -}}
{{- $jwksURI = "" -}}
{{- end -}}
{{- $jwks := printf "%s/openid/v1/jwks" $issuer -}}
{{- if has $issuer (list "https://kubernetes.default.svc" $long) -}}
{{- $jwks = "https://kubernetes.default.svc/openid/v1/jwks" -}}
{{- end -}}
{{- toJson (dict "issuer" $issuer "jwksURI" (default $jwks $jwksURI)) -}}
{{- end -}}
{{- end }}

{{/*
"true" when global.iris.products.<product>.enabled. Takes root, product: the products key
(memory, playbook, lens, contextGateway, intent) or the canonical id (agent_memory, context_gateway).
*/}}
{{- define "redis-onprem.suite.productEnabled" -}}
{{- $key := index (dict "agent_memory" "memory" "context_gateway" "contextGateway") .product | default .product -}}
{{- $products := default (dict) (include "redis-onprem.suite.iris" .root | fromJson).products -}}
{{- if dig $key "enabled" false $products -}}true{{- end -}}
{{- end }}

{{- define "redis-onprem.suite.roleBindings.raw" -}}
{{- toJson (default (list) (dig "auth" "roleBindings" (list) (include "redis-onprem.suite.iris" .root | fromJson))) -}}
{{- end }}

{{/*
group -> role for one canonical product id (agent_memory, playbook, lens, context_gateway,
intent, identity): that product's bindings plus suite scope. A group bound to two roles fails. JSON map.
Takes root, product.
*/}}
{{- define "redis-onprem.suite.roleMappings" -}}
{{- $out := dict -}}
{{- range $b := include "redis-onprem.suite.roleBindings.raw" . | fromJsonArray -}}
{{- if or (not $b.product) (eq $b.product $.product) -}}
{{- if and (hasKey $out $b.group) (ne (index $out $b.group) $b.role) -}}
{{- fail (printf "global.iris.auth.roleBindings: group %q is bound to both %q and %q for %s" $b.group (index $out $b.group) $b.role $.product) -}}
{{- end -}}
{{- $_ := set $out $b.group $b.role -}}
{{- end -}}
{{- end -}}
{{- toJson $out -}}
{{- end }}

{{/*
UI sso.roleMappings: product -> group -> role for every enabled product and identity (always),
suite scope copied under each. JSON map. Takes root.
*/}}
{{- define "redis-onprem.suite.ui.roleMappings" -}}
{{- $out := dict -}}
{{- range $p := list "agent_memory" "playbook" "lens" "context_gateway" "intent" "identity" -}}
{{- if or (eq $p "identity") (include "redis-onprem.suite.productEnabled" (dict "root" $.root "product" $p)) -}}
{{- $_ := set $out $p (include "redis-onprem.suite.roleMappings" (dict "root" $.root "product" $p) | fromJson) -}}
{{- end -}}
{{- end -}}
{{- toJson $out -}}
{{- end }}

{{/*
Identity Service controlAuth.roleBindings: {claim_value, role, scope, product}. Suite scope ->
scope global; product scope -> scope product with the IdS product id, only for enabled products;
identity bindings are UI-only and dropped. JSON list. Takes root.
*/}}
{{- define "redis-onprem.suite.ids.roleBindings" -}}
{{- $ids := dict "agent_memory" "memory" "playbook" "playbook" "lens" "lens" "context_gateway" "context-gateway" "intent" "intent" -}}
{{- $out := list -}}
{{- range $b := include "redis-onprem.suite.roleBindings.raw" . | fromJsonArray -}}
{{- if not $b.product -}}
{{- $out = append $out (dict "claim_value" $b.group "role" $b.role "scope" "global") -}}
{{- else if and (hasKey $ids $b.product) (include "redis-onprem.suite.productEnabled" (dict "root" $.root "product" $b.product)) -}}
{{- $out = append $out (dict "claim_value" $b.group "role" $b.role "scope" "product" "product" (index $ids $b.product)) -}}
{{- end -}}
{{- end -}}
{{- toJson $out -}}
{{- end }}

{{/*
Identity Service credential under the umbrella as JSON {existingSecret, secretKey}: the supplied
aggregate Secret, else the product's generated one, with the key named after the credential:
  dataplane     global.iris.secrets.dataplaneServiceCredentials (generated:
                iris-<product>-dataplane-credential), key <product>-dp
  controlplane  global.iris.secrets.controlplaneInternalTokens (generated:
                iris-<product>-internal-token), key <product>
Takes root, product (memory, playbook, ...), credential (dataplane|controlplane), and optionally
local + field: a local existingSecret naming another Secret fails, naming field. Standalone
returns {}.
*/}}
{{- define "redis-onprem.suite.credential" -}}
{{- if not (include "redis-onprem.suite.enabled" .root) -}}
{}
{{- else -}}
{{- $c := index (dict
  "dataplane" (dict "aggregate" "dataplaneServiceCredentials" "generated" (printf "iris-%s-dataplane-credential" .product) "key" (printf "%s-dp" .product))
  "controlplane" (dict "aggregate" "controlplaneInternalTokens" "generated" (printf "iris-%s-internal-token" .product) "key" .product)) .credential -}}
{{- $secret := default $c.generated (dig "secrets" $c.aggregate "existingSecret" "" (include "redis-onprem.suite.iris" .root | fromJson)) -}}
{{- if and .local (ne .local $secret) -}}
{{- fail (printf "%s (%q) conflicts with the suite's %q (global.iris.secrets.%s.existingSecret): under redis-iris the suite supplies this credential; unset %s" .field .local $secret $c.aggregate .field) -}}
{{- end -}}
{{- toJson (dict "existingSecret" $secret "secretKey" $c.key) -}}
{{- end -}}
{{- end }}

{{/*
The suite's Identity Service Runtime as JSON {baseURL, allowInsecureTransport}: plain http inside
the cluster at 1.0. Takes root.
*/}}
{{- define "redis-onprem.suite.identityService" -}}
{{- /* Product charts render before the umbrella's own guard, which would name this. */ -}}
{{- if and (include "redis-onprem.suite.enabled" .root) (eq (include "redis-onprem.suite.securityProfile" .root) "fips") -}}
{{- fail "global.security.profile: fips is not supported by redis-iris 0.1; FIPS support is planned for redis-iris 1.1" -}}
{{- end -}}
{{- toJson (dict "baseURL" (printf "http://%s:9200" (include "redis-onprem.suite.fqdn" (dict "root" .root "name" "iris-identity-service"))) "allowInsecureTransport" true) -}}
{{- end }}

{{/*
Pod template annotations as YAML ("" when none): the caller's podAnnotations, plus
iris.redis.io/config-revision when global.iris.configRevision is set, so changing that one value
rolls every Deployment. The caller's own annotation wins on that key. Takes root (the chart root,
or a caller context holding it under root, as Context Gateway passes) and podAnnotations.
*/}}
{{- define "redis-onprem.suite.podAnnotations" -}}
{{- $root := .root -}}
{{- if not (hasKey $root "Values") }}{{ $root = $root.root }}{{ end -}}
{{- $out := deepCopy (default (dict) .podAnnotations) -}}
{{- $raw := dig "iris" "configRevision" "" (default (dict) $root.Values.global) -}}
{{- /* A values-file number is a float64, which toString prints with an exponent. */ -}}
{{- $revision := toString $raw -}}
{{- if and (kindIs "float64" $raw) (eq $raw (floor $raw)) }}{{ $revision = printf "%.0f" $raw }}{{ end -}}
{{- if $revision -}}
{{- $out = merge $out (dict "iris.redis.io/config-revision" $revision) -}}
{{- end -}}
{{- with $out }}{{ toYaml . }}{{ end -}}
{{- end }}

# Install Context Gateway with external Identity Service

Use the [release and operations runbook](https://github.com/redislabsdev/iris/blob/main/docs/runbooks/context-gateway-onprem-release.md)
to publish a release, install a pinned public chart, and verify upgrade, rollback,
and uninstall. Release automation does not establish that a version is already
public or that an upgrade pair is compatible; verify the selected versions first.

This chart installs one tenant's control plane and data plane. It does not
install Identity Service, Redis, Vault, CSI drivers, or secret-provider resources.
The intended GA deployment uses a global Helm release for one tenant, with one
Identity Service deployment and one deployment of each enabled product. The
global chart supplies the same tenant ID to the product charts. A second tenant
uses a separate global release, or one standalone release of this chart serves
all tenants in the [multi-tenant mode](#multi-tenant-mode). The component
installation steps below describe the configuration contract and support local
validation.

Use separately managed metadata Redis, credential Redis, and customer databases.
Use a separate Redis ACL user for credentials. Redis endpoint aliases do not prove
database separation; check the actual Redis deployment.

## Prepare files and install the package

1. Configure the external Identity Service release for product
   `context-gateway`, following the
   [Identity Service product contract](#configure-the-identity-service-release)
   below. In that chart's values:
   - `runtime.serviceCredentials[]` holds the data plane's runtime credential
     with `allowedOperations: [api-key-introspect]` and
     `allowedProducts: [context-gateway]`, from the same Secret as
     `dataplane.runtimeToken`. If the data plane uses `auth.oidc` or a service
     subject, also add `subject-grant-lookup` to `allowedOperations`. A service
     subject is a `jwt_subjects` entry with the `identity_service` authority.
   - `productValidation.products.context-gateway.baseURL` reaches the
     control-plane Service. With release name `gateway`, that URL is
     `http://gateway-redis-context-gateway-controlplane:9100` in the same
     namespace. Its `credential` uses the same Secret as
     `controlplane.internalToken`.
   - `runtime.apiKeyTenant.singleTenantID` equals this chart's `tenantId`.
     The control plane refuses grant callbacks that name another tenant.

   Identity Service already knows resource type `gateway` with actions `use`
   and `full`; agent keys carry those grants and need no extra setting.
   Keep the Identity Service Control API credential separate from all three
   Gateway credentials.
2. Prepare two protected YAML files for the default Redis credential backend.
   `metadata.yaml` contains the metadata Redis connection:

   ```yaml
   metadata_db:
     urls: ["rediss://metadata-user:REPLACE@metadata.example.com:6379"]
   ```

   `credential-redis.yaml` contains the separate credential Redis connection:

   ```yaml
   credential_storage:
     redis:
       urls: ["rediss://credential-user:REPLACE@credentials.example.com:6379"]
   ```

   Keep real URLs and passwords only in these protected files. The operator
   provisions the Redis databases and their ACL users. These connections have
   different purposes; a Kubernetes Secret's name does not create either database.
   Also provision at least one customer database and follow the
   [database connection example](#tune-application-defaults-and-kubernetes-workloads)
   below to create its Secret and configure its registry entry before installing.
3. Generate a base64-encoded 32-byte encryption key and create external Secrets.
   Supply a valid Context Gateway license and three distinct credential files.

   ```bash
   umask 077
   openssl rand -base64 32 > k1
   kubectl create secret generic gateway-metadata --from-file=config.yaml=metadata.yaml
   kubectl create secret generic gateway-credential-redis --from-file=config.yaml=credential-redis.yaml
   kubectl create secret generic gateway-keyring --from-file=k1
   kubectl create secret generic gateway-license --from-file=license=/secure/gateway-license
   kubectl create secret generic gateway-admin --from-file=token=/secure/admin-token
   kubectl create secret generic gateway-grant-validation --from-file=token=/secure/grant-token
   kubectl create secret generic gateway-runtime --from-file=token=/secure/runtime-token
   ```

   These commands assume the current Kubernetes namespace is the installation
   namespace. The license must cover this product and deployment. No secret
   content belongs in a Helm `--set` argument.
4. Copy `examples/kubernetes-secret.yaml` and set the tenant, public data-plane
   URL, and external Identity Service URL. The public URL must be reachable by
   MCP clients. The chart exposes ClusterIP Services. Either configure your own
   ingress or gateway, or enable `dataplane.ingress`: one of its hosts must be
   the `publicBaseURL` host, route path `/` with `pathType: Prefix` and no
   rewrite annotation, and, for an `https` URL, have a `tls` entry with a
   `secretName`. The render fails otherwise. Preserve both the MCP request and
   response headers. `fullnameOverride` replaces the
   `<release>-redis-context-gateway` name prefix, and `security.profile` takes
   `""` (standard, the default; `standard` is an alias) or `fips`.
5. Install the selected public release after verifying publication through the
   runbook. Set `GATEWAY_VERSION` to that version. The package includes its pinned
   published library and needs no checkout or local image build:

   ```bash
   helm repo add redis-ai https://helm.redis.io/ai --force-update
   helm repo update redis-ai
   helm upgrade --install gateway redis-ai/redis-context-gateway --version "$GATEWAY_VERSION" \
     -f /secure/gateway-values.yaml --wait --timeout 5m
   kubectl rollout status deployment/gateway-redis-context-gateway-controlplane
   kubectl rollout status deployment/gateway-redis-context-gateway-dataplane
   ```

   Public releases use the chart's default image repositories and tags. For local
   development, package `context-gateway/helm` with `helm dependency build` and
   `helm package`, then supply both component images. Development-image checks
   do not establish production license enforcement or public artifact availability.

## Configure the Identity Service release

These are the values to set on the separately installed Identity Service chart
(`identity-service/helm`). The addresses assume both releases share one
namespace, this chart is installed as release `gateway`, and Identity Service is
installed as release `ids`. After changing a release name or Service port,
restate them here.

| Set on the Identity Service release | Value | Matching Context Gateway value |
|---|---|---|
| `runtime.serviceCredentials[]` | `name: context-gateway-dp`, `subject: context-gateway-dataplane`, `allowedOperations: [api-key-introspect]` (add `subject-grant-lookup` with `auth.oidc` or a service subject on the data plane), `allowedProducts: [context-gateway]`, `existingSecret` + `secretKey` | `dataplane.runtimeToken.existingSecret` + `secretKey`: the same Secret, mounted by the data plane |
| `productValidation.products.context-gateway.baseURL` | `http://gateway-redis-context-gateway-controlplane:9100` | The control-plane Service `<release>-redis-context-gateway-controlplane` on `controlplane.service.port` (default `9100`) |
| `productValidation.products.context-gateway.credential` | The control plane's grant-validation Secret and key | `controlplane.internalToken.existingSecret` + `secretKey` |
| `runtime.apiKeyTenant.singleTenantID` | The Gateway tenant, for example `default` | `tenantId`; they must be equal, or the control plane refuses every grant callback for another tenant |

The Gateway data plane reaches Identity Service through `identityService.baseURL`,
for example `http://ids-iris-identity-service:9200` (set
`identityService.allowInsecureTransport: true` for an in-cluster `http://` URL).

Identity Service configures one grant-validation endpoint per product. The global
release points it at its own Gateway control plane; routing one Identity Service
to independent Gateway deployments is outside this deployment model.

The callback carries a grant-validation credential. Kubernetes operators own
transport protection through the global deployment's service mesh or TLS proxy.
The HTTP examples describe application endpoints; this chart does not configure
transport encryption, and `security.profile: fips` does not encrypt this link.

Gateway agent-key grants need no extra Identity Service setting: it already
knows product `context-gateway`, resource type `gateway` and its actions `use`
(every MCP request on the Gateway) and `full` (implies `use`). Create agent
keys through the Identity Service Control API with a grant such as
`{product: context-gateway, resourceType: gateway, resourceId: <gateway-id>, actions: [use]}`;
grant validation calls the Gateway control plane to check that the Gateway
exists. A service subject gets its Gateway grants from IdS subject grants.
Thus each such grant needs an entry in `subjectGrants.allowed`, for example
`{product: context-gateway, resourceType: gateway, actions: [use]}`. Without a
service subject, no entry is necessary.

```yaml
# Identity Service chart values
runtime:
  apiKeyTenant:
    singleTenantID: default
  serviceCredentials:
    - name: context-gateway-dp
      subject: context-gateway-dataplane
      allowedOperations: [api-key-introspect]   # add subject-grant-lookup with auth.oidc or a service subject
      allowedProducts: [context-gateway]
      existingSecret: gateway-runtime
      secretKey: token
productValidation:
  products:
    context-gateway:
      baseURL: http://gateway-redis-context-gateway-controlplane:9100
      credential:
        existingSecret: gateway-grant-validation
        secretKey: token
```

When the Identity Service release also serves Memory or Playbook, add these
entries to its existing `serviceCredentials` list and `productValidation.products`
map; every product uses the one `singleTenantID`.

## Running under redis-iris

When the chart runs as the `contextGateway` dependency of the `redis-iris`
umbrella (`global.iris` is set), the umbrella sets `fullnameOverride:
redis-context-gateway` and the suite-wide settings come from `global.iris`
(TDD MOD-19479, "Values precedence"):

| Value | Under redis-iris |
| --- | --- |
| `tenantId` | `global.iris.tenantId` (default `default`) |
| `license.existingSecret`, `license.secretKey` | `global.iris.license.*` (defaults `iris-license`, `license.key`) |
| `identityService.baseURL`, `identityService.allowInsecureTransport` | the suite's Identity Service, `http://iris-identity-service.<namespace>.svc.<clusterDomain>:9200` |
| `dataplane.runtimeToken` | `global.iris.secrets.dataplaneServiceCredentials.existingSecret`, else generated `iris-context-gateway-dataplane-credential`; key `context-gateway-dp` |
| `controlplane.internalToken` | `global.iris.secrets.controlplaneInternalTokens.existingSecret`, else generated `iris-context-gateway-internal-token`; key `context-gateway` |
| `tls.caBundle` | `global.tls.caCertSecret` (key `ca.crt`) when the local bundle is unset |
| `imagePullSecrets`, `security.profile` | `global.imagePullSecrets`, `global.security.profile` when unset locally |
| `controlplane.config.auth.oidc` | from `global.iris.auth.oidc` when an issuer is set: the access-token issuer, JWKS, audience, role claims, and `role_mappings` from `global.iris.auth.roleBindings` for `context_gateway` |

Leave these unset: a value that differs fails the render and names the
`contextGateway.` field. The suite supplies the license and both credentials as
Kubernetes Secrets, so a `secretProviderClass` on them fails too. Each plane
mounts only its own credential key. `publicBaseURL`, `controlplane.adminToken`
(the umbrella points it at `iris-context-gateway-admin-token`), the metadata
and credential storage, and MCP caller sign-in (`dataplane.config.auth.oidc`,
`oauth`) stay yours to set. Without `global.iris` nothing changes.

## Choose the credential backend and file-delivery method

| Choice | Configuration and access |
| --- | --- |
| Encrypted Redis, default | `credentialStorage.provider: redis`; URLs through `credentialStorage.redis.connection`; `credentialStorage.redis.keyring` shared by both planes. CP needs `GET`, `SET`, `DEL`; DP needs `GET`. Both need connection/probe commands allowed by the Redis deployment. Scope ACL key patterns to `context-gateway/*` when using the default base path. |
| Vault KV v2 | Layer `examples/vault.yaml` over the Secret example. Create `gateway-vault-writer` and `gateway-vault-reader` Secrets, each with `config.yaml` containing `credential_storage.vault.token`. CP needs create/read/update/patch on `secret/data/context-gateway/*` and delete on `secret/metadata/context-gateway/*`; DP needs read on the data path. A token-only file is not a YAML overlay. |
| AWS Secrets Manager | Layer `examples/aws.yaml` and replace the IAM role ARNs. CP needs GetSecretValue, CreateSecret, PutSecretValue, and DeleteSecret under the shared namespace; DP needs GetSecretValue. With a customer KMS key, grant the required decrypt/encrypt/data-key permissions. The AWS SDK uses its default credential chain. |
| Kubernetes Secret files | Set each purpose-specific reference's `existingSecret` and `secretKey`. Only the selected key is projected for single-file references; the keyring projects only the `keyFiles` entries into its directory. Mounts are read-only without `subPath`. |
| CSI files | Set `secretProviderClass` and `fileName` instead of `existingSecret`; `examples/csi.yaml` shows each purpose-specific reference. Install the Secrets Store CSI driver, the provider, its CRDs, and provider authentication first. Create each SecretProviderClass in the release namespace. No Kubernetes Secret synchronization is required. |

For CSI, `examples/secret-provider-class.yaml` is a Vault provider example for
`gateway-metadata`. Store the metadata YAML above as field `config` at the stated
KV path. Create a `gateway-credential-redis` class whose `config.yaml` contains
the credential Redis fragment above. Create analogous classes for `license` (file `license`), `keyring`
(file `k1`), `admin`, `internal`, and `runtime` (file `token`). Bind the Vault
role to both generated component ServiceAccounts and the installation namespace.
File permissions must allow the pod's identity to read the files. OpenShift assigns
the UID and groups. On other Kubernetes clusters the chart sets them to 65532. The Vault example
uses numeric mode `0444` because CSI files can remain owned by root even when
the pod sets a filesystem group. The files are mounted read-only in each pod.
Kubernetes Secret volumes use mode `0440` with the pod's filesystem group.
Keep the admin-token, grant-validation-token, and Vault writer CSI classes
separate from every class mounted by the data plane. CSI mounts the whole
provider directory, even when the application reads only one named file.

Follow the [driver installation guide](https://secrets-store-csi-driver.sigs.k8s.io/getting-started/installation)
and [Vault provider configuration](https://developer.hashicorp.com/vault/docs/deploy/kubernetes/csi/configurations).
Enable provider rotation if projected files must update without recreating pods.
That updates files; it does not reload application clients initialized at startup.

## Configure file references by purpose

The operator creates the external Secrets or CSI provider objects before
installation. Names such as `gateway-metadata` are examples chosen by the
operator, not special Gateway objects. References may use separate Secrets or
separate keys of one Secret; the chart does not require a Secret per purpose.
Each Kubernetes Secret reference projects only its selected keys. The keyring
mount includes only `credentialStorage.redis.keyFiles`; operators are responsible
for the contents of those files. Rendering fails if both Vault credentials select
the same file.

| Helm reference | File contents | Consuming plane |
| --- | --- | --- |
| `metadataDB` | YAML containing `metadata_db.urls` | Both |
| `credentialStorage.redis.connection` | YAML containing `credential_storage.redis.urls`, when using Redis | Both |
| `credentialStorage.redis.keyring` | Directory of base64-encoded 32-byte AES keys; names match `keyFiles` | Both |
| `credentialStorage.vault.credentials.controlplane` | YAML containing `credential_storage.vault.token`, with write/delete access | Control plane |
| `credentialStorage.vault.credentials.dataplane` | YAML containing `credential_storage.vault.token`, with read access | Data plane |
| `databaseConnections[]` | YAML containing `databases.<id>.urls` for one or more registered databases | Both |
| `controlplane.adminToken` | Raw token sent by operators to the Gateway administration API | Control plane |
| `controlplane.internalToken` | Raw token Identity Service sends to the grant-validation callback | Control plane |
| `dataplane.runtimeToken` | Raw token Gateway sends to Identity Service for agent-key introspection | Data plane |
| `license` | License file as issued | Both |
| `tls.caBundle` | PEM CA bundle | Both |

The admin token is checked directly by Gateway. The internal token must match
the Identity Service chart's `productValidation.products.context-gateway.credential`.
Register the runtime token under the Identity Service chart's
`runtime.serviceCredentials` with `allowedOperations: [api-key-introspect]` and
`allowedProducts: [context-gateway]`. These three values must be distinct.

The two Identity Service HTTP paths currently authenticate shared credentials;
Kubernetes ServiceAccounts do not replace these credentials automatically. MCP
clients use their own agent keys, not any of these service tokens.

Redis URLs and Vault tokens need YAML wrappers because the application loads
configuration files. A raw URL or raw Vault token is not a valid replacement.
License, admin, internal, and runtime files do not use YAML wrappers.

Advanced `shared.overlays` and component `overlays` remain available for
configuration that does not use these references, or for deliberate overrides.

For a Kubernetes Secret:

```yaml
license:
  existingSecret: gateway-license
  secretKey: license
```

For CSI:

```yaml
license:
  secretProviderClass: gateway-license
  fileName: license
```

The default values show Kubernetes Secret fields as active settings and CSI as a
commented alternative. `checksum` is optional for either method. For single-file
CSI references, supply both the provider class and the emitted filename; the
keyring references the provider directory and has no filename selector.

Choose exactly one delivery method per reference. `secretKey` selects a Kubernetes
Secret key; `fileName` selects a file emitted by the CSI provider. When switching
methods in layered values, clear the old selector explicitly. Both delivery
methods accept `checksum` to trigger a rollout after external file changes.
The keyring reference selects a directory; `credentialStorage.redis.keyFiles`
maps key IDs to Secret keys or CSI filenames within it. A Kubernetes Secret
keyring projects only the listed keys, so every key file must exist in the
Secret before its `keyFiles` entry is added; otherwise the pod cannot start.

Kubernetes Secret file references project only the selected key. CSI mounts the
provider class's directory, so scope each class to the files its consuming plane
may read. Runtime credentials must use a different CSI class from control-plane
credentials. The chart does not create SecretProviderClasses or authentication
resources for them.

Use AWS workload identity for Secrets Manager access. `examples/aws.yaml` shows
IRSA with separate IAM roles for the control plane and data plane. Configure the
cluster's identity provider and IAM trust policies before installation. For EKS
Pod Identity, configure the agent and associate each plane's ServiceAccount with
its IAM role outside Helm; role annotations are not required for that method.
The AWS SDK obtains temporary credentials through its default credential chain.
ServiceAccounts accept annotations and an explicit name; automatic API-token
mounting defaults to false. Projected workload-identity tokens are separate from
the agent keys that authenticate MCP callers.

`tls.caBundle` sets `SSL_CERT_FILE` to a mounted PEM bundle for both planes.
It uses the same Secret/CSI fields; leave both selectors empty to disable it.

## Mount additional volumes and private CA certificates

Top-level `volumes` and `volumeMounts` apply to both planes. Each component's
`volumes` and `volumeMounts` are appended to those lists. Entries use Kubernetes
Volume and VolumeMount fields directly, as in the Memory chart. Additional
volume names must be unique within each plane, including managed volume names
and the reserved `config` volume. Mount references must resolve in that plane;
mount paths must be unique and cannot cover `/etc/context-gateway/config` or
`/etc/context-gateway/files` and their descendants.

For a private Redis CA, create `gateway-redis-ca` with a PEM certificate under
key `ca.crt`, then layer `examples/certificates.yaml` over the installation values.
It mounts one read-only certificate file under `/etc/ssl/certs` in both planes,
following Context Retriever's system-trust pattern. Use `rediss://` connection
URLs; the Redis client loads the system certificate pool, including this file.
Mount individual files rather than replacing the whole system certificate
directory, so public CA certificates remain available.

The example uses `subPath` to select the Secret key. Kubernetes does not refresh
these mounts when the Secret changes; restart both planes after certificate
rotation. Changing additional volume or mount definitions changes the pod
template and triggers a rollout. The chart's managed references continue to mount
whole read-only directories without `subPath`.

## Redis client certificates

For a Redis Enterprise database that requires a client certificate (mutual TLS (Transport Layer
Security)), set `redisClientTLS.existingSecret` to a Secret with `tls.crt` and `tls.key`:

```yaml
redisClientTLS:
  existingSecret: gateway-redis-client          # default for every rediss:// client
  extraCertificates:                         # optional per-connection certificates
    - name: store-1
      existingSecret: store-1-redis-client
```

Both planes mount the Secrets read-only at `/etc/redis-client-tls` (without `subPath`), and the
chart sets `redis_client_tls` in the service config to `/etc/redis-client-tls/tls.crt` and
`/etc/redis-client-tls/tls.key`. An extra certificate is mounted at
`/etc/redis-client-tls/<name>/tls.crt` and `tls.key`; name those paths in the `tls:` block
(`cert_path`, `key_path`) of the connection it is for. The chart sets `redis_client_tls` in `shared.yaml`, over any value in `shared.config`; component `config` must not set it, because component configuration loads later and would replace the managed pair. Additional `volumes` and `volumeMounts` must not use the `redis-client-tls` name or path.

For certificate-only login (a certificate-based database user), use a `rediss://` URL with no
username or password; with a password in the URL the client sends both. The server CA is still
trusted through the CA setting above. When the Secret is renewed, new connections use the new
certificate within about 30 seconds, without a restart. See the
[Redis client certificate runbook](../../docs/runbooks/iris-onprem-redis-mtls.md) for the Redis Enterprise setup, rotation and CA rotation.

## Override non-secret configuration

`shared.config` supplies common settings, such as `metadata_db.client`,
`databases` display information, and `opentelemetry`. Component `config`
supplies service-specific settings and overrides shared telemetry. The chart
owns tenant, profile selection, authentication, license paths, backend namespace,
and service ports. Conflicting values fail rendering. Mounted overlays are trusted
operator configuration and can override these settings; keep the two planes'
tenant, registry, keyring, and backend namespace consistent.

Each process receives files in this order:

1. Chart-rendered shared configuration.
2. Chart-rendered component configuration.
3. `metadataDB`, if configured.
4. The active credential backend's connection or per-plane Vault credential file.
5. `databaseConnections`, in list order.
6. Advanced `shared.overlays`, in list order.
7. Advanced component `overlays`, in list order.

Later maps merge and later lists replace earlier lists. Advanced overlays can
replace application values supplied through a purpose-specific reference,
including connection URLs and token-file paths. They do not change the chart's
Kubernetes Secret references or volume mounts. Named connection references are
optional only when `shared.overlays` or the component's `overlays` is set; without
an overlay, rendering fails when one is missing. The real application still
validates those settings at startup.

The application applies environment overrides last. The chart assigns paths
under `/etc/context-gateway/files` to each purpose and ordered overlay.
Inline tokens, passwords, Redis URLs, and removed configuration keys are rejected.
Keep all credential-bearing settings in mounted files; the connection references above are the normal installation interface.

Both planes emit production JSON logs to standard error by default. Set
`profile: dev` for the application's development logging profile. Both profiles
keep agent-key authentication; release images enforce licenses in both profiles.
Prometheus metrics are
available at `/metrics` on each HTTP Service. Set
`shared.config.opentelemetry.enable_tracing: true` and
`otlp_grpc_endpoint: collector.example.com:4317` for OTLP traces. Iris assigns
`service.namespace: context-gateway` and `service.name: controlplane` or
`dataplane` from runtime identity, as Memory and Playbook do. Kubernetes labels
do not supply these values. A conflicting `opentelemetry.service_name` is ignored
with a warning; leave it unset. Every data-plane MCP error returns
`error.data.traceId`. With tracing off, the data-plane log lines of that MCP
request carry the same value as `trace_id`. With tracing on, the request's log
lines carry the HTTP request's `trace_id`, and the MCP span with the returned ID
links to that HTTP span in your trace backend. Enable tracing in production so
that a reported ID leads to the whole request. Pod annotations can configure your metrics scraper. Probes use unauthenticated
operational endpoints; release-build readiness includes license validity.

## Configure embeddings for semantic search

Semantic and hybrid search tools embed the agent's text through
`inference.models` and `embedders_connection_details`. The chart schema does not
list these keys, so deliver both in a mounted overlay file through
`dataplane.overlays` and set the entry's `checksum` so a changed key rolls the
pods. See [`examples/embeddings-vertex-ai.yaml`](examples/embeddings-vertex-ai.yaml)
and [`examples/embeddings-cohere.yaml`](examples/embeddings-cohere.yaml), and the
[Context Surfaces runbook](../../docs/runbooks/context-gateway-context-surfaces.md)
for every validation rule.

| Protocol | Credential | Notes |
| --- | --- | --- |
| `openai` | `static` key | Also serves OpenAI-compatible endpoints. |
| `cohere` | `static` key | `base_url: https://api.cohere.ai/compatibility/v1`. At most 96 texts per call; the shared client splits larger calls. |
| `vertex-ai` | `gcp-service-account` only | Full `:predict` URL; `embeddings_input_field: content`; no `api_key`. At most 250 texts per call. |
| `oip` | `static` or `none` | Self-hosted embedders. |
| `anthropic` | n/a | Anthropic has no embeddings API and is refused at startup. |

For Vertex, put the service-account key in the overlay Secret as
`credentials.gcp.service_account_json`. The key is never in values. A well-formed
key for an unknown identity passes startup and fails on the first search with
`invalid credentials: failed to obtain GCP access token ... invalid_grant`. To replace a key, update the Secret and
change the overlay `checksum`.

## Tune application defaults and Kubernetes workloads

`values.yaml` groups each component's settings in operator order: Kubernetes
deployment, application configuration, then configuration files and credentials.
The three application `config` blocks default to `{}`. Commented examples show
current application defaults and optional settings; uncomment only the overrides
you need. Leaving a setting out lets the image's defaults apply after upgrades.
Chart-owned deployment settings, including replicas and probes, remain active. The JSON schema rejects unknown keys in all three `config`
blocks. Durations use Go units such as `100ms`, `2s`, and `15m`; size limits are
integer bytes. Shared configuration supplies metadata Redis client tuning, the
database registry, and telemetry. Component configuration supplies HTTP deadlines,
control-plane discovery, authentication, and data-plane result limits.

`controlplane.config.upstreams.http.enabled` allows creating http Upstreams,
which call operator-approved HTTP APIs through one tool per route. It is `false`
by default, so a create with kind `HTTP` is refused with 400. An http Upstream
created while it was on keeps being served, updated, and deleted after it is
turned off.

A registry entry's map key is its database ID. Put its display `name` and optional
`account_id` and `subscription_id` in `shared.config.databases`. Supply authenticated
URLs through `databaseConnections` with the same IDs. An on-prem deployment uses
two registry entries: a Gateway database, `gateway-db`, and a Surface database,
`surface-db`. For example, create a protected `databases.yaml` file:

```yaml
databases:
  gateway-db:
    urls: ["rediss://gateway-user:REPLACE@gateway.example.com:6379"]
  surface-db:
    urls: ["rediss://surface-user:REPLACE@surface.example.com:6379"]
```

Create its external Secret:

```bash
kubectl create secret generic gateway-database-connections --from-file=config.yaml=databases.yaml
```

Then configure the registry, the file reference, and the two defaults:

```yaml
shared:
  config:
    databases:
      gateway-db: {name: Gateway database}
      surface-db: {name: Surface database}
databaseConnections:
  - existingSecret: gateway-database-connections
    secretKey: config.yaml
defaultDatabases:
  gatewayDb: gateway-db
  surfaceDb: surface-db
```

`defaultDatabases` is optional, and each key is optional. The chart renders it as
`default_databases.gateway` and `default_databases.surface` in the shared
configuration of both planes. Each key must name a `shared.config.databases`
entry, or both planes refuse to start with an error that names the key.

| Value | Used when | Without it |
| --- | --- | --- |
| `defaultDatabases.gatewayDb` | A Gateway create sends no `databaseId`. The Gateway takes this database, the response returns the resolved database as `databaseBinding`, and `cache` and `compression` default to `enabled` as if you had sent it. An explicit `databaseId` always wins. | A Gateway created without `databaseId` has no database, and both features are `disabled`. |
| `defaultDatabases.surfaceDb` | A context-surface Upstream create sends no `contextSurface.databaseId`. An explicit ID always wins. | That create is refused with 400 on `contextSurface.databaseId`. |

The two databases have different jobs:

- **Gateway database** (`gateway-db`): cache entries and compression
  handles. Only the Gateway writes it. Give it a finite `maxmemory` and
  `maxmemory-policy volatile-ttl`. `noeviction` and an unbounded `maxmemory` (reported as 0), which GA accepted, still work with a
  warning and will be refused in a later release. Redis Software and Redis Cloud enforce
  their own memory limit and do not report `maxmemory`, so they get no warning for it; set the
  eviction policy there in the admin console or API, because `CONFIG SET` is refused. Compression also needs the JSON module
  (Redis 8 or later includes it). Redis enforces the memory limit, not the
  Gateway: the cache and handles share the database, and under a
  `volatile-*` policy Redis makes room by evicting Gateway keys, which all
  carry a TTL. An evicted cache entry is a miss, and an evicted handle reads
  as expired, including one made by `run_tool_as_handle`. When Redis cannot
  make room it refuses the write, and the Gateway serves the call uncached or
  returns the result whole, counted as `out_of_memory`. Compression refuses
  an `allkeys-*` policy, which may evict keys without a TTL. Under `noeviction` a full
  Redis refuses the handle write, counted as `out_of_memory`. Size `maxmemory` for what the cache and
  handles hold together.
- **Surface database** (`surface-db`): the customer data your Context Surfaces
  read. The Gateway never writes it.

Do not point both at one Redis when compression is on. On one Redis the
Gateway's `maxmemory` and eviction policy would also apply to your customer
data, and Redis could evict customer keys that carry a TTL to make room.
The data plane logs a warning at startup when the two defaults reach the same
Redis endpoint. The warning does not stop startup. The control plane runs no
startup check of the defaults. It checks the Gateway database only when
compression is enabled through the API (see below).

Checks that use the Gateway database:

- **Startup, with `dataplane.config.compression.enabled: true` (data plane
  only):** the data
  plane refuses to start when the default Gateway database does not use a
  `volatile-*` policy or `noeviction`, or lacks JSON. The error names the
  database ID, every rule it fails, and the policy found. Fix it with
  `CONFIG SET maxmemory-policy volatile-ttl` (and the same value in
  `redis.conf`), or set `compression.enabled` to `false`. `noeviction` and a
  `maxmemory` of 0 still start, with a deprecation warning that
  recommends `volatile-ttl` and a finite `maxmemory`.
- **Startup, with handles disabled:** a database without a `volatile-*`
  policy only logs a warning. `volatile-ttl` is the documented policy either way.
- **Compression on:** a Gateway create or update that sends `compression:
  ENABLED`, and an update that changes `databaseId` while compression stays
  `ENABLED`, checks the Gateway database first. A database without a
  `volatile-*` policy or `noeviction`, or without JSON, is refused with a
  400 whose `errors` entry points at `/compression` and gives the reason, for
  example `database gateway-db uses allkeys-lru, compression needs
  volatile-ttl or volatile-lru or volatile-lfu or volatile-random`. A database on
  `noeviction` or a `maxmemory` of 0 passes, and the control plane
  logs a deprecation warning. A database that does not report `maxmemory`, such as
  Redis Software or Redis Cloud, passes without one. An unreachable
  database answers 503, so retry. A create that omits `compression` never
  fails on this: when the `databaseId` default would enable compression but the
  database fails the check or cannot be reached, the Gateway is stored with
  compression `DISABLED` and the control plane logs why (info for a failed
  check, warn for an unreachable database). A plain create from the console
  therefore works against a cache-only database, with the cache on and
  compression off. The JSON check is the data plane's own (`JSON.TYPE` on a
  probe key), so both planes agree.
- **Always:** the data plane keeps its runtime check, and returns results whole
  when the database stops meeting the requirements.

One file can hold all connection URLs, or use multiple references for different
ownership and rotation schedules. Do not put the same ID in multiple files unless
you intend the later file to override it. Registration alone does not select a
database for every Gateway: the operator sets `defaultDatabases.gatewayDb` or sends
`databaseId` through the administration API. These databases store result state and
Surface data, not metadata or Upstream credentials.
Do not use removed `results_db` or `result_policies` settings.

Result caching and handles each turn on at two levels. The
deployment switch in `dataplane.config` (`cache.enabled` and
`compression.enabled`, both `false` by default) is the operator's global
flag for every Gateway. Each Gateway then has its own `cache` and
`compression` toggle, set through the administration API. A Gateway serves a
feature only when both are on. Configure either capability through
`dataplane.config`, and no overlay is needed. For example, enable both for this
deployment:

```yaml
dataplane:
  config:
    cache:
      enabled: true
    compression:
      enabled: true
```

Caching still requires a per-tool cache policy. Handles apply to
eligible results above the configured size threshold unless a tool policy
excludes them. Enabling these capabilities alone does not select a database.

Both features store state in the Gateway database, so register that database in
`shared.config.databases` and `databaseConnections` as above, then select it
with `defaultDatabases.gatewayDb` or as the Gateway's `databaseId` through the
administration API. A Gateway created with a `databaseId`, sent or defaulted,
has both toggles `enabled` unless the request sets them,
and one created without a database has both `disabled`. The API refuses to
enable a toggle on a Gateway without a `databaseId`. The Gateway database
should have a finite `maxmemory` and run `maxmemory-policy volatile-ttl`.
Handles also need JSON support and refuse `allkeys-*`. `noeviction` and an
unbounded `maxmemory` still work, with a warning. A Gateway
without a database, or with a toggle `disabled`, is served uncached, returns
results whole, and lists no handle tools. Turning a toggle off deletes
nothing: stored entries expire on their TTL. The `cache` and
`compression` blocks in `dataplane.config` tune limits and timeouts once the
features are enabled.

`metadata_db.client.client_name` optionally names Redis connections for diagnosis
through `CLIENT LIST`. It does not select a database or change authentication.
It is separate from the application's internal Redis instrumentation name.
Leave it omitted unless operators need a connection label.

`controlplane.config.auth.oidc` enables IdP authentication for administration;
`controlplane.adminToken` remains available, including during an IdP outage.
Follow the [paired control-plane and UI example](#enable-idp-administration-and-shared-ui-sessions) below.
`dataplane.config.auth.oidc` enables MCP caller sign-in alongside agent keys. Supply
the issuer, the API's audience, and JWKS URI. The chart uses `tenantId` as the static
tenant for MCP caller sign-in; Identity Service grants authorize Gateway access.
Give the data plane an audience of its own, for example `api://context-gateway-dp`,
registered as a separate API at the IdP (on Entra ID, a second app registration). Do
not use the shared `api://redis-iris` that the control plane and the UI use: MCP clients
hold this token, and the shared audience would also open Agent Memory and Playbook for
the user. The data plane refuses to start with `api://redis-iris`; it cannot see a
renamed shared audience, so choose a different value there too.
Do not give the MCP client the shared audience or its scope: a token that carries both
audiences still opens Agent Memory and Playbook.

> **Upgrading with `dataplane.config.auth.oidc` enabled on the shared audience.** An
> earlier version of this chart told operators to use `api://redis-iris` here, and
> the data plane now fails at startup with that value. Before the upgrade, register
> the separate API at the IdP, assign roles on it, and set
> `dataplane.config.auth.oidc.audience` to it. MCP clients then need to sign in
> again to receive tokens for the new audience.
The data plane publishes the issuer as the authorization server clients fetch
sign-in metadata from, so `dataplane.config.auth.oidc.issuer` must be `https://`
(an `http://` issuer such as AD FS's identifier is accepted only for
`controlplane.config.auth.oidc`, where it is only compared with the token's `iss`).
The data plane's OAuth public URL defaults to `publicBaseURL`.

Each component exposes `startupProbe`, `livenessProbe`, and `readinessProbe` using
native Kubernetes probe fields. Set a probe to `null` to disable it; `{}` merges
with defaults. To replace HTTP with another probe action, set `httpGet: null`.
Startup probes allow 150 seconds by default before liveness checks begin.

The data plane sets the Go runtime's soft memory limit (`GOMEMLIMIT`) at
startup to `config.memory_limit_ratio` of the container's memory limit
(default 0.7), read from the cgroup (`memory.max` on cgroup v2,
`memory.limit_in_bytes` on v1). The garbage collector then works harder as the
heap nears the limit instead of the pod being OOMKilled. The startup log line
`Go memory limit set from the container memory limit` shows the value. A
`GOMEMLIMIT` set in the pod environment wins, and a container without a memory
limit is left alone, so set `resources.limits.memory` on the data plane. The
default leaves room for what the Go runtime does not count, such as stacks,
buffers in the kernel and the page cache: in the bug-bash agent replay at
512Mi, a ratio of 0.85 let the heap reach 425 MB and the working set 500 MiB.

Each component's `autoscaling` can create an HPA with CPU and/or memory targets
and native `behavior` policies. It is off by default. Enable Metrics Server and
set `resources.requests.cpu` or `resources.requests.memory` for every selected
target. With autoscaling on, the Deployment omits `replicas`; otherwise
`replicaCount` applies. Set min/max replicas and scaling behavior for the
installation's capacity requirements. The chart does not change the shared
published Helm library.

## Multi-tenant mode

Leave `tenantId` empty to serve more than one tenant with one release. Then
enable `controlplane.config.auth.oidc` with `tenant_id_claim`. If data-plane
OIDC is enabled, set its `tenant_id_claim` too. The data plane can also run
with agent keys alone: the grants supply each caller's tenant. Do not set
`static_tenant_id`. Control-plane SSO is required in this mode.

Under the `redis-iris` umbrella, set `global.iris.auth.oidc.tenantIdClaim`
instead of `global.iris.tenantId`. The umbrella supplies the control-plane
OIDC settings from the shared issuer and role bindings.

In this mode:

- Each caller keeps the tenant of its credential: the tenant claim of an IdP
  token, or the tenant of an agent key's grants. A Gateway of another tenant
  gives `404`.
- An IdP user's subject grants must name the tenant of its claim. Other grants
  give `403`.
- The Identity Service must serve more than one tenant. Do not set
  `runtime.apiKeyTenant.singleTenantID`.
- All tenants share the database registry (`shared.config.databases` and
  `databaseConnections`). Register only the databases that every tenant can
  use.
- The control plane refuses the admin token, because the token has no tenant
  of its own. Health and readiness still work. Automation and tests must use an
  IdP token with the tenant claim. While the IdP is down, no operator can call
  the control plane in this mode.

## Enable IdP administration and shared UI sessions

Apply these auth overlays to an existing, complete installation. Keep
`/secure/gateway-values.yaml`, including its `tenantId`, `publicBaseURL`, images,
license, Identity Service connection and runtime token, metadata Redis, credential
backend and keyring, database registry and connection files, admin token and
internal token. Operator authentication does not call Identity Service; the data
plane still needs it. Enabling OIDC does not change resource ownership.

This example assumes the Gateway release is `gateway`, the UI release is `iris-ui`,
both use namespace `redis-ai`, and the cluster domain is `cluster.local`. Keep the
UI's complete `/secure/ui-values.yaml`, including `image.tag` and the ingress,
DNS and TLS configuration for `https://iris.example.com`. Adjust the upstream
hostname below if your release, namespace or cluster domain differs.

1. Register the confidential IdP client `iris-ui` with callback
   `https://iris.example.com/auth/callback`. Configure the IdP to issue RS256
   access tokens with audience `api://redis-iris`, a `groups` claim containing
   the mapped group names below, and a `tenant_id` claim equal to the existing
   Gateway `tenantId`. `audienceParameter: none` relies on the IdP's configured
   audience mapper. When using this repository's local test realm, also include
   `iris` in `sso.scopes` to request its audience and role claims.
2. Provision the UI Secrets in `redis-ai`. The client-secret file contains the
   IdP credential; the Redis file contains comma-separated session Redis URLs
   (use `rediss://` for TLS). Generate the session key once and retain it across
   upgrades:

   ```bash
   umask 077
   openssl rand -base64 32 > /secure/iris-ui-session-key
   kubectl -n redis-ai create secret generic iris-ui-idp-client \
     --from-file=client-secret=/secure/iris-ui-client-secret
   kubectl -n redis-ai create secret generic iris-ui-session-key \
     --from-file=key=/secure/iris-ui-session-key
   kubectl -n redis-ai create secret generic iris-ui-session-redis \
     --from-file=urls=/secure/iris-ui-session-redis-urls
   ```

3. Save `/secure/gateway-oidc.yaml`:

   ```yaml
   controlplane:
     config:
       auth:
         oidc:
           enabled: true
           issuer: https://idp.example.com/realms/iris
           jwks_uri: https://idp.example.com/realms/iris/protocol/openid-connect/certs
           audience: [api://redis-iris]
           user_id_claim: sub
           tenant_id_claim: tenant_id
           static_tenant_id: ""
           role_claims: [groups]
           allow_unmapped_roles: false
           required_algorithms: [RS256]
           role_mappings:
             iris-suite-admins: suite_admin
             gateway-admins: product_admin
             gateway-operators: operator
             gateway-viewers: viewer
   ```

   `static_tenant_id` takes precedence over `tenant_id_claim`, so clear it for
   this claim-based mode. A missing tenant claim is rejected with `401`; a
   different tenant is rejected with `403`, including for suite administrators.
   For a trusted single-tenant issuer without a tenant claim, instead set
   `static_tenant_id` to the unchanged deployment `tenantId` and clear
   `tenant_id_claim`. The chart injects `tenantId` only when both sources are
   empty. Neither mode changes the deployment tenant or existing resource owners.

4. Save `/secure/ui-gateway-oidc.yaml`. Keep all existing product routes in this
   file's `products` list: Helm replaces lists instead of appending to them.
   Preserve existing products' role mappings too. The example shows the two Gateway
   entries to add to that complete list:

   ```yaml
   publicURL: https://iris.example.com
   sso:
     enabled: true
     issuer: https://idp.example.com/realms/iris
     clientId: iris-ui
     clientCredential:
       existingSecret: iris-ui-idp-client
       clientSecretKey: client-secret
     scopes: [openid, offline_access]
     audience: api://redis-iris
     audienceParameter: none
     roleClaims: [groups]
     session:
       existingSecret: iris-ui-session-key
       secretKey: key
     redis:
       existingSecret: iris-ui-session-redis
       urlsKey: urls
     roleMappings:
       context_gateway:
         iris-suite-admins: suite_admin
         gateway-admins: product_admin
         gateway-operators: operator
         gateway-viewers: viewer
   products:
     - key: context-gateway
       label: Context Gateway
       product: context_gateway
       authScheme: bearer
       healthPath: /health/readiness
       upstream:
         host: gateway-redis-context-gateway-controlplane.redis-ai.svc.cluster.local
         port: 9100
         basePath: ""
         scheme: http
     - key: context-gateway-dp
       label: Context Gateway DP
       product: context_gateway
       authScheme: bearer
       healthPath: /health/liveness
       showInNavigation: false
       protectedResourceMetadata: true
       upstream:
         host: gateway-redis-context-gateway-dataplane.redis-ai.svc.cluster.local
         port: 8083
         basePath: ""
         scheme: http
   ```

   The route key `context-gateway` sends `/api/context-gateway/iris/v1/context-gateway/...`
   to `/iris/v1/context-gateway/...` on the control plane, and registers the Context Gateway console at
   `/context-gateway` in the UI navigation. The hidden `context-gateway-dp` route
   serves only the console's Connect sign-in status: the console probes
   `/api/context-gateway-dp/health/liveness` and reads a Gateway's sign-in metadata at
   `/api/context-gateway-dp/.well-known/oauth-protected-resource/iris/data/v1/context-gateway/gateways/<id>/mcp`.
   `protectedResourceMetadata: true` opens only that metadata path without a session.
   Every other data plane path under the route, `/iris/data/v1/context-gateway/gateways/<id>/mcp` included, stays
   session-checked. Leave the data plane route out to hide the sign-in status. The UI
   permission prefix is `context_gateway`; the backend product identity remains
   `context-gateway`. Keep the UI and control-plane group mappings identical.

5. Upgrade both releases from the repository root, using the Gateway package
   prepared in the installation steps above and the UI chart's pinned dependency:

   ```bash
   helm upgrade gateway /tmp/gateway-charts/redis-context-gateway-0.2.0.tgz -n redis-ai \
     -f /secure/gateway-values.yaml -f /secure/gateway-oidc.yaml --wait
   helm dependency build iris/ui/helm
   helm upgrade iris-ui iris/ui/helm -n redis-ai \
     -f /secure/ui-values.yaml -f /secure/ui-gateway-oidc.yaml --wait
   ```

Verify direct API access with an IdP access token issued for the same audience,
tenant and mapped groups. Forward the control-plane Service locally:

```bash
kubectl -n redis-ai port-forward service/gateway-redis-context-gateway-controlplane 19100:9100
```

In another terminal, supply the token through `GATEWAY_ACCESS_TOKEN` without
printing it, then run this Bash command. A viewer or higher role receives `200`:

```bash
curl --fail-with-body http://127.0.0.1:19100/iris/v1/context-gateway/gateways \
  --header @<(printf 'Authorization: Bearer %s\n' "$GATEWAY_ACCESS_TOKEN")
```

For browser verification, open `https://iris.example.com/auth/login`, sign in,
then open `/auth/me` on the same origin. A mapped viewer has
`context_gateway_get` in `permissions`. Open
`https://iris.example.com/api/context-gateway/iris/v1/context-gateway/gateways` in that browser: it
returns `200` without entering a token. UI Auth keeps access tokens in its
server-side session; nginx forwards the token to Gateway. Do not retrieve or
store access tokens in browser JavaScript. Browser writes retain the shared
same-origin and `X-CSRF-Token` requirements; obtain that CSRF token from `/auth/me`.

Viewers can read; operators can also create, update and refresh; `product_admin`
and `suite_admin` can also delete. Unmapped groups grant no access. These roles
authorize administration only; agent keys and MCP execution keep their existing
Identity Service grants. OIDC is disabled by default, and the static admin token
continues to work whether OIDC is enabled or disabled.

## Rotate credentials and encryption keys

| File or value | Reload behavior and required action |
| --- | --- |
| Admin or grant-validation token | The verifier rereads the file. Secret/CSI projection is eventual. Coordinate grant-token changes with external Identity Service; use a rollout for a predictable deployment boundary. |
| Identity Service runtime credential | Reread on introspection; cached agent-key results can delay its next use. Coordinate accepted credentials with Identity Service and its cache settings. |
| Metadata and credential Redis URLs, registered database URLs, Vault tokens | Restart the consuming planes after changing files. |
| Upstream credentials | Update through the administration API. The application writes the credential backend. Do not create an Upstream volume mount. |
| Encryption keyring | Loaded at startup. Restart both planes whenever files or active key change. Keep all old keys needed to read referenced credentials. |

For startup files, set the affected reference's `checksum` to an operator-computed
digest, then run `helm upgrade` with the complete values. Alternatively run
`kubectl rollout restart` for each consuming Deployment. A Secret name alone
does not detect content changes. Rendered configuration, file references,
overlay order, and explicit digests contribute to rollout annotations.

To rotate encryption keys:

The steps call the current key `k1` and the new one `k2`. Give the new key an ID and
filename the keyring has never used, such as today's date (`k20261203`), and write it
down. Never overwrite a key file that exists, not even one whose entry you removed:
records written with it may still exist. If an earlier rotation stopped partway, use
the key it added and continue with the step after the last one that finished.

1. Add `k2` to the external keyring, without replacing any existing file, and to
   `credentialStorage.redis.keyFiles`. Keep `k1` active. Update
   `credentialStorage.redis.keyring.checksum` and upgrade both planes. Wait for both
   rollouts (`kubectl rollout status`, as after the install). Every Pod can then read
   either key, and still writes with `k1`.
2. Set `credentialStorage.redis.activeKeyId: k2`, upgrade, and wait for both rollouts
   again. New credential writes use `k2`; existing credentials still open with `k1`.
   Until both rollouts finish, a Pod of the previous revision writes with `k1`: change
   no credential before then.
3. Rewrite remaining referenced credentials through the application API before
   considering removal of `k1`. There is no automatic re-encryption or retirement
   check. Keep `k1` if you cannot prove it is unused, including for rollback and
   retained backups. A rewrite stores a new record and leaves the previous one,
   encrypted with `k1`, in Redis: if `k1` may be exposed, revoke or rotate each
   credential at its provider before you send the new value, so that the old record
   holds only a revoked credential.
4. Roll back only to a revision whose `activeKeyId` is a key that is not exposed, and
   whose `keyFiles` still list every key that records you need were written with,
   `k1` included. If `k1` may be exposed, the revision of step 1 still writes with it:
   do not roll back to it or to any earlier revision.

Uninstall with `helm uninstall gateway`. The chart has no database, Secret,
SecretProviderClass, cleanup hook, or storage deletion resource. External data and
credentials survive. API deletion of a Gateway or Upstream has separate cleanup
behavior; uninstall does not call those APIs.

## Verify a change

- CI and the release workflow use `task context-gateway:test:onprem-e2e` with a
  prepared package, both candidate images, a license file, and a pinned published
  standalone Identity Service. This task runs only Redis credential storage with
  Kubernetes Secret delivery. CI uses development images; release validation uses
  production images and a signed temporary Gateway license. Both run the same
  administration, MCP, and authorization assertions. See the
  [runbook](https://github.com/redislabsdev/iris/blob/main/docs/runbooks/context-gateway-onprem-release.md) for release
  evidence and the separate manual public-install and version-transition checks.
- `task context-gateway:test:chart` checks packaging, rendered files, and startup.
- `task context-gateway:test:chart:e2e` builds development images, creates a
  disposable KinD cluster, installs CSI and its Vault provider, and exercises
  two scenarios: encrypted Redis with Kubernetes Secrets, and Vault credential
  storage with CSI files from the same Vault instance. CSI authenticates through
  Kubernetes; Gateway uses separate control-plane and data-plane Vault tokens
  delivered by CSI. Startup files and Upstream credentials use separate Vault
  paths and policies. It checks authenticated
  registration, discovery, invocation, admin-token and encryption-key rotation,
  and external-state retention after uninstall. It always deletes its cluster.
- `tests/kind-smoke.sh` owns cluster setup, Helm installation, file delivery,
  rotation rollouts, and cleanup. `tests/dependencies.yaml` defines the disposable
  Redis, Vault, Identity Service, and Upstream workloads. `tests/api_smoke.py`
  runs API assertions and reuses the development API smoke test. The harness
  requires Bash, Python 3, jq, OpenSSL, Docker, KinD, kubectl, and Helm.
- `tests/chart_test.go` packages and renders the chart without a cluster. It
  checks generated resources and rejected values; it does not install workloads.
- AWS Secrets Manager remains supported and covered by chart rendering tests,
  but is outside this live deployment suite. Redis with CSI and Vault with
  Kubernetes Secrets are also outside the selected live scenarios.
- Production AWS IAM, external provider availability, and signed release-license
  validation require the corresponding production environment and release build.

## Health probe migration

Chart `0.1.1` uses `/health/liveness` and `/health/readiness` for the
services changed in this chart. Deploy matching service images that expose these
routes; older images and newer chart probes must not be mixed. Update custom
monitoring URLs at the same time.

## Gateway database memory settings

Redis now enforces `maxmemory` on the Gateway database. The Gateway no longer
holds the cache and handles to a share of it, and no longer pauses them at 90
percent. What changed, and what still works:

- Recommended: a finite `maxmemory` and `maxmemory-policy volatile-ttl`. Upgrade
  first, then run `CONFIG SET maxmemory <bytes>` and `CONFIG SET
  maxmemory-policy volatile-ttl` (and set both in `redis.conf`).
- `noeviction`, which GA documented, and a `maxmemory` of 0 still
  work, including for compression. They log a deprecation warning, and a later
  release refuses them.
- Redis Software and Redis Cloud enforce their own memory limit and do not
  report `maxmemory`, so there is no warning for it. They refuse `CONFIG SET`:
  set the eviction policy in the admin console or API.
- `dataplane.config.cache.max_memory_share` and
  `dataplane.config.compression.max_memory_share` are deprecated and ignored.
  The chart still accepts them, `helm install` and `helm upgrade` print a
  warning when either is set, and the data plane logs one warning at startup.
  Remove them. A later chart release removes them from the schema.
- A handle can now be evicted before its TTL under a `volatile-*` policy, and then
  reads as expired.
- The `skipped_low_memory` outcome is gone from
  `iris_context_gateway_cache_writes_total` and
  `iris_context_gateway_compression_creates_total`, because the condition no
  longer exists. Alert on `out_of_memory` instead.

## Cache and compression key migration

Chart `0.2.0` renames the `dataplane.config` blocks `result_cache` to `cache`
and `result_handles` to `compression`. Every nested key keeps its name. Move
the settings before you upgrade. The old blocks have no alias and are not
read: the values schema rejects them as unknown keys at render, and a data
plane that still finds them in a config file or environment ignores them.
Deploy the chart with data-plane images that read the new keys, because an
older image ignores them and leaves both features off. Upgrade the chart and
images together.

The same release renames what the data plane reports and stores. Update
dashboards, alerts and any reader of these names when you upgrade:

- Metrics `context_gateway_result_cache_*` are `context_gateway_cache_*`, and
  `context_gateway_result_handles_*` are `context_gateway_compression_*`.
- Span attributes `iris.gateway.result_cache.*` are `iris.gateway.cache.*`, and
  `iris.gateway.result_handle.*` are `iris.gateway.handle.*`. The operation
  value `result_handle` is `handle`.
- The invocation `_meta` hit mark `resultCache` is `cache`.
- The Gateway fields `resultCache` and `resultHandles` and the stored tool
  policy members `resultCache` and `resultHandle` are `cache` and
  `compression`. Gateways stored under the old names lose their toggles and
  tool policies, so set them again.

Surface capture paging is bounded by `dataplane.config.compression.paged_capture_time_budget` (default `2s`), including the wait for a paging slot. It stops earlier when the request deadline needs time for the handle write. A stopped capture returns a partial handle with the reason in its existing warning.

### Metadata resolution cache

`dataplane.config.metadata_cache.resolution.enabled` defaults to `false`. Enable it only after every control plane raises the Gateway generation after Upstream mutation attempts. `max_age` defaults to `30s` and must be positive. It bounds stale resolutions when a generation raise fails. Credentials and caller permissions are checked on each invocation. See `docs/specs/MOD-20511-gateway-metadata-cache.md` for rollout order.

## Metric name migration

The images released after chart `0.2.0` prefix every Context Gateway metric
name with `iris`, as the other Iris products do. The labels keep their names.
There is no alias, so update dashboards, alerts and any reader of these names
when you upgrade the images:

- `context_gateway_cache_*` is `iris_context_gateway_cache_*`.
- `context_gateway_compression_*` is `iris_context_gateway_compression_*`.
- `context_gateway_mcp_outcomes_total` is
  `iris_context_gateway_mcp_outcomes_total`.
- `context_gateway_upstreams_unreadable_total` is
  `iris_context_gateway_upstreams_unreadable_total`.
- `context_gateway_upstream_reencoded_total` is
  `iris_context_gateway_upstream_reencoded_total`.
- `context_gateway_controlplane_gateway_inventory_skipped_total` is
  `iris_context_gateway_controlplane_gateway_inventory_skipped_total`.
- `context_gateway_metadata_cache_*` is `iris_context_gateway_metadata_cache_*`.
- `context_gateway_controlplane_gateway_metering_skipped_total` is
  `iris_context_gateway_controlplane_gateway_metering_skipped_total`.

The MCP metrics `mcp_server_operation_duration_seconds` and
`mcp_client_operation_duration_seconds` keep their OpenTelemetry names.

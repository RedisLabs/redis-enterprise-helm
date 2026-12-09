# redis-iris

The Redis Iris on-prem suite as one Helm release: the Identity Service, Agent
Memory, Agent Playbook, Lens, Context Gateway, Intent Router, and the on-prem UI.

Each release pins all seven product charts at its own version from
`https://helm.redis.io/ai`; 1.0.0 was the first. What each release changes is in
[`CHANGELOG.md`](CHANGELOG.md). The operations runbooks ship with the chart under
[`docs/runbooks/`](docs/runbooks/).

## Install

```bash
helm repo add redis-ai https://helm.redis.io/ai
helm repo update redis-ai
helm search repo redis-ai/redis-iris --versions          # pick the latest patch of a supported minor
helm pull redis-ai/redis-iris --version <version> --untar   # the examples/ values files and docs/ runbooks
```

1. Check the cluster with the [suite preflight](#suite-preflight), and create the
   Secrets each example's header lists (name, key, and contents). The examples
   are starting points: replace their noop embedding and inference models and
   example hosts with your own.
2. Choose the products and values (see [Suite values](#suite-values) and
   [Product selection](#product-selection)), then install:

   ```bash
   helm install iris redis-ai/redis-iris --version <version> --namespace redis-ai --create-namespace \
     -f redis-iris/examples/memory-only.yaml -f redis-iris/examples/playbook.yaml \
     -f redis-iris/examples/lens.yaml -f redis-iris/examples/context-gateway.yaml \
     -f redis-iris/examples/intent.yaml
   helm test iris --namespace redis-ai --logs
   ```

3. Keep this chart version and your values files: a rollback, and the
   [Admin Token break-glass path](docs/runbooks/iris-onprem-admin-token-break-glass.md),
   need both (`NOTES.txt` prints the `helm pull` command).
4. The install generated the suite credentials (`global.iris.secrets.generate: true`) as
   per-product Secrets. A later `helm upgrade` with the same values keeps them and creates
   only missing ones; a reinstall after `helm uninstall` that keeps them needs
   `generate: false` (see [Credential lifecycle](#credential-lifecycle)).

## Supported environment

| Item | Requirement |
| --- | --- |
| Kubernetes | 1.28 or later (`kubeVersion: ">=1.28.0-0"` on every chart); the suite preflight checks it. |
| Helm | Helm 3.10 or later, or Helm 4.3 or later, for install, upgrade, rollback, and `helm test`. Each release is tested on Helm 3.10.3, 3.22.1 (render checks), and 4.3.1. Release 1.0.x was qualified on Helm 3 only. |
| Distributions | Certified: kind, EKS, and OpenShift with the `restricted-v2` SCC. Best effort: GKE, AKS, and other conformant distributions. |
| Architecture | linux/amd64 and linux/arm64 from 1.0.1: every image tag is one multi-platform index. 1.0.0 is linux/amd64 only. |
| Ingress | Your controller, with TLS. Traefik v3 is the qualified controller; community ingress-nginx is not supported (see [`CHANGELOG.md`](CHANGELOG.md), "Moving from ingress-nginx to Traefik"). |
| FIPS | Not in 1.0: `global.security.profile: fips` fails the install. FIPS arrives in 1.1. |

When Helm detects the OpenShift security API, the charts omit their default numeric
user and group IDs so the namespace's `restricted-v2` SCC can assign them. For
offline rendering, pass `--api-versions security.openshift.io/v1` to `helm template`.
Numeric overrides remain explicit. To use a platform default, remove the override
or set the field to `auto` if the chart lists `auto` as its default.

### Upgrading an OpenShift release that uses `anyuid`

Before upgrading, check the `openshift.io/scc` annotation on the existing Iris
pods. OpenShift can select `anyuid` ahead of `restricted-v2` when the release's
service accounts have access to both. `anyuid` leaves omitted numeric IDs unset,
which can prevent containers from starting or reading mounted Secrets.

If the release must keep using `anyuid`, add this to your Helm values before the
upgrade. Apply it to the whole release so the same defaults are used by the
workloads, the preflight collectors, the credential generator Job, and the Helm
tests. Each service account must have access to an SCC that accepts those IDs,
including service accounts used only by hooks.

```yaml
global:
  openshiftUseNamespaceIDs: false
```

To migrate to `restricted-v2`, export the release's user supplied values. The
export includes overrides originally passed with `--set`, such as the flags
that disable products.

```sh
helm get values <release> -n <namespace> -o yaml > iris-values.yaml
```

In the exported file, set `global.openshiftUseNamespaceIDs: true`, remove
explicit IDs outside the namespace's allowed ranges, and keep the other
overrides. Before upgrading, have your OpenShift administrator remove the
release service accounts' access to `anyuid` and higher priority SCCs that omit
numeric IDs. Run `helm upgrade` with `-f iris-values.yaml --reset-values` so Helm
picks up the new chart defaults. `--reuse-values` can carry over fixed IDs from
the previous chart. After the upgrade, check that the new pods are Ready and
report `openshift.io/scc: restricted-v2`, then run `helm test`.

### Rolling back an OpenShift release to 1.1.1

The 1.1.1 charts use fixed pod IDs. If you migrated to `restricted-v2` and
removed access to an SCC that permits those IDs, have your OpenShift administrator
restore access for the affected workload and hook service accounts before
running `helm rollback`. After rollback, verify the replacement pods are Ready
and run `helm test`.

## Air-gapped installs

Mirror these images by digest. Each release's digests are recorded in its
[release notes](https://github.com/RedisLabs/redis-enterprise-helm/tree/master/ai/releases/redis-iris) (`<version>.md`, and `<version>.json` for tools),
and every tag equals the product version:

| Product | Images |
| --- | --- |
| Identity Service | `redislabs/iris-identity-service` |
| Agent Memory | `redislabs/agent-memory`, `redislabs/agent-memory-control-plane` |
| Agent Playbook | `redislabs/iris-agent-playbook-data`, `redislabs/iris-agent-playbook-control` |
| Lens | `redislabs/iris-lens-data`, `redislabs/iris-lens-control` |
| Context Gateway | `redislabs/iris-context-gateway-data`, `redislabs/iris-context-gateway-control` |
| Intent Router | `redislabs/iris-intent-router-data`, `redislabs/iris-intent-router-control` |
| UI | `redislabs/iris-ui-gateway`, `redislabs/iris-ui-auth` |

The suite also runs two public helper images: `python` (`3.13-alpine`) for
`helm test` (`tests.suiteVerify.image.repository`), and `curlimages/curl` for
the preflight (`preflight.image.repository`), the credential generator Job, which every install with
`global.iris.secrets.generate: true` runs (it uses `preflight.image` unless you set
`credentialGenerator.image`, so the preflight's mirror serves it too), and the Identity Service's
`helm test` Pod (`identityService.tests.image`, a full image reference such as
`<mirror>/curlimages/curl:8.17.0`). The default `preflight.image.tag` carries
the digest of the image's multi-platform index (`8.17.0@sha256:...`), because the
generator Job creates every generated credential: a mirror made with
`skopeo copy --all` keeps that digest; if yours changes it, set
`preflight.image.tag` to your mirror's digest. The other products' own test hooks are off
by default. Agent Memory's support package health checks run
`replicated/troubleshoot` (`memory.supportPackage.healthCheckImage`), and its
optional queue monitor runs `ghcr.io/jpedrosouza/asynqdash` from 1.0.1
(`memory.controlplane.queueMonitor.image`; `hibiken/asynqmon` on Docker Hub in
1.0.0). Point each product image's
`repository` at your mirror under its product's alias (for example
`memory.image.repository`). `helm template` with your values lists every image
the release uses: mirror that list.

From 1.0.1 every image is a multi-platform index (`linux/amd64` and
`linux/arm64`). Copy the whole index, for example with `skopeo copy --all` or
`crane copy`, so that nodes of both platforms can pull it; a single-platform
copy fails on the other platform's nodes.

## Components

| Alias | Chart | Fixed name | Condition |
| --- | --- | --- | --- |
| `identityService` | `iris-identity-service` | `iris-identity-service` | always installed |
| `memory` | `redis-agent-memory` | `redis-agent-memory` (`-controlplane`, `-worker`) | `global.iris.products.memory.enabled` |
| `playbook` | `redis-agent-playbook` | `redis-agent-playbook-controlplane`, `-dataplane` | `global.iris.products.playbook.enabled` |
| `lens` | `redis-lens` | `redis-lens-dataplane` (9000), `-worker`, `-controlplane` (9300) | `global.iris.products.lens.enabled` |
| `contextGateway` | `redis-context-gateway` | `redis-context-gateway-controlplane` (9100), `-dataplane` (8083) | `global.iris.products.contextGateway.enabled` |
| `intent` | `redis-intent-router` | `redis-intent-router-controlplane` (9400), `-dataplane` (9401) | `global.iris.products.intent.enabled` |
| `ui` | `redis-iris-ui` | `iris-ui` | always installed |

Each product's values sit under its alias and keep the meaning the product's
own README gives them. The names are fixed (`fullnameOverride`) so the products
reach each other, and the UI reaches them, by Service name in the release
namespace, whatever the release is called. The UI derives its upstream hosts
from those names and the release namespace (`products[].upstream.service`).

## Suite values

The main product and feature switches, in one place; [`values.yaml`](values.yaml)
points here. Every other value sits under its product's alias (see
[Components](#components)) and keeps the meaning the product's README gives it.

| Key | Default | Prerequisites | Example | Meaning |
| --- | --- | --- | --- | --- |
| `global.iris.products.memory.enabled` | `true` | Secret `mem-secrets`; Secret `cluster-ca` only with `renderMode: gitops` or `global.iris.secrets.generate: false` (otherwise the chart copies it from `kube-root-ca.crt` while `global.tls.caCertSecret` is unset, see [Credentials](#credentials)); `memory.secrets.secretName` (or `memory.secrets.additionalSecrets`, `memory.config.existingSecret`) | [`memory-only.yaml`](examples/memory-only.yaml) | Install Agent Memory |
| `global.iris.products.playbook.enabled` | `true` | `playbook.storage.existingSecret` (two distinct Redis deployments), `playbook.inference.models`, and `playbook.inference.existingSecret` unless every model is `noop` | [`playbook.yaml`](examples/playbook.yaml) | Install Agent Playbook |
| `global.iris.products.lens.enabled` | `true` | `lens.storage.existingSecret` (the data-plane and control-plane storage overlays) | [`lens.yaml`](examples/lens.yaml) | Install Lens |
| `global.iris.products.contextGateway.enabled` | `true` | `contextGateway.publicBaseURL` (an `https://` origin, or an `http://` one such as `http://localhost:8083` with `contextGateway.profile: dev` and `contextGateway.dataplane.ingress.enabled: false`, for local development; never derived from `global.iris.publicURL`); `contextGateway.metadataDB.existingSecret`; the references of the selected `contextGateway.credentialStorage.provider`; and either `contextGateway.dataplane.ingress` or your own routing to `redis-context-gateway-dataplane:8083` | [`context-gateway.yaml`](examples/context-gateway.yaml) | Install Context Gateway |
| `global.iris.products.intent.enabled` | `true` | `intent.storage.existingSecret` (the control-plane and data-plane storage overlays, the data plane's Redis with Search); exactly one `intent.inference.models` entry; `intent.inference.existingSecret` unless the model is `noop` | [`intent.yaml`](examples/intent.yaml) | Install Intent Router |
| `ui.sso.enabled` | `true` | `global.iris.auth.oidc.{issuer,jwksURI}`, `global.iris.publicURL`, `ui.sso.{clientId,clientCredential.existingSecret,redis.existingSecret}` | [`single-product.yaml`](examples/single-product.yaml) | IdP login in the UI; `false` is Admin Token mode, the [break-glass path](docs/runbooks/iris-onprem-admin-token-break-glass.md) |
| `ui.ingress.enabled` | `true` | `global.iris.publicURL` (the host); `global.iris.ingress.{className,tls.secretName}` | [`single-product.yaml`](examples/single-product.yaml) | The UI Ingress |
| `global.iris.tenantId` | `default` | | | The release's one tenant, in every product and the Identity Service. Unset it for [more than one tenant](#more-than-one-tenant) |
| `global.iris.auth.oidc.tenantIdClaim` | `""` | `global.iris.auth.oidc.issuer`; no `global.iris.tenantId` | [More than one tenant](#more-than-one-tenant) | The token claim that names the tenant of each operator: [more than one tenant](#more-than-one-tenant) |
| `global.iris.license.{existingSecret,secretKey}` | `iris-license`, `license.key` | The license Secret | [`memory-only.yaml`](examples/memory-only.yaml) | One suite license for every product |
| `global.iris.clusterDomain` | `cluster.local` | | | Completes every in-cluster URL the suite derives and the default workload identity issuer |
| `global.iris.auth.oidc.*` | issuer empty; audience `api://redis-iris`; roleClaims `[groups]` | | [`single-product.yaml`](examples/single-product.yaml) | The IdP, once, for the UI, the control planes, and Identity Service Control; `accessTokenIssuer` defaults to `issuer`. An `http://` `jwksURI` needs `identityService.configData.profile=dev` and makes every product fetch the IdP keys without TLS: development and test clusters only |
| `global.iris.auth.roleBindings` | `[]` | Suite scope: `suite_admin` only; product scope: `product_admin`, `operator`, or `viewer` with `product` | [`single-product.yaml`](examples/single-product.yaml) | Operator policy, translated for every consumer; a disabled product's bindings are kept and emitted again on re-enable |
| `memory.memory.auth.oidc.enabled` | `false` | `global.iris.auth.oidc.{issuer,jwksURI}` | | Memory's data plane validates IdP access tokens too (opt-in; the suite never turns it on). Its issuer, JWKS, role claims, and role mappings come from `global.iris.auth.oidc` and `global.iris.auth.roleBindings`; a differing local `issuer`, `jwks_uri`, `role_claims`, `role_mappings`, or `allow_insecure_transport: true` against an https JWKS fails the render |
| `global.iris.workloadIdentity.{issuer,jwksURI}` | `https://kubernetes.default.svc.<clusterDomain>`, `<issuer>/openid/v1/jwks` | EKS must set both | | The issuer the Memory and Playbook workers' and the Playbook control plane's ServiceAccount tokens are verified against |
| `global.iris.extraction.enabled` | `false` | Both products; `playbook.worker.{existingSecret,region}`; chart-rendered Memory configs and Playbook control-plane config (no `config.existingSecret`); anonymous issuer discovery on kubeadm/kind (see [Install-time checks](#install-time-checks)) | [`extraction.yaml`](tests/kind/products/extraction.yaml) | Playbook → Memory extraction: the Playbook worker and connection, and Memory's trust in the Playbook worker (reads) and control plane (source ownership). To turn it off, pause or delete the extraction bindings first, then set `false`; the bindings stay in Playbook's Redis |
| `global.iris.redis.<role>` | `{}` | A product reference that names its `iris-*` overlay | [`suite-inputs.yaml`](examples/suite-inputs.yaml) | Redis client objects (`metadata`, `content`, `jobs`, `lens`, `gatewayCredentials`, `intent`) that fill the products' overlay Secrets: see [Suite-level Redis and LLM inputs](#suite-level-redis-and-llm-inputs) |
| `global.iris.inference.openai.*` | `apiKey` empty; `baseURL` `https://api.openai.com/v1`; `chatModel` `gpt-4o-mini`; `embeddingModel` `text-embedding-3-small`; `embeddingDimensions` `1536` | | [`suite-inputs.yaml`](examples/suite-inputs.yaml) | The model provider of every overlay: noop without `apiKey`, OpenAI with it |
| `global.tls.caCertSecret` | `""` | | [`single-product.yaml`](examples/single-product.yaml) | CA trust for Redis, the IdP, and in-cluster TLS, in every product and ui-auth |
| `global.iris.renderMode` | `helm` | `gitops` needs `secrets.generate: false` | [`full-suite-gitops.yaml`](examples/full-suite-gitops.yaml) | `helm` (install/upgrade) or `gitops` (offline render) |
| `global.openshiftUseNamespaceIDs` | `true` | Set `false` before upgrading a release that must retain `anyuid` | | Choose namespace-assigned IDs or retain the previous numeric defaults on OpenShift. |
| `global.iris.secrets.generate` | `true` | `helm install` or `helm upgrade` (`lookup`); the first install fails while a generated credential name exists | [`memory-only.yaml`](examples/memory-only.yaml) | Generate the suite credentials at the first install; an upgrade creates only missing ones. `false`: supply them, through the two aggregate Secrets or the per-product Secrets (see [Credentials](#credentials)) |
| `global.iris.secrets.dataplaneServiceCredentials.existingSecret` | `""` | `generate: false`; keys `memory-dp`, `playbook-dp`, `lens-dp`, `context-gateway-dp`, `intent-dp` for the enabled products; with `renderMode: helm` set both aggregate Secrets or neither (neither: the per-product Secrets) | [`byo-gitops.yaml`](examples/byo-gitops.yaml) | Supplied data-plane credentials, as an aggregate Secret |
| `global.iris.secrets.controlplaneInternalTokens.existingSecret` | `""` | `generate: false`; keys `memory`, `playbook`, `lens`, `context-gateway`, `intent` for the enabled products; with `renderMode: helm` set both aggregate Secrets or neither | [`byo-gitops.yaml`](examples/byo-gitops.yaml) | Supplied control-plane internal tokens, as an aggregate Secret |
| `tests.suiteVerify.databaseId` | `"1"` | A key of Memory's `databases` registry | | The database `helm test` creates its temporary store in |

These values are the only input for what the products share. The product
charts derive their tenant, license, CA, OIDC settings, role mappings,
Identity Service wiring, worker identity, and UI routes from them (TDD
MOD-19479, "Values precedence"). A product value that differs from the one
derived fails the render and names the field: remove it. The Identity Service
registrations and the UI routes follow the product switches, so a product's
`enabled` flag is all it takes to switch it off (see
[Product selection](#product-selection)).

### Suite-level Redis and LLM inputs

Instead of creating each product's Redis and model overlay Secret, set
`global.iris.redis` and, for a model provider, `global.iris.inference.openai`, and point each
product reference at its `iris-*` name: [`examples/suite-inputs.yaml`](examples/suite-inputs.yaml)
does both (layer it last on the product examples). The chart renders an overlay only while its
product is enabled and its reference names it; a reference naming your own Secret keeps it.
The full contract is [the MOD-21051 spec](../../docs/specs/MOD-21051-iris-umbrella-suite-inputs.md).

A missing input fails the render and names it. Without `apiKey`, every product uses noop
models; with it, OpenAI. For Agent Playbook and Intent Router whose `inference.existingSecret` names the
`iris-*-inference` overlay, the `iris-*-storage` overlays set the served embedding model over the
inline `inference.models`, which then only pass the product charts' render checks; choose before
the first install. With your own inference Secret the inline models stay. The inputs are stored in the Helm
release Secret, and in Git under `renderMode: gitops`. Changing one updates the overlay Secret
but does not roll the Pods: run `kubectl rollout restart` on the product's Deployments (the
release notes of such an upgrade print the command).

### Redis client certificates

For a Redis Enterprise cluster that authenticates Iris by client certificate (mutual TLS (Transport
Layer Security)), give each product its own client Secret with the keys `tls.crt` and `tls.key` and
set `<product>.redisClientTLS.existingSecret` for `memory`, `playbook`, `lens`, `contextGateway`,
`intent`, `identityService` and `ui` (the UI auth service).
[`examples/redis-mtls.yaml`](examples/redis-mtls.yaml) sets all seven; layer it on your other values.
There is no suite-wide default: each product logs in as its own Redis Enterprise certificate user.

- Each chart projects its Secret read-only at `/etc/redis-client-tls` into every Deployment that
  talks to Redis and renders `redis_client_tls` into the service config. `<product>.redisClientTLS.extraCertificates`
  adds per-connection pairs; see each product chart's README.
- For certificate-only login, write the Redis URLs in the products' Redis Secrets as `rediss://host:port`
  without a user name or password; trust the servers' CA (certificate authority) with
  `global.tls.caCertSecret`.
- A renewed Secret reaches the Pods without a restart and is used for new connections.

Redis Enterprise setup, rotation and CA rotation are in the
[Redis client certificate runbook](../../docs/runbooks/iris-onprem-redis-mtls.md).

### More than one tenant

By default the release has one tenant, `global.iris.tenantId`. To serve more
than one tenant, set `global.iris.auth.oidc.tenantIdClaim`, and do not set
`global.iris.tenantId`. Its value is the claim of the IdP access token that
names the tenant of each user:

```yaml
global:
  iris:
    auth:
      oidc:
        issuer: https://idp.example.com/realms/iris
        jwksURI: https://idp.example.com/realms/iris/protocol/openid-connect/certs
        tenantIdClaim: tenant_id
```

Then:

- The Identity Service and Agent Memory get `tenant_id_claim`, and no fixed
  tenant. A `product_admin`, `operator` or `viewer` works only in the tenant of
  its token.
- A `suite_admin` works only in the tenant of its token, in Agent Memory and
  on Identity Service Control (MOD-19701). Only the static admin token sees
  the stores of all tenants.
- A `product_admin` of a tenant makes the agent keys of that tenant through
  Identity Service Control, with its own token. A new tenant needs no Control
  token for its first keys.
- Each agent key carries the tenant of the operator that made it.
- The static admin tokens use the reserved tenant `_system` unless an explicit
  admin tenant is configured. Memory admin-token stores belong to that tenant.
  Iris refuses tenant IDs that start with `_` in IdP claims, so an IdP user
  cannot claim those stores. A grant that the Control token makes must name
  its tenant.
- Every product runs in this mode: Agent Memory, Agent Playbook, Lens,
  Context Gateway and Intent Router. Each product reads the claim and takes
  no fixed tenant.
- The Playbook extraction runs in this mode with the same trust as on Neptune.
  Agent Memory trusts the Playbook worker for read access in every tenant.
  The Playbook data plane takes the tenant of each job from its Playbook.
  The Playbook control plane checks the source of each binding with the token
  of the caller. So Agent Memory trusts no Playbook control-plane identity
  here.
- A stolen Playbook worker token reaches the stores of all tenants. For a
  stronger limit, use one release for each tenant.

#### Change a release with one tenant to this mode

1. Set `global.iris.auth.oidc.issuer` and `global.iris.auth.oidc.tenantIdClaim`.
   Remove `global.iris.tenantId` and each product `tenantId`.
2. If Lens is enabled, plan the transition before changing the release. The
   existing single-tenant instance is not migrated. Drain its pending spans
   while its worker still runs, and retain or export any data you need. Revoke
   every agent key that names `lens-instance:<old-instance-id>` before the
   upgrade; otherwise those keys can still ingest into the old instance.
3. Run `helm upgrade` with these values (and, for a release that ran the
   [handover](#hand-over-generated-credentials), its overlay). All five products
   can stay enabled.
4. Visit Lens as an IdP user of each tenant, or call
   `GET /iris/v1beta1/lens/instance` with that user's token, to create its new
   instance. Mint replacement Lens keys for the returned instance ID and
   update the telemetry exporters.

After the upgrade:

- The data of the release stays in its tenant, by default `default`. To keep
  it available, the IdP must give that tenant ID to the users of the first
  tenant.
- Each agent key keeps its tenant, by default `default`. Except for the Lens
  keys revoked above, the keys continue to work in that tenant.
- Lens keeps the old instance and its data under the old instance ID, but no
  worker processes that instance after the change. New tenants use new
  instances. Neither the upgrade nor instance discovery copies the old data.
- The stores that the Memory admin token made before the upgrade stay in that
  tenant. The admin token makes its new stores in `_system` unless
  `memory.controlplane.configData.auth.admin_tenant_id` is set explicitly.
  To preserve the legacy admin tenant of an existing claim-based installation,
  set that value to `"1"` before the upgrade.
  Use this only if tenant `"1"` is the intended owner; its IdP users can access
  those stores.
- A grant that the Control token makes must name its tenant.

#### Go back to one tenant

Run `helm rollback` to the last revision with one tenant. Lens resumes the old
fixed instance; the new per-tenant instances and their data stay in storage and
are not merged into it. Revoked keys stay revoked; issue replacement keys for
that fixed instance if needed. Then:

- Only the agent keys of that tenant work. The Identity Service refuses each
  key of a different tenant, including keys for `_system`.
- The IdP users see only the stores of that tenant. The stores of the other
  tenants, including stores in `_system`, stay in the database. Only the
  static admin token sees them.

`tests/kind.sh MULTI_TENANT=1` installs this mode with two tenants of the test
IdP.

### Not yet supported

| Feature | Key | Status |
| --- | --- | --- |
| FIPS | `global.security.profile: fips` | The install fails; planned for redis-iris 1.1 |

## Credentials

The suite has two credential modes, chosen by `global.iris.secrets.generate`:

- **`generate: true` (the default): the chart generates the credentials.** The
  first `helm install` creates fresh per-product Secrets (named below) in the
  cluster: a `pre-install,pre-upgrade` hook Job, `iris-credential-generator`,
  draws each value there and creates the Secret, so no value is ever part of
  the release (see [Where the values are stored](#where-the-values-are-stored));
  the product charts' own generators are off. Before the Job runs, the chart
  looks up the names it would generate (at an install only those; an upgrade
  also reads the release's Helm records and the Secrets labelled
  `app.kubernetes.io/component=credentials`, which can only make it refuse, never
  make it accept a Secret). At the first install, if any exists, the install
  fails, listing every one that does: it never adopts or overwrites a Secret it
  did not create. A later `helm upgrade` with the same values keeps the
  existing per-product Secrets, changes none of them, and creates only the
  expected ones that are missing (a product you enable, or a Secret a newer
  chart adds). Two upgrades are refused like a first install: one of a release
  that never installed successfully (a retry after a failed first install), and
  one of a release that ran the optional
  [handover](#hand-over-generated-credentials) without its overlay.
- **`generate: false`: you supply the credentials.** The chart generates
  nothing and uses the Secrets your references name, without taking them into
  Helm's ownership: the two aggregate Secrets or, with `renderMode: helm` and
  neither aggregate Secret named, the per-product Secrets below (as kept after
  `helm uninstall` or restored from a backup). It works with
  `helm install`/`helm upgrade` and, with the aggregate Secrets, with offline
  renders (see [Supplied credentials and GitOps](#supplied-credentials-and-gitops)).

A Secret created under a generated name between that lookup and the Job fails
the Job instead: the Job creates each Secret with `kubectl create` semantics (a
POST), gets `409 AlreadyExists`, and stops. Helm reports only that the Job
failed; its log names the Secret
(`kubectl -n <namespace> logs job/iris-credential-generator`). The other Secret
is left as it was; for the retry see "Failed first install and retry" in
[Credential lifecycle](#credential-lifecycle).

### Where the values are stored

Each generated value exists only in its Secret. The Job's ServiceAccount, Role
and RoleBinding are hooks too: the Role allows only `create` on Secrets (the Job
cannot read, list, change or delete one), and Helm deletes the Job and all three
once the install or upgrade hooks succeeded. A failed Job stays, so you can
read its log. Its ServiceAccount, Role and RoleBinding can stay too, on a failed
install and on a failed upgrade alike:

- When the Job fails, Helm 3.22 and Helm 4 delete them; Helm 3.10 leaves them.
- When an admission policy or webhook refuses the Job itself, there is no Job
  and no log, and every Helm version leaves all three. Helm's error names the
  refusal.

A leftover Role still allows only `create`, but on any Secret name in the
namespace (Kubernetes cannot limit `create` to names), to anything that runs as
that ServiceAccount: remove it promptly. A retry the chart refuses renders no hook and removes none of
them, and `helm uninstall` leaves hooks in place: once you have read the log (or
Helm's error), delete them yourself with
`kubectl -n <namespace> delete job,role,rolebinding,serviceaccount iris-credential-generator --ignore-not-found`.
A later install or upgrade that runs the Job replaces them anyway. Helm's
release records (`sh.helm.release.v1.<release>.v<N>`), `helm get hooks`,
`helm get manifest` and `helm template` hold the Secret names and key names only.
`cluster-ca` is still rendered by the chart as a hook Secret: it is a copy of the
cluster's public CA certificate, no credential.

The Job runs the image of the [suite preflight](#suite-preflight)
(`preflight.image`, default `curlimages/curl:8.17.0` pinned by digest), or `credentialGenerator.image`
where you set it, with `global.imagePullSecrets`,
as a non-root user under the restricted Pod Security Standard. Every
`helm install`, and every `helm upgrade` that creates a missing Secret, needs
it: if the image cannot be pulled or the Pod is not admitted (a quota, an
admission policy), the hook times out or fails. Check
`kubectl -n <namespace> describe job iris-credential-generator` and the Pod's events.

Releases installed with an earlier chart (1.0.x, or 1.1.x before this change)
still hold the generated values in the release records of the revisions that
created them. See [Removing old values from the release history](#removing-old-values-from-the-release-history).

| Secret | Key | Consumers (each mounts only its key) |
| --- | --- | --- |
| `iris-memory-dataplane-credential` | `memory-dp` | Memory data plane, Identity Service (introspection credential) |
| `iris-memory-internal-token` | `memory` | Memory control plane, Identity Service (grant validation) |
| `iris-memory-admin-token` | `token` | Memory control plane (admin API) |
| `iris-playbook-dataplane-credential` | `playbook-dp` | Playbook data plane, Identity Service (introspection credential) |
| `iris-playbook-internal-token` | `playbook` | Playbook control plane, Identity Service (grant validation) |
| `iris-playbook-admin-token` | `token` | Playbook control plane and data plane (admin API) |
| `iris-lens-dataplane-credential`, `iris-lens-internal-token`, `iris-lens-admin-token` | `lens-dp`, `lens`, `token` | Lens data plane, control plane, and Identity Service, as for Memory |
| `iris-context-gateway-dataplane-credential`, `iris-context-gateway-internal-token`, `iris-context-gateway-admin-token` | `context-gateway-dp`, `context-gateway`, `token` | Context Gateway data plane, control plane, and Identity Service, as for Memory |
| `iris-intent-dataplane-credential`, `iris-intent-internal-token`, `iris-intent-admin-token` | `intent-dp`, `intent`, `token` | Intent Router data plane, control plane, and Identity Service, as for Memory |
| `iris-identity-service-control-token` | `token` | Identity Service (Control API) |
| `iris-ui-session-key` | `key` | UI auth (only with `ui.sso.enabled`) |
| `gateway-keyring` | `k1` (one per `contextGateway.credentialStorage.redis.keyFiles` file) | Context Gateway (Upstream credential encryption), with `credentialStorage.provider: redis` and the default `keyring.existingSecret: gateway-keyring`; a base64 32-byte key. An existing keyring is never changed; if it is deleted, the next upgrade creates a new key and the stored Upstream credentials can no longer be read, so restore the old key from a backup instead (or enter the Upstream credentials again). Keys are written only when the Secret is created: to add one (for rotation), follow [Replacing an exposed gateway keyring key](#replacing-an-exposed-gateway-keyring-key), which uses a new key ID each time and a command that refuses an ID the Secret already holds: the key first, then the `keyFiles` entry in an upgrade, and only after both planes rolled out, `activeKeyId` in a second upgrade |
| `cluster-ca` | `ca.crt` | Copied from the namespace's ConfigMap `kube-root-ca.crt` while `global.tls.caCertSecret` is unset (the Memory worker verifies the cluster's ServiceAccount issuer with it) |

`cluster-ca` renders only when the namespace and its `kube-root-ca.crt` ConfigMap exist at
install time, so create the namespace before `helm install` rather than with
`--create-namespace`. When `global.tls.caCertSecret` names a Secret the namespace lacks, the
release notes say so: the chart does not create it, and the Pods wait in `ContainerCreating`. A CSI keyring (`contextGateway.credentialStorage.redis.keyring.secretProviderClass`)
needs `keyring.existingSecret: ""`. In Admin Token mode (`ui.sso.enabled: false`), the
release notes print one command that outputs every enabled product's admin token.

An enabled product's first two Secrets are always expected. An admin token, the
Control token, and the session key are expected only while their reference
(`<product>.controlplane.adminToken.existingSecret` for `memory`, `playbook`,
`lens`, `contextGateway`, `intent`; `identityService.control.existingSecret`;
`ui.sso.session.existingSecret`) still names the generated Secret: point one at
your own Secret and the chart neither generates nor checks that name. The
same holds for `gateway-keyring` (while `keyring.existingSecret` names it) and
`cluster-ca` (while `global.tls.caCertSecret` is unset and `kube-root-ca.crt`
exists): to keep a `cluster-ca` you created, set
`global.tls.caCertSecret: cluster-ca`. Never pre-create a generated name for a
first install with `generate: true`; it is refused.

Helm never rotates, restores, or deletes these credentials, generated or
supplied: they are not in the release manifest, so `helm upgrade` and
`helm rollback` keep the current values and `helm uninstall` leaves them. Their
values are in no release record either, since the generator Job creates them
(see [Where the values are stored](#where-the-values-are-stored)).
Delete them yourself to start from scratch:
`kubectl delete secret -l app.kubernetes.io/component=credentials,app.kubernetes.io/name=redis-iris`.

**Security boundary.** The first install adopts no Secret. An upgrade with
`generate: true` cannot tell a Secret created under a generated name it has not
created yet (a product enabled later) from its own, and uses it; `generate: false`
uses the Secrets it finds too. An `existingSecret` reference only selects a
Secret: it does not prove who created it, and neither do Helm's labels or
annotations, which anyone who can create a Secret can copy. Provision external credentials only in a namespace where the
principals that can create or change Secrets are trusted, or protect those names
with an admission policy. The generation check creates or refuses only the
credential names above: other Secrets, such as Helm's release records and
`iris-preflight`, still exist or render as before; an upgrade only reads the
release records and the labelled Secrets to decide whether to refuse.

### Hand over generated credentials

Optional, and needed by no upgrade: move a release with generated credentials to
the two aggregate Secrets (`generate: false`) without changing any value, for
example before rendering it with GitOps (`renderMode: gitops`, which needs them). The generated data-plane credentials and internal
tokens are one Secret per product; `generate: false` reads them from two
aggregates with one key per enabled product. The admin tokens, the Control token,
the session key, `gateway-keyring` and `cluster-ca` stay where they are, and so do their references: your values
or the chart defaults (which name these Secrets) keep selecting them.

With the script that ships in the chart (`helm pull redis-ai/redis-iris --version <version> --untar`):

```bash
NAMESPACE=redis-ai PRODUCTS="memory playbook lens context-gateway intent" \
  bash redis-iris/scripts/handover-credentials.sh >handover-values.yaml
helm upgrade iris redis-ai/redis-iris --version <version> -n redis-ai -f <your values files> -f handover-values.yaml
helm test iris -n redis-ai --logs
```

List every enabled product in `PRODUCTS`: the script refuses a repeated one, and
a missing one whose `iris-<id>-internal-token` exists. It creates
`iris-dataplane-credentials` (keys `<product>-dp`) and `iris-internal-tokens`
(keys `<product>`) with `kubectl create`, copying each value unchanged
(`DATAPLANE_SECRET` and `INTERNAL_SECRET` choose other names), and prints
`handover-values.yaml`: `generate: false` and the two aggregates. It sets no
admin token, Control token, or session key reference, so the overlay never
switches one to a Secret because it has a generated name. It passes values only through pipes and shell variables, never in a command
argument or its output, and changes or deletes nothing that exists:

- An aggregate that already holds exactly these keys and values (an earlier run
  stopped after creating it) is accepted, so after a partial run fix the cause
  and run it again. An aggregate with other keys or values is refused and left
  as it is: check what created it, then remove it or choose another name.
- The per-product Secrets stay. Once `helm test` passes on the aggregates and you
  no longer need to roll back past the handover (see [Rolling back](#rolling-back)),
  delete them (`kubectl -n redis-ai delete secret iris-<id>-dataplane-credential iris-<id>-internal-token`
  for each product). Keep the admin tokens, the Control token, and the session
  key: the references name them.

By hand, the same steps: for each enabled product, read the two values
(`kubectl get secret iris-<id>-dataplane-credential -o go-template='{{ index .data "<id>-dp" }}'`)
into a file or variable, never onto a command line or a terminal you record;
create each aggregate once, from a manifest on stdin or in a file with mode
`0600`, with `kubectl create` (not `apply`, so an existing Secret fails instead
of being changed); compare each key with its source; then write the overlay
(leave the single-value references as your values set them):

```yaml
global:
  iris:
    secrets:
      generate: false
      dataplaneServiceCredentials:
        existingSecret: iris-dataplane-credentials
      controlplaneInternalTokens:
        existingSecret: iris-internal-tokens
```

Keep the overlay with your values files: every later upgrade uses it. An upgrade
without it, with `generate: true`, fails while the aggregate Secrets the script
created exist (it finds them by the labels the script sets) and names them: pass
the overlay, or, if the handover was never completed, delete them. Aggregate
Secrets you created by hand carry no such label: without the overlay that upgrade
succeeds and the Pods read the per-product Secrets again, which may hold a value
you revoked in an aggregate Secret.

### Credential lifecycle

| Case | What happens and what to do |
| --- | --- |
| Fresh install with generated credentials | `generate: true`, no generated name exists: the install creates them |
| Fresh install with external credentials | Create the two aggregates and the single-value Secrets first, set `generate: false` and the references (see [Supplied credentials and GitOps](#supplied-credentials-and-gitops)) |
| Upgrade with generated credentials | `helm upgrade` with the values used at install keeps every per-product Secret, changes none, and creates only expected ones that are missing; nothing else to do |
| Upgrade from 1.0.x or 1.1.x | The same: the upgrade keeps the existing Secrets and creates the missing ones (from 1.0.x, `cluster-ca`). A release that ran the handover upgrades with its overlay |
| Upgrade with supplied credentials | Upgrade with your values (and the handover overlay, if the release ran it); Helm changes no credential |
| Enabling another product | With `generate: true`, the upgrade that enables it creates its three per-product Secrets. With `generate: false`, before that upgrade: with the two aggregate Secrets, add its `<id>-dp` and `<id>` keys to them (new random values, 48 characters like the generated ones, with `kubectl patch --patch-file` so no value reaches a command line) and create its per-product Secret `iris-<id>-admin-token` (or point its reference at one); with no aggregate Secret named, create its three per-product Secrets `iris-<id>-dataplane-credential` (key `<id>-dp`), `iris-<id>-internal-token` (key `<id>`) and `iris-<id>-admin-token` (key `token`), and for Context Gateway `gateway-keyring`. Its Pods fail to start without them |
| Rotation | Change the value in place (the per-product Secret, or the key in an aggregate Secret); see [Rotating a credential](#rotating-a-credential) for the consumers that need a restart |
| Failed first install and retry | A first install that fails leaves the Secrets the generator Job created: some of them when the Job failed (for example, a Secret created under a generated name meanwhile: its log names it), all of them when the install failed afterwards (a `--wait` timeout, a Pod that is not ready). The retry with `generate: true`, as `helm install` or as `helm upgrade --install`, refuses them all (`helm upgrade --install` only while Helm keeps its release records in Secrets, the default). Check with `helm history iris -n redis-ai`: while it lists the release with no `deployed` revision, only the failed attempt has used these values. If its Pods came up after all (a `--wait` timeout) and the suite is in use, do not delete them: upgrade with `global.iris.secrets.generate=false`, which uses them as they are. Otherwise read the failed Job's log first (`kubectl -n redis-ai logs job/iris-credential-generator`): it lists each Secret the attempt created and the request that failed. A Secret that failed with `HTTP 409` was not created by the attempt: someone created it after the chart's check. Find out who and why before you delete it, because it may be another tool's or an attempt to plant a credential the suite would trust. Fix the cause of any other failure (a `403` from an admission policy, a connection error from a network policy, an image that cannot be pulled) before you retry. If Helm's error says the Job itself was refused (an admission policy or webhook), there is no Job and no log, and the attempt created no credential, only `cluster-ca` (a copy of the cluster's public CA certificate), which the retry lists with the others: fix the policy, then delete the Job's leftover permissions as below. Then `helm uninstall iris -n redis-ai` (it stops the attempt's Pods and leaves the Secrets), run the `kubectl -n redis-ai delete secret …` command the error prints (it names exactly the listed Secrets, the `409` one included, so leave that one out until you have checked it), delete the failed Job and any of its permissions left (`kubectl -n redis-ai delete job,role,rolebinding,serviceaccount iris-credential-generator --ignore-not-found`), and install again. Once the release has a `deployed` revision, the Secrets are in use: never delete them; an upgrade keeps them. `helm install --atomic` removes the failed release itself, so `helm history` finds nothing: delete the listed Secrets only if you know they come from that attempt, otherwise start in a new namespace |
| Failed upgrade (generator Job) | An upgrade whose generator Job fails, or whose Job an admission policy or webhook refuses, fails before any workload changes: the previous revision keeps running with its credentials. A failed Job's log (`kubectl -n redis-ai logs job/iris-credential-generator`) lists each Secret it created, which the next upgrade keeps and uses, and the request that failed; a refused Job has no log, Helm's error names the refusal, and it created no credential. A Secret that failed with `HTTP 409` was created by someone else after the chart's check, and the next upgrade would leave it alone and use it as the release's own: find out who created it and why, and delete it unless it is legitimate, before you upgrade again. Fix the cause of any other failure, delete the failed Job and any of its permissions left (`kubectl -n redis-ai delete job,role,rolebinding,serviceaccount iris-credential-generator --ignore-not-found`), and upgrade again |
| Rollback, and the next upgrade | `helm rollback` keeps the current credential values. A revision from before the handover reads the per-product Secrets again (and an older chart does not apply these checks): keep those Secrets with their values, or do not roll back past the handover. Upgrade again with the overlay |
| Uninstall, then reinstall with the same credentials | `helm uninstall` leaves every credential Secret. The reinstall is a new install, so `generate: true` refuses them: set `global.iris.secrets.generate: false` with no aggregate Secret named, and keep it in your values for later upgrades. A release that ran the handover reinstalls with its overlay |
| Backup restore and disaster recovery | Restore the Secrets, then install with `generate: false` (or the handover overlay) ([disaster recovery](docs/runbooks/iris-onprem-disaster-recovery.md)) |
| Moving to the two aggregate Secrets | The optional [handover](#hand-over-generated-credentials); the values never change |
| Switching `generate` back to `true` | From `generate: false` with no aggregate Secret named: the upgrade keeps the per-product Secrets and creates the missing ones. After the handover: refused while the aggregate Secrets the script created exist; stay on the overlay, or delete them, once the per-product Secrets hold the current values |
| Offline GitOps rendering | `renderMode: gitops` with `generate: false`: no lookup, no hook, identical renders. A default `helm template` render prints no credential either, only the generator Job with every name, since it can look nothing up |

### Supplied credentials and GitOps

For an offline render (`helm template`, Argo CD, Flux), set
`global.iris.renderMode: gitops` and `global.iris.secrets.generate: false`:
no `lookup` runs and no hook renders, so every render is identical
(`generate: false` with `renderMode: helm` works the same under `helm install` and
`helm upgrade`, and the [suite preflight](#suite-preflight) checks the keys). Supply the
two aggregates through `global.iris.secrets.dataplaneServiceCredentials` and
`global.iris.secrets.controlplaneInternalTokens` (`existingSecret`), with one
key per enabled product (`<product>-dp`; `<product>`); the products and the
Identity Service derive their references from them and mount only their own
key. A missing key is not caught offline: that product's Pod fails to start.
With `renderMode: helm` you can instead leave both aggregate references empty:
every consumer then reads the per-product Secrets of the
[generated layout](#credentials), which you create or keep (a reinstall or a
restore of a release that had generated credentials). Name both aggregate
Secrets or neither: one alone fails the render. `renderMode: gitops` always needs
both, because the render is its only early warning.
Name the admin token, Control token, and session key Secrets through their
product references. [`examples/byo-gitops.yaml`](examples/byo-gitops.yaml) adds
supplied credentials to the product examples;
[`examples/full-suite-gitops.yaml`](examples/full-suite-gitops.yaml) is the
whole suite with IdP login, extraction, and Context Gateway's Vault credential
storage, layered on `examples/memory-only.yaml`. The render tests render it
twice and compare.

## Install-time checks

`templates/validate.yaml` fails `helm install` and `helm template` with the field
to fix when no product is enabled, Memory is enabled without
`memory.secrets.secretName` (or `memory.config.existingSecret`), `identityService.enabled` is set (the
Identity Service is always installed), a component's `fullnameOverride` differs
from its fixed name (see [Components](#components)), a component's Service port differs from
its fixed port (`identityService.service.port` 9200, `memory.service.port` 9000,
`memory.controlplane.service.port` 9100, `playbook.controlplane.service.port` 9200,
`playbook.dataplane.service.port` 9201), `lens.instance.id` is not `default` (the UI's
Lens route queries that instance), a product `tls.caCertSecret` differs from a set
`global.tls.caCertSecret`, `global.security.profile` is `fips`
(planned for 1.1), `renderMode: gitops` is combined with generated credentials,
a supplied aggregate is set with `generate: true`, only one is set or both name the
same Secret with `generate: false`, or one is missing with `renderMode: gitops`, SSO is on with `generate: false` and no
`ui.sso.session.existingSecret`, or `global.iris.auth.oidc.tenantIdClaim` has a
value with no `global.iris.auth.oidc.issuer`. The library refuses
`global.iris.tenantId` together with `tenantIdClaim`. Product charts render first, so their own
guards can report a problem before these do. Under the umbrella the Playbook
chart's guards name their `playbook.*` field: `playbook.storage.existingSecret`,
`playbook.license.existingSecret`, `playbook.inference.models`, and
`playbook.inference.existingSecret` when a model's provider is not `noop`.
With `global.iris.extraction.enabled`, `validate.yaml` also requires both products and
Playbook's default Memory audiences (`playbook.extraction.connection.ramControlPlaneAudience`
`api://memory-cp`, `playbook.worker.sourceTokenAudience` `api://memory-dp`), and Playbook names
a missing `playbook.worker.existingSecret` or `playbook.worker.region`. It also refuses a
bring-your-own config Secret (`memory.config.existingSecret`,
`memory.controlplane.config.existingSecret`, `playbook.controlplane.config.existingSecret`):
the derived trust and extraction settings land only in the configs the charts render.

### Suite preflight

The [troubleshoot.sh](https://troubleshoot.sh) preflight in Secret `iris-preflight`
(`preflight.enabled`, default `true`) checks the cluster before an install. It replaces Agent
Memory's own preflight, which the umbrella turns off (`memory.preflight.enabled: false`). It reads no
Secret value, prints none, and creates no RBAC.

| Check | Outcome |
| --- | --- |
| Kubernetes version | Fails below 1.28 |
| Baseline sizing: 3 worker nodes, 12 vCPU and 24 GiB allocatable on them in total | Warns below each (provisional figures, pending load tests). Nodes with the `node-role.kubernetes.io/control-plane` label are left out; cordoned or otherwise tainted nodes still count |
| Metrics API (`metrics.k8s.io/v1beta1`) | Warns when it is missing: the HPAs cannot scale |
| Ingress class, with `ui.ingress.enabled` and `global.iris.ingress.className` set | Fails when no IngressClass of that name exists |
| Credential keys, with `global.iris.secrets.generate: false` | Fails for each enabled product whose key (`<product>-dp`, `<product>`) is missing or empty in the supplied aggregate Secret or, with no aggregate Secret named, in its per-product Secret. A collector Pod mounts only those keys and prints `key-<key>=present`, `empty`, or `missing` |
| Workload identity, when a plane fetches the JWKS | Below |

### Workload identity preflight

The Memory and Playbook planes verify ServiceAccount tokens against
`global.iris.workloadIdentity` and fetch its JWKS without a credential. The preflight
checks, from a Pod in the release namespace, that the configured issuer equals the
cluster's ServiceAccount issuer and that the JWKS is reachable anonymously, once per plane that
fetches it (Agent Memory; Agent Playbook with extraction) with the CAs that plane trusts: the system
CAs plus its `tls.caCertSecret` or `global.tls.caCertSecret`. Agent Playbook alone without extraction
fetches no JWKS, so these checks are left out then. For the in-cluster issuer, that Secret
must hold the cluster CA (ConfigMap `kube-root-ca.crt`); without it the check fails. A mismatched issuer
fails, naming the configured one; on EKS set both `global.iris.workloadIdentity` fields to the
cluster's OIDC issuer (`aws eks describe-cluster --query cluster.identity.oidc.issuer`). A JWKS the
cluster refuses anonymously (kubeadm, kind) fails and prints the grant to apply, which the chart
never creates:

```sh
kubectl create clusterrolebinding <namespace>-issuer-discovery \
  --clusterrole=system:service-account-issuer-discovery --group=system:unauthenticated
```

With the [`kubectl preflight`](https://troubleshoot.sh/docs/#installation) plugin (v0.124.0 or
later: older versions do not collect IngressClasses, so the ingress class check only warns), run it before
installing (the namespace must exist):

```sh
helm template iris redis-ai/redis-iris -n <namespace> -f values.yaml --show-only templates/preflight.yaml \
  | yq '.stringData["preflight.yaml"]' | kubectl preflight -
```

On OpenShift, add `--api-versions security.openshift.io/v1` to the
`helm template` command. When namespace IDs are enabled, this lets OpenShift
assign the UID for each preflight collector.

After installing, run `kubectl preflight secret/<namespace>/iris-preflight`.

## Product selection

Every product is on by default, each with its own values file:
[`examples/memory-only.yaml`](examples/memory-only.yaml),
[`examples/playbook.yaml`](examples/playbook.yaml),
[`examples/lens.yaml`](examples/lens.yaml),
[`examples/context-gateway.yaml`](examples/context-gateway.yaml), and
[`examples/intent.yaml`](examples/intent.yaml). The Identity
Service registrations and the UI routes follow the enabled products. To switch
a product off, set its flag; a disabled product needs none of its inputs:

| Selection | Values |
| --- | --- |
| Every product (default) | `memory-only.yaml`, `playbook.yaml`, `lens.yaml`, `context-gateway.yaml`, `intent.yaml` |
| Memory and Playbook | the first two, plus `--set global.iris.products.lens.enabled=false --set global.iris.products.contextGateway.enabled=false --set global.iris.products.intent.enabled=false` |
| One product | its file (and `memory-only.yaml` for the suite license and Identity Service metadata), plus `enabled=false` for every other product |

Context Gateway's data plane is public: MCP clients reach it at
`contextGateway.publicBaseURL`. Either enable `contextGateway.dataplane.ingress`
(its host must be the `publicBaseURL` host, path `/` with `pathType: Prefix`, no
rewrite annotation, and a TLS entry with a `secretName` for that host), or set it
to `false` and route that origin to `redis-context-gateway-dataplane:8083`
yourself. The UI reaches its control plane through `/api/context-gateway` either way.
Each Gateway advertises `<publicBaseURL>/iris/data/v1/context-gateway/gateways/<gatewayId>/mcp`.

Intent Router keeps one embedding model per installation (`intent.inference.models`,
exactly one entry); a Router's vector space must be that model. Its storage Secret holds
a control-plane overlay (the Router metadata Redis) and a data-plane overlay (the data
plane's Redis, which needs Search, and the mailbox, normally the control plane's metadata
Redis); register customer databases in both with the same ids (`intent/helm` README,
"Storage"). The UI derives the `intent` route, shown in navigation as the console at
`/intent`, and the hidden `intent-data` route the console calls for intents and matching;
a `ui.products` entry with `showInNavigation: false` hides the console.

Switching a product off keeps its credentials (Helm never deletes them), so
switching it back on uses them again. With `generate: true` the upgrade that
enables a product that was never on creates its credentials; with
`generate: false` it needs them first ("Enabling another product" in
[Credential lifecycle](#credential-lifecycle)). With no product enabled the render fails.

### Removing a product for good

Switching a product off keeps its credentials and its data, so switching it on again resumes where
it stopped. To remove it for good (a new install of it starts empty, with new credentials):

1. Set `global.iris.products.<product>.enabled: false` and upgrade.
2. Delete its credentials, where `<id>` is `memory`, `playbook`, `lens`, `context-gateway`, or `intent`:

   - With generated credentials (`generate: true`): delete its three per-product Secrets,
     `iris-<id>-admin-token`, `iris-<id>-dataplane-credential` and `iris-<id>-internal-token`
     (`kubectl -n <namespace> delete secret iris-<id>-admin-token iris-<id>-dataplane-credential iris-<id>-internal-token --ignore-not-found`).
     The upgrade that enables the product again creates new per-product Secrets, so adding it again
     needs nothing.
   - With `generate: false` and no aggregate Secret named: delete the same three per-product
     Secrets. Adding the product again needs new per-product Secrets created first.
   - With `generate: false` and the two aggregate Secrets: delete its `<id>-dp` key from the
     aggregate Secret `iris-dataplane-credentials`, its `<id>` key from the aggregate Secret
     `iris-internal-tokens` (`kubectl -n <namespace> edit secret <aggregate>`), and its per-product
     Secret `iris-<id>-admin-token`. Adding the product again needs new keys in both aggregate
     Secrets and a new per-product Secret `iris-<id>-admin-token` first.
3. Delete its data by key pattern, on every Redis its Secrets name. A database can hold other
   products' data too (the KinD fixture shares one Redis between the Identity Service, Memory's
   metadata, store and job queue, the Playbook worker's queue, and the other products' metadata), so
   flush or delete a whole database only after checking that no other component's Secret names it.
   Never delete `iris:*` or `asynq:*`: they include the Identity Service's keys
   (`iris:apikey:*`, `iris:subject-grants:*`, `iris:subject-grant-sets:*`) and the other products' queues.

   | Product | Key patterns (default prefixes) | Where |
   | --- | --- | --- |
   | Agent Memory | `iris:memory:*`, `{iris:memory:*` | metadata (`metadata.namespace`) and the job idempotency URL |
   | | `memory:*`, `memory-write:*`, `{memory-write:*` | its store databases (`databases`) |
   | | `asynq:{ram:*` | its job queue (`background_jobs.redis`, `queue_prefix`) |
   | Agent Playbook | `iris:playbook:*` | metadata and `storage.content` (`playbook.storage.keyPrefix`) |
   | | `asynq:{playbook-extraction:*`, `playbook-queue-admission:{playbook-extraction:*` | the worker's queue (`playbook.worker.queuePrefix`) |
   | Lens | `iris:lens:*` | metadata (`lens.storage.keyPrefix`) |
   | | `lens:*` | the streams, content, and index Redis |
   | Context Gateway | `iris:context-gateway:*` | metadata |
   | | `context-gateway/*` | the credential storage Redis (`credentialStorage.basePath`), with `credentialStorage.provider: redis` |
   | Intent Router | `iris:intent:*` | metadata, the mailbox, and the Router databases (`intent.storage.keyPrefix`) |

   Put the connection to the database you clean in `R`, the same URL its Secret holds, and give it to
   every `redis-cli` below: the one `xargs` starts is a separate process and would otherwise connect to
   local database 0.

   ```bash
   R=(-u 'rediss://<user>:<password>@<host>:<port>/<db>')   # add --tls --cacert <file> if your Redis needs them
   redis-cli "${R[@]}" --scan --pattern 'iris:context-gateway:*' | xargs -r -n 1 redis-cli "${R[@]}" unlink
   ```

   Run that for each pattern, one key per command: a clustered database (Redis OSS Cluster, the OSS
   Cluster API, Active-Active) refuses a multi-key `DEL` across slots with `CROSSSLOT`, which would leave
   data behind. On a Redis OSS Cluster, `--scan` sees only the node it connects to, so run it against
   each primary.
   For a queue, also remove its queue names from the shared queue set:
   `redis-cli "${R[@]}" smembers asynq:queues`, then `redis-cli "${R[@]}" srem asynq:queues <name>` for
   each `ram:*` (Memory) or `playbook-extraction:*` (Playbook) name.
   Deleting keys leaves Search indexes in place, so also drop the product's indexes:
   `redis-cli "${R[@]}" ft._list`, then `redis-cli "${R[@]}" ft.dropindex <name>` for each that starts
   with one of its prefixes above.

   Context Gateway with another `credentialStorage.provider` keeps its upstream credentials outside
   Redis, named `<credentialStorage.basePath>/tenant/<tenant>/gateway/<gateway>/credentials/<id>`. Delete
   them there too:

   - `vault`: every secret under `<basePath>/` in the KV v2 mount (`credentialStorage.vault.mount`).
     `vault kv list -mount=<mount> <basePath>/tenant/` and the levels below it list them;
     `vault kv metadata delete -mount=<mount> <path>` deletes one with all its versions.
   - `aws_secrets_manager`: every secret whose name starts with `<basePath>/`, in
     `credentialStorage.aws.region`:

     ```bash
     aws secretsmanager list-secrets --region <region> --filters Key=name,Values=<basePath>/ \
       --query 'SecretList[].Name' --output text | tr '\t' '\n' \
       | xargs -r -n 1 aws secretsmanager delete-secret --region <region> --force-delete-without-recovery --secret-id
     ```

`tests/kind.sh UPGRADE_FROM` removes Context Gateway this way and adds it again (MOD-20418).

## Availability

Rolling upgrades and node drains keep every data plane serving:

| Setting | Value | Override |
| --- | --- | --- |
| Data-plane rollout (`memory.server`, `playbook.dataplane`, `lens.dataplane.server`, `contextGateway.dataplane`, `intent.dataplane`) | `strategy: RollingUpdate`, `maxUnavailable: 0`, `maxSurge: 1`, also under an HPA | Fixed; another strategy fails the render naming the path |
| `<component>.podDisruptionBudget.enabled` (all seven) | `true`: a PodDisruptionBudget with `maxUnavailable: 1` for each Deployment that keeps more than one Pod (`minReplicas` under autoscaling) | Fixed |
| Replicas | 2: Identity Service, UI gateway (`ui.replicaCount`) and `ui.uiAuth.replicas`, and the Playbook, Lens, Context Gateway and Intent Router data planes; Memory's server and worker (HPA 2–10 and 2–5). 1: the control planes and the Playbook and Lens workers | Yours to size |

A rollout starts one new Pod and removes an old one only when the new one is Ready, so it needs room
for one extra Pod (requests, quota). Without that room it waits, with every old Pod still serving.
A stopping Pod keeps accepting requests for 5 seconds after its SIGTERM, while it leaves its
Services' endpoints, and then finishes the requests in flight within the rest of its 30-second grace period.
A Deployment at one replica gets no PodDisruptionBudget: a drain evicts its Pod. Scale it to two
to keep it serving through drains.

## Local development

```bash
task iris:dev:on          # point the umbrella at local product chart sources
task iris:test:chart      # lint and offline render checks (restores with iris:dev:off)
task iris:test:kind       # install on KinD as release iris in namespace redis-ai
SUITE_INPUTS=1 task iris:test:kind  # the same with examples/suite-inputs.yaml and the local Gateway origin
task iris:dev:off         # restore the committed Chart.yaml and Chart.lock
```

`iris:dev:on` rewrites each umbrella entry's `repository` and `version` to the
local source, after building each product chart's own dependencies. Never commit
that state. `iris:test:kind` builds the Identity Service, Memory, Playbook, Lens,
Context Gateway, Intent Router, and UI gateway images (only the selected products') (the UI build needs `NPM_AUTH_TOKEN`, or set `GATEWAY_IMAGE`); see the
header of `tests/kind.sh` for its options (`PRODUCTS` picks the selection). Intent
Router embeds through the KinD model stub's OpenAI-compatible `/v1/embeddings`. It
installs the product examples and runs `helm test`: for each enabled product
`iris-suite-verify` uses the admin token on the control plane (a store, a Playbook,
a Gateway that must advertise `publicBaseURL`, a Router, the Lens instance), mints a
scoped key, uses it on the data plane (Lens read only: Lens keeps what it ingests),
and calls the UI gateway, then removes what it created.
With `PLAYWRIGHT=1` it also runs the Admin Token browser flow
(`iris/ui/tests/sso-e2e/umbrella`).

## Local quickstart

Try the whole suite on a laptop KinD cluster in two steps, with every replica count at
one, Admin Token mode in the UI, no Ingress, no TLS Secrets and no model provider (Agent
Memory, Agent Playbook and Intent Router use their noop models). You need `kubectl`,
`helm`, a running KinD cluster (about 4 CPUs and 8 GiB), and a signed suite license in
`./license.key` (or `LICENSE_FILE=<path>`): the published images enforce the license and
`setup` stops without one. The license must cover all five products (`agent-memory`,
`playbook`, `lens`, `context-gateway`, `intent`): with a Memory and Playbook license only, the
Intent Router pods crash-loop with "license is for a different product". The script refuses any context that is not `kind-*`, because it
binds `system:service-account-issuer-discovery` cluster-wide (to `system:unauthenticated`).
Never set `ALLOW_CONTEXT=1` on a shared or production cluster. From the repository root:

```bash
# 1. Namespace redis-ai, five local Redis, the cluster CA, the gateway keyring, the
#    license (./license.key), every credential (kept on a rerun) and every input Secret.
iris/helm/scripts/quickstart-local.sh setup
# 2. Install and verify (the chart is the published one; use iris/helm after `helm dependency build`).
helm repo add redis-ai https://helm.redis.io/ai && helm repo update redis-ai
helm upgrade --install iris redis-ai/redis-iris -n redis-ai --wait -f iris/helm/examples/quickstart-local.yaml
helm test iris -n redis-ai
```

Print every product admin token (Memory, Playbook, Lens, Context Gateway, Intent Router,
and the Identity Service Control token), then port-forward the UI to
`http://localhost:8080`:

```bash
iris/helm/scripts/quickstart-local.sh tokens
```

Both commands honor `NAMESPACE`; `setup` also names `RELEASE` in its next-step hint; `setup` is safe to rerun and never replaces a credential, and the chart generates none
(`global.iris.secrets.generate: false`), so a second `helm upgrade --install` (for example with the OpenAI layer) or a retry after a timeout works. With
`OPENAI_API_KEY` set, `setup` stores it in Agent Memory's Secret only (a rerun without it keeps that Secret); add
`-f iris/helm/examples/quickstart-local-openai.yaml` to the install to switch Agent Memory to OpenAI.
Choose the model before the first install: OpenAI embeddings are 3072 wide and the noop ones 384, and
Memory stores created in one mode reject the other's width. To switch modes, tear the quickstart down
(below) and start again; rerunning `setup` is only for retrying a failed install or adding a missing key.
`setup` creates the namespace itself (labelled `iris-quickstart=owned`) and refuses an existing namespace it did
not create, so use another `NAMESPACE` rather than a namespace that holds another Iris demo.
If you unpacked the chart with `helm pull redis-ai/redis-iris --version <version> --untar`, use the same
files under it: `bash redis-iris/scripts/quickstart-local.sh setup`, `-f redis-iris/examples/quickstart-local.yaml`
and `bash redis-iris/scripts/quickstart-local.sh tokens` (run with `bash`, because packaging can drop the
executable bit).
The Context Gateway data plane has no Ingress and its `publicBaseURL` is a placeholder, so MCP
clients need your own routing to Service `redis-context-gateway-dataplane:8083`.
This is a demo: Redis has no password and no volume.
`DEV_LICENSE=1` makes `setup` create a placeholder license, but only the development images
accept it. The published images refuse to start with it.

Remove the quickstart. Deleting the namespace does not remove the cluster-wide binding. Set
`NAMESPACE` and `RELEASE` to the values `setup` used:

```bash
NAMESPACE=redis-ai RELEASE=iris
helm uninstall "$RELEASE" -n "$NAMESPACE"
kubectl delete namespace "$NAMESPACE"
kubectl delete clusterrolebinding "$NAMESPACE-issuer-discovery"
```

## Demo install

`examples/memory-only.yaml` and `examples/playbook.yaml` install the suite with
Agent Memory and Agent Playbook as release `iris` in namespace `redis-ai`, with
generated credentials and the UI in Admin Token mode. Their headers list the
Secrets to create first. The command below adds Lens, Context Gateway, and Intent Router
to install all five products. From the repository root, fetch the published 1.0.0
component charts using the committed dependency lock, then install:

```bash
helm repo add redis-ai https://helm.redis.io/ai
helm repo update redis-ai
helm dependency build iris/helm
helm install iris iris/helm --namespace redis-ai -f iris/helm/examples/memory-only.yaml -f iris/helm/examples/playbook.yaml \
  -f iris/helm/examples/lens.yaml -f iris/helm/examples/context-gateway.yaml -f iris/helm/examples/intent.yaml
helm test iris --namespace redis-ai --logs
```

`helm test` creates its temporary store in Memory database `1`; if your Memory
`databases` registry uses another key, set `tests.suiteVerify.databaseId`.

## Releases and support

- **Versions.** `redis-iris` and its seven product charts share one
  `MAJOR.MINOR.PATCH`. Each product's `version`, `appVersion`, and image tags are
  equal. Redis never republishes a released tag; to guarantee the exact image,
  pull by digest (see [Air-gapped installs](#air-gapped-installs)). Every fix moves all seven
  products and `redis-iris` to the next patch, changed or not. Only `redis-iris`
  publishes release candidates (`X.Y.Z-rc.N`, installed with `--devel`); the
  approved candidate is released as `X.Y.Z`.
- **Cadence.** A new minor about monthly, after a 7-day freeze; patches when a
  fix needs one. Each minor has its own release line, `release/iris-on-prem-vMAJOR.MINOR`,
  which carries its candidates, its release, and its patches. A fix made there
  is assessed for every supported minor and forward-ported to ongoing development.
- **Support window.** The current minor receives all fixes; the previous minor
  receives security fixes only; older minors leave support when the next minor
  is generally available. For example, once 1.2.0 is released, 1.2.x receives all
  fixes, 1.1.x security fixes only, and 1.0.x is unsupported. With monthly
  minors a minor is supported for about two months, so plan to upgrade every
  month or two.
- **Upgrades and rollbacks.**
  - Within a minor, every patch is compatible with every other in both
    directions: patches never change a persisted or wire contract. 1.0.1 has
    two exceptions, both in its [`CHANGELOG.md`](CHANGELOG.md) entry: it cannot
    roll back to 1.0.0 on linux/arm64 nodes, and with the Agent Memory queue
    monitor Ingress enabled, upgrading from or rolling back to 1.0.0 needs one
    `kubectl delete ingress` step first.
  - Across minors, upgrade and roll back only between the latest patch of N-1
    and any patch of N. Skipping a minor is unsupported. From 1.1.0 the chart
    refuses a skipped minor on `helm upgrade`; `helm template` and GitOps tools
    cannot check it, so a GitOps install owns that order itself.
  - A minor that changes a persisted contract lists each change, with its
    rollback behavior, in its [`CHANGELOG.md`](CHANGELOG.md) entry.

## Values compatibility

- Removing a values key, or ceasing to accept its old name, needs a major
  version.
- A minor may introduce a new name for a key only if the old name stays accepted,
  with the same behavior, for the rest of that major. `NOTES.txt` names the
  replacement and the earliest major that may remove the old one.
- The previous minor's values files upgrade unchanged, deprecated names included:
  the old name alone and the new name alone behave the same, equal values under
  both are accepted, and conflicting values under both fail with both paths in
  the error.

## Upgrades, rotation, and recovery

Runbooks: [metadata Redis credential rotation and planned outage](docs/runbooks/iris-onprem-redis-operations.md),
[disaster recovery](docs/runbooks/iris-onprem-disaster-recovery.md),
[uninstall and cleanup](docs/runbooks/iris-onprem-uninstall.md), and
[break glass](docs/runbooks/iris-onprem-admin-token-break-glass.md). They ship with the
chart under `docs/runbooks/`.

### Upgrading

Read the target version's [`CHANGELOG.md`](CHANGELOG.md) entry first: it names
any values to add or remove and, for a minor, each persisted contract change and
its rollback behavior. Then upgrade with your values files:

```bash
helm upgrade iris redis-ai/redis-iris --version <version> --namespace redis-ai -f <your values files>
helm test iris --namespace redis-ai --logs
```

With `generate: true` the upgrade keeps the existing credentials, those of 1.0.x
and 1.1.x included, and creates only the missing ones. If the release ran the
[handover](#hand-over-generated-credentials), your values files include its
overlay.

Within a minor any patch upgrades to any other. Across minors, first move to
the latest patch of your minor, then upgrade to the next minor (see
[Releases and support](#releases-and-support)). 1.0.0 is the first published
release: the 0.x versions were internal milestones, and there is no upgrade from
them.

### Rotating a credential

Change the value in place: in its per-product Secret (generated credentials, or
`generate: false` with no aggregate Secret named), or the product's key in an
aggregate Secret; an admin token, the Control token and the session key are
always single-value Secrets (`kubectl patch --patch-file`, so the value never
reaches a command line).
Helm never rotates a credential, and an upgrade or a rollback keeps the rotated
value. Every product and the Identity Service re-read the mounted file on each
request, so the old value stops working once the kubelet syncs the volume (about
a minute), with no restart. The UI session key is the exception: ui-auth reads it
at startup, so scale `deployment/iris-ui-auth` to 0, then back to its replica
count, which signs everyone out (do not roll it: old and new replicas delete each
other's sessions). A data-plane credential or internal token is read by
two components (the product and the Identity Service): both pick it up from the
same key. Generated Secrets created by an earlier chart have the type
`iris.redis.io/credential-<suffix>`, which Kubernetes keeps immutable: rotate
them with `kubectl patch`; a tool that writes an `Opaque` Secret over one
(`kubectl apply` or `replace`, an External Secrets or Sealed Secrets takeover)
fails until you delete and recreate it. The generator Job creates `Opaque`
Secrets. A rotated value is never copied into the release history: the chart
renders no generated value.

### Removing old values from the release history

A release installed with an earlier chart (1.0.x, or 1.1.x before the generator
Job) keeps each generated value in the Helm release record of the revision that
created it: revision 1, and any upgrade that enabled a product or created a
missing Secret. Upgrading does not remove them, and Helm prunes a record only
once the release has more than `--history-max` revisions (10 by default). To
remove them:

1. Upgrade to this version (the generator Job adds no new value to the history).
   Finish any rollback first: `helm rollback` to a revision from an earlier chart
   copies that revision's hooks, values included, into the new revision it
   creates (with or without `--no-hooks`), so run the scan below after the last
   rollback and the final successful upgrade, and again after any later rollback.
2. [Rotate](#rotating-a-credential) the generated tokens and session key. If the
   release ran the [handover](#hand-over-generated-credentials) and you kept the
   per-product Secrets for a rollback past it, rotate those copies to the same new
   values as the aggregate Secrets, or delete them: a rollback past the handover
   mounts them again, and they still hold the values in the old records.
   If an old revision also contains a `gateway-keyring` key, treat that key as
   exposed, together with every Upstream credential encrypted with it, and follow
   [Replacing an exposed gateway keyring key](#replacing-an-exposed-gateway-keyring-key).
3. List the revisions whose hooks hold a generated value (`cluster-ca` holds only
   a public certificate). This procedure covers Helm's default storage, release
   records in Secrets (`HELM_DRIVER` unset or `secret`), and `HELM_DRIVER=configmap`:
   set `storage=configmaps` below for the latter. It does not cover
   `HELM_DRIVER=sql`, whose records are rows in Helm's database. The scan reads every
   release record from that storage, never holds or prints the hooks (each goes
   straight to the parser, which prints only a match marker), and stops with an
   error if any command fails, the parser included:

   ```bash
   (
     set -euo pipefail
     storage=secrets # configmaps with HELM_DRIVER=configmap
     revisions="$(kubectl -n redis-ai get "$storage" -l owner=helm,name=iris \
       -o go-template='{{ range .items }}{{ .metadata.labels.version }}{{ "\n" }}{{ end }}' | sort -n)"
     [ -n "$revisions" ] || { echo "no release records of iris found" >&2; exit 1; }
     for rev in $revisions; do
       match="$(helm get hooks iris -n redis-ai --revision "$rev" | awk '
         /^---/ { s = 0 } /^kind: Secret$/ { s = 1 }
         s && /^  name: / && $2 != "cluster-ca" { found = 1 }
         END { if (found) print "match" }')"
       if [ "$match" = match ]; then echo "revision $rev"; fi
     done
     echo "scan complete: $(wc -w <<<"$revisions") revisions read"
   )
   ```

   Trust the list only when it ends with `scan complete`. Never run
   `helm get hooks` on its own where its output is recorded: it prints the values.
4. Delete those release records, never the current (`deployed`) revision:
   `kubectl -n redis-ai delete secret sh.helm.release.v1.iris.v<N>`, or with
   `HELM_DRIVER=configmap`, `kubectl -n redis-ai delete configmap sh.helm.release.v1.iris.v<N>`.
   You can no longer `helm rollback` to a deleted revision.
5. Backups of the namespace taken before step 2 still hold the old values until
   they expire. An old Gateway key can still decrypt ciphertext encrypted with
   it in a retained backup.

#### Replacing an exposed gateway keyring key

Context Gateway encrypts Upstream credentials in Redis with the keyring. A new
key protects only what is written with it: every record encrypted with the old
key stays readable with it, including the record an Upstream credential update
leaves behind (an update writes a new record and keeps the one it replaced).
So the old ciphertext stops mattering only once the credentials in it are
useless. Replace the key in this order (the Context Gateway chart's
[key rotation](../../context-gateway/helm/README.md#rotate-credentials-and-encryption-keys)
describes the same rollout). The steps use `k1` for the exposed key; use the ID
your `activeKeyId` names.

1. Choose a key ID that this keyring has never used, and write it down: today's
   date, such as `k20261203` (`k20261203b` for a second key on the same day).
   Never reuse an ID, not even one you removed: records written with the old key
   of that name may still exist. If an earlier rotation stopped partway, use
   the ID it chose instead and continue with the step after the last one that
   finished.
2. Add the key to the Secret. The command refuses an ID the Secret already
   holds, so it never replaces a key that records may use, and it sends the
   Secret's `resourceVersion`, so Kubernetes refuses the change (`409 Conflict`)
   if someone changed the Secret since it was read: run it again then. `printf`
   is a shell builtin, so the key is in no command's arguments (but do not run
   it with `set -x`, which prints them):

   ```bash
   id=k20261203 # the ID from step 1
   rv="$(kubectl -n redis-ai get secret gateway-keyring -o go-template="{{ if index .data \"$id\" }}exists{{ else }}{{ .metadata.resourceVersion }}{{ end }}")"
   case "$rv" in
     exists) echo "gateway-keyring already holds $id: this is that rotation, resumed. Keep the key; continue with step 3." >&2 ;;
     "" | *[!0-9]*) echo "gateway-keyring could not be read (see kubectl's message): nothing changed" >&2 ;;
     *) key="$(openssl rand -base64 32)" || key=""
        if [ "${#key}" -ne 44 ]; then
          echo "openssl returned no 32-byte key: nothing changed" >&2
        else
          printf '{"metadata":{"resourceVersion":"%s"},"stringData":{"%s":"%s"}}' "$rv" "$id" "$key" |
            kubectl -n redis-ai patch secret gateway-keyring --type merge --patch-file /dev/stdin
        fi
        key="" ;;
   esac
   ```

   It changes the Secret only when it read it and `openssl` produced a key; any
   other outcome prints why and changes nothing.

3. Add `k20261203: k20261203` under
   `contextGateway.credentialStorage.redis.keyFiles` in your values files, keep
   `activeKeyId: k1`, and upgrade. Wait until both planes have rolled out:

   ```bash
   kubectl -n redis-ai rollout status deployment/redis-context-gateway-controlplane
   kubectl -n redis-ai rollout status deployment/redis-context-gateway-dataplane
   ```

   Every Pod can now read either key, and still writes with `k1`.
4. Set `contextGateway.credentialStorage.redis.activeKeyId: k20261203` in your
   values, upgrade again, and wait for both rollouts with the same two commands.
   Until both finish, a Pod that still runs the previous revision writes with
   `k1`: change no Upstream credential before then.
5. For each Upstream credential: revoke or rotate it at its provider first, then
   send the new value through the Context Gateway administration API. The new
   record is written with the new key; the old one, readable with `k1`, then
   holds only a revoked credential.
6. Roll back only to a revision that does both:
   - its `activeKeyId` names a key that is not exposed, such as `k20261203`, so
     it writes nothing with `k1`. The revision of step 3 still writes with `k1`:
     never roll back to it, or to any revision before it;
   - its `keyFiles` still list every key that records you need were written
     with, `k1` included, so it can read them.

   Keep `k1` in the Secret and in `keyFiles` until no record, rollback target or
   backup you need uses it.

### Rolling back

`helm rollback iris <revision>` restores the workloads and values of that
revision, never a credential: no credential Secret is in the release manifest.
Rolling back to a revision without a product removes that product's workloads
and keeps its credentials, so a later upgrade uses them again. A revision from
before the [handover](#hand-over-generated-credentials), including a 1.0.x one,
mounts the per-product Secrets again, and its chart does not apply this chart's
checks: keep those Secrets with the current values while you may roll back that
far (a value rotated only in an aggregate is not in them), and upgrade from it
with the overlay. A rollback to a revision from a chart before the generator Job
copies that revision's hooks, generated values included, into the new revision:
see [Removing old values from the release history](#removing-old-values-from-the-release-history)
and scan again once you have upgraded. Keep the chart of each
installed version for a rollback without the repository
(`helm pull redis-ai/redis-iris --version <v>`, which `NOTES.txt` prints).

### A failed or interrupted upgrade

- `helm upgrade --atomic` returns to the previous revision by itself when the
  upgrade does not become ready. On Helm 4 the flag is `--rollback-on-failure`;
  `--atomic` still works there with a deprecation warning.
- An upgrade whose client was interrupted leaves the release in
  `pending-upgrade`, and every later upgrade is refused. Find the last
  `deployed` revision with `helm history iris -n redis-ai`, then
  `helm rollback iris <that revision> -n redis-ai --wait`.

### Tested baselines

The `upgrade-e2e` job of `iris-onprem-helm-test.yml` upgrades from the previous
stable release as customers have it (MOD-20425): `UPGRADE_FROM`
(`redis-ai/redis-iris@1.1.1`) is pulled from `https://helm.redis.io/ai`, installed
with its own `examples/` and the KinD fixtures in `tests/kind/`, and runs its
published images (each product at its chart's `appVersion`). The job runs on
Helm 3.10.3 and on Helm 4.3.1, and the `all` generated scenario of `kind-e2e` (AMD64) also runs on both. Raise `UPGRADE_FROM`
in the workflow when a newer stable release is published. The populated upgrade it
runs is described in `tests/kind.sh` (`UPGRADE_FROM`). The release images enforce
the license, so the job signs a temporary one with `LICENSE_PRIVATE_KEY` on every
path. Locally:

```bash
UPGRADE_FROM=redis-ai/redis-iris@1.1.1 EXTRACTION=1 LICENSE_PRIVATE_KEY="$(cat signing.pem)" task iris:test:kind
```

The release train runs the same suite (`workflow_call`) on the packaged chart it
publishes and the published release images, without building anything:

```bash
CHART=/tmp/redis-iris-1.0.0-rc.1.tgz IMAGES=published LICENSE_PRIVATE_KEY="$(cat signing.pem)" task iris:test:kind
```

## Limitations

- FIPS is not supported yet; see [Not yet supported](#not-yet-supported).
- There is no support bundle yet; it arrives in 1.1 and includes both Intent Router images. The
  [air-gapped image list](#air-gapped-installs) and each release's evidence name every image.

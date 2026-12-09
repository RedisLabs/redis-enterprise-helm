# Changelog

This file lists the changes in each release of the `redis-iris` Helm chart,
which installs the Redis Iris on-prem suite as one Helm release.

`redis-iris` and its seven product charts share one version number. Every
release moves all of them to the same version, including charts that did not
change. Release candidates (`X.Y.Z-rc.N`) are published for `redis-iris` only.
See [Releases and support](README.md#releases-and-support) for the support
window, and [Values compatibility](README.md#values-compatibility) for what a
minor release may change in your values.

## 1.1.2

### OpenShift security contexts

Iris supports OpenShift with the `restricted-v2` SCC. The charts let OpenShift
assign default user and group IDs when Helm detects `security.openshift.io/v1`.
Use `--api-versions security.openshift.io/v1` when rendering offline. Standard
Kubernetes keeps the existing numeric defaults. Helm now rejects invalid values
for the ID fields that accept `auto` or a nonnegative integer.

### Generated credentials stay out of the Helm release history

With `global.iris.secrets.generate: true`, the chart no longer renders the generated credentials
itself. A `pre-install,pre-upgrade` hook Job, `iris-credential-generator`, creates the missing
Secrets in the cluster, with a Role that may only create Secrets. Helm's release records,
`helm get hooks` and `helm template` hold the Secret names only, never a value. Names, keys,
labels and the install and upgrade checks are unchanged; new Secrets get the type `Opaque`.
`cluster-ca`, a copy of the cluster's public CA certificate, is still rendered as a hook Secret.

- Every install, and every upgrade that creates a missing Secret, runs the Job on
  the preflight's image, `preflight.image` (default `curlimages/curl:8.17.0`, now pinned by digest), so an air-gapped
  install that mirrors it needs nothing new; `credentialGenerator.image` gives the Job another
  image. An upgrade with `--reuse-values` from an earlier version, whose values lack this key,
  uses the preflight's image too.
- The Job reaches the Kubernetes API at the address Kubernetes injects into the Pod
  (`KUBERNETES_SERVICE_HOST`, IPv4 or IPv6) and verifies its certificate. It never reads an API
  answer: a failure is logged as the Secret name, the HTTP status and fixed guidance.
- When a Secret appears under a generated name after the chart's check, the Job fails and Helm
  reports a failed Job: `kubectl logs job/iris-credential-generator` names the Secret.
- A failed Job, and its ServiceAccount, Role and RoleBinding on Helm 3.10 or when an admission
  policy refuses the Job, stay after a failed install or upgrade: delete them as
  [Where the values are stored](README.md#where-the-values-are-stored) shows.
- Releases installed with an earlier version still hold the values in their older release records.
  To remove them, rotate the generated credentials, then delete those records: see
  [Removing old values from the release history](README.md#removing-old-values-from-the-release-history).

### Upgrades keep the generated credentials

With the default `global.iris.secrets.generate: true`, `helm upgrade` works again with the
values you installed with: it keeps every existing credential per-product Secret, changes none,
and creates only the expected ones that are missing, such as those of a product you enable
(MOD-21760). Since 1.1.1 such an upgrade refused the release's own Secrets until you ran
`scripts/handover-credentials.sh` and added its overlay; that handover is now optional, and
needed by no upgrade, rollback or reinstall.

- **First install unchanged.** An install with `generate: true` still fails while any generated
  credential name exists, and so does an upgrade of a release that never installed successfully
  (for example `helm upgrade --install` after a failed first install). The message now tells you
  to set `global.iris.secrets.generate=false` to keep Secrets kept after `helm uninstall` or
  restored from a backup.
- **Releases that ran the handover.** Keep passing its overlay. An upgrade with `generate: true`
  while the aggregate Secrets the script created exist fails and names them.
- **`generate: false` without aggregate Secrets.** With `renderMode: helm` you may leave both
  `global.iris.secrets.dataplaneServiceCredentials.existingSecret` and
  `global.iris.secrets.controlplaneInternalTokens.existingSecret` empty: the chart then generates
  nothing and every consumer reads the per-product Secrets (`iris-<id>-dataplane-credential`,
  `iris-<id>-internal-token`), which the rendered preflight spec checks. Naming only one fails the
  render; `renderMode: gitops` still needs both. A reinstall after `helm uninstall` and a
  disaster-recovery restore of a release with generated credentials need only `generate: false`.
- **Upgrade notes.** No values change is needed. Rolling back keeps the current credential values,
  as before.

### Upgrade and rollback notes

**Upgrade on OpenShift.** If the release must keep using `anyuid`, set
`global.openshiftUseNamespaceIDs: false` in your Helm values before upgrading.
Ensure the workload and hook service accounts have access to an SCC that permits
the fixed IDs, including the credential generator's service account when it runs.
See [the OpenShift upgrade instructions](README.md#upgrading-an-openshift-release-that-uses-anyuid).

**Rollback to 1.1.1 on OpenShift.** The 1.1.1 charts use fixed pod IDs.
If you migrated to `restricted-v2` and removed access to an SCC that permits
those IDs, have your OpenShift administrator restore access for the affected
workload and hook service accounts before running `helm rollback`.
See [the OpenShift rollback instructions](README.md#rolling-back-an-openshift-release-to-111).

## 1.1.1

### Agent Memory finds the suite license

Agent Memory no longer crash-loops when only the suite license Secret is set: the chart now sets
`memory.shared.license.license_path` to `/etc/redis-agent-memory/license`, where the Memory chart
mounts the license. If you set `license_key` in Memory's config instead, also set
`memory.shared.license.license_path: null`, because Memory refuses both; the chart fails to
render and names that setting until you do. The chart cannot see a `license_key` inside a
`memory.secrets` Secret (`secretName` or `additionalSecrets`): if yours is there, set
`memory.shared.license.license_path: null` before you upgrade, or Memory refuses to start.
If you change `memory.license.mountDir` or `memory.license.fileName`, set
`memory.shared.license.license_path` to match. If you bring your own Memory config
(`memory.config.existingSecret` or `memory.controlplane.config.existingSecret`), the chart
renders no config, so add `license.license_path` to that config yourself.

### Redis client certificate authentication

Configure `redisClientTLS` per product to use mutual TLS (mTLS) and support
certificate-only Redis login. See the [Redis client certificate runbook](../../docs/runbooks/iris-onprem-redis-mtls.md)
for setup and certificate rotation.

### Fewer hand-made Secrets

Local installs need fewer hand-made Secrets (MOD-21051). Values that set none of the new
inputs render as before, apart from the two generated Secrets below, which never replace an
existing Secret (with `generate: true` an existing one is refused, like the other generated
credentials, MOD-20913), and a CSI keyring, which now needs `keyring.existingSecret: ""`.

- **Generated Context Gateway keyring.** With generated credentials, the chart creates
  `gateway-keyring` (a base64 32-byte key per `keyFiles` file, `k1`) when Context Gateway uses
  Redis credential storage. It writes the keys only when it creates the Secret: to add a
  key later, add it to `gateway-keyring` before the `keyFiles` entry (see the README).
  `contextGateway.credentialStorage.redis.keyring.existingSecret` now defaults to
  `gateway-keyring`. If you use a CSI keyring (`keyring.secretProviderClass`), set
  `keyring.existingSecret: ""` before you upgrade; otherwise the render fails with
  `each required file reference must select exactly one of existingSecret or secretProviderClass`.
- **Generated cluster CA.** With generated credentials and `global.tls.caCertSecret` unset,
  the chart creates `cluster-ca` from the namespace's `kube-root-ca.crt` ConfigMap. Create the
  namespace before installing; to keep a `cluster-ca` you created, set
  `global.tls.caCertSecret: cluster-ca`.
- **Suite-level Redis and LLM inputs.** `global.iris.redis.<role>` and
  `global.iris.inference.openai` fill the products' Redis and model overlay Secrets (`iris-*`)
  that their references name; see `examples/suite-inputs.yaml` and
  [Suite-level Redis and LLM inputs](README.md#suite-level-redis-and-llm-inputs). Without
  `apiKey` every product uses noop models; with it, OpenAI.
- **Local Context Gateway origin.** `contextGateway.publicBaseURL` may be an `http://` origin,
  such as `http://localhost:8083`, with `contextGateway.profile: dev` and the chart's data-plane
  Ingress off.
- **Admin tokens in one command.** In Admin Token mode the release notes print one command that
  outputs every enabled product's admin token.

### Local quickstart

`examples/quickstart-local.yaml` and `scripts/quickstart-local.sh` install the whole suite on a
local KinD cluster in two steps: one replica of everything, Admin Token mode, no Ingress and
no model provider. See [Local quickstart](README.md#local-quickstart).

## 1.0.1

A patch release of the 1.0 line. Every product chart moves to `1.0.1`, with
`appVersion` and default image tags also `1.0.1`, changed or not.

### Linux ARM64

Every image of the suite is now published for `linux/amd64` and `linux/arm64`
under the same tag, as one multi-platform image index; each node pulls the image
of its own platform. When you mirror images, copy the whole index (for example
`skopeo copy --all`), or nodes of the other platform cannot pull it. See
[Air-gapped installs](README.md#air-gapped-installs).

### Agent Memory queue monitor

The optional queue monitor (`memory.controlplane.queueMonitor`) runs Asynqdash
(`ghcr.io/jpedrosouza/asynqdash:1.2.0`), an Asynqmon fork that publishes both
platforms, instead of `hibiken/asynqmon:0.7.2`, which is `linux/amd64` only.

- The default registry moves from Docker Hub to the GitHub Container Registry:
  mirror the new image, or allow `ghcr.io`, before you upgrade.
- Its Deployment, Service and Ingress are renamed from
  `redis-agent-memory-asynqmon` to `redis-agent-memory-asynqdash`. Update any
  NetworkPolicy, monitoring rule or script that matches the old names.
- The new optional `memory.controlplane.queueMonitor.redis.usernameKey`
  (default `REDIS_USERNAME`) names the key of a Redis ACL user in the queue
  monitor's Redis Secret.

### Redis Enterprise TLS

Agent Memory, Lens, Context Gateway and Intent Router accept an optional
`tls_server_name` query parameter on `rediss://` Redis URLs. It verifies the
default Redis Enterprise certificate against a name the certificate covers,
while the suite still connects to the database Service host. Without it,
nothing changes.

### Other changes

- Agent Memory's support package health checks use
  `replicated/troubleshoot:0.134.3`.

### Upgrade and rollback notes

1.0.1 changes no stored data.

- **Upgrade from 1.0.0:** `helm upgrade` with your values files. If the queue
  monitor Ingress is enabled
  (`memory.controlplane.queueMonitor.ingress.enabled=true`), delete its old
  Ingress first. Helm creates the renamed Ingress before it deletes the old one,
  and the ingress-nginx admission webhook rejects a second Ingress on the same
  host and path, so the upgrade fails otherwise:

  ```bash
  kubectl -n redis-ai delete ingress redis-agent-memory-asynqmon
  ```

  The queue monitor UI is unreachable until the upgrade completes; the products
  are not affected.
- **Roll back to 1.0.0:** on `linux/arm64` nodes it is not possible, because the
  1.0.0 images are `linux/amd64` only; roll back only clusters whose nodes are all
  `linux/amd64`. With the queue monitor Ingress enabled, first run
  `kubectl -n redis-ai delete ingress redis-agent-memory-asynqdash`.

These are exceptions to the rule that every patch of a minor upgrades and rolls
back across every other ([Releases and support](README.md#releases-and-support)).

## 1.0.0 (2026-11-05)

The first release of `redis-iris`. Install it fresh: no earlier `redis-iris`
version was released, so there is no upgrade path into 1.0.0.

### Image digests

The chart pulls images by tag (`1.0.0`), not by digest, and Docker Hub tags are
not guaranteed to be immutable. To run exactly the images that were tested for
this release, or to mirror them into a private registry, use the digests in the
[1.0.0 release notes](https://github.com/RedisLabs/redis-enterprise-helm/blob/master/ai/releases/redis-iris/1.0.0.md).

### Products

Every product chart is version `1.0.0` from `https://helm.redis.io/ai`, with
`appVersion` and default image tags also `1.0.0`. Each one requires Kubernetes
1.28 or later and uses the shared library chart `redis-iris-onprem-lib` 0.5.0.

| Chart | Previous release | Notes |
| --- | --- | --- |
| `iris-identity-service` | `0.10.2` | Now released together with the other products. |
| `redis-agent-memory` | `0.10.2` | Data-plane token validation is opt-in; see [Memory data-plane token validation](#memory-data-plane-token-validation). |
| `redis-agent-playbook` | `0.10.2` | |
| `redis-lens` | `0.10.2` | |
| `redis-context-gateway` | `0.10.2` | |
| `redis-intent-router` | none | First release. Images: `redislabs/iris-intent-router-control` and `redislabs/iris-intent-router-data`. |
| `redis-iris-ui` | `0.1.0` | |

Each product's own 1.0.0 changes are listed in the [1.0.0 release notes](https://github.com/RedisLabs/redis-enterprise-helm/blob/master/ai/releases/redis-iris/1.0.0.md).

### Features

- One set of shared settings, `global.iris`: tenant, license, identity provider
  (IdP), role bindings, CA trust, workload identity, and Ingress. If a product
  value conflicts with a shared setting, the install fails and names the value.
- Turn each product on or off with `global.iris.products.<product>.enabled`.
- Let the chart generate credentials, or supply your own Secrets. A `gitops`
  render mode (`global.iris.renderMode: gitops`) renders the suite offline for
  GitOps tools.
- Sign in to the UI through your IdP. If the IdP is unavailable, the
  [Admin Token break-glass procedure](docs/runbooks/iris-onprem-admin-token-break-glass.md)
  switches the UI to Admin Token sign-in.
- Workload identity for the Agent Memory and Agent Playbook workers.
- Extraction from Agent Playbook into Agent Memory, enabled with
  `global.iris.extraction.enabled`.
- Rolling upgrades that keep ready capacity, PodDisruptionBudgets, and a suite
  preflight check you can run before installing.
- Runbooks shipped with the chart:
  [Redis operations](docs/runbooks/iris-onprem-redis-operations.md),
  [disaster recovery](docs/runbooks/iris-onprem-disaster-recovery.md), and
  [uninstall](docs/runbooks/iris-onprem-uninstall.md).

### Memory data-plane token validation

The Agent Memory data plane validates IdP access tokens only when you set
`memory.memory.auth.oidc.enabled=true`; the suite does not turn it on for you.
When it is on, the data plane takes the issuer, JWKS, role claims, and role
mappings from `global.iris.auth.oidc` and `global.iris.auth.roleBindings`. The
install fails if you also set a different local `issuer`, `jwks_uri`,
`role_claims`, or `role_mappings`, or set `allow_insecure_transport: true`
while `global.iris.auth.oidc.jwksURI` is an `https://` URL.

If you install `redis-agent-memory` on its own: enabling `memory.auth.oidc`
without `issuer` and `jwks_uri` now fails the install, instead of leaving the
data plane in a crash loop. This does not apply when `config.existingSecret` or
`config.render=false` is set. A secret overlay (`secrets.secretName`) does not
count: if yours supplies `issuer` and `jwks_uri`, move them to
`memory.auth.oidc.*` values before you upgrade (they are not secrets).

### Upgrade and rollback notes

None for 1.0.0: it is the first release, so there is nothing to upgrade from or
roll back to.

From 1.1.0, every minor release that changes how the suite stores or reads its
data in Redis (queued jobs and their retries, grants, indexes, updates, and
deletes) lists each change here, with what the new version reads and writes,
when any background data migration is complete, and what happens if you roll
back to the previous minor release. Patch releases never change stored data.

### Moving from ingress-nginx to Traefik

Community ingress-nginx is not supported: it was
[retired in March 2026](https://kubernetes.io/blog/2025/11/11/ingress-nginx-retirement/).
Traefik v3 is the tested and supported controller (browser sign-in redirects,
request size limits, streaming, and data-plane routing); other controllers are
best effort. To move a cluster that runs ingress-nginx:

1. Install Traefik v3 alongside ingress-nginx, with its own IngressClass
   (for example `traefik`).
2. Point every Ingress the suite creates at it:
   `global.iris.ingress.className` (the UI), `memory.ingress.className` if
   Agent Memory's Ingress is enabled (its standalone default is `nginx`), and
   `contextGateway.dataplane.ingress.className` if the Context Gateway's Ingress
   is enabled. Remove any `nginx.ingress.kubernetes.io/*` annotations you added.
   Do not move the Agent Memory queue monitor Ingress
   (`memory.controlplane.queueMonitor.ingress`): its sign-in works only on
   ingress-nginx, so on Traefik the queue monitor would be open to anyone.
   Turn it off (`memory.controlplane.queueMonitor.ingress.enabled=false`) and use
   `kubectl port-forward`, or add your own authentication in front of it.
3. Lower the DNS TTL of each host beforehand, and plan a short maintenance
   window: from the upgrade until DNS points at Traefik, requests that still
   reach ingress-nginx are not routed. Run `helm upgrade` with those values,
   then move DNS for each host to Traefik's address. Check that IdP sign-in
   through the UI and the Context Gateway's public endpoint work.
4. Remove ingress-nginx once nothing routes through it.

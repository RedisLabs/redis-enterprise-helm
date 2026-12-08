# Lens chart changes

## 1.1.2

- Let OpenShift assign pod IDs under `restricted-v2`. Set
  `global.openshiftUseNamespaceIDs: false` before upgrading an existing
  `anyuid` release to retain its numeric defaults.
- Keep the data plane ready during the 7-day license grace period, and log one warning an hour with the date it ends.

## 1.1.1

- No component changes.

## 1.1.0

- Add `redisClientTLS` to present a client certificate to Redis (mutual TLS and certificate-only
  login). The Secrets are mounted read-only at `/etc/redis-client-tls` and the config names them;
  a renewed certificate is used without a restart (MOD-14536).

- The records database (`streams` and `index`) may use `maxmemory-policy
  volatile-lru` as well as `noeviction`. Streams carry no TTL, so `volatile-lru`
  never evicts them; under memory pressure it can evict TTL'd keys such as content.

- Show Intent Router calls and matched intents in Lens turns and support per-tenant Lens instances.
- Recreate a Lens instance's Redis stream consumer group when it disappears.

## 1.0.1

- Publish every image of this chart for `linux/amd64` and `linux/arm64` under the same tag, as one
  multi-platform image index (MOD-20940).
- Accept an optional `tls_server_name` query parameter on `rediss://` Redis URLs, to verify the
  Redis Enterprise default certificate against a name it covers (MOD-20944).

## 1.0.0

- Join the Redis Iris 1.0 component release set with matching chart, application,
  and image versions.
- Support suite-managed credentials, licensing, and Identity Service connections
  through `global.iris` when installed by the `redis-iris` umbrella chart.

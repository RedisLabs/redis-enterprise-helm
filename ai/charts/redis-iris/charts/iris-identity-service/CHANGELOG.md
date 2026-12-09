# Identity Service chart changes

## 1.1.2

- Let OpenShift assign pod IDs under `restricted-v2`. Set
  `global.openshiftUseNamespaceIDs: false` before upgrading an existing
  `anyuid` release to retain its numeric defaults.

## 1.1.1

- No component changes.

## 1.1.0

- Add opt-in Iris token exchange and manage external identity provider records and settings per tenant.
- Support Redis client certificates for mutual TLS and certificate-only login.

## 1.0.1

- Publish every image of this chart for `linux/amd64` and `linux/arm64` under the same tag, as one
  multi-platform image index (MOD-20940).

## 1.0.0

- Join the Redis Iris 1.0 component release set with matching chart, application,
  and image versions.
- Support suite-managed identity configuration through `global.iris` when installed
  by the `redis-iris` umbrella chart.

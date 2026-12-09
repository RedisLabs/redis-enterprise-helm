#!/bin/sh
# The credential generator Job (MOD-20909, templates/credentials.yaml): creates each generated credential
# Secret in the cluster, so that no value is ever part of a Helm release record or of a rendered manifest.
#
# Arguments: one per Secret, "<name> <kind> <key>...". kind token: 48 alphanumeric characters per key;
# kind key32: 32 random bytes, base64-encoded, per key (a Context Gateway keyring file). The template has
# already checked which names may be created (install-only rules, MOD-21760); this script only creates them.
# Every Secret is created with a POST, which fails with 409 AlreadyExists on a name that exists by now: the
# script then stops, names it, and leaves it and the later names alone. It never reads, changes or
# deletes a Secret, and prints no value. It never reads an answer either: a successful one holds the
# data, and a refusal's message can quote the submitted object (an admission policy's messageExpression),
# so every response body goes to /dev/null and a failure is reported by name, HTTP status and fixed text.
# Never run it with set -x.
#
# The API is reached at the address Kubernetes injects into every Pod (KUBERNETES_SERVICE_HOST, an IPv4
# or IPv6 address, and KUBERNETES_SERVICE_PORT_HTTPS), whose certificate the API server must cover;
# kubernetes.default.svc need not be in it. Environment: IRIS_RELEASE (the instance label); SA (the
# ServiceAccount directory) exists for the offline tests.
set -euf
export LC_ALL=C
SA="${SA:-/var/run/secrets/kubernetes.io/serviceaccount}"
host="${KUBERNETES_SERVICE_HOST:?KUBERNETES_SERVICE_HOST is not set: the Kubernetes API address is unknown}"
case "$host" in *:*) host="[$host]" ;; esac
api="https://$host:${KUBERNETES_SERVICE_PORT_HTTPS:-${KUBERNETES_SERVICE_PORT:-443}}"
namespace="$(cat "$SA/namespace")"

# value <kind>: one random value, base64-encoded for the Secret's data.
value() {
  case "$1" in
    token) v="$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 48)"; n=48 ;;
    key32) v="$(head -c 32 /dev/urandom | base64 -w 0)"; n=44 ;;
    *) echo "unknown credential kind: $1" >&2; exit 2 ;;
  esac
  [ "${#v}" = "$n" ] || { echo "the random source returned a short value" >&2; exit 1; }
  printf %s "$v" | base64 -w 0
}

for spec in "$@"; do
  # shellcheck disable=SC2086 # the spec is split into its words on purpose
  set -- $spec
  name="$1" kind="$2"
  shift 2
  data="" sep=""
  for key in "$@"; do
    data="$data$sep\"$key\":\"$(value "$kind")\""
    sep=","
  done
  # -g: the brackets of an IPv6 address are no URL glob.
  code="$(printf '{"apiVersion":"v1","kind":"Secret","type":"Opaque","metadata":{"name":"%s","labels":{"app.kubernetes.io/name":"redis-iris","app.kubernetes.io/instance":"%s","app.kubernetes.io/managed-by":"Helm","app.kubernetes.io/component":"credentials"}},"data":{%s}}' \
    "$name" "$IRIS_RELEASE" "$data" |
    curl -sS -g --noproxy '*' --cacert "$SA/ca.crt" -H "Authorization: Bearer $(cat "$SA/token")" \
      -H 'Content-Type: application/json' -X POST --data-binary @- -o /dev/null -w '%{http_code}' \
      "$api/api/v1/namespaces/$namespace/secrets")" || code="${code:-000}"
  data=""
  if [ "$code" = 201 ]; then
    echo "created Secret $name"
    continue
  fi
  case "$code" in
    409) reason="a Secret with this name was created by someone else after the chart checked for it, and was left unchanged" ;;
    401 | 403) reason="the request was refused: the Job's Role, or an admission policy or webhook, denied it" ;;
    000) reason="no answer from the Kubernetes API at $api (a network policy, DNS, TLS or proxy failure: see curl's message above)" ;;
    *) reason="the Kubernetes API refused the Secret (an admission policy or webhook may have denied or changed it)" ;;
  esac
  echo "Secret $name was not created (HTTP $code): $reason. See README.md, Credential lifecycle, of the redis-iris chart." >&2
  exit 1
done

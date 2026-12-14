{{/*
ServiceAccount token credential for an in-cluster JWKS download (MOD-19344).

The Kubernetes API server may refuse an anonymous GET /openid/v1/jwks. The Go
JWKS client then sends a projected ServiceAccount token from jwks_token_file
and trusts jwks_ca_file for that one download. The token is a real API server
credential, so a chart renders it only for the in-cluster API server URL:

  redis-onprem.jwksCredential.enabled     -- "true" or nothing; takes dict "jwksURI"
  redis-onprem.jwksCredential.config      -- {jwks_token_file, jwks_ca_file} as JSON, for the issuer block
  redis-onprem.jwksCredential.volume      -- the projected volume (a list item)
  redis-onprem.jwksCredential.volumeMount -- its read-only mount (a list item)

The volume is mounted without subPath, so the kubelet's token rotation reaches
the pod; the Go client reads the file again on each download.
*/}}

{{/*
"true" when jwksURI is exactly https://kubernetes.default.svc[:443|:]/openid/v1/jwks.
Only the fixed short service name: the credentialed client trusts the system roots as well
as the cluster CA, and no public CA can certify a name under svc, which is not a public
top-level domain. The long host kubernetes.default.svc.<clusterDomain> stays anonymous,
because clusterDomain is an operator value and a public certificate for a name in that zone
would verify (redis-onprem.suite.workloadIdentity points the in-cluster download at the
short name instead). An exact string comparison, not a parse: user info (even empty), a
query, a fragment or a percent-encoded path never match, and every other URL (EKS, GKE, an
external issuer) stays anonymous.
*/}}
{{- define "redis-onprem.jwksCredential.enabled" -}}
{{- $uri := toString (default "" .jwksURI) -}}
{{- range $port := list "" ":443" ":" -}}
{{- if eq $uri (printf "https://kubernetes.default.svc%s/openid/v1/jwks" $port) -}}
true
{{- end -}}
{{- end -}}
{{- end }}

{{- define "redis-onprem.jwksCredential.config" -}}
{{- toJson (dict "jwks_token_file" "/var/run/iris/jwks/token" "jwks_ca_file" "/var/run/iris/jwks/ca.crt") -}}
{{- end }}

{{- define "redis-onprem.jwksCredential.volume" }}
- name: jwks-credential
  projected:
    sources:
      - serviceAccountToken:
          path: token
          expirationSeconds: 3600
      - configMap:
          name: kube-root-ca.crt
          items:
            - key: ca.crt
              path: ca.crt
{{- end }}

{{- define "redis-onprem.jwksCredential.volumeMount" }}
- name: jwks-credential
  mountPath: /var/run/iris/jwks
  readOnly: true
{{- end }}

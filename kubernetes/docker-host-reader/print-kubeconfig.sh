#!/usr/bin/env bash
set -euo pipefail

readonly TOKEN_NAMESPACE="external-access"
readonly TOKEN_SECRET="docker-host-reader-token"

context=""
server_override=""

usage() {
  cat >&2 <<'USAGE'
Usage: print-kubeconfig.sh [--context NAME] [--server HTTPS_URL]

Print a kubeconfig for the docker-host-reader ServiceAccount to stdout.

Options:
  --context NAME   Source kubectl context (defaults to the current context).
  --server URL     Override the API server URL from the source kubeconfig.
  -h, --help       Show this help.

KUBECONFIG is honored by kubectl when selecting the source configuration.
USAGE
}

while (($#)); do
  case "$1" in
    --context)
      [[ $# -ge 2 ]] || { usage; exit 2; }
      context="$2"
      shift 2
      ;;
    --server)
      [[ $# -ge 2 ]] || { usage; exit 2; }
      server_override="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      printf 'Unknown argument: %s\n' "$1" >&2
      usage
      exit 2
      ;;
  esac
done

command -v kubectl >/dev/null 2>&1 || {
  printf 'kubectl is required but was not found in PATH.\n' >&2
  exit 1
}

kubectl_cmd=(kubectl)
if [[ -n "$context" ]]; then
  kubectl_cmd+=(--context "$context")
fi

config_args=(config view --raw --minify --flatten)
server="$("${kubectl_cmd[@]}" "${config_args[@]}" -o 'jsonpath={.clusters[0].cluster.server}')"
ca_data="$("${kubectl_cmd[@]}" "${config_args[@]}" -o 'jsonpath={.clusters[0].cluster.certificate-authority-data}')"
tls_server_name="$("${kubectl_cmd[@]}" "${config_args[@]}" -o 'jsonpath={.clusters[0].cluster.tls-server-name}')"
insecure_skip_tls="$("${kubectl_cmd[@]}" "${config_args[@]}" -o 'jsonpath={.clusters[0].cluster.insecure-skip-tls-verify}')"

if [[ "$insecure_skip_tls" == "true" ]]; then
  printf 'Refusing to emit an insecure kubeconfig: the source context skips TLS verification.\n' >&2
  exit 1
fi

if [[ -n "$server_override" ]]; then
  server="$server_override"
fi

if [[ "$server" != https://* ]]; then
  printf 'The Kubernetes API server URL must use HTTPS (got: %s).\n' "$server" >&2
  exit 1
fi

if [[ -z "$ca_data" ]]; then
  printf 'Could not obtain certificate-authority-data from the source kubeconfig.\n' >&2
  exit 1
fi

token_data="$("${kubectl_cmd[@]}" -n "$TOKEN_NAMESPACE" get secret "$TOKEN_SECRET" -o 'jsonpath={.data.token}')"
if [[ -z "$token_data" ]]; then
  printf 'The ServiceAccount token Secret is not populated yet: %s/%s\n' "$TOKEN_NAMESPACE" "$TOKEN_SECRET" >&2
  printf 'Wait for the Kubernetes ServiceAccount token controller, then run this script again.\n' >&2
  exit 1
fi

# GNU coreutils uses --decode; macOS/BSD base64 uses -D.
if ! token="$(printf '%s' "$token_data" | base64 --decode 2>/dev/null)"; then
  token="$(printf '%s' "$token_data" | base64 -D 2>/dev/null)" || {
    printf 'Unable to decode the ServiceAccount token (base64 is required).\n' >&2
    exit 1
  }
fi

if [[ -z "$token" ]]; then
  printf 'The ServiceAccount token Secret contains an empty token.\n' >&2
  exit 1
fi

# The source is a trusted kubeconfig; validate scalar values to prevent
# accidental multi-line YAML injection into the generated kubeconfig.
for value in "$server" "$ca_data" "$tls_server_name" "$token"; do
  if [[ "$value" == *$'\n'* || "$value" == *$'\r'* ]]; then
    printf 'Refusing to emit a kubeconfig containing a multi-line value.\n' >&2
    exit 1
  fi
done

printf '%s\n' \
  'apiVersion: v1' \
  'kind: Config' \
  'clusters:' \
  '  - name: docker-host-cluster' \
  '    cluster:' \
  "      server: $server" \
  "      certificate-authority-data: $ca_data"

if [[ -n "$tls_server_name" ]]; then
  printf '      tls-server-name: %s\n' "$tls_server_name"
fi

printf '%s\n' \
  'users:' \
  '  - name: docker-host-reader' \
  '    user:' \
  "      token: $token" \
  'contexts:' \
  '  - name: docker-host' \
  '    context:' \
  '      cluster: docker-host-cluster' \
  '      user: docker-host-reader' \
  '      namespace: default' \
  'current-context: docker-host'

#!/usr/bin/env bash
set -euo pipefail

BASE_URL="${BASE_URL:-https://localhost:9443}"

CERT="cluster/pki/jumpserver-client.crt"
KEY="cluster/pki/jumpserver-client.key"
CA="cluster/pki/cluster-root-ca.crt"

curlm() {
  curl -sk --cert "$CERT" --key "$KEY" --cacert "$CA" "$@"
}

usage() {
  cat <<EOF
Usage:
  $0 id
  $0 peers
  $0 pin <CID>
  $0 status <CID>
  $0 unpin <CID>
  $0 health
Env:
  BASE_URL (default: https://localhost:9443)
EOF
}

cmd="${1:-}"
arg="${2:-}"

case "$cmd" in
  id)     curlm "$BASE_URL/id" ;;
  peers)  curlm "$BASE_URL/peers" ;;
  health) curlm "$BASE_URL/health" || curlm "$BASE_URL/id" ;;
  pin)
    test -n "${arg:-}" || { echo "Missing CID"; exit 2; }
    curlm -X POST "$BASE_URL/pins/$arg"
    ;;
  status)
    test -n "${arg:-}" || { echo "Missing CID"; exit 2; }
    curlm "$BASE_URL/pins/$arg"
    ;;
  unpin)
    test -n "${arg:-}" || { echo "Missing CID"; exit 2; }
    curlm -X DELETE "$BASE_URL/pins/$arg"
    ;;
  *) usage; exit 1 ;;
esac

#!/usr/bin/env bash
set -euo pipefail

FILE="${1:-}"
NAME="${2:-}"

: "${GW_IPFS:=https://127.0.0.1:8443}"
: "${GW_CLUSTER:=https://127.0.0.1:9443}"
: "${CERT:=ca/out/jumpserver-client.crt}"
: "${KEY:=ca/out/jumpserver-client.key}"
: "${CA_CERT:=ca/out/storage-root-ca.crt}"

if [[ -z "$FILE" || ! -f "$FILE" ]]; then
  echo "Usage: $0 /path/to/file [logical-name]"
  exit 1
fi
NAME="${NAME:-$(basename "$FILE")}"

# Must be <= 512MiB because nginx cap is 512m (keep margin at 500MiB)
CHUNK_MB="${CHUNK_MB:-500}"

WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

echo "[*] Splitting $FILE into ${CHUNK_MB}MiB chunks..."
split -b "${CHUNK_MB}m" -d -a 4 "$FILE" "$WORKDIR/chunk_"

mkdir -p "$WORKDIR/upload/$NAME"
mv "$WORKDIR"/chunk_* "$WORKDIR/upload/$NAME/"

echo "[*] Adding chunks directory via storage-gateway..."
ADD_OUT="$WORKDIR/add.out"

(
  cd "$WORKDIR/upload"
  curl -s -X POST \
    --cert "$CERT" --key "$KEY" --cacert "$CA_CERT" \
    -F "file=@$NAME;filename=$NAME" \
    "$GW_IPFS/api/v0/add?recursive=true&wrap-with-directory=false&pin=false&quiet=true"
) > "$ADD_OUT"

ROOT_CID="$(tail -n 1 "$ADD_OUT" | sed -n 's/.*"Hash":"\([^"]\+\)".*/\1/p')"
if [[ -z "$ROOT_CID" ]]; then
  echo "[!] Could not parse ROOT_CID. First lines:"
  head -n 5 "$ADD_OUT" || true
  exit 2
fi

echo "[*] ROOT_CID=$ROOT_CID"

echo "[*] Pinning ROOT_CID via cluster-gateway..."
curl -s -X POST \
  --cert "$CERT" --key "$KEY" --cacert "$CA_CERT" \
  "$GW_CLUSTER/pins/$ROOT_CID" | head

echo
echo "[*] Pin status:"
curl -s \
  --cert "$CERT" --key "$KEY" --cacert "$CA_CERT" \
  "$GW_CLUSTER/pins/$ROOT_CID" | head -c 1200; echo

echo
echo "[OK] Save this CID in evidence metadata: $ROOT_CID"

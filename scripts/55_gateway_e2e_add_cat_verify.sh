#!/usr/bin/env bash
set -euo pipefail

GW="${GW:-https://127.0.0.1:8443}"
CERT="${CERT:-ca/out/jumpserver-client.crt}"
KEY="${KEY:-ca/out/jumpserver-client.key}"
CA="${CA:-ca/out/storage-root-ca.crt}"

FILE="${1:-/tmp/ipfs_e2e_test.bin}"
SIZE_MB="${2:-5}"

echo "[1] Generating test file: $FILE (${SIZE_MB}MB)"
dd if=/dev/urandom of="$FILE" bs=1M count="$SIZE_MB" status=none

echo "[2] Local SHA-256"
LOCAL_SHA=$(sha256sum "$FILE" | awk '{print $1}')
echo "    $LOCAL_SHA"

echo "[3] Upload via gateway (ipfs add)"
RESP=$(curl -s -X POST --cert "$CERT" --key "$KEY" --cacert "$CA" \
  -F "file=@${FILE}" \
  "${GW}/api/v0/add?pin=true&quieter=true")

# RESP could be:
# - just CID (quieter)
# - JSON line with "Hash":"<CID>"
CID=$(echo "$RESP" | sed -n 's/.*"Hash":"\([^"]\+\)".*/\1/p')
if [[ -z "$CID" ]]; then
  # fallback: maybe RESP is just the CID
  CID=$(echo "$RESP" | tr -d '\n' | tr -d ' ')
fi

if [[ -z "$CID" ]]; then
  echo "ERROR: could not extract CID from response:"
  echo "$RESP"
  exit 1
fi

echo "    CID=$CID"

echo "[4] Download via gateway (ipfs cat) and hash verify"
DOWN_SHA=$(curl -s -X POST --cert "$CERT" --key "$KEY" --cacert "$CA" \
  "${GW}/api/v0/cat?arg=${CID}" | sha256sum | awk '{print $1}')

echo "    downloaded_sha=$DOWN_SHA"

if [[ "$LOCAL_SHA" != "$DOWN_SHA" ]]; then
  echo "FAIL: Hash mismatch!"
  echo "Response from add was:"
  echo "$RESP"
  exit 2
fi

echo "PASS: Upload/Download integrity verified through mTLS gateway."

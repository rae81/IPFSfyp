#!/usr/bin/env sh
set -eu

NODE_NAME="${NODE_NAME:-ipfs-node}"
REPO_PATH="${REPO_PATH:-/data/ipfs}"

RESERVE_PCT="${RESERVE_PCT:-30}"     # research-backed
MIN_FREE_GB="${MIN_FREE_GB:-20}"     # operational floor
MIN_FREE_BYTES=$((MIN_FREE_GB * 1024 * 1024 * 1024))

# wait for mount
while [ ! -d "$REPO_PATH" ]; do
  sleep 1
done

FREE_BYTES="$(df -B1 "$REPO_PATH" | awk 'NR==2 {print $4}')"

if [ "$FREE_BYTES" -le "$MIN_FREE_BYTES" ]; then
  CAP_BYTES="0"
else
  USABLE_BYTES=$((FREE_BYTES - MIN_FREE_BYTES))
  CAP_BYTES=$((USABLE_BYTES * (100-RESERVE_PCT) / 100))
fi

ipfs config Datastore.StorageMax "$CAP_BYTES"

echo "[${NODE_NAME}] Dynamic StorageMax applied:"
echo "  free_bytes=$FREE_BYTES"
echo "  reserve_pct=$RESERVE_PCT"
echo "  min_free_gb=$MIN_FREE_GB"
echo "  storagemax_bytes=$CAP_BYTES"

exec ipfs daemon --migrate=true


#!/usr/bin/env bash
set -euo pipefail

# Research-backed knobs
RESERVE_PCT=30         # keep 30% free untouched
MIN_FREE_GB=20         # safety floor (operational)
MIN_FREE_BYTES=$((MIN_FREE_GB * 1024 * 1024 * 1024))

echo "Applying dynamic StorageMax now:"
echo "  reserve=${RESERVE_PCT}%  (usable=$((100-RESERVE_PCT))%)"
echo "  min_free=${MIN_FREE_GB}GB"
echo

for node in lab court redundant replica; do
  cname="ipfs-$node"
  echo "== $cname =="

  # Free bytes on the repo mount INSIDE container (portable)
  FREE_BYTES=$(docker exec "$cname" sh -lc "df -B1 /data/ipfs | awk 'NR==2 {print \$4}'")
  if [[ -z "$FREE_BYTES" ]]; then
    echo "  ERROR: could not read free bytes"
    exit 1
  fi

  if (( FREE_BYTES <= MIN_FREE_BYTES )); then
    CAP_BYTES=0
  else
    USABLE_BYTES=$((FREE_BYTES - MIN_FREE_BYTES))
    CAP_BYTES=$((USABLE_BYTES * (100-RESERVE_PCT) / 100))
  fi

  docker exec "$cname" ipfs config Datastore.StorageMax "$CAP_BYTES"

  # Verify from repo/stat
  docker exec "$cname" sh -lc 'ipfs repo stat --human=false | egrep "RepoSize|StorageMax"'

  echo "  free_bytes=$FREE_BYTES"
  echo "  storagemax_bytes=$CAP_BYTES"
  echo
done

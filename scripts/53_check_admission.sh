#!/usr/bin/env bash
set -euo pipefail

R=3
HEADROOM_PCT=15

GB="${1:-1}"
F=$((GB * 1024 * 1024 * 1024))
REQ=$((F * (100 + HEADROOM_PCT) / 100))

ok=0
echo "Admission check (policy): R=${R}, headroom=${HEADROOM_PCT}%, file=${GB}GiB"
echo "required_per_replica_bytes=${REQ}"
echo

for node in lab court redundant replica; do
  cname="ipfs-$node"

  # Robust parsing: strip label + spaces, keep digits only
  repo=$(sudo docker exec "$cname" sh -lc "ipfs repo stat --human=false | sed -n 's/^RepoSize:[[:space:]]*//p' | tr -cd '0-9'")
  max=$(sudo docker exec "$cname" sh -lc "ipfs repo stat --human=false | sed -n 's/^StorageMax:[[:space:]]*//p' | tr -cd '0-9'")

  # sanity
  if [[ -z "$repo" || -z "$max" ]]; then
    echo "$cname ERROR: could not parse repo/max (repo='$repo' max='$max')"
    exit 1
  fi

  rem=$((max - repo))
  if (( rem < 0 )); then rem=0; fi

  eligible="NO"
  if (( rem >= REQ )); then
    eligible="YES"
    ok=$((ok+1))
  fi

  echo "$cname repo=$repo max=$max remaining=$rem eligible=$eligible"
done

echo
echo "eligible_nodes=$ok (need >= ${R})"
if (( ok >= R )); then
  echo "RESULT: ADMIT"
  exit 0
else
  echo "RESULT: REJECT"
  exit 2
fi

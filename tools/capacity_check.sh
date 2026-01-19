#!/usr/bin/env bash
set -euo pipefail

# Default policy (matches your compose envs unless overridden)
RESERVE_PCT="${RESERVE_PCT:-30}"
MIN_FREE_GB="${MIN_FREE_GB:-20}"

# IPFS repo mount paths on host
NODE_DIRS=(
  "cluster/node-lab/ipfs"
  "cluster/node-court/ipfs"
  "cluster/node-redundant/ipfs"
  "cluster/node-replica/ipfs"
)

human_bytes() {
  python3 - "$1" <<'PY'
import sys
n=int(sys.argv[1])
units=["B","KiB","MiB","GiB","TiB"]
i=0
x=float(n)
while x>=1024 and i<len(units)-1:
  x/=1024
  i+=1
print(f"{x:.2f} {units[i]}")
PY
}

bytes_from_mb() {
  python3 - "$1" <<'PY'
import sys
print(int(float(sys.argv[1]) * 1024 * 1024))
PY
}

REQ_MB="${1:-0}"     # optional: requested upload size in MB
REQ_BYTES=0
if [[ "$REQ_MB" != "0" ]]; then
  REQ_BYTES="$(bytes_from_mb "$REQ_MB")"
fi

echo "Policy: RESERVE_PCT=${RESERVE_PCT}%  MIN_FREE_GB=${MIN_FREE_GB}GiB"
echo "Nodes checked: ${#NODE_DIRS[@]}"
echo

ok_nodes=0
min_safe_bytes=0

for d in "${NODE_DIRS[@]}"; do
  if [[ ! -d "$d" ]]; then
    echo "[$d] MISSING DIRECTORY"
    echo
    continue
  fi

  avail_bytes="$(df -PB1 "$d" | awk 'NR==2{print $4}')"
  total_bytes="$(df -PB1 "$d" | awk 'NR==2{print $2}')"

  reserve_bytes="$(python3 - "$total_bytes" "$RESERVE_PCT" <<'PY'
import sys
total=int(sys.argv[1]); pct=float(sys.argv[2])
print(int(total*pct/100.0))
PY
)"

  minfree_bytes="$(python3 - "$MIN_FREE_GB" <<'PY'
import sys
gb=float(sys.argv[1])
print(int(gb*1024*1024*1024))
PY
)"

  safe_bytes="$(python3 - "$avail_bytes" "$reserve_bytes" "$minfree_bytes" <<'PY'
import sys
avail=int(sys.argv[1]); reserve=int(sys.argv[2]); minfree=int(sys.argv[3])
print(max(0, avail - reserve - minfree))
PY
)"

  echo "[$d]"
  echo "  total : $(human_bytes "$total_bytes")"
  echo "  avail : $(human_bytes "$avail_bytes")"
  echo "  reserve(${RESERVE_PCT}%) : $(human_bytes "$reserve_bytes")"
  echo "  minfree(${MIN_FREE_GB}GiB): $(human_bytes "$minfree_bytes")"
  echo "  SAFE_UPLOAD_BUDGET: $(human_bytes "$safe_bytes")  ($safe_bytes bytes)"

  if [[ "$REQ_BYTES" != "0" ]]; then
    if (( safe_bytes >= REQ_BYTES )); then
      echo "  admission: PASS for requested ${REQ_MB}MB"
      ok_nodes=$((ok_nodes+1))
    else
      echo "  admission: FAIL for requested ${REQ_MB}MB"
    fi
  fi

  if (( min_safe_bytes == 0 || safe_bytes < min_safe_bytes )); then
    min_safe_bytes="$safe_bytes"
  fi
  echo
done

echo "Cluster-wide (worst-node) SAFE_UPLOAD_BUDGET: $(human_bytes "$min_safe_bytes")  ($min_safe_bytes bytes)"

# recommended max chunk bounded by gateway cap (512MiB)
gw_cap_bytes=$((512*1024*1024))
recommended_chunk=$(( min_safe_bytes < gw_cap_bytes ? min_safe_bytes : gw_cap_bytes ))
echo "Recommended MAX_CHUNK (bounded by 512MiB gateway cap): $(human_bytes "$recommended_chunk")  ($recommended_chunk bytes)"

if [[ "$REQ_BYTES" != "0" ]]; then
  echo
  echo "Nodes passing admission for ${REQ_MB}MB: $ok_nodes / ${#NODE_DIRS[@]}"
fi

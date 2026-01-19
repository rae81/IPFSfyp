#!/usr/bin/env bash
set -euo pipefail

need=(cluster-court cluster-lab cluster-redundant cluster-replica)

echo "[*] Waiting for cluster containers..."
for c in "${need[@]}"; do
  for i in {1..30}; do
    if sudo docker exec -i "$c" ipfs-cluster-ctl id >/dev/null 2>&1; then
      break
    fi
    sleep 1
  done
done

COURT_ID="$(sudo docker exec -i cluster-court ipfs-cluster-ctl id | awk '{print $1}' | tr -d '\r\n')"
LAB_ID="$(sudo docker exec -i cluster-lab ipfs-cluster-ctl id | awk '{print $1}' | tr -d '\r\n')"
RED_ID="$(sudo docker exec -i cluster-redundant ipfs-cluster-ctl id | awk '{print $1}' | tr -d '\r\n')"
REP_ID="$(sudo docker exec -i cluster-replica ipfs-cluster-ctl id | awk '{print $1}' | tr -d '\r\n')"

echo "COURT=$COURT_ID"
echo "LAB=$LAB_ID"
echo "RED=$RED_ID"
echo "REP=$REP_ID"

echo "[*] Adding peers into court..."
sudo docker exec -i cluster-court ipfs-cluster-ctl peers add "/dns4/cluster-lab/tcp/9096/p2p/$LAB_ID" || true
sudo docker exec -i cluster-court ipfs-cluster-ctl peers add "/dns4/cluster-redundant/tcp/9096/p2p/$RED_ID" || true
sudo docker exec -i cluster-court ipfs-cluster-ctl peers add "/dns4/cluster-replica/tcp/9096/p2p/$REP_ID" || true

echo "[*] Peer view from court:"
sudo docker exec -i cluster-court ipfs-cluster-ctl peers ls

#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

echo "=== [A] Containers ==="
sudo docker ps --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"

echo
echo "=== [B] Cluster sees peers ==="
sudo docker exec -i cluster-court ipfs-cluster-ctl id || true

echo
echo "=== [C] mTLS negative test (no cert must be 401) ==="
curl -sk -o /dev/null -w "HTTP %{http_code}\n" https://localhost:9443/id || true

echo
echo "=== [D] mTLS positive test (must be 200) ==="
curl -sk --cert cluster/pki/jumpserver-client.crt --key cluster/pki/jumpserver-client.key --cacert cluster/pki/cluster-root-ca.crt \
  -o /dev/null -w "HTTP %{http_code}\n" https://localhost:9443/id || true

echo
echo "=== [E] RF=2 pin test ==="
echo "rf2 evidence $(date)" > /tmp/rf2_evidence.txt
CID="$(sudo docker exec -i ipfs-court ipfs add -q < /tmp/rf2_evidence.txt | tr -d '\r\n')"
echo "CID=$CID"
sudo docker exec -i cluster-court ipfs-cluster-ctl pin add "$CID"
sudo docker exec -i cluster-court ipfs-cluster-ctl status "$CID"

echo
echo "=== [F] Failover evidence (stop one peer, still retrievable) ==="
sudo docker stop cluster-lab >/dev/null
sleep 4
sudo docker exec -i cluster-court ipfs-cluster-ctl status "$CID" || true
sudo docker exec -i ipfs-court ipfs cat "$CID" | head -n 2
sudo docker start cluster-lab >/dev/null

echo
echo "=== [G] Last 30 lines of logs ==="
for c in cluster-court cluster-lab cluster-redundant cluster-replica cluster-gateway; do
  echo "--- $c ---"
  sudo docker logs --tail=30 "$c" 2>&1 | tail -n 30
done

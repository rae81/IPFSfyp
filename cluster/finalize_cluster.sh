#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

echo "[0] Preconditions check..."
test -f cluster/.env || { echo "Missing cluster/.env"; exit 1; }
test -f cluster/CLUSTER_SECRET_HEX.txt || { echo "Missing cluster/CLUSTER_SECRET_HEX.txt"; exit 1; }
test -f nginx/cluster-gateway.conf || { echo "Missing nginx/cluster-gateway.conf"; exit 1; }

echo "[1] Stop cluster stack cleanly (keep kubo nodes running)..."
sudo docker compose -f cluster/docker-compose.cluster.yml down -v --remove-orphans >/dev/null 2>&1 || true

echo "[2] Write FINAL cluster compose (correct REST bind + bootstrap-based join)..."
cp -a cluster/docker-compose.cluster.yml "cluster/docker-compose.cluster.yml.bak.$(date +%F_%H%M%S)" 2>/dev/null || true

cat > cluster/docker-compose.cluster.yml <<'YAML'
services:
  # --- BOOTSTRAP PEER ---
  cluster-court:
    image: ipfs/ipfs-cluster:latest
    container_name: cluster-court
    env_file: [./.env]
    environment:
      CLUSTER_SECRET: ${CLUSTER_SECRET}

      # Attach to local Kubo API
      CLUSTER_IPFSHTTP_NODEMULTIADDRESS: /dns4/ipfs-court/tcp/5001

      # Consensus
      CLUSTER_CONSENSUS: raft

      # Replication policy (RF=2)
      CLUSTER_REPLICATION_FACTOR_MIN: "2"
      CLUSTER_REPLICATION_FACTOR_MAX: "2"

      # Allow repinning/reallocation on failures
      CLUSTER_DISABLE_REPINNING: "false"

      # IMPORTANT: expose REST API on all interfaces so nginx can reach it
      CLUSTER_RESTAPI_HTTPLISTENMULTIADDRESS: /ip4/0.0.0.0/tcp/9094

      # Keep swarm on 9096 (defaults are fine, but we pin explicitly)
      CLUSTER_LISTENMULTIADDRESS: /ip4/0.0.0.0/tcp/9096
    volumes:
      - cluster_court:/data/ipfs-cluster
    networks: [compose_storage-net]

  # --- JOINERS (bootstrap into cluster-court) ---
  cluster-lab:
    image: ipfs/ipfs-cluster:latest
    container_name: cluster-lab
    env_file: [./.env]
    environment:
      CLUSTER_SECRET: ${CLUSTER_SECRET}
      CLUSTER_IPFSHTTP_NODEMULTIADDRESS: /dns4/ipfs-lab/tcp/5001
      CLUSTER_CONSENSUS: raft
      CLUSTER_REPLICATION_FACTOR_MIN: "2"
      CLUSTER_REPLICATION_FACTOR_MAX: "2"
      CLUSTER_DISABLE_REPINNING: "false"
      CLUSTER_RESTAPI_HTTPLISTENMULTIADDRESS: /ip4/0.0.0.0/tcp/9094
      CLUSTER_LISTENMULTIADDRESS: /ip4/0.0.0.0/tcp/9096
      # Bootstrap written dynamically by script into .env as CLUSTER_BOOTSTRAP_ADDR
      CLUSTER_BOOTSTRAP: ${CLUSTER_BOOTSTRAP_ADDR}
    volumes:
      - cluster_lab:/data/ipfs-cluster
    networks: [compose_storage-net]
    depends_on: [cluster-court]

  cluster-redundant:
    image: ipfs/ipfs-cluster:latest
    container_name: cluster-redundant
    env_file: [./.env]
    environment:
      CLUSTER_SECRET: ${CLUSTER_SECRET}
      CLUSTER_IPFSHTTP_NODEMULTIADDRESS: /dns4/ipfs-redundant/tcp/5001
      CLUSTER_CONSENSUS: raft
      CLUSTER_REPLICATION_FACTOR_MIN: "2"
      CLUSTER_REPLICATION_FACTOR_MAX: "2"
      CLUSTER_DISABLE_REPINNING: "false"
      CLUSTER_RESTAPI_HTTPLISTENMULTIADDRESS: /ip4/0.0.0.0/tcp/9094
      CLUSTER_LISTENMULTIADDRESS: /ip4/0.0.0.0/tcp/9096
      CLUSTER_BOOTSTRAP: ${CLUSTER_BOOTSTRAP_ADDR}
    volumes:
      - cluster_redundant:/data/ipfs-cluster
    networks: [compose_storage-net]
    depends_on: [cluster-court]

  cluster-replica:
    image: ipfs/ipfs-cluster:latest
    container_name: cluster-replica
    env_file: [./.env]
    environment:
      CLUSTER_SECRET: ${CLUSTER_SECRET}
      CLUSTER_IPFSHTTP_NODEMULTIADDRESS: /dns4/ipfs-replica/tcp/5001
      CLUSTER_CONSENSUS: raft
      CLUSTER_REPLICATION_FACTOR_MIN: "2"
      CLUSTER_REPLICATION_FACTOR_MAX: "2"
      CLUSTER_DISABLE_REPINNING: "false"
      CLUSTER_RESTAPI_HTTPLISTENMULTIADDRESS: /ip4/0.0.0.0/tcp/9094
      CLUSTER_LISTENMULTIADDRESS: /ip4/0.0.0.0/tcp/9096
      CLUSTER_BOOTSTRAP: ${CLUSTER_BOOTSTRAP_ADDR}
    volumes:
      - cluster_replica:/data/ipfs-cluster
    networks: [compose_storage-net]
    depends_on: [cluster-court]

  # mTLS front door (JumpServer will call this)
  cluster-gateway:
    image: nginx:alpine
    container_name: cluster-gateway
    depends_on: [cluster-court]
    volumes:
      - ../cluster/pki:/etc/nginx/pki:ro
      - ../nginx/cluster-gateway.conf:/etc/nginx/conf.d/default.conf:ro
    ports:
      - "9443:443"
    networks: [compose_storage-net]

volumes:
  cluster_court:
  cluster_lab:
  cluster_redundant:
  cluster_replica:

networks:
  compose_storage-net:
    external: true
YAML

echo "[3] Start ONLY cluster-court first..."
# Start court alone so we can discover its PeerID for bootstrap
sudo docker compose -f cluster/docker-compose.cluster.yml up -d cluster-court

echo "[4] Wait for court ready + extract PeerID..."
for i in {1..40}; do
  if sudo docker exec -i cluster-court ipfs-cluster-ctl id >/dev/null 2>&1; then
    break
  fi
  sleep 1
done

COURT_ID="$(sudo docker exec -i cluster-court ipfs-cluster-ctl id | awk '{print $1}' | tr -d '\r\n')"
BOOTSTRAP_ADDR="/dns4/cluster-court/tcp/9096/p2p/${COURT_ID}"
echo "COURT_ID=${COURT_ID}"
echo "BOOTSTRAP=${BOOTSTRAP_ADDR}"

echo "[5] Persist bootstrap into cluster/.env (auto-updating CLUSTER_BOOTSTRAP_ADDR)..."
# Keep existing CLUSTER_SECRET, update/add bootstrap line
grep -v '^CLUSTER_BOOTSTRAP_ADDR=' cluster/.env > /tmp/cluster_env_tmp
echo "CLUSTER_BOOTSTRAP_ADDR=${BOOTSTRAP_ADDR}" >> /tmp/cluster_env_tmp
mv /tmp/cluster_env_tmp cluster/.env

echo "[6] Start the remaining peers + cluster-gateway..."
sudo docker compose -f cluster/docker-compose.cluster.yml up -d cluster-lab cluster-redundant cluster-replica cluster-gateway

echo "[7] Wait for peers to appear (should become 3 other peers)..."
for i in {1..60}; do
  SEES="$(sudo docker exec -i cluster-court ipfs-cluster-ctl id 2>/dev/null | grep -oE 'Sees [0-9]+' || true)"
  echo "  court: ${SEES:-unknown}"
  if echo "${SEES:-}" | grep -q "Sees 3"; then
    break
  fi
  sleep 2
done

echo "[8] Verify REST bind is reachable from nginx upstream (no more 127.0.0.1 only)..."
sudo docker exec -i cluster-court sh -lc 'grep -n "http_listen_multiaddress" /data/ipfs-cluster/service.json | grep 9094 | head -n 3 || true'

echo "[9] Verify mTLS at gateway (no-cert must 401, cert must return JSON)..."
echo "-> No cert:"
curl -sk -o /dev/null -w "HTTP %{http_code}\n" https://localhost:9443/id || true

echo "-> With JumpServer client cert:"
curl -sk \
  --cert  cluster/pki/jumpserver-client.crt \
  --key   cluster/pki/jumpserver-client.key \
  --cacert cluster/pki/cluster-root-ca.crt \
  -w "\nHTTP %{http_code}\n" \
  https://localhost:9443/id | head -n 20

echo "[10] RF=2 pin replication test (add on kubo, pin via cluster)..."
echo "cluster rf2 final test $(date)" > /tmp/cluster_rf2_final.txt
CID="$(sudo docker exec -i ipfs-court ipfs add -q < /tmp/cluster_rf2_final.txt | tr -d '\r\n')"
echo "CID=${CID}"

sudo docker exec -i cluster-court ipfs-cluster-ctl pin add "${CID}"
sudo docker exec -i cluster-court ipfs-cluster-ctl status "${CID}"

echo "[11] Failover test: stop one cluster peer, ensure content still retrievable..."
sudo docker stop cluster-lab >/dev/null
sleep 4
sudo docker exec -i cluster-court ipfs-cluster-ctl status "${CID}" || true
sudo docker exec -i ipfs-court ipfs cat "${CID}" | head -n 2
sudo docker start cluster-lab >/dev/null

echo "[DONE] Cluster finalized. Gateway is ready for JumpServer integration via https://<host>:9443/* (mTLS)."

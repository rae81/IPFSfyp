#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

echo "api pin test $(date)" > /tmp/api_pin_test.txt
CID="$(sudo docker exec -i ipfs-court ipfs add -q < /tmp/api_pin_test.txt | tr -d '\r\n')"
echo "CID=$CID"

./cluster/jumpserver_api.sh pin "$CID"
echo
./cluster/jumpserver_api.sh status "$CID" | head -n 60
echo
echo "[OK] Now fetch from kubo to prove content exists:"
sudo docker exec -i ipfs-court ipfs cat "$CID" | head -n 2

# JumpServer → IPFS Storage Gateway (mTLS)

## Endpoint
- Base URL: https://<STORAGE_HOST>:8443
- Only port 8443 is exposed for storage access (mTLS enforced).

## Certificates (mTLS)
Use these files in JumpServer:
- Trust root:
  - storage-root-ca.crt
- Client identity:
  - jumpserver-client.crt
  - jumpserver-client.key

## Quick test (Linux)
Replace <STORAGE_HOST> with the storage machine IP/DNS.

### With mTLS (should succeed)
curl --cert ./jumpserver-client.crt --key ./jumpserver-client.key --cacert ./storage-root-ca.crt \
  -X POST "https://<STORAGE_HOST>:8443/api/v0/version"

### Without mTLS (should fail)
curl -X POST "https://<STORAGE_HOST>:8443/api/v0/version"

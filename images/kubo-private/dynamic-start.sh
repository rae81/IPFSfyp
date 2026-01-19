#!/bin/sh
set -eu

# Start IPFS daemon normally
# (your repo already contains the config fixes, swarm.key bind, bootstrap, etc.)
exec ipfs daemon --migrate=true

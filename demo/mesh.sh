#!/usr/bin/env bash
# Turn the mesh on or off for the demo apps, without redeploying them.
# Ambient mode: a namespace is in the mesh if it has this label.
set -euo pipefail
case "${1:-}" in
  on)  kubectl label ns shop outsider istio.io/dataplane-mode=ambient --overwrite >/dev/null ;;
  off) kubectl label ns shop outsider istio.io/dataplane-mode- >/dev/null ;;
  *)   echo "usage: $0 on|off" >&2; exit 1 ;;
esac
sleep 3 # let istio-cni/ztunnel (un)enroll the running pods
echo "mesh: $1"

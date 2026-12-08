#!/usr/bin/env bash
# Switch the demo apps between three modes. A namespace label picks the mode:
#   ambient  istio.io/dataplane-mode=ambient  ztunnel on each node; pods untouched
#   sidecar  istio-injection=enabled          an Envoy container injected into each pod
#   off      neither label                    no mesh
# "on" is kept as an alias for ambient.
set -euo pipefail
namespaces=(shop outsider)

has_sidecars() { kubectl get pods -n shop -o jsonpath='{..initContainers[*].name}{..containers[*].name}' | grep -q istio-proxy; }

# Sidecars are added or removed only when a pod is created, so changing to or
# from sidecar mode recreates the app pods. The waypoint (Istio-managed) is skipped.
restart_apps() {
  for ns in "${namespaces[@]}"; do
    kubectl -n "$ns" rollout restart deploy -l '!gateway.networking.k8s.io/gateway-name' >/dev/null
  done
  for ns in "${namespaces[@]}"; do
    kubectl -n "$ns" rollout status deploy -l '!gateway.networking.k8s.io/gateway-name' --timeout=180s >/dev/null
  done
  # Wait for the old pods to finish terminating, so `kubectl exec deploy/...` hits a new one.
  for ns in "${namespaces[@]}"; do
    while [[ -n $(kubectl -n "$ns" get pods -o jsonpath='{.items[?(@.metadata.deletionTimestamp)].metadata.name}') ]]; do sleep 1; done
  done
}

mode="${1:-}"
case "$mode" in
  on|ambient) mode=ambient; labels=(istio.io/dataplane-mode=ambient istio-injection-) ;;
  sidecar)    labels=(istio.io/dataplane-mode- istio-injection=enabled) ;;
  off)        labels=(istio.io/dataplane-mode- istio-injection-) ;;
  *)          echo "usage: $0 ambient|sidecar|off" >&2; exit 1 ;;
esac

kubectl label ns "${namespaces[@]}" "${labels[@]}" --overwrite >/dev/null
if [[ $mode == sidecar ]] || has_sidecars; then
  restart_apps
else
  sleep 3 # ambient needs no restart: istio-cni/ztunnel (un)enroll the running pods
fi
echo "mesh: $mode"

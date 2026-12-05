#!/usr/bin/env bash
# Run a command while sniffing every kind node's network, then print any
# X-Password header that crossed the wire in readable form.
# Usage: demo/wire.sh kubectl -n shop exec deploy/frontend -- curl ...
set -euo pipefail
cluster="${KIND_CLUSTER:-mesh-demo}"
image=mesh-demo-sniffer

docker image inspect "$image" >/dev/null 2>&1 ||
  docker build -q -t "$image" - >/dev/null <<<'FROM alpine:3
RUN apk add --no-cache tcpdump'

sniffers=()
for node in $(docker ps --filter "label=io.x-k8s.kind.cluster=$cluster" --format '{{.Names}}'); do
  sniffers+=("$(docker run -d --net "container:$node" --cap-add NET_RAW "$image" \
    tcpdump -i any -nn -A -l -s0 tcp)")
done
trap 'docker rm -f "${sniffers[@]}" >/dev/null' EXIT
sleep 2

"$@" || true
sleep 1

seen=$(for s in "${sniffers[@]}"; do docker logs "$s" 2>/dev/null; done | grep -ao 'X-Password: [^[:cntrl:]]*' | sort -u || true)
echo "on the wire: ${seen:-nothing readable (encrypted)}"

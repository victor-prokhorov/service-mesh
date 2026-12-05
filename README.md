# service-mesh

A small Kubernetes service mesh example in Terraform: **Istio in ambient mode**
showing mutual TLS (mTLS), identity-based access control and mesh-level retries,
each compared with what happens without a mesh. The same mesh module runs on two
free platforms.

```
platforms/kind/   local cluster in Docker          $0, no account needed
platforms/oke/    Oracle Cloud "Always Free" OKE   $0, real cloud, Arm nodes
modules/mesh/     Istio ambient + Gateway API CRDs (Helm) + demo chart, shared by both
apps/flaky/       Axum service that fails twice, then succeeds (retry demo)
```

## What the demo shows

| Demo | Without a mesh | With the mesh |
|---|---|---|
| 1. Encryption | passwords readable on the network | encrypted (mTLS), no app changes |
| 2. Who may call whom | anyone can call anything | only allowed identities get through |
| 3. Retries | caller sees `500` and must retry itself | mesh retries with jittered exponential backoff; caller sees `200` |

Services (all in `modules/mesh/demo-chart`):

```
shop/frontend      curl client, the "good" caller          (in mesh)
shop/backend       echo server                             (in mesh, only frontend allowed)
shop/flaky         apps/flaky (Axum): 500, 500, 200, ...   (in mesh, behind the waypoint with retries)
shop/flaky-raw     same pods as flaky, no retry policy     (in mesh, L4 only)
outsider/client    curl, in mesh, wrong identity
legacy/client      curl, NOT in mesh, plain text
```

How it works: Istio **ambient** mode. A per-node `ztunnel` intercepts traffic
for pods in namespaces labelled `istio.io/dataplane-mode=ambient`, adds mTLS
with a per-ServiceAccount identity, and enforces L4 policy. HTTP-level features
such as retries need an Envoy **waypoint** proxy, which only `shop/flaky` uses.
There are no sidecars.

## Walkthrough

Set up the cluster first ([Option 1](#option-1-local-kind-always-free)), then:

```bash
export KUBECONFIG=$PWD/platforms/kind/kubeconfig
```

### 1. Identity and access control

```bash
# frontend -> backend: ALLOWED (identity spiffe://cluster.local/ns/shop/sa/frontend is on the allow list)
kubectl -n shop exec deploy/frontend -- curl -s http://backend | head -1
# with mesh:    Hostname: backend-5ccc8f5876-48vbx
# without mesh: Hostname: backend-5ccc8f5876-48vbx      (same)

# outsider -> backend: in the mesh, encrypted, but wrong identity
kubectl -n outsider exec deploy/client -- curl -sS http://backend.shop
# with mesh:    curl: (56) Recv failure: Connection reset by peer
#               ztunnel log: "policy rejection: allow policies exist, but none allowed"
# without mesh: Hostname: backend-...                    (anyone can call anything)

# legacy -> backend: not in the mesh, sends plain text
kubectl -n legacy exec deploy/client -- curl -sS http://backend.shop
# with mesh:    curl: (56) Recv failure: Connection reset by peer
#               ztunnel log: "explicitly denied by: istio-system/istio_converted_static_strict"
# without mesh: Hostname: backend-...

# see the reasons yourself
kubectl -n istio-system logs -l app=ztunnel --tail=20 | grep -E 'policy rejection|src.identity'
```

Policies: `modules/mesh/demo-chart/templates/policies.yaml`.

### 2. Encryption on the wire

Capture traffic on the node in one terminal:

```bash
docker run --rm -it --net container:mesh-demo-worker --cap-add NET_RAW alpine \
  sh -c 'apk add -q tcpdump grep && tcpdump -i any -nn -A -l port 80 or port 15008 | grep --line-buffered X-Password'
```

Send a "password" from each client in another terminal:

```bash
kubectl -n shop   exec deploy/frontend -- curl -s -H 'X-Password: hunter2-frontend' http://backend      >/dev/null
kubectl -n legacy exec deploy/client   -- curl -s -H 'X-Password: hunter2-legacy'   http://backend.shop >/dev/null
# with mesh:    only "X-Password: hunter2-legacy" shows up (port 80, plain text, then rejected;
#               it may print twice because the packet crosses two network interfaces).
#               frontend's request travels encrypted on port 15008: nothing readable.
# without mesh: both passwords show up in plain text.
```

### 3. Retries with exponential backoff and jitter

`apps/flaky` is a small Axum service with an in-memory counter: attempts 1 and 2
return `500`, attempt 3 returns `200`, then the counter starts again. It
prints the caller's IP and the time between attempts.

`flaky` and `flaky-raw` are two Services for the **same pod**. The only
difference is that `flaky` goes through the waypoint, which applies this
standard Gateway API policy (`templates/retries.yaml`):

```yaml
retry:
  attempts: 2        # up to 2 retries = 3 tries in total
  backoff: 100ms     # Envoy: wait before retry N = random in [0, (2^N - 1) * 100ms)
  codes: [500, 502, 503, 504]
```

Without mesh retries, the caller has to retry by hand:

```bash
kubectl -n shop exec deploy/frontend -- curl -s -X POST http://flaky-raw/reset

kubectl -n shop exec deploy/frontend -- curl -s -w '[HTTP %{http_code}]\n' http://flaky-raw
# attempt 1 from 10.244.1.8: failing on purpose (succeeds on attempt 3)
# [HTTP 500]
kubectl -n shop exec deploy/frontend -- curl -s -w '[HTTP %{http_code}]\n' http://flaky-raw
# attempt 2 from 10.244.1.8: failing on purpose (succeeds on attempt 3)
# [HTTP 500]
kubectl -n shop exec deploy/frontend -- curl -s -w '[HTTP %{http_code}]\n' http://flaky-raw
# attempt 3 from 10.244.1.8: OK
# ms between attempts: [2140, 1875]      <- you, typing the command again
# [HTTP 200]
```

With mesh retries, one call succeeds:

```bash
kubectl -n shop exec deploy/frontend -- curl -s -w '[HTTP %{http_code}] in %{time_total}s\n' http://flaky
# attempt 3 from 10.244.1.11: OK
# ms between attempts: [5, 148]          <- retry 1 waited 0-100ms, retry 2 waited 0-300ms (random each time)
# [HTTP 200] in 0.157323s

kubectl -n shop exec deploy/frontend -- curl -s -w '[HTTP %{http_code}] in %{time_total}s\n' http://flaky
# attempt 3 from 10.244.1.11: OK
# ms between attempts: [9, 100]          <- different random waits = jitter
# [HTTP 200] in 0.111308s
```

How to read this:
- `from 10.244.1.8` is the frontend pod. `from 10.244.1.11` is the **waypoint**
  (`kubectl -n shop get pods -o wide`): the mesh made the calls, not curl.
- The server saw three attempts for each single curl:
  ```bash
  kubectl -n shop logs deploy/flaky --tail=6
  # attempt 1/3 from 10.244.1.11
  # attempt 2/3 from 10.244.1.11
  # attempt 3/3 from 10.244.1.11
  ```
- The waits are random and their range grows with each retry. That's Envoy's
  "fully jittered" exponential backoff: when many clients retry at once, they
  spread out instead of hammering a struggling service together.
- Neither the Axum app nor curl contains any retry code.

Your IPs will differ. Note that this is a single counter shared by all callers,
so run the commands one at a time.

## Option 1: local (kind), always free

Requirements: Docker, Terraform >= 1.6, kubectl.

```sh
cd platforms/kind
terraform init
terraform apply
export KUBECONFIG=$PWD/kubeconfig
terraform output -raw try_it     # quick checks; full walkthrough above
terraform destroy                # when done
```

**Docker on a spinning HDD?** Set `ram_disk = true` (already set in
`platforms/kind/terraform.tfvars`). Kubernetes bootstrap flushes to disk
(`fsync`) thousands of times. A 5400 rpm laptop HDD manages about 3 flushes per
second, so containerd stalls unpacking images and `kubeadm init` times out.
With `ram_disk = true`, each node's image store goes on tmpfs (`/dev/shm`) and
etcd runs with `--unsafe-no-fsync`. That costs about 1 GB of RAM per node, and
the cluster won't survive a host reboot (run `terraform destroy` and
`terraform apply` again). Use it only for a throwaway local cluster.

## Option 2: Oracle Cloud (OKE), Always Free

As far as I know, OCI is the only big cloud where a managed Kubernetes cluster
can run for $0 with no time limit:

- The `BASIC_CLUSTER` control plane is free.
- Always Free Ampere A1 gives 4 OCPU and 24 GB RAM in total. This setup uses
  2 nodes, each with 2 OCPU and 12 GB.
- The demo creates no `LoadBalancer` service, so there's no load balancer cost.

Requirements: an OCI account, the [OCI CLI](https://docs.oracle.com/en-us/iaas/Content/API/SDKDocs/cliinstall.htm)
set up with `oci setup config`, Terraform, and kubectl.

```sh
cd platforms/oke
cp terraform.tfvars.example terraform.tfvars   # fill in OCIDs, home region, your IP
terraform init
terraform apply
$(terraform output -raw kubeconfig)
terraform output -raw try_it
terraform destroy
```

Things to know:
- The retry demo (`apps/flaky`) is skipped on OKE: its image is built on your
  machine. To include it, push the image to a registry (e.g. OCI Container
  Registry, built for `linux/arm64`) and pass `flaky_image` to the module.
- **"Out of host capacity"** for A1 is common on free accounts. You can retry
  later, or upgrade the account to Pay-As-You-Go. Always Free resources stay
  free after the upgrade; set a budget alert anyway.
- A1 instances only exist in your **home region**.
- If `apply` fails because providers can't reach the cluster yet, run
  `terraform apply -target=oci_containerengine_node_pool.a1` and then
  `terraform apply`.

## Cost comparison (approximate, verify current pricing)

| Platform | Control plane | Nodes | Free path |
|---|---|---|---|
| kind / k3d / minikube | free | your laptop | **forever** |
| **Oracle OKE (Basic)** | free | A1 Arm up to 4 OCPU / 24 GB free | **forever (Always Free)** |
| Google GKE | 1 zonal cluster covered by free tier | paid | $300 trial credit, 90 days |
| Azure AKS (Free tier) | free | paid | $200 credit, 30 days |
| DigitalOcean DOKS | free | ~$12/mo per small node | $200 credit, 60 days |
| AWS EKS | ~$73/mo | paid | most expensive option for this |

## Why Istio ambient

- Linkerd is the other lightweight option, but stable Linkerd builds are now
  distributed by Buoyant. The open-source releases are "edge" builds only.
- Istio is a CNCF graduated project with no vendor gating. Ambient mode is GA
  and has the lowest resource overhead.

Next steps: HTTP-level authorization on the waypoint (e.g. allow `GET`, deny
`DELETE`), canary traffic splitting with `HTTPRoute` weights, or Kiali and
Prometheus to see the service graph.

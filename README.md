# service-mesh

A small Kubernetes service mesh example in Terraform: **Istio in ambient mode**
with two services (`frontend` -> `backend`) using mutual TLS (mTLS), plus a
zero-trust policy. The same mesh module runs on two free platforms.

```
platforms/kind/   local cluster in Docker          $0, no account needed
platforms/oke/    Oracle Cloud "Always Free" OKE   $0, real cloud, Arm nodes
modules/mesh/     Istio ambient (Helm) + demo chart, shared by both
```

## What the demo shows

| Caller | In mesh? | Result | Why |
|---|---|---|---|
| `shop/frontend` | yes | ✅ 200 | mTLS, and its identity `ns/shop/sa/frontend` is allowed |
| `outsider/client` | yes | ❌ denied | mTLS works, but `AuthorizationPolicy` rejects its identity |
| `legacy/client` | no | ❌ denied | sends plain text; `PeerAuthentication STRICT` rejects it |

Ambient mode means no sidecars. A per-node `ztunnel` handles mTLS and L4 policy
for every pod in a namespace labelled `istio.io/dataplane-mode=ambient`. That
needs much less memory than sidecars, which matters on free-tier nodes.

## Option 1: local (kind), always free

Requirements: Docker, Terraform >= 1.6, kubectl.

```sh
cd platforms/kind
terraform init
terraform apply
export KUBECONFIG=$PWD/kubeconfig
terraform output -raw try_it     # copy-paste the commands it prints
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

Next steps: install Gateway API CRDs and add a **waypoint** proxy for L7
features (HTTP routing, retries, header-based authorization), or install
Kiali/Prometheus to see the service graph.

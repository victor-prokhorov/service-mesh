# Setup, platforms and costs

## Option 1: local (kind), always free

Requirements: Docker, Terraform >= 1.6, kubectl.

```sh
cd platforms/kind
terraform init
terraform apply
export KUBECONFIG=$PWD/kubeconfig
terraform output -raw try_it     # the demo commands
terraform destroy                # when done
```

**Docker on a spinning HDD?** Set `ram_disk = true` (already set in
[`platforms/kind/terraform.tfvars`](../platforms/kind/terraform.tfvars)). Kubernetes bootstrap flushes to disk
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
- The retry demo ([`apps/flaky`](../apps/flaky)) is skipped on OKE: its image is built on your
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

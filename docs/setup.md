# Setup and platforms

## Option 1: local (kind)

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

## Option 2: Oracle Cloud (OKE)

The cluster uses a `BASIC_CLUSTER` control plane and 2 Ampere A1 (Arm) nodes,
each with 2 OCPU and 12 GB. The demo creates no `LoadBalancer` service.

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
- **"Out of host capacity"** for A1 can happen; retry later.
- A1 instances only exist in your **home region**.
- If `apply` fails because providers can't reach the cluster yet, run
  `terraform apply -target=oci_containerengine_node_pool.a1` and then
  `terraform apply`.

## Why Istio ambient

- Linkerd is the other lightweight option, but stable Linkerd builds are now
  distributed by Buoyant. The open-source releases are "edge" builds only.
- Istio is a CNCF graduated project with no vendor gating. Ambient mode is GA
  and has the lowest resource overhead.

Next steps: HTTP-level authorization on the waypoint (e.g. allow `GET`, deny
`DELETE`), canary traffic splitting with `HTTPRoute` weights, or Kiali and
Prometheus to see the service graph.

# Setup

## Local cluster (kind)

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

## Why Istio ambient

- Linkerd is the other lightweight option, but stable Linkerd builds are now
  distributed by Buoyant. The open-source releases are "edge" builds only.
- Istio is a CNCF graduated project with no vendor gating. Ambient mode is GA
  and has the lowest resource overhead.

Next steps: HTTP-level authorization on the waypoint (e.g. allow `GET`, deny
`DELETE`), canary traffic splitting with `HTTPRoute` weights, or Kiali and
Prometheus to see the service graph.

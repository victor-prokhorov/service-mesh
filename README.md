# Why a service mesh?

Your services talk to each other over the network. Three things usually go
wrong there:

1. **Anyone on the network can read the traffic.** Passwords and tokens travel in plain text.
2. **Any service can call any other service.** One compromised pod can reach everything.
3. **Networks fail now and then.** Every caller in every language has to implement its own retries.

A service mesh fixes all three **outside your code**. Your apps keep making
plain `http://` calls.

This repo shows it with [Istio](https://istio.io) on a local
[kind](https://kind.sigs.k8s.io) cluster, built with Terraform. It runs the
**same commands three times**: with the mesh in ambient mode, without the mesh,
and with the mesh in the classic sidecar mode
([what's the difference](#sidecar-vs-ambient-whats-the-difference)).

```bash
cd platforms/kind && terraform init && terraform apply && cd ../..
export KUBECONFIG=$PWD/platforms/kind/kubeconfig
```

## Architecture

What `terraform apply` builds:

```mermaid
flowchart LR
  tf["terraform apply<br/>platforms/kind"] --> kind["kind cluster<br/>control-plane + worker node"]
  tf --> img["docker build apps/flaky<br/>load the image into the nodes"]
  tf --> mod["modules/mesh<br/>Helm releases"]
  mod --> crds["istio-base + gateway-api-crds<br/>CRDs"]
  mod --> istio["istiod, istio-cni, ztunnel<br/>the mesh"]
  mod --> demo["demo-chart<br/>apps + mesh policies"]
```

What runs in the cluster. The three arrows are the three demos below; the
mesh mode only changes **who enforces** them (see
[sidecar vs ambient](#sidecar-vs-ambient-whats-the-difference)):

```mermaid
flowchart TB
  subgraph sys["namespace istio-system: control plane"]
    istiod["istiod<br/>config, mTLS certificates,<br/>sidecar injector"]
    cni["istio-cni<br/>one per node: redirects pod traffic"]
    zt["ztunnel<br/>one per node: L4 proxy"]
  end
  subgraph shop["namespace shop"]
    fe["frontend<br/>curl, SA frontend"]
    be["backend x2<br/>whoami"]
    fl["flaky<br/>apps/flaky"]
    wp["waypoint<br/>Envoy, L7"]
    pol[/"PeerAuthentication STRICT<br/>AuthorizationPolicy<br/>HTTPRoute retry"/]
  end
  subgraph out["namespace outsider"]
    cl["client<br/>curl, SA client"]
  end
  fe -- "(1) X-Password header: allowed" --> be
  cl -. "(2) not frontend: denied" .-> be
  fe -- "(3) retried on 5xx" --> fl
  istiod -. "config + certs" .-> zt
  istiod -. "config" .-> wp
  pol -. "read by" .-> istiod
```

- **istiod** turns the policies into proxy config and issues each workload an
  mTLS certificate for its ServiceAccount identity
  (`spiffe://cluster.local/ns/shop/sa/frontend`).
- **istio-cni** and **ztunnel** run on every node; they handle ambient pods.
- **waypoint** is only on the path for `flaky`, and only in ambient mode.

## The commands

| # | Command | Question it answers |
|---|---|---|
| 1 | `demo/wire.sh … curl -H 'X-Password: hunter2' http://backend` | Can someone on the network read the request? [`demo/wire.sh`](demo/wire.sh) sniffs the nodes while the curl runs. |
| 2 | `kubectl -n outsider exec … curl http://backend.shop` | Can a pod from another team (`outsider` namespace) call our backend? |
| 3 | `curl http://flaky` | Does the caller see failures? [`apps/flaky`](apps/flaky/src/main.rs#L25-L65) fails twice, then succeeds on the 3rd attempt ([counter](apps/flaky/src/main.rs#L52-L57)). |

## 1. With the mesh

[`demo/mesh.sh ambient`](demo/mesh.sh) puts the `shop` and `outsider` namespaces in the mesh by
adding one label ([namespaces.yaml](modules/mesh/demo-chart/templates/namespaces.yaml#L7)).
Then:

1. **Encrypted.** The node proxy (ztunnel) wraps every connection in mutual TLS (mTLS),
   so nothing readable crosses the network. The rule that requires it:
   [`PeerAuthentication STRICT`](modules/mesh/demo-chart/templates/policies.yaml#L1-L9).
2. **Denied.** Only the frontend's identity may call the backend:
   [`AuthorizationPolicy`](modules/mesh/demo-chart/templates/policies.yaml#L11-L28).
   `outsider` is refused (`000`, connection reset).
3. **Retried.** Calls to `flaky` go through a waypoint (an Envoy proxy,
   [Gateway](modules/mesh/demo-chart/templates/retries.yaml#L39-L53)) that retries 5xx responses
   ([HTTPRoute `retry`](modules/mesh/demo-chart/templates/retries.yaml#L55-L74),
   [values](modules/mesh/demo-chart/values.yaml#L8-L11)). One curl, **HTTP 200**.
   `from 10.244.1.11` is the waypoint calling on the caller's behalf. The waits
   between attempts (`[26, 179]` ms) are random and grow with each retry:
   exponential backoff with jitter.

The configuration behind this, shortened (full files linked above):

```yaml
# ON SWITCH: this label puts every pod in the namespace into the mesh.
# ztunnel on each node then intercepts their traffic. Nothing else is needed for mTLS.
kind: Namespace
metadata:
  name: shop
  labels:
    istio.io/dataplane-mode: ambient
---
# 1. Encryption: refuse any plain-text connection into `shop`; only mTLS is accepted.
kind: PeerAuthentication
metadata: { namespace: shop }
spec:
  mtls: { mode: STRICT }
---
# 2. Access: only the frontend's identity (its ServiceAccount, carried in its
#    mTLS certificate) may call the backend on port 80. Everyone else is refused.
kind: AuthorizationPolicy
metadata: { namespace: shop }
spec:
  selector: { matchLabels: { app: backend } }
  action: ALLOW
  rules:
    - from: [{ source: { principals: ["cluster.local/ns/shop/sa/frontend"] } }]
      to:   [{ operation: { ports: ["80"] } }]
---
# 3a. Retries need HTTP (L7), so deploy a waypoint: an Envoy proxy for the namespace...
kind: Gateway
metadata: { name: waypoint, namespace: shop }
spec:
  gatewayClassName: istio-waypoint
---
# 3b. ...and send traffic for the `flaky` Service through it.
kind: Service
metadata:
  name: flaky
  labels:
    istio.io/use-waypoint: waypoint
---
# 3c. The retry policy the waypoint applies: up to 2 retries on 5xx, 100ms base backoff with jitter.
kind: HTTPRoute
spec:
  parentRefs: [{ kind: Service, name: flaky }]
  rules:
    - retry:
        attempts: 2
        backoff: 100ms
        codes: [500, 502, 503, 504]
```

```bash
$ demo/mesh.sh ambient
mesh: ambient
$ demo/wire.sh kubectl -n shop exec deploy/frontend -- curl -s -o /dev/null -w '%{http_code}\n' -H 'X-Password: hunter2' http://backend
200
on the wire: nothing readable (encrypted)
$ kubectl -n outsider exec deploy/client -- curl -sS -o /dev/null -w '%{http_code}\n' http://backend.shop
curl: (56) Recv failure: Connection reset by peer
000
command terminated with exit code 56
$ kubectl -n shop exec deploy/frontend -- curl -s -X POST http://flaky/reset
counter reset
$ kubectl -n shop exec deploy/frontend -- curl -s -w '[HTTP %{http_code}]\n' http://flaky
attempt 3 from 10.244.1.11: OK
ms between attempts: [26, 179]
[HTTP 200]
$
```

## 2. Without the mesh

`demo/mesh.sh off` removes the label. The same pods and commands now run with no mesh:

1. The password **is readable on the network**: `X-Password: hunter2`.
2. `outsider` **gets in**: `200`.
3. The caller **gets the failure**: `HTTP 500`, `from 10.244.1.8` (the frontend
   itself; nobody retries for it).

The only change is the label ([`demo/mesh.sh`](demo/mesh.sh)):

```bash
kubectl label ns shop outsider istio.io/dataplane-mode-   # trailing "-" removes the label
```

```yaml
kind: Namespace
metadata:
  name: shop
  labels: {}            # no istio.io/dataplane-mode: ztunnel stops intercepting these pods
```

The `PeerAuthentication`, `AuthorizationPolicy`, waypoint and `HTTPRoute` above
are all still in the cluster. With the pods out of the mesh, their traffic
never reaches ztunnel or the waypoint, so none of these rules is applied. Pods
talk to each other directly over plain TCP, through regular Kubernetes Service
routing.

```bash
$ demo/mesh.sh off
mesh: off
$ demo/wire.sh kubectl -n shop exec deploy/frontend -- curl -s -o /dev/null -w '%{http_code}\n' -H 'X-Password: hunter2' http://backend
200
on the wire: X-Password: hunter2
$ kubectl -n outsider exec deploy/client -- curl -sS -o /dev/null -w '%{http_code}\n' http://backend.shop
200
$ kubectl -n shop exec deploy/frontend -- curl -s -X POST http://flaky/reset
counter reset
$ kubectl -n shop exec deploy/frontend -- curl -s -w '[HTTP %{http_code}]\n' http://flaky
attempt 1 from 10.244.1.8: failing on purpose (succeeds on attempt 3)
[HTTP 500]
$
```

## 3. With the mesh, sidecar mode

Sidecar mode is how Istio has worked since its start: an Envoy proxy container
(`istio-proxy`) is added to **every pod**, and all of the pod's traffic goes
through it. [`demo/mesh.sh sidecar`](demo/mesh.sh) swaps the namespace label and
recreates the app pods, because a sidecar can only be added when a pod is created:

```bash
kubectl label ns shop outsider istio.io/dataplane-mode- istio-injection=enabled
kubectl -n shop rollout restart deploy      # same for outsider; the waypoint is skipped
```

```yaml
kind: Namespace
metadata:
  name: shop
  labels:
    istio-injection: enabled   # istiod's webhook adds an istio-proxy container to each new pod
```

Nothing else changes. The same `PeerAuthentication`, `AuthorizationPolicy` and
`HTTPRoute` are now enforced by the sidecars instead of ztunnel and the waypoint.
All three results hold, but two of them look different:

1. **Encrypted.** Same as ambient: the sidecars talk mTLS to each other.
2. **Denied, with an HTTP answer.** `outsider` gets `403 RBAC: access denied`,
   not a connection reset. The backend's sidecar is an Envoy that already
   parses HTTP, so it accepts the connection, reads the request, checks the
   caller's identity and answers with an HTTP error.
3. **Retried, by the caller's own sidecar.** The frontend's `istio-proxy` reads
   the `HTTPRoute` and retries itself; the waypoint isn't used (sidecar clients
   ignore the `istio.io/use-waypoint` label). `from 127.0.0.6` is the flaky
   pod's own sidecar handing the request to the app on localhost.

Each app pod now has 2 containers (`READY 2/2`). The waypoint stays `1/1`: it
*is* an Envoy, no sidecar needed.

```bash
$ demo/mesh.sh sidecar
mesh: sidecar
$ kubectl -n shop get pods
NAME                       READY   STATUS    RESTARTS   AGE
backend-588d4bd6ff-8qlsp   2/2     Running   0          33s
backend-588d4bd6ff-srxrc   2/2     Running   0          39s
flaky-575657f649-56z2m     2/2     Running   0          39s
frontend-57d594578-fp7wk   2/2     Running   0          39s
waypoint-d576cddd-tpggr    1/1     Running   0          5m43s
$ demo/wire.sh kubectl -n shop exec deploy/frontend -- curl -s -o /dev/null -w '%{http_code}\n' -H 'X-Password: hunter2' http://backend
200
on the wire: nothing readable (encrypted)
$ kubectl -n outsider exec deploy/client -- curl -sS -w '\n%{http_code}\n' http://backend.shop
RBAC: access denied
403
$ kubectl -n shop exec deploy/frontend -- curl -s -X POST http://flaky/reset
counter reset
$ kubectl -n shop exec deploy/frontend -- curl -s -w '[HTTP %{http_code}]\n' http://flaky
attempt 3 from 127.0.0.6: OK
ms between attempts: [16, 50]
[HTTP 200]
$ kubectl -n shop get pod -l app=frontend -o jsonpath='{.items[0].spec.initContainers[?(@.name=="istio-proxy")].resources.requests}'
{"cpu":"100m","memory":"128Mi"}
$
```

`demo/mesh.sh ambient` or `demo/mesh.sh off` removes the sidecars again (it
recreates the pods for that too).

## Sidecar vs ambient: what's the difference

Both modes give the same three guarantees from the same Istio resources. They
differ in **where the proxy runs**:

**Ambient**: pods keep one container. The node's ztunnel does mTLS and
identity checks; HTTP features go through a waypoint, for opted-in Services only.

```mermaid
flowchart LR
  subgraph src["source node"]
    fe["frontend pod<br/>1 container"] --> zt1["ztunnel<br/>mTLS + identity"]
  end
  subgraph dst["destination node"]
    zt2["ztunnel<br/>mTLS + authz: reset"] --> be["backend / flaky pod<br/>1 container"]
  end
  zt1 == "mTLS" ==> zt2
  zt1 -. "flaky only" .-> wp["waypoint pod<br/>Envoy: retries"]
  wp -. "mTLS" .-> zt2
```

**Sidecar**: every pod gets an Envoy (`istio-proxy`) next to the app, and it
does everything: mTLS, authorization, retries.

```mermaid
flowchart LR
  subgraph fep["frontend pod: 2 containers"]
    fe["curl"] --> fes["istio-proxy<br/>Envoy: mTLS + retries"]
  end
  subgraph bep["backend / flaky pod: 2 containers"]
    bes["istio-proxy<br/>Envoy: mTLS + authz: 403"] --> be["app"]
  end
  fes == "mTLS" ==> bes
```

| | Sidecar | Ambient |
|---|---|---|
| Where the proxy runs | an `istio-proxy` container in every pod | ztunnel per node (L4) + optional waypoint per namespace or Service (L7) |
| Join or leave the mesh | label + **restart every pod** | label only, running pods are picked up |
| Resources | one Envoy per pod: here 100m CPU / 128Mi requested **each**, 5 pods = 500m / 640Mi | one ztunnel per node + one waypoint, whatever the pod count |
| L7 features (retries, HTTP authz, routing) | on every call, always | only for Services sent through a waypoint |
| Denied call looks like | `403 RBAC: access denied` | connection reset (`000`), refused at L4 |
| Who retries | the **caller's** sidecar, inside the caller's pod | the waypoint, a separate pod |
| Upgrading Istio | restart every pod to get the new proxy | upgrade ztunnel/waypoints, apps untouched |
| Blast radius of a proxy bug | one pod | ztunnel: every pod on the node |
| Maturity | since 2017, every feature, the most docs | GA since Istio 1.24 (2024); some features still sidecar-only |

When to pick **sidecar**: you need a feature ambient doesn't have yet (some
`EnvoyFilter` uses, VMs in the mesh, multi-cluster setups ambient doesn't
support), you want L7 on every call anyway, or your platform already runs it.
When to pick **ambient**: most services only need mTLS and identity policy, you
care about the per-pod cost, or you don't want app rollouts tied to mesh
upgrades. The two modes can run side by side in one cluster, one namespace in
each, as `demo/mesh.sh` shows by switching between them.

## Summary

| | Without mesh | With mesh | Code you wrote in the apps |
|---|---|---|---|
| Encryption | plain text | mTLS everywhere, certificates rotated automatically | none |
| Who may call whom | anyone | only allowed identities | none |
| Retries | each caller writes its own | one policy, jittered exponential backoff | none |

The cost: more infrastructure to run, upgrade and debug (Istio, ztunnel,
waypoints). It's usually worth it once you have many services or teams, or an
audit that requires encrypted internal traffic. For a handful of services it's
often overkill.

## Why some features work at L4 and others at L7

(This is about ambient mode. In sidecar mode there's no split: every pod's
Envoy does both L4 and L7 on every call.)

Ambient mode splits the mesh into two layers, and each feature lives at the
lowest layer that has the information it needs.

- **L4, ztunnel (one per node, always on).** It sees TCP connections and the
  identity of each end, taken from the mTLS certificate. It doesn't parse HTTP.
  That's enough for **encryption** and **who may call whom**, since both are
  decided once per connection. This is why `outsider` gets a connection reset
  (`000`) and not an HTTP `403`: the connection is refused before any HTTP is
  exchanged. Load balancing here is **per connection**. A keep-alive or HTTP/2
  connection stays on the backend pod it was first sent to.
- **L7, waypoint (an Envoy proxy, opt in per Service).** It terminates HTTP, so
  it sees each request and response: method, path, headers, status code.
  **Retries** need that. The proxy has to see the `500` and replay the request,
  and ztunnel only sees bytes, so it can't. Load balancing here is
  **per request**, so a retry can go to a different pod.

Keeping L7 opt-in means you pay for an extra proxy hop and HTTP parsing only on
the Services that need it. Everything else gets mTLS and identity policy from
ztunnel at low cost.

## Where things are

```
platforms/kind/      local cluster (Terraform)
modules/mesh/        Istio install (main.tf) + demo chart (demo-chart/)
apps/flaky/          Axum service that fails twice, then succeeds
demo/                mesh.sh (ambient/sidecar/off), wire.sh (network sniffer)
```

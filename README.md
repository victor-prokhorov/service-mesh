# Why a service mesh?

Your services talk to each other over the network. Three things usually go
wrong there:

1. **Anyone on the network can read the traffic.** Passwords and tokens travel in plain text.
2. **Any service can call any other service.** One compromised pod can reach everything.
3. **Networks fail now and then.** Every caller in every language has to implement its own retries.

A service mesh fixes all three **outside your code**. Your apps keep making
plain `http://` calls.

This repo shows it with [Istio](https://istio.io) (ambient mode) on a local
[kind](https://kind.sigs.k8s.io) cluster, built with Terraform. It runs the
**same commands twice**, once with the mesh and once without.

```bash
cd platforms/kind && terraform init && terraform apply && cd ../..
export KUBECONFIG=$PWD/platforms/kind/kubeconfig
```

## The commands

| # | Command | Question it answers |
|---|---|---|
| 1 | `demo/wire.sh … curl -H 'X-Password: hunter2' http://backend` | Can someone on the network read the request? [`demo/wire.sh`](demo/wire.sh) sniffs the nodes while the curl runs. |
| 2 | `kubectl -n outsider exec … curl http://backend.shop` | Can a pod from another team (`outsider` namespace) call our backend? |
| 3 | `curl http://flaky` | Does the caller see failures? [`apps/flaky`](apps/flaky/src/main.rs#L25-L65) fails twice, then succeeds on the 3rd attempt ([counter](apps/flaky/src/main.rs#L52-L57)). |

## 1. With the mesh

[`demo/mesh.sh on`](demo/mesh.sh) puts the `shop` and `outsider` namespaces in the mesh by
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
$ demo/mesh.sh on
mesh: on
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
demo/                mesh.sh (on/off), wire.sh (network sniffer)
```

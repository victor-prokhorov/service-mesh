# Istio in *ambient* mode: no sidecars. A per-node ztunnel gives every pod in a
# labelled namespace mTLS + L4 authorization. Cheapest mesh in CPU/RAM terms.
# istiod still runs the sidecar injector, so a namespace labelled
# istio-injection=enabled gets classic sidecars instead (demo/mesh.sh sidecar).

locals {
  repo = "https://istio-release.storage.googleapis.com/charts"
  ns   = "istio-system"
}

resource "helm_release" "base" {
  name             = "istio-base"
  repository       = local.repo
  chart            = "base"
  version          = var.istio_version
  namespace        = local.ns
  create_namespace = true
}

# Gateway API CRDs: required for waypoint proxies (L7 features like retries).
# Note: Helm installs files in crds/ once and never upgrades them.
resource "helm_release" "gateway_api_crds" {
  name       = "gateway-api-crds"
  chart      = "${path.module}/gateway-api-crds"
  namespace  = local.ns
  depends_on = [helm_release.base]
}

resource "helm_release" "istiod" {
  name       = "istiod"
  repository = local.repo
  chart      = "istiod"
  version    = var.istio_version
  namespace  = local.ns
  wait       = true
  values     = [yamlencode({ profile = "ambient" })]
  depends_on = [helm_release.base, helm_release.gateway_api_crds]
}

resource "helm_release" "cni" {
  name       = "istio-cni"
  repository = local.repo
  chart      = "cni"
  version    = var.istio_version
  namespace  = local.ns
  wait       = true
  values     = [yamlencode({ profile = "ambient" })]
  depends_on = [helm_release.istiod]
}

resource "helm_release" "ztunnel" {
  name       = "ztunnel"
  repository = local.repo
  chart      = "ztunnel"
  version    = var.istio_version
  namespace  = local.ns
  wait       = true
  depends_on = [helm_release.cni]
}

resource "helm_release" "demo" {
  count     = var.install_demo ? 1 : 0
  name      = "mesh-demo"
  chart     = "${path.module}/demo-chart"
  namespace = "default"
  wait      = true
  values    = [yamlencode({ flakyImage = coalesce(var.flaky_image, "") })]
  # The chart contains Istio CRs, so the mesh must be fully up first.
  depends_on = [helm_release.ztunnel]
}

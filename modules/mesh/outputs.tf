output "try_it" {
  description = "Commands to see the mesh in action."
  value       = <<-EOT
    # 1. Allowed: frontend (SA shop/frontend) -> backend over mTLS
    kubectl -n shop exec deploy/frontend -- curl -s --max-time 3 http://backend

    # 2. Denied by AuthorizationPolicy: meshed pod with the wrong identity
    kubectl -n outsider exec deploy/client -- curl -s --max-time 3 http://backend.shop || echo "DENIED"

    # 3. Denied by STRICT mTLS: pod outside the mesh sends plaintext
    kubectl -n legacy exec deploy/client -- curl -s --max-time 3 http://backend.shop || echo "DENIED"

    # 4. Retries: flaky fails twice, then succeeds. Raw = you see the 500s;
    #    via the mesh = one call returns 200 after the waypoint retried twice
    kubectl -n shop exec deploy/frontend -- curl -s -X POST http://flaky-raw/reset
    kubectl -n shop exec deploy/frontend -- curl -s -w '[HTTP %%{http_code}]\n' http://flaky-raw
    kubectl -n shop exec deploy/frontend -- curl -s -X POST http://flaky-raw/reset
    kubectl -n shop exec deploy/frontend -- curl -s -w '[HTTP %%{http_code}]\n' http://flaky

    # Watch ztunnel log the mTLS connections (src/dst SPIFFE identities)
    kubectl -n istio-system logs ds/ztunnel --tail=20
  EOT
}

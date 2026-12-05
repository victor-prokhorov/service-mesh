output "try_it" {
  description = "Commands to see the mesh in action. Full walkthrough: README.md."
  value       = <<-EOT
    # 1. Encryption: is the password readable on the network?
    demo/wire.sh kubectl -n shop exec deploy/frontend -- curl -s -o /dev/null -w '%%{http_code}\n' -H 'X-Password: hunter2' http://backend

    # 2. Access control: may a pod from another namespace call the backend?
    kubectl -n outsider exec deploy/client -- curl -sS -o /dev/null -w '%%{http_code}\n' http://backend.shop

    # 3. Retries: flaky fails twice, then succeeds
    kubectl -n shop exec deploy/frontend -- curl -s -X POST http://flaky/reset
    kubectl -n shop exec deploy/frontend -- curl -s -w '[HTTP %%{http_code}]\n' http://flaky

    # Compare: demo/mesh.sh off, run them again, then demo/mesh.sh on
  EOT
}

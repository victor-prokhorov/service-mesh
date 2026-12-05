variable "istio_version" {
  description = "Istio Helm chart version."
  type        = string
  default     = "1.30.9"
}

variable "install_demo" {
  description = "Deploy the demo services (frontend -> backend, plus two denied clients)."
  type        = bool
  default     = true
}

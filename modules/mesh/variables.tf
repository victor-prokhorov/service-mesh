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

variable "flaky_image" {
  description = "Image of apps/flaky (the retry demo). Null skips the retry demo, e.g. on a cluster that can't reach a locally built image."
  type        = string
  default     = null
}

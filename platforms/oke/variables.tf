variable "tenancy_ocid" {
  type = string
}

variable "compartment_ocid" {
  description = "Compartment to create everything in (the tenancy OCID works for a sandbox)."
  type        = string
}

variable "region" {
  description = "Must be your tenancy's HOME region: Always Free A1 capacity only exists there."
  type        = string
}

variable "oci_profile" {
  description = "Profile in ~/.oci/config."
  type        = string
  default     = "DEFAULT"
}

variable "api_allowed_cidr" {
  description = "Who may reach the Kubernetes API. Set to your own IP, e.g. 203.0.113.7/32."
  type        = string
  default     = "0.0.0.0/0"
}

variable "kubernetes_version" {
  description = "e.g. v1.33.1. Null = newest version OKE offers."
  type        = string
  default     = null
}

# Always Free Ampere A1 allowance: 4 OCPU + 24 GB RAM total, 200 GB block storage.
# 2 nodes x (2 OCPU, 12 GB, 50 GB boot) uses exactly the CPU/RAM and half the disk.
variable "node_count" {
  type    = number
  default = 2
}

variable "node_ocpus" {
  type    = number
  default = 2
}

variable "node_memory_gb" {
  type    = number
  default = 12
}

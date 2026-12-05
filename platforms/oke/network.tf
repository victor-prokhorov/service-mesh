# Minimal public VCN: one subnet for the API endpoint + load balancers, one for
# workers. Everything uses the internet gateway, so no (paid-elsewhere) NAT.
# All VCN gateways and security lists are free on OCI.

locals {
  vcn_cidr    = "10.0.0.0/16"
  api_cidr    = "10.0.0.0/24"
  worker_cidr = "10.0.1.0/24"
  pod_cidr    = "10.244.0.0/16"
}

resource "oci_core_vcn" "this" {
  compartment_id = var.compartment_ocid
  cidr_blocks    = [local.vcn_cidr]
  display_name   = "mesh-demo"
  dns_label      = "meshdemo"
}

resource "oci_core_internet_gateway" "this" {
  compartment_id = var.compartment_ocid
  vcn_id         = oci_core_vcn.this.id
  display_name   = "mesh-demo-igw"
}

resource "oci_core_route_table" "public" {
  compartment_id = var.compartment_ocid
  vcn_id         = oci_core_vcn.this.id
  display_name   = "mesh-demo-public"
  route_rules {
    destination       = "0.0.0.0/0"
    network_entity_id = oci_core_internet_gateway.this.id
  }
}

resource "oci_core_security_list" "this" {
  compartment_id = var.compartment_ocid
  vcn_id         = oci_core_vcn.this.id
  display_name   = "mesh-demo"

  egress_security_rules {
    destination = "0.0.0.0/0"
    protocol    = "all"
  }

  # Anything inside the VCN (nodes <-> control plane <-> LBs) and pod network.
  ingress_security_rules {
    source   = local.vcn_cidr
    protocol = "all"
  }
  ingress_security_rules {
    source   = local.pod_cidr
    protocol = "all"
  }

  # Kubernetes API from your machine.
  ingress_security_rules {
    source   = var.api_allowed_cidr
    protocol = "6" # TCP
    tcp_options {
      min = 6443
      max = 6443
    }
  }

  # Path MTU discovery.
  ingress_security_rules {
    source   = "0.0.0.0/0"
    protocol = "1" # ICMP
    icmp_options {
      type = 3
      code = 4
    }
  }
}

resource "oci_core_subnet" "api" {
  compartment_id    = var.compartment_ocid
  vcn_id            = oci_core_vcn.this.id
  cidr_block        = local.api_cidr
  display_name      = "mesh-demo-api"
  dns_label         = "api"
  route_table_id    = oci_core_route_table.public.id
  security_list_ids = [oci_core_security_list.this.id]
}

resource "oci_core_subnet" "workers" {
  compartment_id    = var.compartment_ocid
  vcn_id            = oci_core_vcn.this.id
  cidr_block        = local.worker_cidr
  display_name      = "mesh-demo-workers"
  dns_label         = "workers"
  route_table_id    = oci_core_route_table.public.id
  security_list_ids = [oci_core_security_list.this.id]
}

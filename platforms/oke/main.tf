# Oracle Kubernetes Engine on the Always Free tier:
#  - BASIC_CLUSTER control plane: free
#  - VM.Standard.A1.Flex (Arm) workers within 4 OCPU / 24 GB: free
#  - No LoadBalancer Service is created, so no LB charges either.

provider "oci" {
  region              = var.region
  config_file_profile = var.oci_profile
}

data "oci_identity_availability_domains" "ads" {
  compartment_id = var.tenancy_ocid
}

data "oci_containerengine_cluster_option" "all" {
  cluster_option_id = "all"
}

locals {
  k8s_version = coalesce(var.kubernetes_version, reverse(data.oci_containerengine_cluster_option.all.kubernetes_versions)[0])
}

data "oci_containerengine_node_pool_option" "all" {
  node_pool_option_id = "all"
  compartment_id      = var.compartment_ocid
}

locals {
  # Newest Oracle Linux aarch64 OKE image built for our Kubernetes version (no GPU).
  node_image_id = [
    for s in data.oci_containerengine_node_pool_option.all.sources : s.image_id
    if strcontains(s.source_name, "aarch64")
    && strcontains(s.source_name, "OKE-${trimprefix(local.k8s_version, "v")}")
    && !strcontains(s.source_name, "GPU")
  ][0]
}

resource "oci_containerengine_cluster" "this" {
  compartment_id     = var.compartment_ocid
  name               = "mesh-demo"
  kubernetes_version = local.k8s_version
  vcn_id             = oci_core_vcn.this.id
  type               = "BASIC_CLUSTER"

  cluster_pod_network_options {
    cni_type = "FLANNEL_OVERLAY"
  }

  endpoint_config {
    is_public_ip_enabled = true
    subnet_id            = oci_core_subnet.api.id
  }

  options {
    service_lb_subnet_ids = [oci_core_subnet.api.id]
    kubernetes_network_config {
      pods_cidr     = local.pod_cidr
      services_cidr = "10.96.0.0/16"
    }
  }
}

resource "oci_containerengine_node_pool" "a1" {
  compartment_id     = var.compartment_ocid
  cluster_id         = oci_containerengine_cluster.this.id
  name               = "a1-free"
  kubernetes_version = local.k8s_version
  node_shape         = "VM.Standard.A1.Flex"

  node_shape_config {
    ocpus         = var.node_ocpus
    memory_in_gbs = var.node_memory_gb
  }

  node_source_details {
    source_type             = "IMAGE"
    image_id                = local.node_image_id
    boot_volume_size_in_gbs = 50
  }

  node_config_details {
    size = var.node_count
    dynamic "placement_configs" {
      for_each = data.oci_identity_availability_domains.ads.availability_domains
      content {
        availability_domain = placement_configs.value.name
        subnet_id           = oci_core_subnet.workers.id
      }
    }
  }

  initial_node_labels {
    key   = "pool"
    value = "a1-free"
  }
}

# Auth via the OCI CLI (`oci ce cluster generate-token`), same as `oci ce cluster create-kubeconfig`.
provider "helm" {
  kubernetes = {
    host                   = "https://${oci_containerengine_cluster.this.endpoints[0].public_endpoint}"
    cluster_ca_certificate = base64decode(yamldecode(data.oci_containerengine_cluster_kube_config.this.content).clusters[0].cluster["certificate-authority-data"])
    exec = {
      api_version = "client.authentication.k8s.io/v1beta1"
      command     = "oci"
      args = [
        "ce", "cluster", "generate-token",
        "--cluster-id", oci_containerengine_cluster.this.id,
        "--region", var.region,
        "--profile", var.oci_profile,
      ]
    }
  }
}

data "oci_containerengine_cluster_kube_config" "this" {
  cluster_id = oci_containerengine_cluster.this.id
}

module "mesh" {
  source     = "../../modules/mesh"
  depends_on = [oci_containerengine_node_pool.a1]
}

output "kubeconfig" {
  value = "oci ce cluster create-kubeconfig --cluster-id ${oci_containerengine_cluster.this.id} --region ${var.region} --profile ${var.oci_profile} --file $HOME/.kube/config --token-version 2.0.0 --kube-endpoint PUBLIC_ENDPOINT"
}

output "try_it" {
  value = module.mesh.try_it
}

locals {
  vpc_modules = merge(
    { usw2 = module.vpc_usw2 },
    length(module.vpc_euc1) > 0 ? { euc1 = module.vpc_euc1[0] } : {},
    length(module.vpc_use1) > 0 ? { use1 = module.vpc_use1[0] } : {},
    length(module.vpc_apne1) > 0 ? { apne1 = module.vpc_apne1[0] } : {},
    length(module.vpc_apse1) > 0 ? { apse1 = module.vpc_apse1[0] } : {},
  )
}

output "home_key" {
  value = local.home
}

output "regions" {
  description = "Per enabled region: the AWS region, VPC, subnets and route tables."
  value = {
    for k, m in local.vpc_modules : k => {
      region                  = local.r[k].region
      role                    = local.r[k].role
      vpc_id                  = m.vpc_id
      cidr                    = m.cidr
      azs                     = m.azs
      public_subnet_ids       = m.public_subnet_ids
      private_subnet_ids      = m.private_subnet_ids
      public_route_table_id   = m.public_route_table_id
      private_route_table_ids = m.private_route_table_ids
      nat_public_ips          = m.nat_public_ips
      s3_endpoint_id          = m.s3_endpoint_id
    }
  }
}

output "home_vpc_id" {
  value = module.vpc_usw2.vpc_id
}

output "home_cidr" {
  value = module.vpc_usw2.cidr
}

output "home_public_subnet_ids" {
  value = module.vpc_usw2.public_subnet_ids
}

output "home_private_subnet_ids" {
  value = module.vpc_usw2.private_subnet_ids
}

output "home_private_cidrs" {
  description = "The us-west-2 VPC's private subnet CIDRs (nothing runs in them)."
  value       = module.vpc_usw2.private_cidrs
}

output "home_nat_public_ips" {
  description = "The us-west-2 NAT's addresses: [] with home_nat_mode = none (media's rehearsal switch reads it). The control plane's own: va-network."
  value       = module.vpc_usw2.nat_public_ips
}

output "home_endpoints_security_group_id" {
  description = "null while home_interface_endpoints is empty."
  value       = module.vpc_usw2.endpoints_security_group_id
}

output "edge_cidrs" {
  description = "The media/game VPC CIDRs without us-west-2's (va-network's edge_cidrs has all five)."
  value       = { for k, m in local.vpc_modules : k => m.cidr if k != local.home }
}

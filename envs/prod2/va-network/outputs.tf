# The same names as envs/prod2/network, so the copied va-* stacks change little. Not here: `regions` and `home_key` —
# the media VPCs stay `network`'s, and home_key stays usw2 (where ECR and the build plane live).

output "home_vpc_id" {
  value = module.vpc_home.vpc_id
}

output "home_cidr" {
  value = module.vpc_home.cidr
}

output "home_public_subnet_ids" {
  value = module.vpc_home.public_subnet_ids
}

output "home_private_subnet_ids" {
  value = module.vpc_home.private_subnet_ids
}

output "home_private_cidrs" {
  description = "The home VPC's private subnet CIDRs: the internal ALB's nodes and every ECS task live here."
  value       = module.vpc_home.private_cidrs
}

output "home_nat_public_ips" {
  description = "The control plane's egress addresses (one, with a single NAT)."
  value       = module.vpc_home.nat_public_ips
}

output "home_endpoints_security_group_id" {
  value = module.vpc_home.endpoints_security_group_id
}

output "edge_cidrs" {
  description = "Region key → CIDR of ALL FIVE media VPCs. Unlike `network`'s, it includes usw2: that box is remote from here too."
  value       = { for k, e in local.edges : k => e.cidr }
}

output "ecs_tasks_security_group_id" {
  value = aws_security_group.ecs_tasks.id
}

output "product_task_security_group_ids" {
  description = "Per product (cms, engine, fm): its own task SG. Services carry it beside ecs_tasks; its stores admit only it (SPEC-PROD-NO-CROSSOVER-V1)."
  value       = { for k, sg in aws_security_group.product_tasks : k => sg.id }
}

output "peering_ids" {
  description = "Region key → the peering between the new home and that region's media VPC."
  value = {
    usw2  = module.peer_usw2.id
    euc1  = module.peer_euc1.id
    use1  = aws_vpc_peering_connection.use1.id
    apne1 = module.peer_apne1.id
    apse1 = module.peer_apse1.id
  }
}

output "cluster_name" {
  value = aws_ecs_cluster.this.name
}

output "cluster_arn" {
  value = aws_ecs_cluster.this.arn
}

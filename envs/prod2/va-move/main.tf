# va-move — every TEMPORARY thing of the move to us-east-1 (SPEC-PROD-MOVE-TO-VIRGINIA-V3 B10, B11). Destroyed after the
# bake (G4 row 1): nothing here is part of the control plane, and with it go the temporary rules on the OLD side.
#   main.tf   the states, the switch, what every task here shares, the markers of the move
#   db.tf     the database copy and Valkey tasks (tools/gkoi-move-db)
# It changes nothing in the old stacks: its only us-west-2 resources are the ingress rules in db.tf.

data "terraform_remote_state" "network" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/va-network/terraform.tfstate"
    region = "us-west-2"
  }
}

# The NEW stores (us-east-1).
data "terraform_remote_state" "va_data" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/va-data/terraform.tfstate"
    region = "us-west-2"
  }
}

# The OLD stores (us-west-2).
data "terraform_remote_state" "old_data" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/data/terraform.tfstate"
    region = "us-west-2"
  }
}

locals {
  region     = "us-east-1"
  old_region = "us-west-2"
  net        = data.terraform_remote_state.network.outputs
  new        = data.terraform_remote_state.va_data.outputs
  old        = data.terraform_remote_state.old_data.outputs
  ecr        = "${var.account_id}.dkr.ecr.${local.region}.amazonaws.com"

  # Where the control plane lives: envs/prod2/control-home.json, unless the variable is set (tests). A task here carries
  # the home of the last APPLY of this stack. The switch (S0) does not apply it, so copies stay allowed at S6; the apply
  # at S15 closes them.
  control_home = var.control_home != null ? var.control_home : jsondecode(file("${path.module}/../control-home.json")).home

  assume_ecs_tasks = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Condition = {
        StringEquals = { "aws:SourceAccount" = var.account_id }
        ArnLike      = { "aws:SourceArn" = "arn:aws:ecs:${local.region}:${var.account_id}:*" }
      }
    }]
  })
}

# The gateway endpoint's address list: ECR image layers come from S3.
data "aws_ec2_managed_prefix_list" "s3" {
  name = "com.amazonaws.${local.region}.s3"
}

# The markers of the move, one flat JSON object: db.<product>, efs.<name>, boxes. The tools write it, never Terraform; the
# start of the new services reads it. Made here so that a destroyed move leaves no stale "final" behind.
resource "aws_ssm_parameter" "state" {
  name        = "/gkoi/prod2/move/state"
  description = "The move's markers (JSON). Written by tools/gkoi-move-*, never by Terraform."
  type        = "String"
  value       = "{}"

  lifecycle {
    ignore_changes = [value]
    precondition {
      condition     = contains(["usw2", "use1"], local.control_home)
      error_message = "envs/prod2/control-home.json: home must be usw2 or use1."
    }
  }
}

locals {
  gateway_ssm_prefix = "/platform/ai-gateway/${var.environment}"
}

data "aws_ssm_parameter" "vpc_id" {
  name = "${local.gateway_ssm_prefix}/vpc_id"
}

data "aws_ssm_parameter" "vpc_cidr" {
  name = "${local.gateway_ssm_prefix}/vpc_cidr"
}

data "aws_ssm_parameter" "private_app_subnet_ids" {
  name = "${local.gateway_ssm_prefix}/private_app_subnet_ids"
}

data "aws_ssm_parameter" "private_data_subnet_ids" {
  name = "${local.gateway_ssm_prefix}/private_data_subnet_ids"
}

data "aws_ssm_parameter" "internal_alb_dns_name" {
  name = "${local.gateway_ssm_prefix}/internal_alb_dns_name"
}

data "aws_ssm_parameter" "master_key_secret_arn" {
  name = "${local.gateway_ssm_prefix}/master_key_secret_arn"
}

locals {
  vpc_id                  = data.aws_ssm_parameter.vpc_id.value
  vpc_cidr                = data.aws_ssm_parameter.vpc_cidr.value
  private_app_subnet_ids  = split(",", data.aws_ssm_parameter.private_app_subnet_ids.value)
  private_data_subnet_ids = split(",", data.aws_ssm_parameter.private_data_subnet_ids.value)
  litellm_endpoint_url    = "http://${data.aws_ssm_parameter.internal_alb_dns_name.value}"
}

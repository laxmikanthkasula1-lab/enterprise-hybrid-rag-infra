# environments/prod/main.tf
module "storage_vector" {
  source = "../../modules/storage-vector"

  name_prefix             = "${var.project_prefix}-${var.environment}"
  vpc_id                  = local.vpc_id
  vpc_cidr                = local.vpc_cidr
  private_data_subnet_ids = local.private_data_subnet_ids
}

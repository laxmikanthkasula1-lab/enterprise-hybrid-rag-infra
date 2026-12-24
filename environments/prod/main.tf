# environments/prod/main.tf
module "storage_vector" {
  source = "../../modules/storage-vector"

  name_prefix             = "${var.project_prefix}-${var.environment}"
  vpc_id                  = local.vpc_id
  vpc_cidr                = local.vpc_cidr
  private_data_subnet_ids = local.private_data_subnet_ids
}

module "ingestion_pipeline" {
  source = "../../modules/ingestion-pipeline"

  name_prefix                   = "${var.project_prefix}-${var.environment}"
  vpc_id                        = local.vpc_id
  private_app_subnet_ids        = local.private_app_subnet_ids
  kms_key_arn                   = module.storage_vector.kms_key_arn
  documents_bucket_name         = module.storage_vector.raw_documents_bucket_name
  documents_bucket_arn          = module.storage_vector.raw_documents_bucket_arn
  aurora_cluster_endpoint       = module.storage_vector.aurora_cluster_endpoint
  aurora_secret_arn             = module.storage_vector.aurora_secret_arn
  litellm_endpoint_url          = local.litellm_endpoint_url
  litellm_master_key_secret_arn = data.aws_ssm_parameter.master_key_secret_arn.value
}

module "retrieval_api" {
  source = "../../modules/retrieval-api"

  name_prefix                   = "${var.project_prefix}-${var.environment}"
  vpc_id                        = local.vpc_id
  vpc_cidr                      = local.vpc_cidr
  private_app_subnet_ids        = local.private_app_subnet_ids
  ecs_cluster_id                = module.ingestion_pipeline.ecs_cluster_id
  kms_key_arn                   = module.storage_vector.kms_key_arn
  aurora_cluster_endpoint       = module.storage_vector.aurora_cluster_endpoint
  aurora_secret_arn             = module.storage_vector.aurora_secret_arn
  litellm_endpoint_url          = local.litellm_endpoint_url
  litellm_master_key_secret_arn = data.aws_ssm_parameter.master_key_secret_arn.value
}



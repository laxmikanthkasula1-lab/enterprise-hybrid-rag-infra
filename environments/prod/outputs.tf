# environments/prod/outputs.tf
output "raw_documents_bucket_name" {
  value = module.storage_vector.raw_documents_bucket_name
}

output "aurora_cluster_endpoint" {
  value = module.storage_vector.aurora_cluster_endpoint
}

output "aurora_secret_arn" {
  value = module.storage_vector.aurora_secret_arn
}

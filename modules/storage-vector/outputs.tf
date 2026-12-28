output "kms_key_arn" {
  value = aws_kms_key.rag_data.arn
}

output "raw_documents_bucket_name" {
  value = aws_s3_bucket.documents.id
}

output "raw_documents_bucket_arn" {
  value = aws_s3_bucket.documents.arn
}

output "aurora_cluster_endpoint" {
  value = aws_db_instance.pgvector.address
}

output "aurora_secret_arn" {
  value = aws_secretsmanager_secret.db_secret.arn
}

output "aurora_security_group_id" {
  value = aws_security_group.aurora.id
}

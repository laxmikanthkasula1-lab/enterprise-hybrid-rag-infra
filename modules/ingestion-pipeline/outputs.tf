output "ecs_cluster_id" {
  value = aws_ecs_cluster.rag.id
}

output "ecs_cluster_name" {
  value = aws_ecs_cluster.rag.name
}

output "ingestion_queue_url" {
  value = aws_sqs_queue.ingestion.id
}

output "worker_ecr_repository_url" {
  value = aws_ecr_repository.worker.repository_url
}

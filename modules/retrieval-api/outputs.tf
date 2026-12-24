output "retrieval_alb_dns_name" {
  value = aws_lb.retrieval.dns_name
}

output "api_ecr_repository_url" {
  value = aws_ecr_repository.api.repository_url
}

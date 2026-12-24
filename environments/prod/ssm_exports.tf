# Publishes Repo 2's retrieval_alb_dns_name to SSM for Repo 3
resource "aws_ssm_parameter" "retrieval_alb_dns" {
  name        = "/platform/hybrid-rag/${var.environment}/retrieval_alb_dns_name"
  description = "Internal ALB DNS for Enterprise Hybrid RAG Retrieval API"
  type        = "String"
  value       = module.retrieval_api.retrieval_alb_dns_name
}
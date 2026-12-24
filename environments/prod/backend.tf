terraform {
  backend "s3" {
    bucket       = "tfstate-enterprise-ai-platform-726701726025"
    key          = "hybrid-rag/prod/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }
}

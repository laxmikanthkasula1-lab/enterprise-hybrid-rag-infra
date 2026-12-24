variable "name_prefix" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "private_app_subnet_ids" {
  type = list(string)
}

variable "kms_key_arn" {
  type = string
}

variable "documents_bucket_name" {
  type = string
}

variable "documents_bucket_arn" {
  type = string
}

variable "aurora_cluster_endpoint" {
  type = string
}

variable "aurora_secret_arn" {
  type = string
}

variable "litellm_endpoint_url" {
  type = string
}

variable "litellm_master_key_secret_arn" {
  type = string
}

data "aws_caller_identity" "current" {}

# 1. KMS Key for RAG Storage & Vector DB
resource "aws_kms_key" "rag_data" {
  description             = "KMS key for ${var.name_prefix} S3 documents and Aurora pgvector"
  deletion_window_in_days = 7
  enable_key_rotation     = true
}

resource "aws_kms_alias" "rag_data" {
  name          = "alias/${var.name_prefix}-data"
  target_key_id = aws_kms_key.rag_data.key_id
}

# 2. S3 Raw & Processed Document Bucket
resource "aws_s3_bucket" "documents" {
  bucket        = "${var.name_prefix}-docs-${data.aws_caller_identity.current.account_id}"
  force_destroy = true
}

resource "aws_s3_bucket_versioning" "documents" {
  bucket = aws_s3_bucket.documents.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "documents" {
  bucket = aws_s3_bucket.documents.id
  rule {
    apply_server_side_encryption_by_default {
      kms_master_key_id = aws_kms_key.rag_data.arn
      sse_algorithm     = "aws:kms"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "documents" {
  bucket                  = aws_s3_bucket.documents.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_notification" "documents_eventbridge" {
  bucket      = aws_s3_bucket.documents.id
  eventbridge = true
}

# 3. Aurora PostgreSQL Serverless v2 (pgvector + tsvector hybrid search)
resource "aws_db_subnet_group" "aurora" {
  name       = "${var.name_prefix}-aurora-subnets"
  subnet_ids = var.private_data_subnet_ids
}

resource "aws_security_group" "aurora" {
  name        = "${var.name_prefix}-aurora-sg"
  description = "Allow PostgreSQL access strictly from internal VPC CIDR"
  vpc_id      = var.vpc_id

  ingress {
    description = "PostgreSQL from VPC"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_rds_cluster" "pgvector" {
  cluster_identifier            = "${var.name_prefix}-pgvector"
  engine                        = "aurora-postgresql"
  engine_mode                   = "provisioned"
  engine_version                = "16.4"
  database_name                 = "hybrid_rag"
  master_username               = "rag_admin"
  manage_master_user_password   = true
  master_user_secret_kms_key_id = aws_kms_key.rag_data.arn

  db_subnet_group_name   = aws_db_subnet_group.aurora.name
  vpc_security_group_ids = [aws_security_group.aurora.id]
  storage_encrypted      = true
  kms_key_id             = aws_kms_key.rag_data.arn
  skip_final_snapshot    = true

  serverlessv2_scaling_configuration {
    min_capacity = 0.5
    max_capacity = 2.0
  }
}

resource "aws_rds_cluster_instance" "pgvector_writer" {
  identifier         = "${var.name_prefix}-pgvector-writer-1"
  cluster_identifier = aws_rds_cluster.pgvector.id
  instance_class     = "db.serverless"
  engine             = aws_rds_cluster.pgvector.engine
  engine_version     = aws_rds_cluster.pgvector.engine_version
}

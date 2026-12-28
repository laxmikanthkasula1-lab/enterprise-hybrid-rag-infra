resource "random_password" "aurora" {
  length  = 24
  special = false
}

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

resource "aws_db_instance" "pgvector" {
  identifier             = "${var.name_prefix}-pgvector"
  engine                 = "postgres"
  engine_version         = "16"
  instance_class         = "db.t4g.micro"
  allocated_storage      = 20
  storage_encrypted      = true
  db_name                = "hybrid_rag"
  username               = "rag_admin"
  password               = random_password.aurora.result
  db_subnet_group_name   = aws_db_subnet_group.aurora.name
  vpc_security_group_ids = [aws_security_group.aurora.id]
  skip_final_snapshot    = true
  publicly_accessible    = false
}


resource "aws_secretsmanager_secret" "db_secret" {
  name                    = "${var.name_prefix}-pgvector-secret"
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "db_secret" {
  secret_id = aws_secretsmanager_secret.db_secret.id
  secret_string = jsonencode({
    username = aws_db_instance.pgvector.username
    password = random_password.aurora.result
    host     = aws_db_instance.pgvector.address
    port     = 5432
    dbname   = aws_db_instance.pgvector.db_name
  })
}

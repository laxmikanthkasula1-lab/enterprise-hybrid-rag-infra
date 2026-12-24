# 1. ECR Repository for Retrieval API
resource "aws_ecr_repository" "api" {
  name                 = "${var.name_prefix}-retrieval-api"
  image_tag_mutability = "MUTABLE"
  force_delete         = true

  image_scanning_configuration {
    scan_on_push = true
  }
}

# 2. Security Groups (Internal ALB -> ECS Fargate Task)
resource "aws_security_group" "alb" {
  name        = "${var.name_prefix}-retrieval-alb-sg"
  description = "Allow HTTP traffic from internal VPC CIDR to Retrieval ALB"
  vpc_id      = var.vpc_id

  ingress {
    description = "HTTP from VPC"
    from_port   = 80
    to_port     = 80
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

resource "aws_security_group" "api_task" {
  name        = "${var.name_prefix}-retrieval-task-sg"
  description = "Allow port 8000 strictly from Retrieval ALB"
  vpc_id      = var.vpc_id

  ingress {
    description     = "FastAPI port from ALB"
    from_port       = 8000
    to_port         = 8000
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# 3. Internal Application Load Balancer & Target Group
resource "aws_lb" "retrieval" {
  name               = "${var.name_prefix}-rag-alb"
  internal           = true
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = var.private_app_subnet_ids
}

resource "aws_lb_target_group" "retrieval" {
  name        = "${var.name_prefix}-rag-tg"
  port        = 8000
  protocol    = "HTTP"
  vpc_id      = var.vpc_id
  target_type = "ip"

  health_check {
    path                = "/health"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
    matcher             = "200"
  }
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.retrieval.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.retrieval.arn
  }
}

# 4. IAM Roles & CloudWatch Logs
resource "aws_cloudwatch_log_group" "api" {
  name              = "/ecs/${var.name_prefix}-retrieval-api"
  retention_in_days = 14
}

resource "aws_iam_role" "ecs_execution" {
  name = "${var.name_prefix}-api-exec-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ecs_execution_default" {
  role       = aws_iam_role.ecs_execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_iam_role" "api_task" {
  name = "${var.name_prefix}-api-task-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "api_permissions" {
  name = "${var.name_prefix}-api-least-privilege"
  role = aws_iam_role.api_task.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue"]
        Resource = [var.aurora_secret_arn, var.litellm_master_key_secret_arn]
      },
      {
        Effect   = "Allow"
        Action   = ["kms:Decrypt"]
        Resource = [var.kms_key_arn]
      }
    ]
  })
}

# 5. ECS Fargate Service
resource "aws_ecs_task_definition" "api" {
  family                   = "${var.name_prefix}-retrieval-api"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = "1024"
  memory                   = "2048"
  execution_role_arn       = aws_iam_role.ecs_execution.arn
  task_role_arn            = aws_iam_role.api_task.arn

  container_definitions = jsonencode([
    {
      name      = "retrieval-api"
      image     = "${aws_ecr_repository.api.repository_url}:latest"
      essential = true
      portMappings = [
        {
          containerPort = 8000
          protocol      = "tcp"
        }
      ]
      environment = [
        { name = "AURORA_HOST", value = var.aurora_cluster_endpoint },
        { name = "AURORA_DB", value = "hybrid_rag" },
        { name = "AURORA_SECRET_ARN", value = var.aurora_secret_arn },
        { name = "LITELLM_BASE_URL", value = var.litellm_endpoint_url },
        { name = "LITELLM_SECRET_ARN", value = var.litellm_master_key_secret_arn },
        { name = "EMBEDDING_MODEL", value = "amazon.titan-embed-text-v2:0" },
        { name = "CHAT_MODEL", value = "anthropic.claude-3-5-sonnet-20240620-v1:0" }
      ]
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.api.name
          "awslogs-region"        = "us-east-1"
          "awslogs-stream-prefix" = "api"
        }
      }
    }
  ])
}

resource "aws_ecs_service" "api" {
  name            = "${var.name_prefix}-retrieval-api"
  cluster         = var.ecs_cluster_id
  task_definition = aws_ecs_task_definition.api.arn
  desired_count   = 1
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = var.private_app_subnet_ids
    security_groups  = [aws_security_group.api_task.id]
    assign_public_ip = false
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.retrieval.arn
    container_name   = "retrieval-api"
    container_port   = 8000
  }

  depends_on = [aws_lb_listener.http]
}

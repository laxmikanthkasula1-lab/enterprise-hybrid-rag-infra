#!/usr/bin/env bash
set -euo pipefail

AWS_REGION="${AWS_REGION:-us-east-1}"
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
ECR_REGISTRY="${ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"
PREFIX="ent-hybrid-rag-prod"

echo "Logging into ECR: ${ECR_REGISTRY}..."
aws ecr get-login-password --region "${AWS_REGION}" | docker login --username AWS --password-stdin "${ECR_REGISTRY}"

echo "Building & pushing ingestion-worker..."
docker build -t "${ECR_REGISTRY}/${PREFIX}-ingestion-worker:latest" ./services/ingestion-worker
docker push "${ECR_REGISTRY}/${PREFIX}-ingestion-worker:latest"

echo "Building & pushing retrieval-api..."
docker build -t "${ECR_REGISTRY}/${PREFIX}-retrieval-api:latest" ./services/retrieval-api
docker push "${ECR_REGISTRY}/${PREFIX}-retrieval-api:latest"

echo "Both images pushed successfully!"

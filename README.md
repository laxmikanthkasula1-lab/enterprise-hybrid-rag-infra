# Enterprise Hybrid RAG & Document Ingestion Pipeline (`enterprise-hybrid-rag-infra`)

**Layer 2 of the 3-Repo Enterprise AI Platform on AWS**

This repository provisions a completely private, event-driven Hybrid Retrieval-Augmented Generation (RAG) data plane using Terraform. It consumes shared networking and LLM gateway services from **Repo 1 (`enterprise-ai-gateway-infra`)** via AWS SSM Parameter Store and exposes a citation-enforced retrieval API for **Repo 3 (`enterprise-llmops-agents-infra`)**.

---

## Architecture

```mermaid
flowchart LR
    subgraph Repo1["Repo 1: AI Gateway (Shared Platform)"]
        SSM[SSM Parameter Store]
        ALB1[Internal LiteLLM ALB]
    end

    subgraph Repo2["Repo 2: Hybrid RAG Data Plane"]
        S3[(S3 Raw Docs\nKMS Encrypted)] -->|Object Created| EB[EventBridge]
        EB --> SQS[SQS Queue + DLQ]
        SQS -->|Auto-Scaling| Worker[ECS Fargate\nIngestion Worker]
        Worker -->|Embeddings| ALB1
        Worker -->|Upsert Vectors + TSV| Aurora[(RDS PostgreSQL 16\npgvector + tsvector)]
        
        Client[Internal App / Repo 3 Agent] --> ALB2[Internal Retrieval ALB]
        ALB2 --> API[ECS Fargate\nFastAPI Retrieval API]
        API -->|Hybrid RRF SQL + Rerank| Aurora
        API -->|Citation Synthesis| ALB1
    end
```

---

## Key Engineering Highlights
* **Zero-Coupling Multi-Repo Discovery:** Reads VPC IDs, isolated subnets, and LiteLLM endpoints dynamically from `/platform/ai-gateway/prod/*` in SSM Parameter Store and exports `/platform/hybrid-rag/prod/retrieval_alb_dns_name` for downstream consumers.
* **True Hybrid Search (RRF):** Combines dense `pgvector` HNSW cosine similarity with PostgreSQL native `tsvector` GIN full-text ranking via Reciprocal Rank Fusion (RRF), followed by cross-encoder reranking (`BAAI/bge-reranker-base`).
* **Backpressure & Resilience:** Asynchronous S3 → EventBridge → SQS ingestion with Dead-Letter Queues (`maxReceiveCount = 3`) and SQS backlog target-tracking autoscaling (`1–5` Fargate tasks).
* **Resilient Embedding Strategy:** Routes embeddings through Repo 1's LiteLLM gateway (`amazon.titan-embed-text-v2:0`, 1024-dim) with an automatic local `BAAI/bge-large-en-v1.5` (1024-dim) fallback.

---

## Remote State Bootstrap (Terraform Chicken-and-Egg Pattern)
Because Terraform cannot create the S3 bucket that stores its own remote state during `terraform init`—and managing the state bucket inside an environment stack risks state loss during `terraform destroy`—state storage is provisioned once out-of-band via `scripts/bootstrap-backend.sh`:

* **Shared State Bucket:** `tfstate-enterprise-ai-platform-<account-id>` (versioned, AES256-encrypted, public access blocked)
* **Native S3 State Locking:** Uses Terraform `>= 1.10` `use_lockfile = true` (`.tflock`), eliminating the need for a separate DynamoDB lock table
* **Isolated State Keys Across Repos:**
  * Repo 1: `ai-gateway/prod/terraform.tfstate`
  * Repo 2: `hybrid-rag/prod/terraform.tfstate`
  * Repo 3: `llmops-agents/prod/terraform.tfstate`

Run once per AWS account before initializing any repository:
```bash
./scripts/bootstrap-backend.sh
```

---

## Deployment Order

### Prerequisites
* **Repo 1 (`enterprise-ai-gateway-infra`)** applied in `us-east-1` so `/platform/ai-gateway/prod/*` SSM parameters exist.
* Terraform `>= 1.10.0`, AWS CLI v2, and Docker Desktop running.

### Step-by-Step Deployment
1. **Bootstrap Remote State (if not already created by Repo 1):**
   ```bash
   ./scripts/bootstrap-backend.sh
   ```
2. **Initialize Terraform & Create ECR Repositories First:**
   ```bash
   cd environments/prod
   terraform init
   terraform apply -target=module.ingestion_pipeline.aws_ecr_repository.worker -target=module.retrieval_api.aws_ecr_repository.api
   ```
3. **Build & Push Container Images to ECR:**
   ```bash
   cd ../..
   ./scripts/push_images.sh
   ```
4. **Provision the Full Hybrid RAG Stack:**
   ```bash
   cd environments/prod
   terraform apply
   ```
5. **Verify & Benchmark Retrieval Latency (from inside VPC):**
   ```bash
   python ../../scripts/benchmark_rag.py --base-url "http://\$(terraform output -raw retrieval_alb_dns_name)"
   ```

## Async Ingestion & Hybrid Retrieval Flow

```mermaid
sequenceDiagram
    autonumber
    actor User as Data Producer / Agent
    participant S3 as S3 Docs Bucket
    participant EB as EventBridge + SQS
    participant Worker as Ingestion Worker (Fargate)
    participant PG as RDS PostgreSQL 16 (pgvector)
    participant ALB as Internal Retrieval ALB
    participant API as FastAPI Retrieval API

    rect rgb(255, 248, 235)
        Note over User,PG: Asynchronous Document Indexing Pipeline
        User->>S3: Upload document (PDF / TXT / MD)
        S3->>EB: ObjectCreated event
        EB->>Worker: Poll SQS message
        Worker->>S3: Download & chunk document
        Worker->>Worker: Generate 1024-d embeddings (fastembed)
        Worker->>PG: Upsert chunks + HNSW & tsvector indexes
    end

    rect rgb(235, 245, 255)
        Note over User,API: Low-Latency Hybrid Search Flow
        User->>ALB: POST /v1/retrieve (query, top_k)
        ALB->>API: Forward search request
        API->>API: Encode query vector locally
        API->>PG: Execute Semantic + Keyword RRF query
        PG-->>API: Fused top-K document chunks
        API-->>User: HTTP 200 OK (ranked chunks & metadata)
    end
```

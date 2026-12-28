import json
import logging
import os
import signal
from typing import List

import boto3
import psycopg
import pymupdf
from openai import OpenAI
from pgvector.psycopg import register_vector

logging.basicConfig(
    level=logging.INFO,
    format='{"timestamp": "%(asctime)s", "level": "%(levelname)s", "message": "%(message)s"}'
)
logger = logging.getLogger("ingestion-worker")

RUNNING = True
_local_embedder = None


def handle_sigterm(signum, frame):
    global RUNNING
    logger.info("Received shutdown signal, finishing current batch...")
    RUNNING = False


signal.signal(signal.SIGTERM, handle_sigterm)
signal.signal(signal.SIGINT, handle_sigterm)


def get_secret_json(secrets_client, secret_arn: str) -> dict:
    resp = secrets_client.get_secret_value(SecretId=secret_arn)
    raw = resp["SecretString"].strip()
    return json.loads(raw) if raw.startswith("{") else {"master_key": raw, "api_key": raw}


def get_db_connection(secrets_client, host: str, dbname: str, secret_arn: str):
    creds = get_secret_json(secrets_client, secret_arn)
    conn = psycopg.connect(
        host=host,
        dbname=dbname,
        user=creds["username"],
        password=creds["password"],
        port=5432,
        sslmode="require",
        autocommit=True,
    )
    with conn.cursor() as cur:
        cur.execute("CREATE EXTENSION IF NOT EXISTS vector;")
    register_vector(conn)
    return conn


def ensure_schema(conn):
    with conn.cursor() as cur:
        cur.execute("CREATE EXTENSION IF NOT EXISTS vector;")
        cur.execute("""
            CREATE TABLE IF NOT EXISTS documents (
                doc_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
                s3_bucket TEXT NOT NULL,
                s3_key TEXT NOT NULL UNIQUE,
                etag TEXT,
                status TEXT NOT NULL DEFAULT 'INDEXED',
                metadata JSONB DEFAULT '{}'::jsonb,
                created_at TIMESTAMPTZ DEFAULT NOW(),
                updated_at TIMESTAMPTZ DEFAULT NOW()
            );
        """)
        cur.execute("""
            CREATE TABLE IF NOT EXISTS document_chunks (
                chunk_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
                doc_id UUID NOT NULL REFERENCES documents(doc_id) ON DELETE CASCADE,
                chunk_index INT NOT NULL,
                content TEXT NOT NULL,
                embedding vector(1024),
                content_tsv tsvector GENERATED ALWAYS AS (to_tsvector('english', content)) STORED,
                metadata JSONB DEFAULT '{}'::jsonb,
                created_at TIMESTAMPTZ DEFAULT NOW()
            );
        """)
        cur.execute("""
            CREATE INDEX IF NOT EXISTS idx_chunks_embedding_hnsw
            ON document_chunks USING hnsw (embedding vector_cosine_ops)
            WITH (m = 16, ef_construction = 64);
        """)
        cur.execute("""
            CREATE INDEX IF NOT EXISTS idx_chunks_content_tsv
            ON document_chunks USING gin (content_tsv);
        """)
    logger.info("Verified Aurora pgvector + tsvector hybrid schema.")


def extract_text(s3_client, bucket: str, key: str) -> str:
    obj = s3_client.get_object(Bucket=bucket, Key=key)
    raw_bytes = obj["Body"].read()

    if key.lower().endswith(".pdf"):
        doc = pymupdf.open(stream=raw_bytes, filetype="pdf")
        pages = [page.get_text("text") for page in doc]
        return "\n\n".join(pages)
    return raw_bytes.decode("utf-8", errors="ignore")


def chunk_text(text: str, chunk_size: int = 1200, overlap: int = 200) -> List[str]:
    clean = " ".join(text.split())
    if not clean:
        return []
    chunks = []
    start = 0
    while start < len(clean):
        end = min(start + chunk_size, len(clean))
        chunks.append(clean[start:end])
        if end == len(clean):
            break
        start += chunk_size - overlap
    return chunks


def get_embeddings(texts: List[str], litellm_client: OpenAI, model_name: str) -> List[List[float]]:
    global _local_embedder
    try:
        resp = litellm_client.embeddings.create(
            model=model_name,
            input=texts,
            dimensions=1024,
        )
        return [item.embedding for item in resp.data]
    except Exception as exc:
        logger.warning(f"LiteLLM embedding failed ({exc}); falling back to local BAAI/bge-large-en-v1.5 (1024-dim)")
        if _local_embedder is None:
            from fastembed import TextEmbedding
            _local_embedder = TextEmbedding(model_name="BAAI/bge-large-en-v1.5")
        return [vec.tolist() for vec in _local_embedder.embed(texts)]


def process_s3_event(detail: dict, s3_client, conn, litellm_client: OpenAI, model_name: str):
    bucket = detail["bucket"]["name"]
    key = detail["object"]["key"]
    etag = detail["object"].get("e-tag", "")

    logger.info(f"Processing document s3://{bucket}/{key}")
    text = extract_text(s3_client, bucket, key)
    chunks = chunk_text(text)
    if not chunks:
        logger.warning(f"No extractable text found in {key}, skipping.")
        return

    embeddings = get_embeddings(chunks, litellm_client, model_name)

    with conn.cursor() as cur:
        cur.execute("""
            INSERT INTO documents (s3_bucket, s3_key, etag, status, updated_at)
            VALUES (%s, %s, %s, 'INDEXED', NOW())
            ON CONFLICT (s3_key) DO UPDATE
            SET etag = EXCLUDED.etag, status = 'INDEXED', updated_at = NOW()
            RETURNING doc_id;
        """, (bucket, key, etag))
        doc_id = cur.fetchone()[0]

        cur.execute("DELETE FROM document_chunks WHERE doc_id = %s;", (doc_id,))

        for idx, (chunk_str, emb) in enumerate(zip(chunks, embeddings)):
            cur.execute("""
                INSERT INTO document_chunks (doc_id, chunk_index, content, embedding, metadata)
                VALUES (%s, %s, %s, %s, %s::jsonb);
            """, (doc_id, idx, chunk_str, emb, json.dumps({"source": key, "chunk_index": idx})))

    logger.info(f"Indexed {len(chunks)} chunks for {key} (doc_id={doc_id})")


def main():
    aws_region = os.getenv("AWS_REGION", "us-east-1")
    sqs_queue_url = os.environ["SQS_QUEUE_URL"]
    aurora_host = os.environ["AURORA_HOST"]
    aurora_db = os.getenv("AURORA_DB", "hybrid_rag")
    aurora_secret_arn = os.environ["AURORA_SECRET_ARN"]
    litellm_base_url = os.environ["LITELLM_BASE_URL"]
    litellm_secret_arn = os.environ["LITELLM_SECRET_ARN"]
    embedding_model = os.getenv("EMBEDDING_MODEL", "amazon.titan-embed-text-v2:0")

    sqs_client = boto3.client("sqs", region_name=aws_region)
    s3_client = boto3.client("s3", region_name=aws_region)
    secrets_client = boto3.client("secretsmanager", region_name=aws_region)

    litellm_secret = get_secret_json(secrets_client, litellm_secret_arn)
    api_key = litellm_secret.get("master_key") or litellm_secret.get("LITELLM_MASTER_KEY")
    litellm_client = OpenAI(base_url=f"{litellm_base_url}/v1", api_key=api_key)

    conn = get_db_connection(secrets_client, aurora_host, aurora_db, aurora_secret_arn)
    ensure_schema(conn)

    logger.info(f"Polling SQS queue: {sqs_queue_url}")
    while RUNNING:
        resp = sqs_client.receive_message(
            QueueUrl=sqs_queue_url,
            MaxNumberOfMessages=5,
            WaitTimeSeconds=20,
        )
        for msg in resp.get("Messages", []):
            try:
                body = json.loads(msg["Body"])
                if "detail" in body:
                    process_s3_event(body["detail"], s3_client, conn, litellm_client, embedding_model)
                sqs_client.delete_message(QueueUrl=sqs_queue_url, ReceiptHandle=msg["ReceiptHandle"])
            except Exception as err:
                logger.error(f"Failed processing SQS message: {err}")


if __name__ == "__main__":
    main()

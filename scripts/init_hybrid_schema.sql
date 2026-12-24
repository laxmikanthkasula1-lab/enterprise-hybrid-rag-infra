-- Enable pgvector extension
CREATE EXTENSION IF NOT EXISTS vector;

-- Parent document registry (tracks S3 object versions and ingestion status)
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

-- Hybrid chunks table: stores 1536-dim (or 1024-dim) embeddings + generated tsvector
CREATE TABLE IF NOT EXISTS document_chunks (
    chunk_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    doc_id UUID NOT NULL REFERENCES documents(doc_id) ON DELETE CASCADE,
    chunk_index INT NOT NULL,
    content TEXT NOT NULL,
    embedding vector(1536),
    content_tsv tsvector GENERATED ALWAYS AS (to_tsvector('english', content)) STORED,
    metadata JSONB DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ DEFAULT NOW()
);

-- HNSW index for fast approximate nearest-neighbor cosine similarity
CREATE INDEX IF NOT EXISTS idx_chunks_embedding_hnsw
    ON document_chunks USING hnsw (embedding vector_cosine_ops)
    WITH (m = 16, ef_construction = 64);

-- GIN index for fast lexical full-text keyword search
CREATE INDEX IF NOT EXISTS idx_chunks_content_tsv
    ON document_chunks USING gin (content_tsv);

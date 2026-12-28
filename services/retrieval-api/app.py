import json
import logging
import os
from typing import Any, Dict, List, Optional

import boto3
import psycopg
from fastapi import FastAPI, HTTPException
from openai import OpenAI
from pgvector.psycopg import register_vector
from pydantic import BaseModel, Field

logging.basicConfig(
    level=logging.INFO,
    format='{"timestamp": "%(asctime)s", "level": "%(levelname)s", "message": "%(message)s"}'
)
logger = logging.getLogger("retrieval-api")

app = FastAPI(
    title="Enterprise Hybrid RAG Retrieval API",
    version="1.0.0",
    description="Hybrid Vector + Lexical RRF Retrieval & Reranking Service",
)

_local_embedder = None
_reranker = None


class RetrieveRequest(BaseModel):
    query: str = Field(..., min_length=2, description="User search query")
    top_k: int = Field(default=5, ge=1, le=20, description="Final chunks to return after reranking")
    candidate_pool: int = Field(default=20, ge=5, le=50, description="RRF candidates fed into reranker")
    use_reranker: bool = Field(default=True, description="Apply cross-encoder reranking")


class RetrievedChunk(BaseModel):
    chunk_id: str
    source: str
    chunk_index: int
    content: str
    rrf_score: float
    rerank_score: Optional[float] = None


class RetrieveResponse(BaseModel):
    query: str
    results: List[RetrievedChunk]


class QueryRequest(BaseModel):
    query: str = Field(..., min_length=2)
    top_k: int = Field(default=5, ge=1, le=15)


class QueryResponse(BaseModel):
    query: str
    answer: str
    citations: List[RetrievedChunk]


def get_secret_json(secrets_client, secret_arn: str) -> dict:
    resp = secrets_client.get_secret_value(SecretId=secret_arn)
    raw = resp["SecretString"].strip()
    return json.loads(raw) if raw.startswith("{") else {"master_key": raw, "api_key": raw}


def get_clients() -> Dict[str, Any]:
    aws_region = os.getenv("AWS_REGION", "us-east-1")
    secrets_client = boto3.client("secretsmanager", region_name=aws_region)

    aurora_creds = get_secret_json(secrets_client, os.environ["AURORA_SECRET_ARN"])
    conn = psycopg.connect(
        host=os.environ["AURORA_HOST"],
        dbname=os.getenv("AURORA_DB", "hybrid_rag"),
        user=aurora_creds["username"],
        password=aurora_creds["password"],
        port=5432,
        sslmode="require",
        autocommit=True,
    )
    register_vector(conn)

    litellm_secret = get_secret_json(secrets_client, os.environ["LITELLM_SECRET_ARN"])
    api_key = litellm_secret.get("master_key") or litellm_secret.get("LITELLM_MASTER_KEY")
    litellm_client = OpenAI(base_url=f"{os.environ['LITELLM_BASE_URL']}/v1", api_key=api_key)

    return {"db": conn, "llm": litellm_client}


def embed_query(text: str, litellm_client: OpenAI) -> List[float]:
    global _local_embedder
    model_name = os.getenv("EMBEDDING_MODEL", "amazon.titan-embed-text-v2:0")
    try:
        resp = litellm_client.embeddings.create(
            model=model_name,
            input=[text],
            dimensions=1024,
        )
        return resp.data[0].embedding
    except Exception as exc:
        logger.warning(f"LiteLLM query embedding failed ({exc}); using local BAAI/bge-large-en-v1.5")
        if _local_embedder is None:
            from fastembed import TextEmbedding
            _local_embedder = TextEmbedding(model_name="BAAI/bge-large-en-v1.5")
        return next(_local_embedder.embed([text])).tolist()


def rerank_chunks(query: str, chunks: List[RetrievedChunk], top_k: int) -> List[RetrievedChunk]:
    global _reranker
    if not chunks:
        return []
    if _reranker is None:
        from fastembed.rerank.cross_encoder import TextCrossEncoder
        _reranker = TextCrossEncoder(model_name="BAAI/bge-reranker-base")

    passages = [c.content for c in chunks]
    scores = list(_reranker.rerank(query, passages))
    for chunk, score in zip(chunks, scores):
        chunk.rerank_score = float(score)

    ranked = sorted(chunks, key=lambda c: c.rerank_score or 0.0, reverse=True)
    return ranked[:top_k]


def hybrid_rrf_search(conn, query_text: str, query_vec: List[float], limit: int = 20, k_rrf: int = 60) -> List[RetrievedChunk]:
    sql = """
    WITH vector_search AS (
        SELECT
            c.chunk_id,
            d.s3_key AS source,
            c.chunk_index,
            c.content,
            ROW_NUMBER() OVER (ORDER BY c.embedding <=> %s::vector ASC) AS rank_vec
        FROM document_chunks c
        JOIN documents d ON c.doc_id = d.doc_id
        ORDER BY c.embedding <=> %s::vector ASC
        LIMIT %s
    ),
    keyword_search AS (
        SELECT
            c.chunk_id,
            d.s3_key AS source,
            c.chunk_index,
            c.content,
            ROW_NUMBER() OVER (ORDER BY ts_rank_cd(c.content_tsv, plainto_tsquery('english', %s)) DESC) AS rank_kw
        FROM document_chunks c
        JOIN documents d ON c.doc_id = d.doc_id
        WHERE c.content_tsv @@ plainto_tsquery('english', %s)
        ORDER BY ts_rank_cd(c.content_tsv, plainto_tsquery('english', %s)) DESC
        LIMIT %s
    )
    SELECT
        COALESCE(v.chunk_id, k.chunk_id)::text AS chunk_id,
        COALESCE(v.source, k.source) AS source,
        COALESCE(v.chunk_index, k.chunk_index) AS chunk_index,
        COALESCE(v.content, k.content) AS content,
        (COALESCE(1.0 / (%s + v.rank_vec), 0.0) + COALESCE(1.0 / (%s + k.rank_kw), 0.0)) AS rrf_score
    FROM vector_search v
    FULL OUTER JOIN keyword_search k ON v.chunk_id = k.chunk_id
    ORDER BY rrf_score DESC
    LIMIT %s;
    """
    with conn.cursor() as cur:
        cur.execute(
            sql,
            (query_vec, query_vec, limit, query_text, query_text, query_text, limit, k_rrf, k_rrf, limit),
        )
        rows = cur.fetchall()

    return [
        RetrievedChunk(
            chunk_id=row[0],
            source=row[1],
            chunk_index=row[2],
            content=row[3],
            rrf_score=float(row[4]),
        )
        for row in rows
    ]


@app.get("/health")
def health_check():
    return {"status": "healthy", "service": "retrieval-api"}


@app.post("/v1/retrieve", response_model=RetrieveResponse)
def retrieve(req: RetrieveRequest):
    clients = get_clients()
    try:
        q_vec = embed_query(req.query, clients["llm"])
        candidates = hybrid_rrf_search(clients["db"], req.query, q_vec, limit=req.candidate_pool)
        if req.use_reranker and candidates:
            final_chunks = rerank_chunks(req.query, candidates, req.top_k)
        else:
            final_chunks = candidates[: req.top_k]
        return RetrieveResponse(query=req.query, results=final_chunks)
    finally:
        clients["db"].close()


@app.post("/v1/query", response_model=QueryResponse)
def query_rag(req: QueryRequest):
    retrieval = retrieve(RetrieveRequest(query=req.query, top_k=req.top_k, use_reranker=True))
    if not retrieval.results:
        return QueryResponse(
            query=req.query,
            answer="No relevant enterprise documents were found to answer this question.",
            citations=[],
        )

    context_blocks = [
        f"[Source: {c.source}, Chunk #{c.chunk_index}]\n{c.content}"
        for c in retrieval.results
    ]
    context_str = "\n\n---\n\n".join(context_blocks)

    system_prompt = (
        "You are an enterprise AI assistant. Answer the user's question using ONLY the provided context. "
        "Cite every factual claim inline using the exact format [Source: <filename>, Chunk #<number>]. "
        "If the context does not contain the answer, say 'Insufficient information in indexed documents.'"
    )

    clients = get_clients()
    try:
        chat_model = os.getenv("CHAT_MODEL", "anthropic.claude-3-5-sonnet-20240620-v1:0")
        completion = clients["llm"].chat.completions.create(
            model=chat_model,
            temperature=0.1,
            messages=[
                {"role": "system", "content": system_prompt},
                {"role": "user", "content": f"Context:\n{context_str}\n\nQuestion: {req.query}"},
            ],
        )
        answer_text = completion.choices[0].message.content
        return QueryResponse(query=req.query, answer=answer_text, citations=retrieval.results)
    except Exception as exc:
        raise HTTPException(status_code=502, detail=f"Upstream LiteLLM gateway error: {exc}")
    finally:
        clients["db"].close()

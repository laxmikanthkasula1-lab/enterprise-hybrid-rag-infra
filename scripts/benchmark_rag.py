import argparse
import statistics
import time
import urllib.request
import json

def post_json(url: str, payload: dict) -> dict:
    req = urllib.request.Request(
        url,
        data=json.dumps(payload).encode("utf-8"),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=30) as resp:
        return json.loads(resp.read().decode("utf-8"))

def main():
    parser = argparse.ArgumentParser(description="Benchmark Hybrid RAG Retrieval API")
    parser.add_argument("--base-url", required=True, help="Internal ALB URL (e.g., http://amazonaws.com)")
    parser.add_argument("--query", default="What are the encryption and network isolation policies for enterprise AI workloads?")
    parser.add_argument("--runs", type=int, default=10)
    args = parser.parse_args()

    latencies_ms = []
    for i in range(args.runs):
        t0 = time.perf_counter()
        res = post_json(f"{args.base_url}/v1/retrieve", {"query": args.query, "top_k": 5, "use_reranker": True})
        elapsed = (time.perf_counter() - t0) * 1000
        latencies_ms.append(elapsed)
        if i == 0:
            print(f"Sample Top Result (RRF={res['results'][0]['rrf_score']:.4f}, Rerank={res['results'][0]['rerank_score']:.4f}):")
            print(f"  Source: {res['results'][0]['source']} (Chunk #{res['results'][0]['chunk_index']})\n")

    latencies_ms.sort()
    p50 = statistics.median(latencies_ms)
    p95 = latencies_ms[int(len(latencies_ms) * 0.95) - 1]
    print(f"Completed {args.runs} retrieval runs -> p50: {p50:.1f} ms | p95: {p95:.1f} ms")

if __name__ == "__main__":
    main()

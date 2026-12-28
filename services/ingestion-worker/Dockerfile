FROM python:3.12-slim

WORKDIR /app

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY worker.py .

RUN useradd -m appuser
USER appuser

ENV FASTEMBED_CACHE_PATH=/home/appuser/.cache/fastembed
RUN python -c "from fastembed import TextEmbedding; TextEmbedding(model_name='BAAI/bge-large-en-v1.5', cache_dir='/home/appuser/.cache/fastembed')"

CMD ["python", "worker.py"]

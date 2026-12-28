FROM python:3.12-slim

WORKDIR /app

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY app.py .

RUN useradd -m appuser
USER appuser

EXPOSE 8000

ENV FASTEMBED_CACHE_PATH=/home/appuser/.cache/fastembed
RUN python -c "from fastembed import TextEmbedding; TextEmbedding(model_name='BAAI/bge-large-en-v1.5', cache_dir='/home/appuser/.cache/fastembed')"

CMD ["uvicorn", "app:app", "--host", "0.0.0.0", "--port", "8000"]

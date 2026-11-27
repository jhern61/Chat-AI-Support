FROM python:3.12-slim

WORKDIR /srv

# Create a non-root user; AKS/Pod Security Standards defaults expect this.
RUN useradd -u 10001 -m appuser

COPY requirements.txt ./
RUN pip install --no-cache-dir -r requirements.txt

COPY . ./app

# SQLite file lives here, backed by a PVC in the Helm chart.
RUN mkdir -p /data && chown -R appuser:appuser /data /srv

USER appuser

EXPOSE 8080

ENV PYTHONUNBUFFERED=1 \
    DB_PATH=/data/support_assistant.db

CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8080"]

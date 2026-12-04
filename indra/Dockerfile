# Indra OCR proxy (shared-infra) — CPU-only OCR/layout parser behind a small FastAPI HTTP server.
# Opt-in (compose profile `ingest`): heavier than the always-on shared services, so only up when
# evidence ingestion needs OCR for scans/images/complex tables (digital PDFs/docx/txt don't need it).
FROM python:3.12-slim

# System libs commonly needed by the CV/rendering stack indra pulls in (image decode + PDF render).
RUN apt-get update && apt-get install -y --no-install-recommends \
      libgl1 libglib2.0-0 \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

# indra-ocr = the CPU OCR engine (datalab-to); + a minimal HTTP surface.
RUN pip install --no-cache-dir \
      "indra-ocr" \
      "fastapi>=0.115" \
      "uvicorn[standard]>=0.30" \
      "python-multipart>=0.0.9"

COPY app.py .

# Model weights cache (persisted via a volume so restarts don't re-download the ~114 MB model).
ENV HF_HOME=/models \
    XDG_CACHE_HOME=/models \
    INDRA_THREADS=4

EXPOSE 8000
CMD ["uvicorn", "app:app", "--host", "0.0.0.0", "--port", "8000"]

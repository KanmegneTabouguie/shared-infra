# access-verifier — tiny Cloudflare Access JWT validator (Traefik forwardAuth target).
# Built in CI (arm64, matching the Oracle A1 box) → ghcr.io/kanmegnetabouguie/access-verifier.
# The Mac (dev) is also arm64, so a local `docker build` produces the same image — no buildx.
FROM python:3.12-slim

WORKDIR /app

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY app.py .

EXPOSE 8080
USER nobody

# 2 sync workers is plenty for a per-request auth check; JWKS keys are cached in-process.
CMD ["gunicorn", "-b", "0.0.0.0:8080", "-w", "2", "--access-logfile", "-", "app:app"]

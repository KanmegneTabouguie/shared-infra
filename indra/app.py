"""Indra OCR proxy (shared-infra) — thin HTTP wrapper around the `indra_ocr` Python lib, which ships
no server of its own (CLI + lib only). Exposes a markitdown-style endpoint so any local project can
turn a PDF/scan/image into Markdown over HTTP, in-perimeter (no document leaves the host).

  POST /convert   multipart `file`  → { markdown, pages, chars }
  GET  /healthz                     → { status, model_loaded }

The model (~114 MB, CPU-only) loads lazily on the first /convert and is cached in the mounted volume,
so container restarts don't re-download. Opt-in service (compose profile `ingest`) — it's heavier than
the always-on shared services, so it's only brought up when evidence ingestion needs OCR/layout.
"""
import logging
import os
import tempfile

from fastapi import FastAPI, File, HTTPException, UploadFile

logging.basicConfig(level=logging.INFO)
log = logging.getLogger("indra-proxy")

app = FastAPI(title="Indra OCR proxy (shared-infra)")
_conv = None


def _converter():
    """Lazy-load the Indra converter once (first request pays the model download/load)."""
    global _conv
    if _conv is None:
        import indra_ocr  # imported lazily so /healthz works before the model is loaded

        log.info("loading Indra model…")
        _conv = indra_ocr.load(threads=int(os.getenv("INDRA_THREADS", "4")))
        log.info("Indra model loaded")
    return _conv


def _page_markdown(page) -> str:
    """Defensive: indra pages expose `.markdown`; fall back to `.text`/str()."""
    for attr in ("markdown", "text"):
        val = getattr(page, attr, None)
        if isinstance(val, str) and val.strip():
            return val
    return str(page)


@app.get("/healthz")
def healthz():
    return {"status": "ok", "model_loaded": _conv is not None}


@app.post("/convert")
async def convert(file: UploadFile = File(...)):
    suffix = os.path.splitext(file.filename or "document.pdf")[1] or ".pdf"
    data = await file.read()
    if not data:
        raise HTTPException(status_code=400, detail="empty file")
    with tempfile.NamedTemporaryFile(suffix=suffix) as tmp:
        tmp.write(data)
        tmp.flush()
        try:
            pages = []
            for item in _converter().convert(tmp.name):
                # convert() yields either a page or a (index, page) tuple across versions.
                page = item[1] if isinstance(item, (tuple, list)) and len(item) == 2 else item
                pages.append(_page_markdown(page))
        except Exception as e:  # noqa: BLE001 — surface a clean 422 to the caller, never 500
            log.warning("convert failed for %s: %s", file.filename, e)
            raise HTTPException(status_code=422, detail=f"indra convert failed: {e}")
    markdown = "\n\n".join(p for p in pages if p).strip()
    return {"markdown": markdown, "pages": len(pages), "chars": len(markdown)}

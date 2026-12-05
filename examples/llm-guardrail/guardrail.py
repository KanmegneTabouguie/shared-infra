#!/usr/bin/env python3
"""
LLM input/output guardrail — a COPY-ME reference showing how a project wires the shared
capabilities together: Presidio (PII) around a LiteLLM call.

Flow:
    user text
      → [INPUT GUARD]  Presidio analyze + anonymize  → PII redacted BEFORE it leaves
      → LiteLLM gateway (capped + traced)             → model never sees raw PII
      → [OUTPUT GUARD] Presidio analyze + anonymize   → scrub any PII the model echoed back
      → safe answer

Stdlib only (urllib) → no pip install; runs in a bare python:slim container on the shared
network. URLs default to the in-cluster service names; override via env for a local run.

    make guardrail-demo                 # runs this on the shared network
    python examples/llm-guardrail/guardrail.py "My name is Jean Dupont, card 4111 1111 1111 1111"
"""
import json
import os
import sys
import urllib.request

ANALYZER = os.environ.get("PRESIDIO_ANALYZER_URL", "http://presidio-analyzer:3000")
ANONYMIZER = os.environ.get("PRESIDIO_ANONYMIZER_URL", "http://presidio-anonymizer:3000")
LITELLM_BASE = os.environ.get("LITELLM_BASE_URL", "http://litellm:4000/v1")
LITELLM_KEY = os.environ.get("LITELLM_API_KEY") or os.environ.get("LITELLM_MASTER_KEY", "")
MODEL = os.environ.get("GUARDRAIL_MODEL", "tier-standard")
LANG = os.environ.get("GUARDRAIL_LANG", "en")


def _post(url, payload, headers=None):
    body = json.dumps(payload).encode()
    req = urllib.request.Request(url, data=body, method="POST",
                                 headers={"Content-Type": "application/json", **(headers or {})})
    with urllib.request.urlopen(req, timeout=60) as resp:
        return json.loads(resp.read().decode())


def redact_pii(text):
    """Return (redacted_text, entity_types). Empty list → nothing sensitive found."""
    results = _post(f"{ANALYZER}/analyze", {"text": text, "language": LANG})
    if not results:
        return text, []
    out = _post(f"{ANONYMIZER}/anonymize", {"text": text, "analyzer_results": results})
    return out["text"], sorted({r["entity_type"] for r in results})


def llm_chat(prompt):
    data = _post(
        f"{LITELLM_BASE}/chat/completions",
        {"model": MODEL, "messages": [{"role": "user", "content": prompt}], "max_tokens": 200},
        headers={"Authorization": f"Bearer {LITELLM_KEY}"},
    )
    return data["choices"][0]["message"]["content"]


def guarded_chat(user_text):
    """The middleware: redact in, call the model, redact out."""
    safe_in, found_in = redact_pii(user_text)       # INPUT GUARD — PII never leaves
    raw_answer = llm_chat(safe_in)
    safe_out, found_out = redact_pii(raw_answer)     # OUTPUT GUARD — scrub echoed PII
    return {
        "redacted_input": safe_in,
        "input_pii_removed": found_in,
        "answer": safe_out,
        "output_pii_removed": found_out,
    }


if __name__ == "__main__":
    text = " ".join(sys.argv[1:]) or \
        "My name is Jean Dupont, email jean@example.com, card 4111 1111 1111 1111 — summarise my request."
    print(f"→ user text:\n  {text}\n")
    r = guarded_chat(text)
    print(f"[INPUT GUARD]  PII removed: {r['input_pii_removed'] or 'none'}")
    print(f"               sent to model: {r['redacted_input']}\n")
    print(f"[MODEL answer] {r['answer']}\n")
    print(f"[OUTPUT GUARD] PII removed: {r['output_pii_removed'] or 'none'}")

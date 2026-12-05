# examples/llm-guardrail — copy-me LLM PII guardrail

A tiny, dependency-free (`urllib` only) reference showing how a project combines the shared
capabilities: **Presidio around a LiteLLM call**.

```
user text → [INPUT GUARD Presidio] → LiteLLM (capped+traced) → [OUTPUT GUARD Presidio] → safe answer
```

- **Input guard** redacts PII *before* it leaves the perimeter → the model/cloud never sees raw PII.
- **Output guard** scrubs any PII echoed back in the response.
- The model call goes through `litellm:4000` → stays under `max_budget`, traced in Langfuse.

## Run

```bash
make safety-up          # Presidio analyzer + anonymizer
make guardrail-demo     # runs guardrail.py on the shared network (service names resolve)
# custom text:
make guardrail-demo TEXT='"My SSN is 078-05-1120, help me"'
```

## Reuse in a project

Copy `guardrail.py`, call `guarded_chat(user_text)`. Configure via env (defaults = in-cluster
service names):

| Env | Default |
|---|---|
| `PRESIDIO_ANALYZER_URL` | `http://presidio-analyzer:3000` |
| `PRESIDIO_ANONYMIZER_URL` | `http://presidio-anonymizer:3000` |
| `LITELLM_BASE_URL` | `http://litellm:4000/v1` |
| `LITELLM_API_KEY` | `$LITELLM_MASTER_KEY` |
| `GUARDRAIL_MODEL` | `tier-standard` |

**Tuning note:** Presidio flags broad entity types by default (e.g. `DATE_TIME`, `URL`). In
production, pass an explicit `entities: [...]` list to `/analyze` and per-entity operators to
`/anonymize` (mask/hash/replace) so you redact exactly what you intend.

> Per this platform's deployment-repo-vs-code rule, this is a **reference example**; the real
> guardrail lives in each product's own repo (middleware/interceptor) pointed at these same URLs.

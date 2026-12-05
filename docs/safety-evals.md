# Content Safety & Evals

Two governance capabilities, both **self-hosted, free, and cost-safe** (any model/judge traffic
goes through the LiteLLM gateway, so it stays under the `$5/30d` `max_budget` cap and is traced in
Langfuse). Both are **opt-in** so they don't tax the 16 GB Mac by default.

## Content Safety — Presidio (PII / DLP)

Microsoft's open-source [Presidio](https://microsoft.github.io/presidio/), two services:

- **`presidio-analyzer`** — detects PII entities (PERSON, EMAIL_ADDRESS, PHONE_NUMBER, CREDIT_CARD, …)
- **`presidio-anonymizer`** — redacts/masks text from the analyzer's results

Projects consume them by service name on the shared network:
`http://presidio-analyzer:3000/analyze` and `http://presidio-anonymizer:3000/anonymize`
(typical use: an input/output guardrail around LLM calls, or masking PII before it reaches logs).

```bash
make safety-up                 # starts both (opt-in `safety` profile)
./scripts/presidio-smoke.sh    # detect → redact, end-to-end
```

Verified output (detect → redact):

```json
// POST /analyze  → entities found
[ {"entity_type":"EMAIL_ADDRESS","score":1.0}, {"entity_type":"CREDIT_CARD","score":1.0},
  {"entity_type":"PERSON","score":0.85}, {"entity_type":"URL","score":0.5} ]

// POST /anonymize → redacted text
{ "text": "My name is <PERSON>, email <EMAIL_ADDRESS>, card <CREDIT_CARD>" }
```

| | Image (pinned by digest) | Host port | Internal API | mem_limit |
|---|---|---|---|---|
| analyzer | `mcr.microsoft.com/presidio-analyzer` | `5001` | `presidio-analyzer:3000/analyze` | 1536m |
| anonymizer | `mcr.microsoft.com/presidio-anonymizer` | `5002` | `presidio-anonymizer:3000/anonymize` | 256m |

### Ready-made guardrail (`examples/llm-guardrail/`)

A copy-me, dependency-free middleware wrapping a LiteLLM call with Presidio on both sides:

```
user text → [INPUT GUARD] redact PII → LiteLLM (capped+traced) → [OUTPUT GUARD] redact PII → safe answer
```

```bash
make safety-up && make guardrail-demo
```

Verified run — raw PII never reaches the model; the return path is scrubbed too:

```
[INPUT GUARD]  PII removed: ['CREDIT_CARD', 'EMAIL_ADDRESS', 'PERSON', 'URL']
               sent to model: My name is <PERSON>, email <EMAIL_ADDRESS>, card <CREDIT_CARD> …
[MODEL answer] …
[OUTPUT GUARD] PII removed: ['DATE_TIME']
```

Copy `guardrail.py` into a product and call `guarded_chat(text)`; all URLs/model are env-configurable
(defaults = the in-cluster service names). Tune the entity list per `/analyze` in production.

## Evals — promptfoo (model **and** judge via LiteLLM)

A starter [promptfoo](https://promptfoo.dev) suite in `evals/promptfooconfig.yaml`. The key design
point: **both the system-under-test and the LLM-as-judge run through `http://litellm:4000/v1`** (a
LiteLLM alias + `apiKeyEnvar: LITELLM_MASTER_KEY`), so eval spend is **capped by the gateway** and
traced like app traffic — it never bypasses the cost brake the way a direct provider call (or Azure
AI Foundry evals) would.

```bash
make eval      # runs promptfooconfig.yaml one-shot on the shared network
```

Verified run — model via `tier-standard`, judge via `tier-premium`, both through the gateway:

```
✓ 3 passed (100%)   0 failed   0 errors
Total Tokens: 872   (Provider 199, Grading 673)   Duration: 4s
```

The starter config includes a deterministic string assert, an LLM-rubric (judge) assert, and a
prompt-injection refusal check — add your cases there.

### Where Ragas / DeepEval belong (honest boundary)

promptfoo is a **shared runner** → it lives here. **Ragas** and **DeepEval** are **Python
libraries** (test code), so a real RAG/agent eval suite using them belongs in the **product's own
repo** (`tests/evals/`, run in that repo's CI), *not* in this deployment repo — same gateway wiring
(`base_url=http://litellm:4000/v1`, `model=tier-premium`). See `evals/README.md`.

!!! note "Why opt-in, not always-on"
    Presidio's analyzer loads a spaCy model (~500 MB) and the eval runner is one-shot — neither
    needs to sit resident on a 16 GB laptop. `make safety-up` / `make eval` bring them up on demand;
    promote Presidio to always-on only if a project calls it on every request.

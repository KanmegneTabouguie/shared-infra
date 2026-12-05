# evals/ — LLM evaluation harness

A **starter** eval suite ([promptfoo](https://promptfoo.dev)) wired so that **both the model
under test and the LLM-as-judge run through the shared LiteLLM gateway** — eval token spend is
therefore capped by `litellm` `max_budget` ($5/30d) and traced in Langfuse, exactly like app
traffic. No direct provider calls, no bypass of the cost brake.

```bash
make safety-up   # (optional) Presidio, if an eval checks PII handling
make eval        # runs promptfooconfig.yaml on the shared network → litellm:4000
```

`promptfooconfig.yaml` holds the provider wiring + a few example tests (a string assert, an
LLM-rubric judge, and a prompt-injection refusal check). Add your cases there, or point the
runner at another config.

## Why promptfoo is here but Ragas / DeepEval are not

Be honest about the boundary (it follows this platform's *deployment-repo vs code-repo* rule):

- **promptfoo** is a **runner/CLI** — a genuinely *shared capability*. It sits here because any
  project can run it against the shared gateway with no per-project setup. It is **not** a
  long-running service (nothing is added to the always-on stack); `make eval` runs it one-shot in
  a throwaway container on `shared-infra-net`.
- **Ragas** and **DeepEval** are **Python libraries**, not services. A real RAG/agent eval suite
  using them is **test code** and belongs in the **product's own repo** (`tests/evals/`), run in
  that repo's CI — not in this deployment repo. The pattern is identical: point their LLM at
  `http://litellm:4000/v1` (OpenAI-compatible, `apiKey = LITELLM_MASTER_KEY`) so the judge stays
  under the cap. Example per-project snippet:

  ```python
  # in <product>/tests/evals/  (NOT in shared-infra)
  from langchain_openai import ChatOpenAI
  judge = ChatOpenAI(base_url="http://litellm:4000/v1", api_key=LITELLM_MASTER_KEY,
                     model="tier-premium")          # routed through the gateway → capped + traced
  # ragas: metrics=[faithfulness, answer_relevancy]; deepeval: GEval(...)
  ```

So: **the shared harness lives here; product-specific suites live with the product.** This keeps
`shared-infra` a deployment/capability repo, not a dumping ground for every project's tests.

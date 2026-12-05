# Content Safety & Évals

Deux capacités de gouvernance, **self-hosted, gratuites et cost-safe** (tout trafic modèle/juge
passe par la passerelle LiteLLM → sous le cap `max_budget` de `$5/30j` et tracé dans Langfuse).
Les deux sont **opt-in** pour ne pas charger le Mac 16 Go par défaut.

## Content Safety — Presidio (PII / DLP)

[Presidio](https://microsoft.github.io/presidio/) (Microsoft, open-source), deux services :

- **`presidio-analyzer`** — détecte les entités PII (PERSON, EMAIL_ADDRESS, PHONE_NUMBER, CREDIT_CARD, …)
- **`presidio-anonymizer`** — masque / redacte le texte à partir des résultats de l'analyzer

Les projets les consomment par nom de service sur le réseau partagé :
`http://presidio-analyzer:3000/analyze` et `http://presidio-anonymizer:3000/anonymize`
(usage typique : un garde-fou entrée/sortie autour des appels LLM, ou le masquage des PII avant
qu'elles n'atteignent les logs).

```bash
make safety-up                 # démarre les deux (profil opt-in `safety`)
./scripts/presidio-smoke.sh    # détecte → redacte, de bout en bout
```

Sortie vérifiée (détecte → redacte) :

```json
// POST /analyze  → entités trouvées
[ {"entity_type":"EMAIL_ADDRESS","score":1.0}, {"entity_type":"CREDIT_CARD","score":1.0},
  {"entity_type":"PERSON","score":0.85}, {"entity_type":"URL","score":0.5} ]

// POST /anonymize → texte redacté
{ "text": "My name is <PERSON>, email <EMAIL_ADDRESS>, card <CREDIT_CARD>" }
```

| | Image (épinglée par digest) | Port hôte | API interne | mem_limit |
|---|---|---|---|---|
| analyzer | `mcr.microsoft.com/presidio-analyzer` | `5001` | `presidio-analyzer:3000/analyze` | 1536m |
| anonymizer | `mcr.microsoft.com/presidio-anonymizer` | `5002` | `presidio-anonymizer:3000/anonymize` | 256m |

### Garde-fou prêt à l'emploi (`examples/llm-guardrail/`)

Un middleware copy-me, sans dépendance, qui encadre un appel LiteLLM avec Presidio des deux côtés :

```
texte user → [GARDE ENTRÉE] redact PII → LiteLLM (cappé+tracé) → [GARDE SORTIE] redact PII → réponse sûre
```

```bash
make safety-up && make guardrail-demo
```

Run vérifié — la PII brute n'atteint jamais le modèle ; le chemin retour est aussi nettoyé :

```
[INPUT GUARD]  PII removed: ['CREDIT_CARD', 'EMAIL_ADDRESS', 'PERSON', 'URL']
               sent to model: My name is <PERSON>, email <EMAIL_ADDRESS>, card <CREDIT_CARD> …
[MODEL answer] …
[OUTPUT GUARD] PII removed: ['DATE_TIME']
```

Copie `guardrail.py` dans un produit et appelle `guarded_chat(text)` ; toutes les URL/le modèle sont
configurables par env (défauts = les noms de service in-cluster). Affine la liste d'entités via
`/analyze` en production.

## Évals — promptfoo (modèle **et** juge via LiteLLM)

Une suite de départ [promptfoo](https://promptfoo.dev) dans `evals/promptfooconfig.yaml`. Le point de
conception clé : **le système testé ET le juge LLM passent par `http://litellm:4000/v1`** (un alias
LiteLLM + `apiKeyEnvar: LITELLM_MASTER_KEY`), donc la dépense d'éval est **cappée par la passerelle**
et tracée comme le trafic applicatif — ça ne contourne jamais le frein de coût (contrairement à un
appel provider direct, ou aux évals d'Azure AI Foundry).

```bash
make eval      # lance promptfooconfig.yaml one-shot sur le réseau partagé
```

Run vérifié — modèle via `tier-standard`, juge via `tier-premium`, les deux via la passerelle :

```
✓ 3 passed (100%)   0 failed   0 errors
Total Tokens: 872   (Provider 199, Grading 673)   Duration: 4s
```

La config de départ inclut un assert string déterministe, un assert LLM-rubric (juge) et un test de
refus d'injection de prompt — ajoute tes cas là.

### Où vivent Ragas / DeepEval (frontière honnête)

promptfoo est un **runner partagé** → il vit ici. **Ragas** et **DeepEval** sont des **librairies
Python** (du code de test), donc une vraie suite d'éval RAG/agent les utilisant vit dans le **repo du
produit** (`tests/evals/`, lancée dans la CI de ce repo), *pas* dans ce repo de déploiement — même
câblage de passerelle (`base_url=http://litellm:4000/v1`, `model=tier-premium`). Voir `evals/README.md`.

!!! note "Pourquoi opt-in, pas always-on"
    L'analyzer Presidio charge un modèle spaCy (~500 Mo) et le runner d'éval est one-shot — aucun ne
    doit rester résident sur un laptop 16 Go. `make safety-up` / `make eval` les démarrent à la
    demande ; ne passe Presidio en always-on que si un projet l'appelle à chaque requête.

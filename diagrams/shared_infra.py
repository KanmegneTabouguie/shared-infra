#!/usr/bin/env python3
"""
System design — shared-infra (local Mac M3).

Diagram-as-code (mingrammer `diagrams` + Graphviz). Regénère avec :
    pip install diagrams   # + brew install graphviz
    python3 shared_infra.py          # -> shared_infra.png + shared_infra.svg

Convention d'arêtes :
  - trait PLEIN  = flux principal
  - trait TIRETÉ = dépendance / flux secondaire (cache, télémétrie, secours, cloud direct)
Chaque arête porte un VERBE. Icône = le plus proche sémantiquement ; le LABEL fait foi.
Layout PAYSAGE : direction LR + grand ranksep (étale en largeur) + sous-clusters aplatis.
"""
# pyright: reportUnusedExpression=false
# (le DSL `diagrams` utilise l'opérateur `>>` pour ses effets de bord — "unused expression" attendu)
from diagrams import Diagram, Cluster, Edge
from diagrams.onprem.client import Users
from diagrams.onprem.network import Traefik
from diagrams.onprem.compute import Server
from diagrams.onprem.database import PostgreSQL
from diagrams.onprem.inmemory import Redis
from diagrams.onprem.monitoring import Grafana
from diagrams.saas.cdn import Cloudflare
from diagrams.azure.ml import CognitiveServices
from diagrams.programming.framework import React
from diagrams.programming.language import Nodejs, Python
from diagrams.generic.database import SQL
from diagrams.generic.storage import Storage
from diagrams.generic.compute import Rack

graph_attr = {
    "bgcolor": "white",
    "fontsize": "22",
    "fontname": "Helvetica",
    "labelloc": "t",
    "pad": "0.8",
    "nodesep": "0.28",   # vertical (LR) → comprime la hauteur
    "ranksep": "2.0",    # horizontal (LR) → étale en LARGEUR
    "splines": "spline",
    "concentrate": "true",
}
node_attr = {"fontsize": "11", "fontname": "Helvetica"}
edge_attr = {"fontsize": "10", "fontname": "Helvetica", "color": "#555555"}

DASH = "dashed"

with Diagram(
    "shared-infra — system design (local Mac M3)   ·   plein = flux principal · tirets = dépendance / cloud",
    filename="shared_infra",
    outformat=["png", "svg"],
    show=False,
    direction="LR",
    graph_attr=graph_attr,
    node_attr=node_attr,
    edge_attr=edge_attr,
):
    users = Users("Dev (local)\n/ Jury (public)")

    # Colonne 2 — entrée réseau (dans shared-infra, mais sortie en tête pour le flux LR)
    with Cluster("Entrée réseau (local)"):
        cfd = Cloudflare("cloudflared\ntunnel + Access (opt-in)")
        traefik = Traefik("Traefik\nreverse proxy")

    # Colonne 3 — les apps du/des projet(s)
    with Cluster("Projets — conteneurs app (par projet)"):
        fe = React("Frontend\n(Next.js)")
        be = Nodejs("Backend\n(Express)")
        crew = Python("Crew\n(CrewAI)")

    # Colonne 4 — shared-infra local (gateway + collecteur + data-engines)
    with Cluster("shared-infra — LOCAL (Docker, léger)"):
        litellm = Server("LiteLLM gateway\n(alias · max_budget)")
        otel = Server("OTel Collector")
        pg = PostgreSQL("Postgres\n1 DB/projet")
        qdrant = SQL("Qdrant\n1 collection/projet")
        redis = Redis("Redis (option)")

    # Colonne 5 — cloud-free (EU)
    with Cluster("Cloud-free (EU) — lourd / occasionnel · 0 RAM locale"):
        azure = CognitiveServices("Azure OpenAI\nchat + embeddings")
        anthropic = Rack("Anthropic\nchat (secours)")
        grafana = Grafana("Grafana Cloud\ntélémétrie app")
        langfuse = Rack("Langfuse Cloud\ntélémétrie LLM")
        resend = Rack("Resend\nemail")
        r2 = Storage("Cloudflare R2\nobject storage")

    # --- entrée réseau (flux principal) ---
    users >> Edge(label="HTTP (.localhost)") >> traefik
    users >> Edge(label="public (.devandre.sbs)", style=DASH) >> cfd
    cfd >> Edge(label="tunnel sortant") >> traefik
    traefik >> Edge(label="route") >> fe
    traefik >> Edge(label="route") >> be
    fe >> Edge(label="API") >> be
    be >> Edge(label="A2A") >> crew

    # --- data-engines (par requête, local) ---
    be >> Edge(label="persiste") >> pg
    be >> Edge(label="vecteurs") >> qdrant
    be >> Edge(label="cache/queues", style=DASH) >> redis

    # --- AI gateway → modèles cloud ---
    be >> Edge(label="appelle LLM") >> litellm
    crew >> Edge(label="appelle LLM") >> litellm
    litellm >> Edge(label="chat + embeddings") >> azure
    litellm >> Edge(label="chat (secours)", style=DASH) >> anthropic
    litellm >> Edge(label="trace LLM", style=DASH) >> langfuse

    # --- observabilité app (OTLP → Grafana Cloud) ---
    be >> Edge(label="OTLP", style=DASH) >> otel
    crew >> Edge(label="OTLP", style=DASH) >> otel
    otel >> Edge(label="expédie", style=DASH) >> grafana

    # --- services cloud directs ---
    be >> Edge(label="email", style=DASH) >> resend
    be >> Edge(label="objets", style=DASH) >> r2

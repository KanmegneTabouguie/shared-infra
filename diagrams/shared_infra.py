#!/usr/bin/env python3
"""
System design — shared-infra (local Mac M3).

Diagram-as-code (mingrammer `diagrams` + Graphviz) with vendor icons. Regenerate:
    pip install diagrams            # + brew install graphviz librsvg
    python3 diagrams/shared_infra.py          # -> diagrams/shared_infra.{png,svg}

Icons:
  - built-in mingrammer icons where they exist (Traefik, Postgres, Redis, NATS, Grafana,
    Cloudflare, Docker, Azure Cognitive Services, React, Node);
  - Custom() brand logos in ./logos/*.png (Simple Icons, rasterised with rsvg-convert) for
    Qdrant, n8n, Authentik, OpenTelemetry, Anthropic, Resend, Vaultwarden, ERPNext/Frappe;
  - a plain Server icon for LiteLLM / Langfuse (no brand icon available).

Edge convention:
  - SOLID line = main request-path flow
  - DASHED line = dependency / secondary flow (cache, telemetry, events, fallback, cloud, secrets)
Every edge carries a VERB. Layout: LANDSCAPE (direction LR) with a large ranksep.
"""
# pyright: reportUnusedExpression=false
# (the `diagrams` DSL uses `>>` for side effects — "unused expression" is expected)
import base64
import os
import re

from diagrams import Diagram, Cluster, Edge
from diagrams.custom import Custom
from diagrams.onprem.client import Users
from diagrams.onprem.network import Traefik
from diagrams.onprem.compute import Server
from diagrams.onprem.container import Docker
from diagrams.onprem.database import PostgreSQL
from diagrams.onprem.inmemory import Redis
from diagrams.onprem.queue import Nats
from diagrams.onprem.monitoring import Grafana
from diagrams.saas.cdn import Cloudflare
from diagrams.azure.ml import CognitiveServices
from diagrams.programming.framework import React
from diagrams.programming.language import Nodejs

# Run from the script dir so output + logo paths resolve regardless of cwd.
BASE = os.path.dirname(os.path.abspath(__file__))
os.chdir(BASE)
LOGO = lambda n: os.path.join(BASE, "logos", f"{n}.png")  # noqa: E731

graph_attr = {
    "bgcolor": "white",
    "fontsize": "22",
    "fontname": "Helvetica",
    "labelloc": "t",
    "pad": "0.8",
    "nodesep": "0.40",
    "ranksep": "2.0",
    "splines": "spline",
    "concentrate": "true",
}
node_attr = {"fontsize": "11", "fontname": "Helvetica"}
edge_attr = {"fontsize": "10", "fontname": "Helvetica", "color": "#555555"}
DASH = "dashed"

with Diagram(
    "shared-infra — system design (local Mac M3)   ·   solid = request path · dashed = dependency / cloud",
    filename="shared_infra",
    outformat=["png", "svg"],
    show=False,
    direction="LR",
    graph_attr=graph_attr,
    node_attr=node_attr,
    edge_attr=edge_attr,
):
    users = Users("Dev (local)\n/ Jury (public)")

    with Cluster("Edge / entrée réseau (local)"):
        cfd = Cloudflare("cloudflared\ntunnel + Access (opt-in)")
        traefik = Traefik("Traefik\nreverse proxy")

    with Cluster("Projet — conteneurs app (par projet)"):
        fe = React("Frontend")
        be = Nodejs("Backend / API")

    with Cluster("shared-infra — LOCAL (Docker, léger)"):
        with Cluster("Identité & événements"):
            authentik = Custom("Authentik\nSSO (OIDC/SAML/LDAP)", LOGO("authentik"))
            nats = Nats("NATS\nJetStream (bus)")
            n8n = Custom("n8n\nautomation", LOGO("n8n"))
            vaultwarden = Custom("Vaultwarden\ncoffre secrets", LOGO("vaultwarden"))

        with Cluster("IA & télémétrie"):
            litellm = Server("LiteLLM gateway\nalias · max_budget")
            otel = Custom("OTel Collector", LOGO("opentelemetry"))

        with Cluster("Données (par requête)"):
            pg = PostgreSQL("Postgres\n1 DB/projet")
            qdrant = Custom("Qdrant\n1 collection/projet", LOGO("qdrant"))
            redis = Redis("Redis")

        with Cluster("Opt-in (profils)"):
            indra = Docker("Indra OCR\n(ingest)")
            erpnext = Custom("ERPNext\nsource RH (hr)", LOGO("frappe"))

    with Cluster("Cloud-free (EU) — lourd / occasionnel · 0 RAM locale"):
        azure = CognitiveServices("Azure OpenAI\nchat + embeddings")
        anthropic = Custom("Anthropic\nchat (secours)", LOGO("anthropic"))
        grafana = Grafana("Grafana Cloud\ntélémétrie app")
        langfuse = Server("Langfuse Cloud\ntélémétrie LLM")
        resend = Custom("Resend\nemail", LOGO("resend"))
        r2 = Cloudflare("Cloudflare R2\nobject storage")

    # --- network entry (request path) ---
    users >> Edge(label="HTTP (.localhost)") >> traefik
    users >> Edge(label="public (.devandre.sbs)", style=DASH) >> cfd
    cfd >> Edge(label="tunnel sortant") >> traefik
    traefik >> Edge(label="route") >> fe
    fe >> Edge(label="API") >> be

    # --- identity (SSO) ---
    be >> Edge(label="SSO / OIDC", style=DASH) >> authentik

    # --- data engines (per request, local) ---
    be >> Edge(label="persiste") >> pg
    be >> Edge(label="vecteurs") >> qdrant
    be >> Edge(label="cache", style=DASH) >> redis

    # --- AI gateway -> cloud models ---
    be >> Edge(label="appelle LLM") >> litellm
    litellm >> Edge(label="chat + embeddings") >> azure
    litellm >> Edge(label="secours", style=DASH) >> anthropic
    litellm >> Edge(label="trace LLM", style=DASH) >> langfuse

    # --- app observability (OTLP -> Grafana Cloud) ---
    be >> Edge(label="OTLP", style=DASH) >> otel
    otel >> Edge(label="expédie", style=DASH) >> grafana

    # --- HR events + automation (NATS JetStream) ---
    erpnext >> Edge(label="événements JML") >> nats
    nats >> Edge(label="consume", style=DASH) >> n8n

    # --- OCR (opt-in) ---
    be >> Edge(label="OCR / parse", style=DASH) >> indra

    # --- reuse of the shared datastore (design point) ---
    authentik >> Edge(label="réutilise PG", style=DASH) >> pg
    n8n >> Edge(label="réutilise PG", style=DASH) >> pg

    # --- direct cloud services ---
    be >> Edge(label="email", style=DASH) >> resend
    be >> Edge(label="objets", style=DASH) >> r2

    # --- secrets / break-glass (human path) ---
    users >> Edge(label="secrets · age key (break-glass)", style=DASH) >> vaultwarden


def _inline_svg_images(svg_path):
    """Make the SVG self-contained: graphviz references each icon by an ABSOLUTE local
    path (site-packages + ./logos), which 404s when the SVG is served from GitHub Pages
    → no icons. Inline every referenced PNG as a base64 data URI so the SVG stands alone."""
    with open(svg_path, "r", encoding="utf-8") as fh:
        svg = fh.read()
    cache = {}

    def repl(match):
        path = match.group(1)
        if path.startswith("data:"):
            return match.group(0)
        if path not in cache:
            try:
                with open(path, "rb") as img:
                    cache[path] = base64.b64encode(img.read()).decode("ascii")
            except OSError:
                return match.group(0)  # not a local file (anchor/url) — leave it
        return f'xlink:href="data:image/png;base64,{cache[path]}"'

    svg = re.sub(r'xlink:href="([^"]+)"', repl, svg)
    with open(svg_path, "w", encoding="utf-8") as fh:
        fh.write(svg)


_inline_svg_images(os.path.join(BASE, "shared_infra.svg"))

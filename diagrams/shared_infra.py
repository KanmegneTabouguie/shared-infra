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
  - DASHED line = dependency / secondary flow (cache, telemetry, events, fallback, cloud)
Every edge carries a VERB. Layout: LANDSCAPE (direction LR), compact rank spacing so edges
stay short; clusters ordered so Data + AI sit nearest the Backend they serve.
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
    "pad": "0.6",
    "nodesep": "0.40",
    "ranksep": "1.5",
    "splines": "spline",
    "concentrate": "true",   # merge parallel edges → far less clutter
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
    users = Users("Dev (local)\n/ Demo (public)")

    with Cluster("Edge / network entry (local)"):
        cfd = Cloudflare("cloudflared\ntunnel + Access (opt-in)")
        traefik = Traefik("Traefik\nreverse proxy")

    with Cluster("Project — app containers (per project)"):
        fe = React("Frontend")
        be = Nodejs("Backend / API")

    # shared-infra LOCAL — flat top-level clusters (light blue) so Graphviz can place each
    # next to the Backend it serves → short edges. Declared Data + AI first (nearest the BE).
    LOCAL = {"bgcolor": "#E8F1FB", "style": "rounded"}

    with Cluster("shared-infra · Data (per request)", graph_attr=LOCAL):
        pg = PostgreSQL("Postgres\n1 DB/project")
        qdrant = Custom("Qdrant\n1 collection/project", LOGO("qdrant"))
        redis = Redis("Redis")

    with Cluster("shared-infra · AI & telemetry", graph_attr=LOCAL):
        litellm = Server("LiteLLM gateway\nalias · max_budget")
        otel = Custom("OTel Collector", LOGO("opentelemetry"))

    with Cluster("shared-infra · Identity & events", graph_attr=LOCAL):
        authentik = Custom("Authentik\nSSO (OIDC/SAML/LDAP)", LOGO("authentik"))
        nats = Nats("NATS\nJetStream (bus)")
        n8n = Custom("n8n\nautomation", LOGO("n8n"))
        vaultwarden = Custom("Vaultwarden\nsecret vault", LOGO("vaultwarden"))

    with Cluster("shared-infra · Opt-in (profiles)", graph_attr=LOCAL):
        indra = Docker("Indra OCR\n(ingest)")
        erpnext = Custom("ERPNext\nHR source (hr)", LOGO("frappe"))

    with Cluster("Cloud-free (EU) — heavy / occasional · 0 local RAM",
                 graph_attr={"bgcolor": "#EAF6EC", "style": "rounded"}):
        azure = CognitiveServices("Azure OpenAI\nchat + embeddings")
        anthropic = Custom("Anthropic\nchat (fallback)", LOGO("anthropic"))
        grafana = Grafana("Grafana Cloud\napp telemetry")
        langfuse = Server("Langfuse Cloud\nLLM telemetry")
        resend = Custom("Resend\nemail", LOGO("resend"))
        r2 = Cloudflare("Cloudflare R2\nobject storage")

    # --- network entry (request path) ---
    users >> Edge(label="HTTP (.localhost)") >> traefik
    users >> Edge(label="public (.devandre.sbs)", style=DASH) >> cfd
    cfd >> Edge(label="outbound tunnel") >> traefik
    traefik >> Edge(label="route") >> fe
    fe >> Edge(label="API") >> be

    # --- data engines (per request, local) — nearest the backend ---
    be >> Edge(label="persists") >> pg
    be >> Edge(label="vectors") >> qdrant
    be >> Edge(label="cache", style=DASH) >> redis

    # --- AI gateway -> cloud models ---
    be >> Edge(label="calls LLM") >> litellm
    litellm >> Edge(label="chat + embeddings") >> azure
    litellm >> Edge(label="fallback", style=DASH) >> anthropic
    litellm >> Edge(label="LLM trace", style=DASH) >> langfuse

    # --- app observability (OTLP -> Grafana Cloud) ---
    be >> Edge(label="OTLP", style=DASH) >> otel
    otel >> Edge(label="forwards", style=DASH) >> grafana

    # --- identity (SSO) ---
    be >> Edge(label="SSO / OIDC", style=DASH) >> authentik

    # --- HR events + automation (NATS JetStream) ---
    erpnext >> Edge(label="JML events") >> nats
    nats >> Edge(label="consumes", style=DASH) >> n8n

    # --- OCR (opt-in) ---
    be >> Edge(label="OCR / parse", style=DASH) >> indra

    # --- reuse of the shared datastore (design point) ---
    authentik >> Edge(label="reuses PG", style=DASH) >> pg

    # --- direct cloud services ---
    be >> Edge(label="email", style=DASH) >> resend
    be >> Edge(label="objects", style=DASH) >> r2

    # NOTE: Vaultwarden is the break-glass secret store (holds the SOPS age key), not on
    # the request path — kept as a node without a full-width edge to avoid a long line
    # (documented in docs/secrets). n8n also reuses Postgres (omitted edge for clarity).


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

# enterprise/ — ktayl-solution insurance IS (cloud view)

The insurance organisation's information-system domains, run as tenants on shared-infra. This is the
**cloud-migration / portfolio** view of the IS — the *real, production* ktayl-solution IS lives on the
on-prem **ThinkPad 6-node k3s cluster** (`minicloud`). Running (a subset of) the same domains here
demonstrates "the same business IS, migrated to a managed/cloud shape."

## Domains (as tenants)

| Domain | Borrows | Notes |
|---|---|---|
| Claims (sinistres) | PG DB `claims` + pgvector, Redis, LiteLLM, OTel | FNOL / lifecycle |
| HR (RH / JML) | PG DB `hr`, NATS `HR_LIFECYCLE` (enable the `nats` service in prod) | Joiner/Mover/Leaver events; Odoo is the opt-in source (`hr` profile), reusing the shared Postgres |
| Compliance (conformité) | PG DB `compliance`, Presidio (`safety` profile) for PII | GDPR / audit |
| SSO | **Authentik** (already core) | the Keycloak-equivalent; every enterprise app is an OIDC client |

## Scope note

- These are **demonstration tenants**, deliberately lean on the 12 GB box. The authoritative,
  multi-domain ktayl IS (Claims #11, Underwriting #12, …) is the on-prem k3s platform — see the main
  `cloudplateform` repo. Here we run what's useful to *show*, not the whole org.
- NATS + Odoo are **opt-in** on the box (RAM): enable the `nats` service (flip its `profiles` in
  `docker-compose.prod.yml`) / the `hr` profile only when a demo needs the JML bus.

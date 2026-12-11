# Custom Odoo image = stock odoo + OCA `auth_oidc` (OpenID Connect authorization-code flow) so
# Odoo can SSO against Authentik. The core `auth_oauth` only does OAuth2 implicit (response_type=token),
# which Authentik (OIDC-strict) rejects — auth_oidc uses response_type=code (supported).
# auth_oidc needs the python-jose lib (id_token signature validation via JWKS).
# Built ON the box (amd64), like postgres/access-verifier.
ARG ODOO_TAG=17
FROM odoo:${ODOO_TAG}

USER root
# PEP-668 (Debian bookworm) → --break-system-packages; fall back if the flag is unknown.
RUN pip3 install --no-cache-dir --break-system-packages "python-jose[cryptography]" \
    || pip3 install --no-cache-dir "python-jose[cryptography]"

# Vendored OCA module (AGPL-3) — baked in so the image is self-contained + reproducible.
COPY extra-addons /mnt/extra-addons

USER odoo

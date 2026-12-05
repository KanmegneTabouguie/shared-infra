#!/usr/bin/env bash
# =============================================================================
# nats-hr-bootstrap.sh — crée le stream JetStream `HR_LIFECYCLE` (sujet
# `hr.lifecycle.>`) sur le NATS partagé. C'est le backbone J/M/L que le
# consumer durable `ktayl-iam-joiner` de ktayl-iam vient brancher (il ajoute
# SON consumer mais ne crée PAS le stream). Idempotent.
#
#   make hr-stream        (ou)   ./scripts/nats-hr-bootstrap.sh
#
# Prérequis : le conteneur shared-nats tourne (make infra-up).
# =============================================================================
set -euo pipefail

NET="${NET:-shared-infra-net}"
NATS="${NATS_URL:-nats://nats:4222}"

nb() { docker run --rm --network "$NET" natsio/nats-box:latest nats -s "$NATS" "$@"; }

if nb stream info HR_LIFECYCLE >/dev/null 2>&1; then
  echo "✅ stream HR_LIFECYCLE déjà présent (sujet hr.lifecycle.>)"
else
  nb stream add HR_LIFECYCLE --subjects='hr.lifecycle.>' --storage=file --defaults
  echo "✅ stream HR_LIFECYCLE créé — sujet hr.lifecycle.>  → ktayl-iam s'y abonne (durable ktayl-iam-joiner)"
fi

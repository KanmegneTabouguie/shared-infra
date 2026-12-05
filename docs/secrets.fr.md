# Secrets & Vaultwarden

shared-infra garde **tous** les secrets dans un seul **`.env`** gitignoré à la racine du repo — Docker
Compose le lit et injecte les valeurs au `docker compose up`. Pas de gestionnaire de secrets au runtime :
pour un poste de dev mono-utilisateur, c'est le bon niveau d'outillage (c'est le standard 12-factor). Ce
que cette page ajoute, c'est le **chiffrement au repos** pour que ces vraies clés cloud ne traînent jamais
en clair sur le disque ni ne fuitent via une sauvegarde.

## Deux mécanismes d'injection (tous deux depuis `.env`)

1. **`env_file: [.env]`** — tout le fichier est injecté comme variables d'env. Utilisé par les services
   qui parlent aux backends cloud : `litellm` (Azure/Anthropic/Langfuse), `otel-collector` (Grafana),
   `cloudflared`.
2. **Interpolation `${VAR}`** — Compose substitue des variables précises dans le YAML. Utilisé par les
   services d'infra : `postgres`, `authentik`, `n8n`, etc. Noter les fallbacks `:-default`
   (`${POSTGRES_SUPER_PASSWORD:-postgres}`) — les services d'infra utilisent des **défauts dev** pour que
   le stack démarre même avec un `.env` à moitié rempli ; seules les vraies creds externes doivent être
   remplies.

## Chiffrement au repos — SOPS + age

Le vrai risque sur un poste local, ce ne sont pas les défauts dev — ce sont les quelques **clés d'API
cloud vivantes** en clair. [SOPS](https://github.com/getsops/sops) +
[age](https://github.com/FiloSottile/age) les chiffrent au repos pour que le fichier chiffré soit
committable et sûr dans les sauvegardes.

```
.env.example  (committé, template)
.env          (gitignoré, vraies valeurs — ce que Compose lit)
.env.sops     (committé, CHIFFRÉ — seules les valeurs chiffrées ; clés + commentaires restent lisibles en diff)
```

- L'**identité age privée** vit dans `~/.config/sops/age/keys.txt` — **jamais** committée.
- Le **destinataire public** est dans `.sops.yaml` (committable sans risque).
- Seules les **valeurs** sont chiffrées, donc une rotation apparaît en diff propre ligne par ligne.

### Workflow

```bash
make secrets-edit      # déchiffre → $EDITOR → re-chiffre à la sauvegarde (aucun plaintext écrit sur disque)
make secrets-encrypt   # .env → .env.sops   (après avoir modifié .env directement)
make secrets-decrypt   # .env.sops → .env   (auto-exécuté par `make infra-up` si .env absent)
```

!!! warning "Sauvegarde la clé age"
    `~/.config/sops/age/keys.txt` est la **seule** chose qui peut déchiffrer `.env.sops`. La perdre rend le
    fichier chiffré irrécupérable. Garde au moins une copie **hors de cette machine**.

## Vaultwarden — le coffre secrets local & store break-glass

Vaultwarden tourne **dans le stack** comme l'équivalent local, cluster-down, d'un gestionnaire de mots de
passe hébergé, et comme le store break-glass de la clé age SOPS. Il est délibérément conçu pour éviter une
dépendance circulaire :

!!! danger "Le piège circulaire qu'il contourne"
    Si le store qui détient la clé age ne peut démarrer qu'**après** que la clé age soit présente, perdre
    la clé signifie ne pas pouvoir démarrer le store qui détient la clé. Impasse.

    ```
    besoin clé age → pour déchiffrer .env → pour démarrer le store → pour lire la clé age   ❌ circulaire
    ```

Donc ce Vaultwarden est :

- **SQLite** (son propre volume Docker) — démarre même si Postgres est down.
- **Entièrement configuré par défaut** via les `${VAR:-default}` compose — démarre **sans aucun `.env`**,
  donc il ne dépend jamais du secret qu'il protège.
- Protégé par **ton master password** (dans ta tête, jamais sur disque).

### Chemin de récupération non circulaire

```
perte de ~/.config/sops/age/keys.txt
  → docker compose up -d vaultwarden      (démarre sans .env, sans Postgres)
  → connexion avec ton master password
  → ouvre "shared-infra SOPS age key"  → restaure keys.txt (chmod 600)
  → make infra-up  → .env.sops se déchiffre → tout le stack démarre          ✅
```

### Accès & opérations

- Coffre web : `http://vault-pw.localhost` ou `http://localhost:8200`.
- Les inscriptions sont **verrouillées** par défaut (`SIGNUPS_ALLOWED=false`) ; mettre
  `VAULTWARDEN_SIGNUPS_ALLOWED=true` dans `.env` uniquement pour se réinscrire après une perte de volume.
- Stocke la clé age avec le helper idempotent (demande le master password, qui ne touche jamais
  disque/argv/historique) :

```bash
bash scripts/vw-backup-agekey.sh <ton-email-vaultwarden>
```

!!! note "Une seule machine ≠ plan de reprise"
    Un Vaultwarden local sur le même Mac protège d'une suppression accidentelle de la clé ou d'un reset
    Docker — **pas** d'un disque mort. Pour un vrai DR, garde une copie des 189 octets de la clé hors de
    cette machine (imprimée, ou une note iCloud Keychain chiffrée).

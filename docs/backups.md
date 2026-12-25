# Backups — 3-2-1 → Cloudflare R2

> Data-protection for the prod box. Encrypted, offsite, restore-tested. Set up 2026-12-11 (Phase 2).

## The 3-2-1

| Copy | Where | How |
|---|---|---|
| 1 — live | the box (Postgres + Docker volumes) | the running stack |
| 2 — offsite | **Cloudflare R2** `shared-infra-backups/daily/` | `deploy/backup-to-r2.sh`, daily 02:00 UTC |
| 3 — local | your **Mac** `~/shared-infra-backups/` | `deploy/restore-drill.sh` pulls + keeps a copy |

**2 media** = the box's disk + R2 (object storage). **1 offsite** = R2 (and the Mac).

## What's backed up
- **Postgres — ALL databases + roles** (`pg_dumpall`): `authentik`, `odoo`, `n8n`, `litellm`, `retrieva`.
- **Stateful Docker volumes**: `odoo_data` (Odoo filestore/attachments), `authentik_media`,
  `authentik_templates`, `n8n_data` (incl. n8n's credential-encryption material).
- *Not* backed up (reproducible from git): the Compose stack, Traefik/cloudflared config, the images.

## Encryption — the box cannot read its own backups (PLAN #5)
Each bundle is `age`-encrypted to a **backup public key**
(`age1g9phnv6mqn24688mff5x6zaedy0ajwyct8hcsyqsylvxuz97zpzqn3ln9w`). The **private half lives ONLY on
the Mac** at `~/.config/sops/age/shared-infra-backup.txt` — never on the box. So a box compromise, or an
R2/key leak, cannot decrypt the data; only the Mac can restore.

> ⚠️ **DR for the backup key itself:** if you lose the Mac AND this key, the backups are unreadable.
> It is the one secret not protected by any other layer. See the procedure below.

### Disaster recovery for the age keys (DO THIS)
Two keys under `~/.config/sops/age/` are equally critical — back up **both, together**:

| Key | Unlocks |
|---|---|
| `keys.txt` | the **SOPS** key → decrypts `.env.prod.sops` (every prod secret) |
| `shared-infra-backup.txt` | decrypts the **R2 backups** |

**Recommended (no new password to remember — the known failure mode):**
1. **iCloud Keychain / Trousseau** (primary) — unlocked by your existing Apple ID + device passcode,
   and synced so it survives a lost/wiped Mac. Store both keys in a *secure note*:
   ```bash
   cat ~/.config/sops/age/keys.txt ~/.config/sops/age/shared-infra-backup.txt | pbcopy
   # → paste into a locked Apple Note / Keychain secure note
   ```
2. **Printed paper** (ultimate offline fallback — survives even an Apple-account loss). An age private
   key is a single `AGE-SECRET-KEY-1…` line; print and store in a safe/locked drawer:
   ```bash
   cat ~/.config/sops/age/keys.txt ~/.config/sops/age/shared-infra-backup.txt   # print this
   ```
3. *(optional)* a passphrase-encrypted copy on an offline USB:
   ```bash
   cat ~/.config/sops/age/*.txt | age -p -o /Volumes/<usb>/age-keys-backup.age
   ```

**Do NOT:** keep them only on the Mac (single point of failure = the exact risk); put them in a
self-hosted password manager (Vaultwarden/Vault run on the infra these keys restore — chicken-and-egg);
or wrap them behind a brand-new master password.

## Schedule & ops (on the box)
Daily `systemd` timer `shared-infra-backup.timer` (02:00 UTC, before the 04:00 reboot window), installed
by the Ansible `shared_infra` role. Retention: **14 daily** copies (`KEEP_DAYS`, rclone `--min-age`).

```bash
# run a backup now / inspect:
ssh deploy@<box> 'cd ~/shared-infra && bash deploy/backup-to-r2.sh'
ssh deploy@<box> 'systemctl list-timers shared-infra-backup.timer --all'
ssh deploy@<box> 'journalctl -u shared-infra-backup.service --no-pager | tail'
```

## Restore / monthly drill (on the Mac — it has the key)
```bash
cd ~/Developer/cloudplateform/shared-infra
./deploy/restore-drill.sh            # latest daily; or pass a specific object name
```
It pulls the latest `.age` from R2 (keeping a 3rd copy under `~/shared-infra-backups/`), decrypts with the
Mac private key, restores Postgres into a **throwaway** container, prints the DB list + a couple of row
counts (`res_users`, `authentik_core_user`), then tears the container down. Run it **monthly** — a backup
you've never restored is not a backup.

### Real restore to the box (disaster)
1. `./deploy/restore-drill.sh <object>` on the Mac → decrypt → get `postgres-all.sql.gz` + the `*.tar.gz`.
2. Rebuild the box (Ansible) so the stack + empty volumes exist; stop the app containers.
3. `gunzip -c postgres-all.sql.gz | docker exec -i shared-postgres psql -U postgres` (restores all DBs+roles).
4. For each volume: `docker run --rm -v shared-infra_<vol>:/v -v $PWD:/in alpine sh -c 'tar xzf /in/<vol>.tar.gz -C /v'`.
5. `make prod-up` → verify (`auth`/`erp` live, data present).

## Gotchas
- The box reaches R2 over IPv4 (IPv6 is disabled — it broke registry pulls). R2 creds come from the box
  `.env` (decrypted from `.env.prod.sops`).
- `pg_dumpall` captures roles too → a clean-slate Postgres restores logins (odoo/n8n/retrieva/…) as well.
- First run creates the R2 bucket (`rclone mkdir`, idempotent).
- Tooling is containerised (`rclone/rclone`, `alpine`) — nothing extra installed on the box.

## Future option (DEFERRED — not implemented) — a 4th copy on OneDrive/SharePoint

If the **Microsoft 365 Business Basic** subscription (1 user, ~€7/mo) is kept, its **~2 TB** of
OneDrive (1 TB) + SharePoint (~1 TB) can serve as an **extra offsite backup destination** — far larger
than R2's free tier. `rclone` already in the pipeline **natively supports OneDrive and SharePoint
remotes**, so it's near-zero extra effort:

- Add an `onedrive`/`sharepoint` rclone remote (OAuth token in `.env.prod.sops`), then
  `rclone sync` the **already-encrypted `.age` artifacts** from R2 → OneDrive (sync *ciphertext* only —
  never decrypt into a 3rd-party cloud).
- Role: a **second independent offsite copy** (strengthens 3-2-1 → effectively 3-2-**2**), *complementing*
  R2, not replacing it.

**Why deferred:** it adds a recurring cost + a US-cloud dependency, against the box's zero-cost/sovereign
posture — only worth it once the M365 subscription is a committed decision. It is **not** app object
storage (that stays R2; OneDrive has no clean S3 API). **When adopted, record it as an ADR** (same as
[ADR 0007](adr/0007-secondary-r2-cost-capped.md) for R2) and wire it into `deploy/backup-to-r2.sh` as an
optional second `rclone` target. See [shared-datastores.md](shared-datastores.md) for the storage model.

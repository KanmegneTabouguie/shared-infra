# deploy/ — provision → reach → configure → run

The Oracle A1 prod box, stood up with a strict one-tool-per-concern split (see `PLAN.md` + the docs site
*Production* page). **Cloudflare-only connectivity** (no Tailscale — ADR 0004).

| Layer | Tool | Where |
|---|---|---|
| Provision | **Terraform** (`oci`) | `../terraform/` — instance + VCN + Cloudflare tunnel/Access/DNS + R2 state |
| Reach | **cloud-init** | `cloud-init.yaml` — SSH key + python3 + break-glass sudo password |
| Configure | **Ansible** | `ansible/` — hardening, firewall, Docker, bring-up |
| Run | **Compose + Makefile** | `../docker-compose.prod.yml` + `make prod-*` |

## Order of operations

```bash
# 0a — PROVISION (orders the paid-but-free A1 box; needs terraform.tfvars filled)
cd ../terraform
terraform init -migrate-state -backend-config=...   # R2 state (first time; see backend.tf)
terraform apply                                      # creates the box + Cloudflare edges
BOX_IP=$(terraform output -raw box_public_ip)

# 0b — REACH: cloud-init runs automatically on first boot. For the FIRST Ansible connection,
#      open public SSH to your IP: set admin_ssh_cidr="<you>/32" in terraform.tfvars + re-apply.

# 0c — CONFIGURE (from the Mac)
cd ../deploy/ansible
ansible-galaxy collection install -r requirements.yml
sed -i '' "s/REPLACE_WITH_box_public_ip/$BOX_IP/" inventory.ini   # bootstrap target
ansible-playbook site.yml --tags provision-config

# --- age-key dance (first run only; the playbook prints the box public key) ---
#   1. copy the printed box age PUBLIC key → ../.sops.yaml (2nd recipient on the .env.prod rule)
#   2. on the Mac:  sops updatekeys ../.env.prod.sops   (re-encrypts to Mac + box)
#      (first ever: create ../.env.prod.sops from real prod values, then updatekeys)
#   3. git commit + push
#   4. re-run the bring-up:  ansible-playbook site.yml --tags deploy

# ONGOING — switch inventory to the Cloudflare Access SSH ProxyCommand, then CLOSE public SSH:
#   (uncomment the ansible_ssh_common_args block in inventory.ini)
#   set admin_ssh_cidr="" in terraform.tfvars + terraform apply
#   routine deploys:  ansible-playbook site.yml --tags deploy
```

## Admin access (Cloudflare Access, no VPN)

```bash
# SSH:
ssh -o ProxyCommand="cloudflared access ssh --hostname ssh.int.kanmegne.com" ubuntu@ssh.int.kanmegne.com
# DBeaver → prod Postgres (then point DBeaver at 127.0.0.1:5433, role <proj>_ro):
cloudflared access tcp --hostname db.int.kanmegne.com --url 127.0.0.1:5433
```

## Break-glass

If Cloudflare Access / the tunnel is unreachable: the **OCI Cloud Console → serial console** + the
**local sudo password** (set by cloud-init, stored off-box). Terraform carries `prevent_destroy` on the
instance; keep the tenancy on Pay-As-You-Go so Oracle doesn't reclaim the idle Always-Free VM.

# Security Policy

> Default policy for all **KanmegneTabouguie** repositories (propagated from the `.github` repo).
> A repo may override this with its own `SECURITY.md`.

## Reporting a vulnerability

**Do not open a public issue for a security vulnerability.** Instead:

- Use **GitHub Private Vulnerability Reporting** on the affected repo (*Security → Report a
  vulnerability*), or
- Email **kanmegnea@gmail.com** with details and, if possible, a minimal reproduction.

You'll get an acknowledgement within a few days. Please allow reasonable time for a fix before any
public disclosure.

## Scope & handling

- Supported: the **default branch** (`main`) of each repo.
- Secrets are encrypted at rest with **SOPS + age** and must never be committed in plaintext
  (a `gitleaks` pre-commit + CI gate enforces this). If you believe a secret leaked, report it as a
  vulnerability — rotation is treated as urgent.
- Container images are scanned (**Trivy**, CRITICAL) and signed (**cosign**); dependencies are tracked
  (**Dependabot**) and code is analysed (**CodeQL**). Findings are triaged on the repo's Security tab.

## Good practice for contributors

- Never paste live credentials into issues, PRs, logs, or commits.
- Pull requests that touch auth, secrets, network policy, or public surface get extra review.
- Report suspected supply-chain issues (a malicious/typosquatted dependency, a compromised Action)
  with the same urgency as a code vulnerability.

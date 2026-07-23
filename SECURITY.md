# Security policy

## Safe deployment assumptions

This repository is designed for one trusted Windows machine.

- Keep Odysseus, the model API, SearXNG, and ChromaDB on `127.0.0.1`.
- Keep Odysseus authentication enabled.
- Do not publish `config\local.psd1`.
- Do not commit model weights, databases, logs, `.env`, certificates, or keys.
- Do not expose raw service ports through a router, public firewall rule, or tunnel.

If remote access is required, use a properly authenticated HTTPS reverse proxy or private network and follow Odysseus’s upstream security guidance.

## Local API-key limitation

When `--api-key` is passed to `llama-server.exe`, another administrator or sufficiently privileged local process may be able to inspect the process command line. The key protects the API from casual local access; it is not a boundary against a hostile machine administrator.

## Before publishing a change

Run:

```powershell
.\scripts\Test-RepositorySafety.ps1
git status --short
git diff --cached
```

The scanner rejects:

- personal Windows user paths;
- common token/private-key patterns;
- live local config and application state;
- model/binary extensions;
- unexpectedly large files.

GitHub secret scanning is an additional safety net, not a substitute for review.

## If a secret is committed

1. Revoke or rotate it immediately.
2. Remove it from the working tree.
3. Purge it from Git history before making the repository public.
4. Check forks, caches, release assets, Actions logs, and screenshots.

Changing the Git history without rotating the credential is insufficient.

## Reporting a vulnerability

Please use GitHub’s private vulnerability-reporting feature when available. Do not open a public issue containing credentials, private paths, or exploit details.

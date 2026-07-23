<div align="center">

# Odysseus + TurboQuant on Windows

**A friendly, local-first launcher and configuration kit for running Odysseus with a TurboQuant/llama.cpp-compatible GGUF model on Windows 11.**

[![Windows](https://img.shields.io/badge/Windows-11-0078D4?logo=windows11&logoColor=white)](https://www.microsoft.com/windows/windows-11)
[![PowerShell](https://img.shields.io/badge/PowerShell-5.1%2B-5391FE?logo=powershell&logoColor=white)](https://learn.microsoft.com/powershell/)
[![License](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE)
[![Validate](https://github.com/xdCloudy/odysseus-turboquant-windows/actions/workflows/validate.yml/badge.svg)](https://github.com/xdCloudy/odysseus-turboquant-windows/actions/workflows/validate.yml)

[Quick start](#quick-start) · [Windows LLM patch](docs/WINDOWS-LLM-PATCH.md) · [Configuration](docs/CONFIGURATION.md) · [Troubleshooting](docs/TROUBLESHOOTING.md) · [Security](SECURITY.md)

</div>

---

## What this is

This repository joins four local services into one predictable Windows workflow:

```text
TurboQuant / llama-server
          ↓ OpenAI-compatible API
       Odysseus
        ↙     ↘
   SearXNG   ChromaDB
```

The launcher can:

- validate paths and prerequisites;
- start or reuse Docker Desktop, SearXNG, and ChromaDB;
- start or reuse a loopback-only model API;
- verify a normal model response;
- verify a native PowerShell function call;
- optionally patch Odysseus so agent commands and model guidance are Windows-native;
- start Odysseus from its Python virtual environment;
- wait for health/readiness;
- prevent accidental duplicate services;
- write timestamped logs;
- stop only the processes it started.

It does **not** redistribute Odysseus, TurboQuant, model weights, or any credentials.

## Quick start

### 1. Install the prerequisites

- Windows 11
- Windows PowerShell 5.1 or PowerShell 7
- [Git](https://git-scm.com/download/win)
- [Docker Desktop](https://www.docker.com/products/docker-desktop/)
- a working [Odysseus](https://github.com/odysseus-dev/odysseus) source checkout with its Windows virtual environment
- a TurboQuant or compatible `llama-server.exe`
- a GGUF model that supports the chat template/features you intend to use

This kit assumes Odysseus itself is already installed. See its upstream setup guide first.

### 2. Clone this repository

```powershell
git clone https://github.com/xdCloudy/odysseus-turboquant-windows.git
Set-Location .\odysseus-turboquant-windows
```

### 3. Create your private local config

```powershell
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass `
  -File .\scripts\Initialize-Config.ps1 `
  -ApplyWindowsPatch
```

The setup asks for three paths:

1. your Odysseus checkout;
2. the directory containing `llama-server.exe`;
3. your GGUF model.

It writes `config\local.psd1`, generates a random local API key, and never prints that key. The file is ignored by Git.

`-ApplyWindowsPatch` also applies the repository's [reversible Windows LLM patch](docs/WINDOWS-LLM-PATCH.md) to the selected Odysseus source checkout. It makes both model-facing guidance and command execution PowerShell-aware. Omit the switch if your Odysseus fork already provides equivalent native Windows handling.

### 4. Configure Odysseus

Copy the relevant lines from [`config/odysseus.env.example`](config/odysseus.env.example) into the `.env` in your Odysseus checkout.

Then add a model endpoint in Odysseus Settings:

```text
Base URL: http://127.0.0.1:8011/v1
Model:    the ModelAlias from config\local.psd1
API key:  the ModelApiKey from config\local.psd1
```

The illustrative endpoint shape is in [`config/odysseus-model-endpoint.example.json`](config/odysseus-model-endpoint.example.json). Configure it through the UI; do not replace live Odysseus state with the example JSON.

### 5. Start everything

```powershell
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass `
  -File .\scripts\Start-OdysseusTurboQuant.ps1 `
  -LeaveRunning
```

Odysseus opens at [http://127.0.0.1:7000](http://127.0.0.1:7000).

## Common commands

Start without opening the browser:

```powershell
.\scripts\Start-OdysseusTurboQuant.ps1 -NoBrowser -LeaveRunning
```

Check an already-running stack:

```powershell
.\scripts\Start-OdysseusTurboQuant.ps1 -HealthCheckOnly -NoBrowser
```

Run the repository safety check:

```powershell
.\scripts\Test-RepositorySafety.ps1
```

Check or remove the Odysseus Windows patch:

```powershell
.\scripts\Set-OdysseusWindowsLlmPatch.ps1 `
  -OdysseusDirectory 'C:\path\to\odysseus' `
  -Action Status

.\scripts\Set-OdysseusWindowsLlmPatch.ps1 `
  -OdysseusDirectory 'C:\path\to\odysseus' `
  -Action Remove
```

## Safe defaults

- All four service ports bind to `127.0.0.1`.
- Odysseus authentication remains enabled.
- The generated local API key lives only in an ignored file.
- Logs, databases, local config, binaries, and model weights are ignored.
- The launcher refuses placeholder paths and unhealthy occupied ports.
- No firewall rule or Windows security setting is changed.

Read [SECURITY.md](SECURITY.md) before exposing any service beyond the local machine.

## Tested configuration

The original configuration was validated with:

- Windows 11;
- a TurboQuant-modified Windows `llama-server.exe`;
- Qwen 3.x 35B-class GGUF;
- 131,072-token context;
- a single parallel slot;
- Flash Attention;
- `q8_0` K cache and TurboQuant `turbo3` V cache;
- SearXNG on port 8080;
- ChromaDB on port 8100;
- Odysseus on port 7000;
- model API on port 8011.

Those values are examples, not universal recommendations. Adjust context, cache types, CPU MoE layers, GPU offload, batch size, and threads for your hardware.

## Repository layout

```text
config/
  local.example.psd1                 safe launcher template
  odysseus.env.example               minimal Odysseus .env overlay
  odysseus-model-endpoint.example.json
docs/
  ARCHITECTURE.md
  CONFIGURATION.md
  QUICKSTART.md
  TROUBLESHOOTING.md
scripts/
  Initialize-Config.ps1
  Set-OdysseusWindowsLlmPatch.ps1
  Start-OdysseusTurboQuant.ps1
  Test-RepositorySafety.ps1
tests/
  Test-WindowsLlmPatch.ps1
```

## Important notes

- `-ExecutionPolicy Bypass` applies only to that PowerShell process. It does not change machine policy.
- API keys passed to `llama-server.exe` can be visible to local process-inspection tools. Keep the host trusted and loopback-only.
- Some Qwen templates support `chat_template_kwargs.enable_thinking`; others do not. Disable `DisableThinkingForHealthChecks` if your server rejects it.
- Turn off `RunToolCallHealthCheck` if your model intentionally does not support function calling.
- Do not commit `config\local.psd1`.

## Upstream projects

- [Odysseus](https://github.com/odysseus-dev/odysseus) — self-hosted AI workspace
- [llama.cpp](https://github.com/ggml-org/llama.cpp) — local inference server/API
- [Qwen](https://github.com/QwenLM/Qwen3) — model family
- [SearXNG](https://github.com/searxng/searxng) — metasearch
- [Chroma](https://github.com/chroma-core/chroma) — vector database

TurboQuant builds and model weights have their own licences and distribution terms. Obtain them from sources you trust.

## Contributing

Small, focused improvements are welcome. Please read [CONTRIBUTING.md](CONTRIBUTING.md), keep examples generic, and run the safety scanner before committing.

## Disclaimer

This community configuration kit is not affiliated with or endorsed by the upstream projects. It is provided without warranty. Review scripts before running them and keep backups of configuration you care about.

## License

The scripts and documentation in this repository are available under the [MIT License](LICENSE). Upstream software and models retain their own licences.

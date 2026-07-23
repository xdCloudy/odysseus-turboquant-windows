# Quick start

This is the short version. The main [README](../README.md) contains the explanations.

## Before you begin

Confirm these paths exist:

```text
<Odysseus>\venv\Scripts\python.exe
<TurboQuant>\llama-server.exe
<Models>\your-model.gguf
```

Docker Desktop should be installed. It may be stopped; the launcher can start it.

## Set up

```powershell
git clone https://github.com/xdCloudy/odysseus-turboquant-windows.git
Set-Location .\odysseus-turboquant-windows

powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass `
  -File .\scripts\Initialize-Config.ps1 `
  -ApplyWindowsPatch
```

The optional switch installs the reversible [Windows LLM patch](WINDOWS-LLM-PATCH.md). Omit it when the Odysseus checkout already has native PowerShell execution and Windows runtime guidance.

Copy the safe overlay values from `config\odysseus.env.example` into the `.env` in your Odysseus checkout.

In Odysseus Settings, add:

```text
URL:      http://127.0.0.1:8011/v1
Model:    value of ModelAlias in config\local.psd1
API key:  value of ModelApiKey in config\local.psd1
```

## Start

```powershell
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass `
  -File .\scripts\Start-OdysseusTurboQuant.ps1 `
  -LeaveRunning
```

Open [http://127.0.0.1:7000](http://127.0.0.1:7000).

## Check

```powershell
.\scripts\Start-OdysseusTurboQuant.ps1 -HealthCheckOnly -NoBrowser
```

Expected final line:

```text
All health checks passed.
```

If it does not pass, see [Troubleshooting](TROUBLESHOOTING.md).

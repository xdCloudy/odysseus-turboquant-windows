# Troubleshooting

## PowerShell says the script is not digitally signed

Run it with a process-scoped bypass:

```powershell
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass `
  -File .\scripts\Start-OdysseusTurboQuant.ps1 `
  -LeaveRunning
```

This does not change the machine-wide execution policy.

## `config\local.psd1` is missing

Run:

```powershell
.\scripts\Initialize-Config.ps1
```

To replace an existing local config:

```powershell
.\scripts\Initialize-Config.ps1 -Force
```

## A required path is missing

Check:

```powershell
Test-Path '<Odysseus>\venv\Scripts\python.exe'
Test-Path '<TurboQuant>\llama-server.exe'
Test-Path '<Models>\your-model.gguf'
```

The TurboQuant directory must directly contain `llama-server.exe`.

## A port is occupied but unhealthy

Find the listener:

```powershell
Get-NetTCPConnection -State Listen -LocalPort 7000,8011,8080,8100 |
  Select-Object LocalAddress,LocalPort,OwningProcess
```

Inspect the process:

```powershell
Get-CimInstance Win32_Process -Filter 'ProcessId=<PID>' |
  Select-Object ProcessId,Name,CommandLine
```

Do not terminate an unknown process. Change the port or stop the known conflicting application.

## Docker Desktop will not become ready

Open Docker Desktop and wait for the engine to finish starting:

```powershell
docker info
docker compose version
```

Then rerun the launcher.

## SearXNG or ChromaDB will not start

From the Odysseus checkout:

```powershell
docker compose ps
docker compose logs --tail 100 searxng
docker compose logs --tail 100 chromadb
```

Verify the service names in your Odysseus Compose file match `ComposeServices`.

## The model API starts but the normal probe fails

- Confirm `ModelAlias` matches the advertised model.
- Check the newest `logs\*-model.stderr.log`.
- Lower context/batch/cache settings for your hardware.
- If the template rejects `chat_template_kwargs`, set:

```powershell
DisableThinkingForHealthChecks = $false
```

## The PowerShell tool-call probe fails

The model or chat template did not return an OpenAI-compatible function call.

Try:

- ensuring the server was started with `--jinja`;
- using a model/template with tool support;
- reviewing the model server log;
- setting `RunToolCallHealthCheck = $false` only if tool calling is intentionally unsupported.

## Odysseus is healthy but cannot use the model

In Odysseus Settings, confirm:

```text
Base URL = http://127.0.0.1:8011/v1
Model    = ModelAlias from config\local.psd1
API key  = ModelApiKey from config\local.psd1
```

Do not paste the key into an issue or screenshot.

## Where are the logs?

The launcher writes to:

```text
<this repository>\logs
```

The directory is ignored by Git. Check the latest health log first, then model/Odysseus stderr.

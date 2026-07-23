# Configuration

The launcher reads `config\local.psd1`. Create it with `Initialize-Config.ps1` or copy `local.example.psd1`.

## Core paths

| Key | Meaning |
|---|---|
| `OdysseusDirectory` | source checkout containing `app.py` and `venv` |
| `TurboQuantDirectory` | folder containing `llama-server.exe` |
| `ModelPath` | absolute path to one GGUF model |
| `ModelAlias` | name advertised by the OpenAI-compatible API |
| `ModelApiKey` | local API key shared with the Odysseus endpoint |

Never commit `local.psd1`.

## Ports

| Key | Default | Service |
|---|---:|---|
| `OdysseusPort` | 7000 | web UI/API |
| `ModelPort` | 8011 | local OpenAI-compatible model API |
| `SearXNGPort` | 8080 | local web search |
| `ChromaDBPort` | 8100 | local vector database |

The launcher binds the model and Odysseus to `127.0.0.1`. The bundled Odysseus Compose file should also bind SearXNG and ChromaDB to loopback.

## Docker support services

Set:

```powershell
ManageDockerServices = $true
ComposeServices = @('searxng', 'chromadb')
```

The launcher finds the Compose file in the Odysseus checkout and starts only missing services. It tracks which services it started and stops only those when running in attached mode.

Set `ManageDockerServices = $false` if you operate these services separately.

## Model arguments

The launcher owns these arguments:

```text
-m <ModelPath>
--alias <ModelAlias>
--host 127.0.0.1
--port <ModelPort>
--api-key <ModelApiKey>   (when non-empty)
```

Do not repeat them in `LlamaArguments`.

Example tuning block:

```powershell
LlamaArguments = @(
    '--no-mmproj'
    '--jinja'
    '-c'
    '131072'
    '-np'
    '1'
    '-ngl'
    'auto'
    '--n-cpu-moe'
    '24'
    '--flash-attn'
    'on'
    '--cache-type-k'
    'q8_0'
    '--cache-type-v'
    'turbo3'
)
```

Not every llama.cpp build supports TurboQuant-specific cache types. Use values supported by your binary.

## Health checks

`DisableThinkingForHealthChecks = $true` adds:

```json
{
  "chat_template_kwargs": {
    "enable_thinking": false
  }
}
```

This keeps small Qwen probes short. Set it to false when the template rejects the option.

`RunToolCallHealthCheck = $true` requires the model to emit a native function call named `powershell`. Set false for a text-only model.

## Odysseus environment overlay

`config\odysseus.env.example` is intentionally short. Merge it into the current upstream `.env.example` rather than replacing that file. Preserve any settings your installation already needs.

## Timeouts

Startup timeouts are seconds:

```powershell
StartupTimeouts = @{
    Docker = 180
    SearXNG = 180
    ChromaDB = 180
    Model = 300
    Odysseus = 120
}
```

Large models on slower disks may need a longer `Model` timeout.

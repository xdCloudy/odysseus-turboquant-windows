# Architecture

## Startup sequence

```mermaid
flowchart TD
    A["Load ignored local.psd1"] --> B["Validate paths and placeholders"]
    B --> C{"Manage Docker services?"}
    C -- Yes --> D["Start/reuse Docker Desktop"]
    D --> E["Start/reuse SearXNG and ChromaDB"]
    C -- No --> F["Skip Docker management"]
    E --> G["Start/reuse loopback model API"]
    F --> G
    G --> H["Normal model completion probe"]
    H --> I["Optional PowerShell tool-call probe"]
    I --> J["Start/reuse Odysseus source"]
    J --> K["Health/readiness gate"]
    K --> L["Open UI or leave running"]
```

## Ownership model

The launcher records which components it started:

- model process;
- Odysseus process;
- individual Compose services.

In attached mode, Ctrl+C reaches `finally`, which stops only those owned components. Healthy services that were already running are reused and left running.

`-LeaveRunning` deliberately clears ownership before the script exits.

## Trust boundaries

- All HTTP services use loopback addresses.
- The model API key is stored in ignored local configuration.
- The launcher does not edit Odysseus databases or settings directly.
- The user adds the model endpoint through the Odysseus UI.
- Docker socket access is not enabled by this repository.

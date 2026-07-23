@{
    # Copy this file to config\local.psd1, or run:
    #   .\scripts\Initialize-Config.ps1
    #
    # local.psd1 is ignored by Git. Never commit the generated API key.

    OdysseusDirectory = 'C:\path\to\odysseus'
    TurboQuantDirectory = 'C:\path\to\turboquant-build'
    ModelPath = 'C:\path\to\your-model.gguf'

    ModelAlias = 'qwen-local'
    ModelApiKey = '<generated-by-initialize-config>'

    OdysseusPort = 7000
    ModelPort = 8011
    SearXNGPort = 8080
    ChromaDBPort = 8100

    # The launcher can start the two supporting services from the Odysseus
    # Docker Compose file. Set false if you manage them another way.
    ManageDockerServices = $true
    ComposeServices = @('searxng', 'chromadb')

    # Useful for Qwen-family reasoning models served by llama.cpp-compatible
    # APIs. Disable if your server/template rejects chat_template_kwargs.
    DisableThinkingForHealthChecks = $true
    RunToolCallHealthCheck = $true

    StartupTimeouts = @{
        Docker = 180
        SearXNG = 180
        ChromaDB = 180
        Model = 300
        Odysseus = 120
    }

    # These options are appended after the launcher-managed model, alias,
    # loopback host, port, and optional API key arguments.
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
        '-b'
        '2048'
        '-ub'
        '512'
        '-t'
        '6'
        '-tb'
        '12'
        '--cache-prompt'
        '--cache-ram'
        '1024'
    )
}

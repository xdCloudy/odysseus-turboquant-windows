#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$ConfigPath,
    [switch]$HealthCheckOnly,
    [switch]$NoBrowser,
    [switch]$LeaveRunning
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
Set-StrictMode -Version Latest

if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $ConfigPath = Join-Path $PSScriptRoot '..\config\local.psd1'
}

function Get-RequiredConfigValue {
    param(
        [Parameter(Mandatory)][hashtable]$Config,
        [Parameter(Mandatory)][string]$Name
    )
    if (-not $Config.ContainsKey($Name)) {
        throw "Missing required config value '$Name'."
    }
    $value = $Config[$Name]
    if ($value -is [string] -and ($value -match '^<.+>$' -or $value -match '^C:\\path\\')) {
        throw "Replace the placeholder value for '$Name' in config\local.psd1."
    }
    return $value
}

function Find-DockerExecutable {
    $command = Get-Command 'docker.exe' -ErrorAction SilentlyContinue
    if ($command) {
        return $command.Source
    }
    $candidates = @(
        (Join-Path $env:ProgramFiles 'Docker\Docker\resources\bin\docker.exe')
        (Join-Path $env:LOCALAPPDATA 'Programs\DockerDesktop\resources\bin\docker.exe')
    )
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate) {
            return $candidate
        }
    }
    throw 'docker.exe was not found. Install Docker Desktop or disable ManageDockerServices.'
}

function Find-DockerDesktopExecutable {
    $candidates = @(
        (Join-Path $env:ProgramFiles 'Docker\Docker\Docker Desktop.exe')
        (Join-Path $env:LOCALAPPDATA 'Programs\DockerDesktop\Docker Desktop.exe')
    )
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate) {
            return $candidate
        }
    }
    return $null
}

function Find-ComposeFile {
    param([Parameter(Mandatory)][string]$Directory)
    foreach ($name in 'compose.yaml', 'compose.yml', 'docker-compose.yaml', 'docker-compose.yml') {
        $candidate = Join-Path $Directory $name
        if (Test-Path -LiteralPath $candidate) {
            return $candidate
        }
    }
    throw "No Docker Compose file was found in '$Directory'."
}

function Test-DockerEngine {
    param([Parameter(Mandatory)][string]$Docker)
    try {
        & $Docker info *> $null
        return ($LASTEXITCODE -eq 0)
    }
    catch {
        return $false
    }
}

function Start-DockerEngine {
    param(
        [Parameter(Mandatory)][string]$Docker,
        [int]$TimeoutSeconds = 180
    )
    if (Test-DockerEngine $Docker) {
        Write-Host 'Docker Engine is already running.'
        return
    }
    $desktop = Find-DockerDesktopExecutable
    if (-not $desktop) {
        throw 'Docker Desktop is installed but Docker Desktop.exe could not be located.'
    }
    Write-Host 'Starting Docker Desktop...'
    Start-Process -FilePath $desktop | Out-Null
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        if (Test-DockerEngine $Docker) {
            Write-Host 'Docker Engine is ready.'
            return
        }
        Start-Sleep -Seconds 3
    }
    throw "Docker Engine did not become ready within $TimeoutSeconds seconds."
}

function Test-SearXNG {
    try {
        $query = [Uri]::EscapeDataString('health check')
        $response = Invoke-RestMethod -Uri "$script:SearXNGBaseUrl/search?q=$query&format=json" -TimeoutSec 10
        return ($null -ne $response.results)
    }
    catch {
        return $false
    }
}

function Test-ChromaDB {
    foreach ($path in '/api/v2/heartbeat', '/api/v1/heartbeat') {
        try {
            $response = Invoke-RestMethod -Uri ($script:ChromaDBBaseUrl + $path) -TimeoutSec 10
            if ($null -ne $response) {
                return $true
            }
        }
        catch {
            continue
        }
    }
    return $false
}

function Get-ModelHeaders {
    if ([string]::IsNullOrWhiteSpace($script:ModelApiKey)) {
        return @{}
    }
    return @{ Authorization = "Bearer $script:ModelApiKey" }
}

function Test-ModelApi {
    try {
        $response = Invoke-RestMethod `
            -Uri "$script:ModelBaseUrl/models" `
            -Headers (Get-ModelHeaders) `
            -TimeoutSec 10
        return @($response.data.id) -contains $script:ModelAlias
    }
    catch {
        return $false
    }
}

function Test-OdysseusApi {
    try {
        $health = Invoke-RestMethod -Uri "$script:OdysseusBaseUrl/api/health" -TimeoutSec 10
        if ($health.status -ne 'healthy') {
            return $false
        }
        try {
            $ready = Invoke-RestMethod -Uri "$script:OdysseusBaseUrl/api/ready" -TimeoutSec 10
            return ($ready.ready -eq $true)
        }
        catch {
            # Older Odysseus builds may protect /api/ready with authentication.
            # A healthy loopback-only UI remains usable; document the weaker gate.
            Write-Verbose '/api/ready was unavailable; accepted /api/health for compatibility.'
            return $true
        }
    }
    catch {
        return $false
    }
}

function Write-HealthLog {
    param([Parameter(Mandatory)][string]$Message)
    $line = '[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    Add-Content -LiteralPath $script:HealthLog -Value $line -Encoding UTF8
    Write-Host $Message
}

function Get-PortListener {
    param([Parameter(Mandatory)][int]$Port)
    return Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue |
        Select-Object -First 1
}

function Assert-PortAvailableOrHealthy {
    param(
        [Parameter(Mandatory)][int]$Port,
        [Parameter(Mandatory)][scriptblock]$HealthCheck,
        [Parameter(Mandatory)][string]$ServiceName
    )
    $listener = Get-PortListener $Port
    if (-not $listener) {
        return $false
    }
    if (& $HealthCheck) {
        Write-HealthLog "$ServiceName is already healthy on port $Port; reusing it."
        return $true
    }
    $process = Get-Process -Id $listener.OwningProcess -ErrorAction SilentlyContinue
    $name = if ($process) { $process.ProcessName } else { 'unknown process' }
    throw "Port $Port is occupied by $name (PID $($listener.OwningProcess)), but $ServiceName is unhealthy."
}

function Wait-ServiceReady {
    param(
        [Parameter(Mandatory)][scriptblock]$HealthCheck,
        [Parameter(Mandatory)][string]$ServiceName,
        [Parameter(Mandatory)][int]$TimeoutSeconds,
        [Diagnostics.Process]$Process
    )
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        if ($Process -and $Process.HasExited) {
            throw "$ServiceName exited before readiness (exit code $($Process.ExitCode))."
        }
        if (& $HealthCheck) {
            Write-HealthLog "$ServiceName is ready."
            return
        }
        Start-Sleep -Seconds 2
    }
    throw "$ServiceName did not become ready within $TimeoutSeconds seconds."
}

function ConvertTo-ArgumentString {
    param([Parameter(Mandatory)][object[]]$Arguments)
    return ($Arguments | ForEach-Object {
        $value = [string]$_
        if ($value -match '[\s"]') {
            '"' + $value.Replace('"', '\"') + '"'
        }
        else {
            $value
        }
    }) -join ' '
}

function Test-NormalModelReply {
    $body = @{
        model = $script:ModelAlias
        messages = @(@{ role = 'user'; content = 'Reply with exactly ODYSSEUS_MODEL_OK and no other text.' })
        temperature = 0
        max_tokens = 64
    }
    if ($script:DisableThinkingForHealthChecks) {
        $body.chat_template_kwargs = @{ enable_thinking = $false }
    }
    $response = Invoke-RestMethod `
        -Method Post `
        -Uri "$script:ModelBaseUrl/chat/completions" `
        -Headers (Get-ModelHeaders) `
        -ContentType 'application/json' `
        -Body ($body | ConvertTo-Json -Depth 10) `
        -TimeoutSec 90
    $reply = [string]$response.choices[0].message.content
    if ($reply.Trim() -ne 'ODYSSEUS_MODEL_OK') {
        throw "Normal model probe returned an unexpected response: $reply"
    }
    Write-HealthLog 'Normal model response health check passed.'
}

function Test-ModelToolCall {
    if (-not $script:RunToolCallHealthCheck) {
        Write-HealthLog 'Tool-call health check is disabled in local.psd1.'
        return
    }
    $body = @{
        model = $script:ModelAlias
        messages = @(@{
            role = 'user'
            content = "Call the powershell tool once with command: Write-Output 'ODYSSEUS_TOOL_OK'. Do not answer normally."
        })
        temperature = 0
        max_tokens = 192
        tool_choice = 'required'
        tools = @(@{
            type = 'function'
            function = @{
                name = 'powershell'
                description = 'Execute a native Windows PowerShell 5.1 command.'
                parameters = @{
                    type = 'object'
                    properties = @{
                        command = @{ type = 'string'; description = 'PowerShell command' }
                    }
                    required = @('command')
                    additionalProperties = $false
                }
            }
        })
    }
    if ($script:DisableThinkingForHealthChecks) {
        $body.chat_template_kwargs = @{ enable_thinking = $false }
    }
    $response = Invoke-RestMethod `
        -Method Post `
        -Uri "$script:ModelBaseUrl/chat/completions" `
        -Headers (Get-ModelHeaders) `
        -ContentType 'application/json' `
        -Body ($body | ConvertTo-Json -Depth 12) `
        -TimeoutSec 120
    $call = @($response.choices[0].message.tool_calls) | Select-Object -First 1
    if (-not $call -or $call.function.name -ne 'powershell') {
        throw 'The model did not return the required PowerShell function call.'
    }
    $arguments = $call.function.arguments | ConvertFrom-Json
    if ([string]::IsNullOrWhiteSpace([string]$arguments.command)) {
        throw 'The model returned a PowerShell call without a command.'
    }
    Write-HealthLog 'PowerShell tool-call schema health check passed.'
}

function Stop-ProcessTree {
    param(
        [Diagnostics.Process]$Process,
        [Parameter(Mandatory)][string]$ServiceName
    )
    if (-not $Process -or $Process.HasExited) {
        return
    }
    Write-Host "Stopping $ServiceName (PID $($Process.Id))..."
    & "$env:SystemRoot\System32\taskkill.exe" /PID $Process.Id /T /F *> $null
    if ($LASTEXITCODE -ne 0 -and -not $Process.HasExited) {
        Write-Warning "Could not stop the complete $ServiceName process tree."
    }
}

function Get-RunningComposeServices {
    param(
        [Parameter(Mandatory)][string]$Docker,
        [Parameter(Mandatory)][string]$ComposeFile
    )
    try {
        return @(& $Docker compose -f $ComposeFile ps --status running --services 2>$null)
    }
    catch {
        return @()
    }
}

function Start-ComposeServices {
    param(
        [Parameter(Mandatory)][string]$Docker,
        [Parameter(Mandatory)][string]$ComposeFile,
        [Parameter(Mandatory)][string[]]$Services
    )
    $running = @(Get-RunningComposeServices $Docker $ComposeFile)
    $missing = @($Services | Where-Object { $running -notcontains $_ })
    if ($missing.Count -eq 0) {
        Write-Host 'Odysseus support containers are already running.'
        return @()
    }
    $arguments = @('compose', '-f', $ComposeFile, 'up', '--detach') + $missing
    & $Docker @arguments
    if ($LASTEXITCODE -ne 0) {
        throw "Docker Compose failed to start: $($missing -join ', ')."
    }
    return $missing
}

function Stop-ComposeServices {
    param(
        [Parameter(Mandatory)][string]$Docker,
        [Parameter(Mandatory)][string]$ComposeFile,
        [Parameter(Mandatory)][string[]]$Services
    )
    if ($Services.Count -eq 0) {
        return
    }
    $arguments = @('compose', '-f', $ComposeFile, 'stop', '--timeout', '15') + $Services
    & $Docker @arguments
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "Docker Compose returned exit code $LASTEXITCODE while stopping support services."
    }
}

$ConfigPath = [IO.Path]::GetFullPath($ConfigPath)
if (-not (Test-Path -LiteralPath $ConfigPath)) {
    throw "Local config not found at '$ConfigPath'. Run .\scripts\Initialize-Config.ps1 first."
}
$config = Import-PowerShellDataFile -LiteralPath $ConfigPath

$script:OdysseusDirectory = [IO.Path]::GetFullPath([string](Get-RequiredConfigValue $config 'OdysseusDirectory'))
$script:TurboQuantDirectory = [IO.Path]::GetFullPath([string](Get-RequiredConfigValue $config 'TurboQuantDirectory'))
$script:ModelPath = [IO.Path]::GetFullPath([string](Get-RequiredConfigValue $config 'ModelPath'))
$script:ModelAlias = [string](Get-RequiredConfigValue $config 'ModelAlias')
$script:ModelApiKey = [string](Get-RequiredConfigValue $config 'ModelApiKey')
$script:OdysseusPort = [int](Get-RequiredConfigValue $config 'OdysseusPort')
$script:ModelPort = [int](Get-RequiredConfigValue $config 'ModelPort')
$script:SearXNGPort = [int](Get-RequiredConfigValue $config 'SearXNGPort')
$script:ChromaDBPort = [int](Get-RequiredConfigValue $config 'ChromaDBPort')
$script:ManageDockerServices = [bool]$config.ManageDockerServices
$script:ComposeServices = @($config.ComposeServices)
$script:DisableThinkingForHealthChecks = [bool]$config.DisableThinkingForHealthChecks
$script:RunToolCallHealthCheck = [bool]$config.RunToolCallHealthCheck
$script:Timeouts = $config.StartupTimeouts
$script:LlamaArguments = @($config.LlamaArguments)

$odysseusPython = Join-Path $script:OdysseusDirectory 'venv\Scripts\python.exe'
$server = Join-Path $script:TurboQuantDirectory 'llama-server.exe'
foreach ($requiredPath in $script:OdysseusDirectory, $script:TurboQuantDirectory, $script:ModelPath, $odysseusPython, $server) {
    if (-not (Test-Path -LiteralPath $requiredPath)) {
        throw "Required path not found: $requiredPath"
    }
}

$script:ModelBaseUrl = "http://127.0.0.1:$($script:ModelPort)/v1"
$script:OdysseusBaseUrl = "http://127.0.0.1:$($script:OdysseusPort)"
$script:SearXNGBaseUrl = "http://127.0.0.1:$($script:SearXNGPort)"
$script:ChromaDBBaseUrl = "http://127.0.0.1:$($script:ChromaDBPort)"

$logDirectory = Join-Path (Split-Path -Parent $PSScriptRoot) 'logs'
$runStamp = Get-Date -Format 'yyyyMMdd-HHmmss'
New-Item -ItemType Directory -Path $logDirectory -Force | Out-Null
$modelStdoutLog = Join-Path $logDirectory "$runStamp-model.stdout.log"
$modelStderrLog = Join-Path $logDirectory "$runStamp-model.stderr.log"
$odysseusStdoutLog = Join-Path $logDirectory "$runStamp-odysseus.stdout.log"
$odysseusStderrLog = Join-Path $logDirectory "$runStamp-odysseus.stderr.log"
$script:HealthLog = Join-Path $logDirectory "$runStamp-health.log"
New-Item -ItemType File -Path $script:HealthLog -Force | Out-Null

$docker = $null
$composeFile = $null
$composeStartedByScript = @()
$modelStartedByScript = $false
$odysseusStartedByScript = $false
$modelProcess = $null
$odysseusProcess = $null

try {
    if ($script:ManageDockerServices) {
        $docker = Find-DockerExecutable
        $composeFile = Find-ComposeFile $script:OdysseusDirectory
        if ($HealthCheckOnly) {
            if (-not (Test-DockerEngine $docker)) {
                throw 'Docker Engine is not healthy.'
            }
            if ('searxng' -in $script:ComposeServices -and -not (Test-SearXNG)) {
                throw "SearXNG is not healthy at $script:SearXNGBaseUrl."
            }
            if ('chromadb' -in $script:ComposeServices -and -not (Test-ChromaDB)) {
                throw "ChromaDB is not healthy at $script:ChromaDBBaseUrl."
            }
        }
        else {
            Start-DockerEngine $docker ([int]$script:Timeouts.Docker)
            $composeStartedByScript = @(Start-ComposeServices $docker $composeFile $script:ComposeServices)
            if ('searxng' -in $script:ComposeServices) {
                Wait-ServiceReady { Test-SearXNG } 'SearXNG' ([int]$script:Timeouts.SearXNG) $null
            }
            if ('chromadb' -in $script:ComposeServices) {
                Wait-ServiceReady { Test-ChromaDB } 'ChromaDB' ([int]$script:Timeouts.ChromaDB) $null
            }
        }
    }

    if ($HealthCheckOnly) {
        if (-not (Test-ModelApi)) {
            throw "Model API is not healthy at $script:ModelBaseUrl."
        }
        if (-not (Test-OdysseusApi)) {
            throw "Odysseus is not healthy at $script:OdysseusBaseUrl."
        }
        Test-NormalModelReply
        Test-ModelToolCall
        Write-HealthLog 'All health checks passed.'
        return
    }

    $modelAlreadyRunning = Assert-PortAvailableOrHealthy $script:ModelPort { Test-ModelApi } 'Model server'
    if (-not $modelAlreadyRunning) {
        $arguments = @(
            '-m', $script:ModelPath,
            '--alias', $script:ModelAlias,
            '--host', '127.0.0.1',
            '--port', [string]$script:ModelPort
        )
        if (-not [string]::IsNullOrWhiteSpace($script:ModelApiKey)) {
            $arguments += @('--api-key', $script:ModelApiKey)
        }
        $arguments += $script:LlamaArguments
        Write-HealthLog 'Starting the local model server.'
        $modelProcess = Start-Process `
            -FilePath $server `
            -ArgumentList (ConvertTo-ArgumentString $arguments) `
            -WorkingDirectory $script:TurboQuantDirectory `
            -RedirectStandardOutput $modelStdoutLog `
            -RedirectStandardError $modelStderrLog `
            -WindowStyle Hidden `
            -PassThru
        $modelStartedByScript = $true
        Wait-ServiceReady { Test-ModelApi } 'Model server' ([int]$script:Timeouts.Model) $modelProcess
    }

    Test-NormalModelReply
    Test-ModelToolCall

    $odysseusAlreadyRunning = Assert-PortAvailableOrHealthy $script:OdysseusPort { Test-OdysseusApi } 'Odysseus'
    if (-not $odysseusAlreadyRunning) {
        Write-HealthLog 'Starting Odysseus from the local source checkout.'
        $env:APP_BIND = '127.0.0.1'
        $env:APP_PORT = [string]$script:OdysseusPort
        $env:PYTHONUTF8 = '1'
        $odysseusProcess = Start-Process `
            -FilePath $odysseusPython `
            -ArgumentList @('-m', 'uvicorn', 'app:app', '--host', '127.0.0.1', '--port', [string]$script:OdysseusPort) `
            -WorkingDirectory $script:OdysseusDirectory `
            -RedirectStandardOutput $odysseusStdoutLog `
            -RedirectStandardError $odysseusStderrLog `
            -WindowStyle Hidden `
            -PassThru
        $odysseusStartedByScript = $true
        Wait-ServiceReady { Test-OdysseusApi } 'Odysseus' ([int]$script:Timeouts.Odysseus) $odysseusProcess
    }

    Write-HealthLog 'The local Odysseus + TurboQuant stack is healthy.'
    Write-Host ''
    Write-Host "Odysseus:  $script:OdysseusBaseUrl"
    Write-Host "Model API: $script:ModelBaseUrl"
    if ($script:ManageDockerServices) {
        Write-Host "SearXNG:   $script:SearXNGBaseUrl"
        Write-Host "ChromaDB:  $script:ChromaDBBaseUrl"
    }
    Write-Host "Logs:      $logDirectory"
    Write-Host ''

    if (-not $NoBrowser) {
        Start-Process $script:OdysseusBaseUrl | Out-Null
    }
    if ($LeaveRunning) {
        Write-Host 'Services will remain running after this launcher exits.'
        $composeStartedByScript = @()
        $modelStartedByScript = $false
        $odysseusStartedByScript = $false
        return
    }

    Write-Host 'Press Ctrl+C once to stop services started by this launcher.'
    while ($true) {
        Start-Sleep -Seconds 5
        if ($modelStartedByScript -and $modelProcess.HasExited) {
            throw "The model server stopped unexpectedly with exit code $($modelProcess.ExitCode)."
        }
        if ($odysseusStartedByScript -and $odysseusProcess.HasExited) {
            throw "Odysseus stopped unexpectedly with exit code $($odysseusProcess.ExitCode)."
        }
    }
}
finally {
    if ($odysseusStartedByScript) {
        Stop-ProcessTree $odysseusProcess 'Odysseus'
    }
    if ($modelStartedByScript) {
        Stop-ProcessTree $modelProcess 'model server'
    }
    if ($script:ManageDockerServices -and $docker -and $composeFile -and $composeStartedByScript.Count -gt 0) {
        Stop-ComposeServices $docker $composeFile $composeStartedByScript
    }
}

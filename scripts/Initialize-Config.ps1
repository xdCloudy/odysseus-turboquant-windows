#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$OutputPath,
    [switch]$ApplyWindowsPatch,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

if ([string]::IsNullOrWhiteSpace($OutputPath)) {
    $OutputPath = Join-Path $PSScriptRoot '..\config\local.psd1'
}

function Read-RequiredPath {
    param([Parameter(Mandatory)][string]$Prompt)

    while ($true) {
        $value = (Read-Host $Prompt).Trim().Trim('"')
        if ($value -and (Test-Path -LiteralPath $value)) {
            return (Resolve-Path -LiteralPath $value).Path
        }
        Write-Host 'That path does not exist. Try again.' -ForegroundColor Yellow
    }
}

function ConvertTo-Psd1String {
    param([AllowEmptyString()][string]$Value)
    return "'" + $Value.Replace("'", "''") + "'"
}

function New-LocalApiKey {
    $bytes = New-Object byte[] 32
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $rng.GetBytes($bytes)
    }
    finally {
        $rng.Dispose()
    }
    return [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

$OutputPath = [IO.Path]::GetFullPath($OutputPath)
if ((Test-Path -LiteralPath $OutputPath) -and -not $Force) {
    throw "Configuration already exists at '$OutputPath'. Use -Force to replace it."
}

Write-Host ''
Write-Host 'Odysseus + TurboQuant Windows setup' -ForegroundColor Cyan
Write-Host 'This writes an ignored local config; it does not modify Odysseus or your model.'
Write-Host ''

$odysseusDirectory = Read-RequiredPath 'Path to your Odysseus checkout'
$turboQuantDirectory = Read-RequiredPath 'Path to the folder containing llama-server.exe'
$modelPath = Read-RequiredPath 'Path to your GGUF model'

$serverPath = Join-Path $turboQuantDirectory 'llama-server.exe'
if (-not (Test-Path -LiteralPath $serverPath)) {
    throw "llama-server.exe was not found directly inside '$turboQuantDirectory'."
}

$venvPython = Join-Path $odysseusDirectory 'venv\Scripts\python.exe'
if (-not (Test-Path -LiteralPath $venvPython)) {
    throw "Odysseus venv Python was not found at '$venvPython'. Complete the native Odysseus setup first."
}

$modelAlias = (Read-Host 'Model alias [qwen-local]').Trim()
if (-not $modelAlias) {
    $modelAlias = 'qwen-local'
}
if ($modelAlias -notmatch '^[A-Za-z0-9._-]+$') {
    throw 'Model alias may contain only letters, numbers, dots, underscores, and hyphens.'
}

$apiKey = New-LocalApiKey
$odysseusLiteral = ConvertTo-Psd1String $odysseusDirectory
$turboLiteral = ConvertTo-Psd1String $turboQuantDirectory
$modelLiteral = ConvertTo-Psd1String $modelPath
$aliasLiteral = ConvertTo-Psd1String $modelAlias
$keyLiteral = ConvertTo-Psd1String $apiKey

$content = @"
@{
    OdysseusDirectory = $odysseusLiteral
    TurboQuantDirectory = $turboLiteral
    ModelPath = $modelLiteral

    ModelAlias = $aliasLiteral
    ModelApiKey = $keyLiteral

    OdysseusPort = 7000
    ModelPort = 8011
    SearXNGPort = 8080
    ChromaDBPort = 8100

    ManageDockerServices = `$true
    ComposeServices = @('searxng', 'chromadb')
    DisableThinkingForHealthChecks = `$true
    RunToolCallHealthCheck = `$true

    StartupTimeouts = @{
        Docker = 180
        SearXNG = 180
        ChromaDB = 180
        Model = 300
        Odysseus = 120
    }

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
"@

$outputDirectory = Split-Path -Parent $OutputPath
New-Item -ItemType Directory -Path $outputDirectory -Force | Out-Null
Set-Content -LiteralPath $OutputPath -Value $content -Encoding UTF8

if ($ApplyWindowsPatch) {
    Write-Host ''
    Write-Host 'Installing the reversible Windows LLM compatibility patch...' -ForegroundColor Cyan
    & (Join-Path $PSScriptRoot 'Set-OdysseusWindowsLlmPatch.ps1') `
        -OdysseusDirectory $odysseusDirectory `
        -Action Install
}

Write-Host ''
Write-Host "Created: $OutputPath" -ForegroundColor Green
Write-Host 'A random local API key was generated and stored there. It was not printed.'
Write-Host ''
Write-Host 'Next:'
if (-not $ApplyWindowsPatch) {
    Write-Host '  1. Optionally run Set-OdysseusWindowsLlmPatch.ps1 (see docs\WINDOWS-LLM-PATCH.md).'
}
else {
    Write-Host '  1. The Windows LLM patch is installed; the launcher will restart Odysseus.'
}
Write-Host '  2. Add the matching model endpoint in Odysseus Settings.'
Write-Host '  3. Copy the safe values from config\odysseus.env.example into Odysseus .env.'
Write-Host '  4. Run .\scripts\Start-OdysseusTurboQuant.ps1 -LeaveRunning'

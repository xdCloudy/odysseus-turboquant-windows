#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$RepositoryRoot
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

if ([string]::IsNullOrWhiteSpace($RepositoryRoot)) {
    $RepositoryRoot = Join-Path $PSScriptRoot '..'
}
$RepositoryRoot = (Resolve-Path -LiteralPath $RepositoryRoot).Path
$failures = New-Object System.Collections.Generic.List[string]
$forbiddenNames = @(
    'local.psd1',
    '.env',
    'settings.json',
    'app.db',
    'memory.json'
)
$forbiddenExtensions = @(
    '.gguf', '.safetensors', '.onnx', '.engine', '.exe', '.dll',
    '.pfx', '.p12', '.sqlite', '.sqlite3'
)

$files = Get-ChildItem -LiteralPath $RepositoryRoot -Recurse -File -Force |
    Where-Object {
        $_.FullName -notmatch '[\\/]\.git[\\/]' -and
        $_.Name -ne 'Test-RepositorySafety.ps1'
    }

foreach ($file in $files) {
    $relative = $file.FullName.Substring($RepositoryRoot.Length).TrimStart('\', '/')
    if ($forbiddenNames -contains $file.Name) {
        $failures.Add("Forbidden local-state file: $relative")
    }
    if ($forbiddenExtensions -contains $file.Extension.ToLowerInvariant()) {
        $failures.Add("Forbidden binary/model extension: $relative")
    }
    if ($file.Length -gt 5MB) {
        $failures.Add("Unexpected file larger than 5 MiB: $relative")
    }
    if ($file.Length -gt 1MB) {
        continue
    }

    try {
        $text = Get-Content -LiteralPath $file.FullName -Raw -ErrorAction Stop
    }
    catch {
        continue
    }

    $checks = @(
        @{ Name = 'personal Windows user path'; Pattern = 'C:\\Users\\(?!YOUR_USERNAME|username|path\\)[^\\\r\n]+' }
        @{ Name = 'GitHub token'; Pattern = 'gh[pousr]_[A-Za-z0-9]{20,}' }
        @{ Name = 'OpenAI-style secret'; Pattern = 'sk-[A-Za-z0-9_-]{20,}' }
        @{ Name = 'AWS access key'; Pattern = 'AKIA[0-9A-Z]{16}' }
        @{ Name = 'private key block'; Pattern = '-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----' }
        @{ Name = 'live API key assignment'; Pattern = 'ModelApiKey\s*=\s*[''"](?!<|generated|replace|your-)[^''"]{12,}[''"]' }
    )
    foreach ($check in $checks) {
        if ($text -match $check.Pattern) {
            $failures.Add("$($check.Name): $relative")
        }
    }
}

if ($failures.Count -gt 0) {
    $message = "Repository safety scan failed:`n- " + ($failures -join "`n- ")
    throw $message
}

Write-Host "Repository safety scan passed ($($files.Count) files)." -ForegroundColor Green

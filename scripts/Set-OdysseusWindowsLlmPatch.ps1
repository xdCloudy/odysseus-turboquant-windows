#Requires -Version 5.1
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)]
    [string]$OdysseusDirectory,

    [ValidateSet('Install', 'Status', 'Remove')]
    [string]$Action = 'Install',

    [switch]$Force
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$PatchName = 'odysseus-windows-llm-v1'
$MarkerPrefix = 'ODYSSEUS_WINDOWS_LLM_PATCH'
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Get-Sha256Text {
    param([Parameter(Mandatory)][string]$Text)

    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes($Text)
        return ([BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant()
    }
    finally {
        $sha.Dispose()
    }
}

function Get-Sha256File {
    param([Parameter(Mandatory)][string]$Path)

    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Get-Newline {
    param([Parameter(Mandatory)][string]$Text)

    if ($Text.Contains("`r`n")) {
        return "`r`n"
    }
    return "`n"
}

function Add-AfterLiteral {
    param(
        [Parameter(Mandatory)][string]$Text,
        [Parameter(Mandatory)][string]$Needle,
        [Parameter(Mandatory)][string]$Addition,
        [Parameter(Mandatory)][string]$Label
    )

    $first = $Text.IndexOf($Needle, [StringComparison]::Ordinal)
    if ($first -lt 0) {
        throw "Unsupported Odysseus version: could not locate $Label."
    }
    if ($Text.IndexOf($Needle, $first + $Needle.Length, [StringComparison]::Ordinal) -ge 0) {
        throw "Refusing ambiguous patch: found more than one $Label."
    }
    return $Text.Insert($first + $Needle.Length, $Addition)
}

function Replace-OneLiteral {
    param(
        [Parameter(Mandatory)][string]$Text,
        [Parameter(Mandatory)][string]$Old,
        [Parameter(Mandatory)][string]$New,
        [Parameter(Mandatory)][string]$Label
    )

    $first = $Text.IndexOf($Old, [StringComparison]::Ordinal)
    if ($first -lt 0) {
        throw "Unsupported Odysseus version: could not locate $Label."
    }
    if ($Text.IndexOf($Old, $first + $Old.Length, [StringComparison]::Ordinal) -ge 0) {
        throw "Refusing ambiguous patch: found more than one $Label."
    }
    return $Text.Substring(0, $first) + $New + $Text.Substring($first + $Old.Length)
}

function Add-ImportMarker {
    param(
        [Parameter(Mandatory)][string]$Text,
        [Parameter(Mandatory)][string]$ImportName,
        [Parameter(Mandatory)][string]$AfterImport,
        [Parameter(Mandatory)][string]$MarkerName
    )

    if ($Text -match "(?m)^import $([regex]::Escape($ImportName))\s*$") {
        return $Text
    }
    $nl = Get-Newline $Text
    $needle = "import $AfterImport$nl"
    $block = (
        "# $MarkerPrefix BEGIN: $MarkerName$nl" +
        "import $ImportName$nl" +
        "# $MarkerPrefix END: $MarkerName$nl"
    )
    return Add-AfterLiteral $Text $needle $block "the import anchor in $MarkerName"
}

function Add-ImportsMarker {
    param(
        [Parameter(Mandatory)][string]$Text,
        [Parameter(Mandatory)][string[]]$ImportNames,
        [Parameter(Mandatory)][string]$AfterImport,
        [Parameter(Mandatory)][string]$MarkerName
    )

    $missing = @($ImportNames | Where-Object {
        $Text -notmatch "(?m)^import $([regex]::Escape($_))\s*$"
    })
    if ($missing.Count -eq 0) {
        return $Text
    }
    $nl = Get-Newline $Text
    $needle = "import $AfterImport$nl"
    $body = ($missing | ForEach-Object { "import $_" }) -join $nl
    $block = (
        "# $MarkerPrefix BEGIN: $MarkerName$nl" +
        "$body$nl" +
        "# $MarkerPrefix END: $MarkerName$nl"
    )
    return Add-AfterLiteral $Text $needle $block "the import anchor in $MarkerName"
}

function Patch-AgentLoop {
    param([Parameter(Mandatory)][string]$Text)

    if ($Text.Contains("$MarkerPrefix BEGIN: agent-runtime-guidance")) {
        return $Text
    }
    $text = Add-ImportMarker $Text 'os' 'logging' 'agent-loop-import'
    $nl = Get-Newline $text

    $guidance = @(
        "# $MarkerPrefix BEGIN: agent-runtime-guidance"
        '_WINDOWS_LLM_GUIDANCE = ('
        '    "## Windows runtime rules\n"'
        '    "- The host operating system is Windows. The legacy `bash` tool name executes "'
        '    "Windows PowerShell, not Bash, on this host.\n"'
        '    "- Use PowerShell cmdlets, PowerShell quoting, Windows drive letters, and quoted "'
        '    "Windows paths. Do not emit POSIX paths or Bash utilities unless a tool result "'
        '    "positively identifies WSL, Git Bash, Docker, or another POSIX environment.\n"'
        '    "- PowerShell, cmd.exe, WSL, and Bash are different shells. Invoke "'
        '    "`cmd.exe /d /s /c` explicitly only for commands that specifically require CMD.\n"'
        '    "- Prefer dedicated file tools and Python APIs for portable file operations."'
        '    if os.name == "nt"'
        '    else ""'
        ')'
        "# $MarkerPrefix END: agent-runtime-guidance"
        ''
    ) -join $nl
    $domainIndex = $text.IndexOf('_DOMAIN_RULES = {', [StringComparison]::Ordinal)
    if ($domainIndex -lt 0) {
        throw 'Unsupported Odysseus version: could not locate _DOMAIN_RULES.'
    }
    $text = $text.Insert($domainIndex, $guidance)

    $compactOld = (
        '            "## Available tools\n" + ("\n".join(tool_lines) if tool_lines else "none"),' + $nl +
        '            _API_AGENT_RULES,'
    )
    $compactNew = (
        '            "## Available tools\n" + ("\n".join(tool_lines) if tool_lines else "none"),' + $nl +
        "            # ${MarkerPrefix}: compact-prompt-guidance$nl" +
        '            *([_WINDOWS_LLM_GUIDANCE] if _WINDOWS_LLM_GUIDANCE else []),' + $nl +
        '            _API_AGENT_RULES,'
    )
    $text = Replace-OneLiteral $text $compactOld $compactNew 'the compact agent prompt'

    $normalOld = '    parts.append(_AGENT_RULES)'
    $normalNew = (
        "    # $MarkerPrefix BEGIN: full-prompt-guidance$nl" +
        '    if _WINDOWS_LLM_GUIDANCE:' + $nl +
        '        parts.append(_WINDOWS_LLM_GUIDANCE)' + $nl +
        "    # $MarkerPrefix END: full-prompt-guidance$nl" +
        $normalOld
    )
    return Replace-OneLiteral $text $normalOld $normalNew 'the full agent prompt'
}

function Patch-ToolSchemas {
    param([Parameter(Mandatory)][string]$Text)

    if ($Text.Contains("$MarkerPrefix BEGIN: shell-schema")) {
        return $Text
    }
    $text = Add-ImportMarker $Text 'os' 'logging' 'tool-schema-import'
    $nl = Get-Newline $text

    $old = '            "description": "Run a shell command (full access). Prefer a dedicated tool whenever one fits the job (reading, writing, editing, searching, or listing files); use bash only for what no dedicated tool covers (installs, git, builds, running programs, system info). Do NOT create or edit files via bash redirects/heredocs/sed -- use the dedicated file tools.",'
    $new = @(
        "            # $MarkerPrefix BEGIN: shell-schema"
        '            "description": ('
        '                "Execute a Windows PowerShell command (full access). The function keeps "'
        '                "the legacy name `bash` for Odysseus compatibility, but on Windows its "'
        '                "command is executed by PowerShell, not Bash. Use PowerShell cmdlets, "'
        '                "quoted Windows paths, and PowerShell quoting. Use cmd.exe explicitly "'
        '                "only for CMD-specific commands. Never emit Bash/Linux commands unless "'
        '                "WSL, Git Bash, Docker, or another POSIX environment was verified. "'
        '                "Prefer dedicated file/search tools whenever they fit."'
        '                if os.name == "nt"'
        '                else'
        '                "Run a Bash shell command (full access). Prefer a dedicated tool whenever "'
        '                "one fits the job; use Bash only when no dedicated tool fits."'
        '            ),'
        "            # $MarkerPrefix END: shell-schema"
    ) -join $nl
    return Replace-OneLiteral $text $old $new 'the shell function description'
}

function Patch-ToolParsing {
    param([Parameter(Mandatory)][string]$Text)

    if ($Text.Contains("$MarkerPrefix BEGIN: shell-aliases")) {
        return $Text
    }
    $nl = Get-Newline $Text
    $old = '    "bash": "bash",'
    $new = @(
        $old
        "    # $MarkerPrefix BEGIN: shell-aliases"
        '    "powershell": "bash",'
        '    "pwsh": "bash",'
        "    # $MarkerPrefix END: shell-aliases"
    ) -join $nl
    return Replace-OneLiteral $Text $old $new 'the shell tool-name map'
}

function Patch-AgentSubprocessTool {
    param([Parameter(Mandatory)][string]$Text)

    if ($Text.Contains("$MarkerPrefix BEGIN: agent-shell-spawn")) {
        return $Text
    }
    $text = Add-ImportsMarker $Text @('os', 'subprocess') 'asyncio' 'agent-subprocess-imports'
    $nl = Get-Newline $text
    $helper = @(
        ''
        "# $MarkerPrefix BEGIN: agent-powershell-argv"
        'def _windows_powershell_argv(command: str) -> list[str]:'
        '    utf8_prefix = ('
        '        "[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false); "'
        '        "$OutputEncoding = [Console]::OutputEncoding; "'
        '    )'
        '    return ['
        '        "powershell.exe", "-NoLogo", "-NoProfile", "-NonInteractive",'
        '        "-ExecutionPolicy", "Bypass", "-Command", utf8_prefix + command,'
        '    ]'
        "# $MarkerPrefix END: agent-powershell-argv"
        ''
    ) -join $nl
    $text = Add-AfterLiteral $text "PROGRESS_TAIL_LINES = 12$nl" $helper 'the agent subprocess helper anchor'

    $old = @(
        '        proc = await asyncio.create_subprocess_shell('
        '            content,'
        '            stdout=asyncio.subprocess.PIPE,'
        '            stderr=asyncio.subprocess.PIPE,'
        '            env=_subproc_env,'
        '            cwd=agent_cwd(),'
        '        )'
    ) -join $nl
    $new = @(
        "        # $MarkerPrefix BEGIN: agent-shell-spawn"
        '        if os.name == "nt":'
        '            proc = await asyncio.create_subprocess_exec('
        '                *_windows_powershell_argv(content),'
        '                stdout=asyncio.subprocess.PIPE,'
        '                stderr=asyncio.subprocess.PIPE,'
        '                env=_subproc_env,'
        '                cwd=agent_cwd(),'
        '                creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),'
        '            )'
        '        else:'
        '            proc = await asyncio.create_subprocess_shell('
        '                content,'
        '                stdout=asyncio.subprocess.PIPE,'
        '                stderr=asyncio.subprocess.PIPE,'
        '                env=_subproc_env,'
        '                cwd=agent_cwd(),'
        '            )'
        "        # $MarkerPrefix END: agent-shell-spawn"
    ) -join $nl
    return Replace-OneLiteral $text $old $new 'the agent shell subprocess'
}

function Patch-BackgroundJobs {
    param([Parameter(Mandatory)][string]$Text)

    if ($Text.Contains("$MarkerPrefix BEGIN: background-shell-selection")) {
        return $Text
    }
    $nl = Get-Newline $Text
    $helper = @(
        ''
        "# $MarkerPrefix BEGIN: background-powershell-quote"
        'def _powershell_single_quote(value: object) -> str:'
        '    return "''" + str(value).replace("''", "''''") + "''"'
        "# $MarkerPrefix END: background-powershell-quote"
        ''
    ) -join $nl
    $text = Add-AfterLiteral $Text "_RETENTION_S = 3600  # 1 hour after follow-up$nl" $helper 'the background-job helper anchor'

    $selectionOld = '    bash = find_bash()'
    $selectionNew = @(
        "    # $MarkerPrefix BEGIN: background-shell-selection"
        '    # A Git Bash installation must not override the native Windows shell.'
        '    bash = None if os.name == "nt" else find_bash()'
        "    # $MarkerPrefix END: background-shell-selection"
    ) -join $nl
    $text = Replace-OneLiteral $text $selectionOld $selectionNew 'the background shell selection'

    $fallbackOld = @(
        '    else:'
        '        # Windows without any bash installed: cmd.exe wrapper. The command runs'
        '        # in its own child .cmd so %ERRORLEVEL% is the command''s real exit code.'
        '        child_path = _JOBS_DIR / f"{job_id}.child.cmd"'
        '        child_path.write_text("@echo off\r\n" + command + "\r\n", encoding="utf-8")'
        '        script_path = _JOBS_DIR / f"{job_id}.cmd"'
        '        script_path.write_text('
        '            "@echo off\r\n"'
        '            f''call "{child_path}" > "{log_path}" 2>&1\r\n'''
        '            f''echo %ERRORLEVEL%> "{exit_path}"\r\n'','
        '            encoding="utf-8",'
        '        )'
        '        argv = [os.environ.get("ComSpec", "cmd.exe"), "/c", str(script_path)]'
    ) -join $nl
    $fallbackNew = @(
        '    else:'
        "        # $MarkerPrefix BEGIN: background-powershell-wrapper"
        '        if os.name != "nt":'
        '            raise RuntimeError("A POSIX shell is required for detached jobs on this platform")'
        '        # Keep the user command in a child script so `exit` cannot prevent'
        '        # the wrapper from recording its real exit code.'
        '        child_path = _JOBS_DIR / f"{job_id}.child.ps1"'
        '        child_path.write_text(command + "\r\n", encoding="utf-8-sig")'
        '        script_path = _JOBS_DIR / f"{job_id}.ps1"'
        '        child_ps = _powershell_single_quote(child_path)'
        '        log_ps = _powershell_single_quote(log_path)'
        '        exit_ps = _powershell_single_quote(exit_path)'
        '        script_path.write_text('
        '            "$ErrorActionPreference = ''Continue''\r\n"'
        '            f"& powershell.exe -NoLogo -NoProfile -NonInteractive "'
        '            f"-ExecutionPolicy Bypass -File {child_ps} 2>&1 | "'
        '            f"Out-File -LiteralPath {log_ps} -Encoding utf8\r\n"'
        '            "$code = if ($null -eq $LASTEXITCODE) { 1 } else { $LASTEXITCODE }\r\n"'
        '            f"[IO.File]::WriteAllText({exit_ps}, [string]$code)\r\n"'
        '            "exit $code\r\n",'
        '            encoding="utf-8-sig",'
        '        )'
        '        argv = ['
        '            "powershell.exe", "-NoLogo", "-NoProfile", "-NonInteractive",'
        '            "-ExecutionPolicy", "Bypass", "-File", str(script_path),'
        '        ]'
        "        # $MarkerPrefix END: background-powershell-wrapper"
    ) -join $nl
    return Replace-OneLiteral $text $fallbackOld $fallbackNew 'the Windows background-job wrapper'
}

function Patch-ShellService {
    param([Parameter(Mandatory)][string]$Text)

    if ($Text.Contains("$MarkerPrefix BEGIN: shell-service-execute")) {
        return $Text
    }
    $text = Add-ImportsMarker $Text @('os', 'subprocess') 'asyncio' 'shell-service-imports'
    $nl = Get-Newline $text
    $helper = @(
        ''
        "# $MarkerPrefix BEGIN: shell-service-helper"
        'def _windows_powershell_argv(command: str) -> list[str]:'
        '    utf8_prefix = ('
        '        "[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false); "'
        '        "$OutputEncoding = [Console]::OutputEncoding; "'
        '    )'
        '    return ['
        '        "powershell.exe", "-NoLogo", "-NoProfile", "-NonInteractive",'
        '        "-ExecutionPolicy", "Bypass", "-Command", utf8_prefix + command,'
        '    ]'
        ''
        ''
        'async def _spawn_native_shell(command: str, *, cwd: str):'
        '    kwargs = {'
        '        "stdout": asyncio.subprocess.PIPE,'
        '        "stderr": asyncio.subprocess.PIPE,'
        '        "cwd": cwd,'
        '    }'
        '    if os.name == "nt":'
        '        return await asyncio.create_subprocess_exec('
        '            *_windows_powershell_argv(command),'
        '            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),'
        '            **kwargs,'
        '        )'
        '    return await asyncio.create_subprocess_shell(command, **kwargs)'
        "# $MarkerPrefix END: shell-service-helper"
        ''
    ) -join $nl
    $text = Add-AfterLiteral $text "from pathlib import Path$nl" $helper 'the shell service helper anchor'

    $executeOld = @(
        '            proc = await asyncio.create_subprocess_shell('
        '                command,'
        '                stdout=asyncio.subprocess.PIPE,'
        '                stderr=asyncio.subprocess.PIPE,'
        '                cwd=cwd,'
        '            )'
    ) -join $nl
    $executeNew = @(
        "            # $MarkerPrefix BEGIN: shell-service-execute"
        '            proc = await _spawn_native_shell(command, cwd=cwd)'
        "            # $MarkerPrefix END: shell-service-execute"
    ) -join $nl
    $text = Replace-OneLiteral $text $executeOld $executeNew 'the shell service execute subprocess'

    $streamOld = @(
        '            proc = await asyncio.create_subprocess_shell('
        '                command,'
        '                stdout=asyncio.subprocess.PIPE,'
        '                stderr=asyncio.subprocess.PIPE,'
        '                cwd=self.cwd,'
        '            )'
    ) -join $nl
    $streamNew = @(
        "            # $MarkerPrefix BEGIN: shell-service-stream"
        '            proc = await _spawn_native_shell(command, cwd=self.cwd)'
        "            # $MarkerPrefix END: shell-service-stream"
    ) -join $nl
    return Replace-OneLiteral $text $streamOld $streamNew 'the shell service stream subprocess'
}

function Get-TargetFiles {
    return [ordered]@{
        'src/agent_loop.py'                   = ${function:Patch-AgentLoop}
        'src/tool_schemas.py'                 = ${function:Patch-ToolSchemas}
        'src/tool_parsing.py'                 = ${function:Patch-ToolParsing}
        'src/agent_tools/subprocess_tools.py' = ${function:Patch-AgentSubprocessTool}
        'src/bg_jobs.py'                      = ${function:Patch-BackgroundJobs}
        'services/shell/service.py'           = ${function:Patch-ShellService}
    }
}

function Get-RequiredMarkers {
    return [ordered]@{
        'src/agent_loop.py' = @(
            "$MarkerPrefix BEGIN: agent-runtime-guidance",
            "${MarkerPrefix}: compact-prompt-guidance",
            "$MarkerPrefix BEGIN: full-prompt-guidance"
        )
        'src/tool_schemas.py' = @(
            "$MarkerPrefix BEGIN: shell-schema"
        )
        'src/tool_parsing.py' = @(
            "$MarkerPrefix BEGIN: shell-aliases"
        )
        'src/agent_tools/subprocess_tools.py' = @(
            "$MarkerPrefix BEGIN: agent-powershell-argv",
            "$MarkerPrefix BEGIN: agent-shell-spawn"
        )
        'src/bg_jobs.py' = @(
            "$MarkerPrefix BEGIN: background-powershell-quote",
            "$MarkerPrefix BEGIN: background-shell-selection",
            "$MarkerPrefix BEGIN: background-powershell-wrapper"
        )
        'services/shell/service.py' = @(
            "$MarkerPrefix BEGIN: shell-service-helper",
            "$MarkerPrefix BEGIN: shell-service-execute",
            "$MarkerPrefix BEGIN: shell-service-stream"
        )
    }
}

function Get-PatchStatus {
    param(
        [Parameter(Mandatory)][string]$Root,
        [switch]$Quiet
    )

    $targets = Get-TargetFiles
    $requiredMarkers = Get-RequiredMarkers
    $installed = 0
    $partial = $false
    foreach ($relative in $targets.Keys) {
        $path = Join-Path $Root $relative
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            if (-not $Quiet) {
                Write-Host "[missing] $relative" -ForegroundColor Red
            }
            continue
        }
        $text = [IO.File]::ReadAllText($path)
        $hasAllMarkers = $true
        foreach ($marker in $requiredMarkers[$relative]) {
            if (-not $text.Contains($marker)) {
                $hasAllMarkers = $false
                break
            }
        }
        if ($hasAllMarkers) {
            $installed++
            if (-not $Quiet) {
                Write-Host "[patched] $relative" -ForegroundColor Green
            }
        }
        elseif ($text.Contains($MarkerPrefix)) {
            $partial = $true
            if (-not $Quiet) {
                Write-Host "[partial] $relative" -ForegroundColor Yellow
            }
        }
        elseif (-not $Quiet) {
            Write-Host "[plain]   $relative"
        }
    }

    $state = if ($partial) {
        'Partial'
    }
    elseif ($installed -eq 0) {
        'NotInstalled'
    }
    elseif ($installed -eq $targets.Count) {
        'Installed'
    }
    else {
        'Partial'
    }
    if (-not $Quiet) {
        Write-Host "Status: $state ($installed/$($targets.Count) files)"
    }
    return $state
}

$rootItem = Get-Item -LiteralPath $OdysseusDirectory -ErrorAction Stop
if (-not $rootItem.PSIsContainer) {
    throw "OdysseusDirectory is not a directory: $OdysseusDirectory"
}
$root = $rootItem.FullName
if (-not (Test-Path -LiteralPath (Join-Path $root 'app.py') -PathType Leaf)) {
    throw "This does not look like an Odysseus source checkout (app.py not found): $root"
}

$localAppData = [Environment]::GetFolderPath('LocalApplicationData')
if ([string]::IsNullOrWhiteSpace($localAppData)) {
    throw 'LOCALAPPDATA is unavailable; cannot create a safe backup.'
}
$targetId = (Get-Sha256Text $root.ToLowerInvariant()).Substring(0, 16)
$stateRoot = Join-Path $localAppData "OdysseusWindowsLlmPatch\$targetId"
$manifestPath = Join-Path $stateRoot 'manifest.json'

if ($Action -eq 'Status') {
    Get-PatchStatus $root | Out-Null
    if (Test-Path -LiteralPath $manifestPath) {
        Write-Host "Backup manifest: $manifestPath"
    }
    return
}

$currentStatus = Get-PatchStatus $root -Quiet

if ($Action -eq 'Install') {
    if ($currentStatus -eq 'Installed') {
        Write-Host 'The Windows LLM patch is already installed.' -ForegroundColor Green
        return
    }
    if ($currentStatus -eq 'Partial') {
        throw 'A partial Windows LLM patch was detected. Restore from your backup or remove the partial markers before retrying.'
    }

    $targets = Get-TargetFiles
    $planned = [ordered]@{}
    foreach ($relative in $targets.Keys) {
        $path = Join-Path $root $relative
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw "Required Odysseus file not found: $relative"
        }
        $before = [IO.File]::ReadAllText($path)
        $after = & $targets[$relative] $before
        if ($after -eq $before) {
            throw "Patch transform made no change to $relative."
        }
        $planned[$relative] = @{
            Path = $path
            Before = $before
            After = $after
        }
    }

    if (-not $PSCmdlet.ShouldProcess($root, 'Install the reversible Windows LLM compatibility patch')) {
        foreach ($relative in $planned.Keys) {
            Write-Host "[would patch] $relative"
        }
        return
    }

    $backupRoot = Join-Path $stateRoot ('backups\' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    New-Item -ItemType Directory -Path $backupRoot -Force | Out-Null
    $manifestFiles = New-Object System.Collections.Generic.List[object]

    try {
        foreach ($relative in $planned.Keys) {
            $item = $planned[$relative]
            $backupPath = Join-Path $backupRoot ($relative -replace '/', '\')
            New-Item -ItemType Directory -Path (Split-Path -Parent $backupPath) -Force | Out-Null
            Copy-Item -LiteralPath $item.Path -Destination $backupPath -Force
            [IO.File]::WriteAllText($item.Path, $item.After, $Utf8NoBom)
            $manifestFiles.Add([ordered]@{
                path = $relative
                backup = $backupPath
                before_sha256 = Get-Sha256Text $item.Before
                after_sha256 = Get-Sha256File $item.Path
            })
            Write-Host "[patched] $relative" -ForegroundColor Green
        }

        $python = Join-Path $root 'venv\Scripts\python.exe'
        if (-not (Test-Path -LiteralPath $python -PathType Leaf)) {
            $pythonCommand = Get-Command python.exe -ErrorAction SilentlyContinue
            $python = if ($pythonCommand) { $pythonCommand.Source } else { $null }
        }
        if ($python) {
            $paths = @($manifestFiles | ForEach-Object { Join-Path $root $_.path })
            $syntaxCheck = (
                'import ast, pathlib, sys; ' +
                '[ast.parse(pathlib.Path(p).read_text(encoding=''utf-8''), filename=p) ' +
                'for p in sys.argv[1:]]'
            )
            & $python -c $syntaxCheck @paths
            if ($LASTEXITCODE -ne 0) {
                throw "Python syntax validation failed with exit code $LASTEXITCODE."
            }
            Write-Host 'Python syntax validation passed.'
        }
        else {
            Write-Warning 'Python was not found; syntax validation was skipped.'
        }

        $manifestFileArray = @($manifestFiles | ForEach-Object { $_ })
        $manifest = [ordered]@{
            patch = $PatchName
            installed_at = (Get-Date).ToString('o')
            odysseus_directory = $root
            files = $manifestFileArray
        }
        New-Item -ItemType Directory -Path $stateRoot -Force | Out-Null
        [IO.File]::WriteAllText(
            $manifestPath,
            ($manifest | ConvertTo-Json -Depth 6),
            $Utf8NoBom
        )
    }
    catch {
        Write-Warning 'Patch installation failed; restoring every file from the new backup.'
        foreach ($relative in $planned.Keys) {
            $backupPath = Join-Path $backupRoot ($relative -replace '/', '\')
            if (Test-Path -LiteralPath $backupPath -PathType Leaf) {
                Copy-Item -LiteralPath $backupPath -Destination (Join-Path $root $relative) -Force
            }
        }
        throw
    }

    Write-Host ''
    Write-Host 'Windows LLM patch installed.' -ForegroundColor Green
    Write-Host "Backup manifest: $manifestPath"
    Write-Host 'Restart Odysseus before testing a new agent conversation.'
    return
}

if ($Action -eq 'Remove') {
    if ($currentStatus -eq 'NotInstalled') {
        Write-Host 'The Windows LLM patch is not installed.'
        return
    }
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        throw "Backup manifest not found: $manifestPath"
    }
    $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    if ($manifest.patch -ne $PatchName) {
        throw "Unexpected backup manifest patch id: $($manifest.patch)"
    }

    foreach ($entry in $manifest.files) {
        $path = Join-Path $root $entry.path
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw "Patched file is missing: $($entry.path)"
        }
        $currentHash = Get-Sha256File $path
        if ($currentHash -ne $entry.after_sha256 -and -not $Force) {
            throw (
                "Refusing to overwrite changes made after patching: $($entry.path). " +
                'Review the file or rerun Remove with -Force.'
            )
        }
        if (-not (Test-Path -LiteralPath $entry.backup -PathType Leaf)) {
            throw "Backup file is missing: $($entry.backup)"
        }
    }

    if (-not $PSCmdlet.ShouldProcess($root, 'Restore the pre-patch Odysseus files')) {
        foreach ($entry in $manifest.files) {
            Write-Host "[would restore] $($entry.path)"
        }
        return
    }

    foreach ($entry in $manifest.files) {
        Copy-Item -LiteralPath $entry.backup -Destination (Join-Path $root $entry.path) -Force
        Write-Host "[restored] $($entry.path)" -ForegroundColor Green
    }
    Remove-Item -LiteralPath $manifestPath -Force
    Write-Host 'Windows LLM patch removed. The timestamped backup was retained.' -ForegroundColor Green
}

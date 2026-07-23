#Requires -Version 5.1
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repositoryRoot = Split-Path -Parent $PSScriptRoot
$patcher = Join-Path $repositoryRoot 'scripts\Set-OdysseusWindowsLlmPatch.ps1'
$fixtureRoot = Join-Path ([IO.Path]::GetTempPath()) ('odysseus-windows-patch-' + [Guid]::NewGuid().ToString('N'))
$utf8NoBom = New-Object Text.UTF8Encoding($false)

function Write-FixtureFile {
    param(
        [Parameter(Mandatory)][string]$RelativePath,
        [Parameter(Mandatory)][string]$Content
    )

    $path = Join-Path $fixtureRoot $RelativePath
    New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force | Out-Null
    [IO.File]::WriteAllText($path, $Content.TrimStart("`r", "`n"), $utf8NoBom)
}

function Get-FixtureHashes {
    param([Parameter(Mandatory)][string[]]$RelativePaths)

    $result = [ordered]@{}
    foreach ($relative in $RelativePaths) {
        $result[$relative] = (Get-FileHash -LiteralPath (Join-Path $fixtureRoot $relative) -Algorithm SHA256).Hash
    }
    return $result
}

function Assert-Equal {
    param(
        [Parameter(Mandatory)]$Actual,
        [Parameter(Mandatory)]$Expected,
        [Parameter(Mandatory)][string]$Message
    )

    if ($Actual -ne $Expected) {
        throw "$Message`nExpected: $Expected`nActual:   $Actual"
    }
}

try {
    New-Item -ItemType Directory -Path $fixtureRoot -Force | Out-Null

    Write-FixtureFile 'app.py' @'
app = object()
'@

    Write-FixtureFile 'src/agent_loop.py' @'
import logging

_LINK_RULES = "links"

_DOMAIN_RULES = {}
_API_AGENT_RULES = "api rules"
_AGENT_RULES = "agent rules"


def _domain_rules_for_tools(included):
    return []


def _assemble_prompt(tool_names: set, disabled_tools: set = None, compact: bool = False) -> str:
    disabled = disabled_tools or set()
    included = tool_names - disabled
    if compact:
        tool_lines = []
        parts = [
            "native tools",
            "## Available tools\n" + ("\n".join(tool_lines) if tool_lines else "none"),
            _API_AGENT_RULES,
        ]
        parts.extend(_domain_rules_for_tools(included))
        return "\n\n".join(parts)

    parts = ["agent"]
    parts.append(_AGENT_RULES)
    parts.extend(_domain_rules_for_tools(included))
    return "\n\n".join(parts)
'@

    Write-FixtureFile 'src/tool_schemas.py' @'
import json
import logging

FUNCTION_TOOL_SCHEMAS = [
    {
        "type": "function",
        "function": {
            "name": "bash",
            "description": "Run a shell command (full access). Prefer a dedicated tool whenever one fits the job (reading, writing, editing, searching, or listing files); use bash only for what no dedicated tool covers (installs, git, builds, running programs, system info). Do NOT create or edit files via bash redirects/heredocs/sed -- use the dedicated file tools.",
            "parameters": {"type": "object"},
        },
    }
]
'@

    Write-FixtureFile 'src/tool_parsing.py' @'
_TOOL_NAME_MAP = {
    "shell": "bash",
    "bash": "bash",
    "terminal": "bash",
}
'@

    Write-FixtureFile 'src/agent_tools/subprocess_tools.py' @'
import asyncio
import sys
import time
import collections
from typing import Optional, Callable, Awaitable, Tuple, Dict

PROGRESS_INTERVAL_S = 2.0
PROGRESS_TAIL_LINES = 12


async def _run_subprocess_streaming(proc, *, timeout, progress_cb=None):
    stdout, stderr = await proc.communicate()
    return stdout.decode(), stderr.decode(), proc.returncode, False


class BashTool:
    async def execute(self, content: str, ctx: dict) -> dict:
        progress_cb = ctx.get("progress_cb")
        _subproc_env = ctx.get("subproc_env")
        proc = await asyncio.create_subprocess_shell(
            content,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE,
            env=_subproc_env,
            cwd=agent_cwd(),
        )
        return {"exit_code": proc.returncode or 0}
'@

    Write-FixtureFile 'src/bg_jobs.py' @'
import os
from pathlib import Path

_JOBS_DIR = Path(".")
_RETENTION_S = 3600  # 1 hour after follow-up


def find_bash():
    return None


def launch(command: str, job_id: str):
    log_path = _JOBS_DIR / f"{job_id}.log"
    exit_path = _JOBS_DIR / f"{job_id}.exit"
    bash = find_bash()
    if bash:
        cmd_path = _JOBS_DIR / f"{job_id}.cmd.sh"
        script_path = _JOBS_DIR / f"{job_id}.sh"
        argv = [bash, str(script_path)]
    else:
        # Windows without any bash installed: cmd.exe wrapper. The command runs
        # in its own child .cmd so %ERRORLEVEL% is the command's real exit code.
        child_path = _JOBS_DIR / f"{job_id}.child.cmd"
        child_path.write_text("@echo off\r\n" + command + "\r\n", encoding="utf-8")
        script_path = _JOBS_DIR / f"{job_id}.cmd"
        script_path.write_text(
            "@echo off\r\n"
            f'call "{child_path}" > "{log_path}" 2>&1\r\n'
            f'echo %ERRORLEVEL%> "{exit_path}"\r\n',
            encoding="utf-8",
        )
        argv = [os.environ.get("ComSpec", "cmd.exe"), "/c", str(script_path)]
    return argv
'@

    Write-FixtureFile 'services/shell/service.py' @'
from dataclasses import dataclass
from typing import Optional, AsyncIterator
import asyncio
from pathlib import Path


@dataclass
class ShellResult:
    stdout: str
    stderr: str
    exit_code: int


class ShellService:
    def __init__(self):
        self.cwd = str(Path.home())

    async def execute(self, command: str, cwd: Optional[str] = None) -> ShellResult:
        cwd = cwd or self.cwd
        try:
            proc = await asyncio.create_subprocess_shell(
                command,
                stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.PIPE,
                cwd=cwd,
            )
            stdout, stderr = await proc.communicate()
            return ShellResult(stdout.decode(), stderr.decode(), proc.returncode)
        except Exception as exc:
            return ShellResult("", str(exc), -1)

    async def stream(self, command: str) -> AsyncIterator[dict]:
        try:
            proc = await asyncio.create_subprocess_shell(
                command,
                stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.PIPE,
                cwd=self.cwd,
            )
            await proc.wait()
            yield {"exit_code": proc.returncode}
        except Exception as exc:
            yield {"error": str(exc)}
'@

    $targets = @(
        'src/agent_loop.py',
        'src/tool_schemas.py',
        'src/tool_parsing.py',
        'src/agent_tools/subprocess_tools.py',
        'src/bg_jobs.py',
        'services/shell/service.py'
    )
    $originalHashes = Get-FixtureHashes $targets

    & $patcher -OdysseusDirectory $fixtureRoot -Action Install -WhatIf
    foreach ($relative in $targets) {
        $text = [IO.File]::ReadAllText((Join-Path $fixtureRoot $relative))
        if ($text.Contains('ODYSSEUS_WINDOWS_LLM_PATCH')) {
            throw "WhatIf modified $relative."
        }
    }

    & $patcher -OdysseusDirectory $fixtureRoot -Action Install
    foreach ($relative in $targets) {
        $text = [IO.File]::ReadAllText((Join-Path $fixtureRoot $relative))
        if (-not $text.Contains('ODYSSEUS_WINDOWS_LLM_PATCH')) {
            throw "Install did not mark $relative."
        }
    }

    $installedHashes = Get-FixtureHashes $targets
    & $patcher -OdysseusDirectory $fixtureRoot -Action Install
    $secondInstallHashes = Get-FixtureHashes $targets
    foreach ($relative in $targets) {
        Assert-Equal $secondInstallHashes[$relative] $installedHashes[$relative] "Install was not idempotent for $relative."
    }

    $status = (& $patcher -OdysseusDirectory $fixtureRoot -Action Status 6>&1) -join "`n"
    if ($status -notmatch 'Status: Installed \(6/6 files\)') {
        throw "Unexpected installed status:`n$status"
    }

    & $patcher -OdysseusDirectory $fixtureRoot -Action Remove
    $restoredHashes = Get-FixtureHashes $targets
    foreach ($relative in $targets) {
        Assert-Equal $restoredHashes[$relative] $originalHashes[$relative] "Remove did not restore $relative."
    }

    Write-Host 'Windows LLM patch lifecycle test passed.' -ForegroundColor Green
}
finally {
    $resolvedTemp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    $resolvedFixture = [IO.Path]::GetFullPath($fixtureRoot)
    if (
        $resolvedFixture.StartsWith($resolvedTemp, [StringComparison]::OrdinalIgnoreCase) -and
        (Split-Path -Leaf $resolvedFixture).StartsWith('odysseus-windows-patch-', [StringComparison]::Ordinal)
    ) {
        Remove-Item -LiteralPath $resolvedFixture -Recurse -Force -ErrorAction SilentlyContinue
    }
}

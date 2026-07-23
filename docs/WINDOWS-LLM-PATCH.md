# Windows LLM compatibility patch

Odysseus historically exposes its general command tool as `bash`. That name is a strong signal to an LLM, even when the application is running on Windows. The result can be Linux paths, Bash utilities, and quoting that Windows PowerShell cannot execute.

This repository includes a small, reversible source patch for Odysseus checkouts:

```powershell
.\scripts\Set-OdysseusWindowsLlmPatch.ps1 `
  -OdysseusDirectory 'C:\path\to\odysseus' `
  -Action Install
```

Restart Odysseus after installation.

## What it changes

The patch makes six focused changes:

1. Adds trusted Windows runtime rules to full and compact agent prompts.
2. Clarifies in the shell function schema that the legacy `bash` function name executes PowerShell on Windows.
3. Accepts `powershell` and `pwsh` as aliases for the internal shell tool.
4. Runs agent shell calls through non-interactive Windows PowerShell with UTF-8 output.
5. Runs the user-facing shell service through the same native PowerShell path.
6. Runs detached `#!bg` agent jobs through PowerShell instead of preferring an installed Git Bash.

On Linux and macOS, the patched code retains its existing POSIX-shell behaviour.

It does not install PowerShell, alter Windows execution policy globally, change firewall rules, enable tools for unprivileged users, or weaken Odysseus authentication.

## Safety behaviour

- The patcher modifies only six known Python files.
- Every expected source anchor must match exactly before any file is written.
- A partial or unfamiliar source layout fails closed.
- Original files are backed up under `%LOCALAPPDATA%\OdysseusWindowsLlmPatch`.
- All transformed files are syntax-checked before installation completes.
- A failed install automatically restores every file.
- Running `Install` twice is idempotent.
- Removal refuses to overwrite source changes made after installation unless `-Force` is explicitly supplied.

Preview without changing files:

```powershell
.\scripts\Set-OdysseusWindowsLlmPatch.ps1 `
  -OdysseusDirectory 'C:\path\to\odysseus' `
  -Action Install `
  -WhatIf
```

Check status:

```powershell
.\scripts\Set-OdysseusWindowsLlmPatch.ps1 `
  -OdysseusDirectory 'C:\path\to\odysseus' `
  -Action Status
```

Restore the exact pre-patch files:

```powershell
.\scripts\Set-OdysseusWindowsLlmPatch.ps1 `
  -OdysseusDirectory 'C:\path\to\odysseus' `
  -Action Remove
```

## Why the tool keeps its internal `bash` name

Odysseus uses `bash` as an internal dispatch identifier in several places. Renaming it throughout the application would be a broad, version-sensitive migration. This patch keeps the internal identifier for compatibility while changing the model-facing description, adding aliases, injecting explicit runtime guidance, and switching the Windows execution path to PowerShell.

That combination improves behaviour across local models without rewriting Odysseus’s tool registry.

## Updating Odysseus

Remove the patch before pulling or switching Odysseus versions:

```powershell
.\scripts\Set-OdysseusWindowsLlmPatch.ps1 `
  -OdysseusDirectory 'C:\path\to\odysseus' `
  -Action Remove
```

Update Odysseus, then run `Install` again. If upstream source has changed around a guarded anchor, the patcher will stop rather than guess. Check this repository for an updated patcher.

## Security note

The general shell tool already has the privileges of the Odysseus process. This patch changes which native shell interprets commands on Windows; it does not add a sandbox. Keep shell access restricted to trusted administrators and keep Odysseus bound to a trusted interface.

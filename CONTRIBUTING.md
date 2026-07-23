# Contributing

Thanks for helping make local AI setup friendlier on Windows.

## Ground rules

- Keep pull requests small and focused.
- Preserve PowerShell 5.1 compatibility unless a breaking change is discussed.
- Use native PowerShell for Windows work; do not assume Bash.
- Keep every service loopback-only by default.
- Never include personal paths, credentials, logs, databases, models, or binaries.
- Do not silently change Windows security or firewall settings.

## Validate

```powershell
.\scripts\Test-RepositorySafety.ps1

$errors = $null
[Management.Automation.Language.Parser]::ParseFile(
  '.\scripts\Start-OdysseusTurboQuant.ps1',
  [ref]$null,
  [ref]$errors
) | Out-Null
$errors
```

Open a pull request only when the safety scan passes and the parser returns no errors.

## Documentation style

- Write for someone comfortable installing software but new to local inference.
- Prefer copy-pasteable PowerShell with quoted Windows paths.
- Explain what a setting changes and when not to use it.
- Use placeholders instead of a real machine path or key.

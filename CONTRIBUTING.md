# Contributing to PSYamlTUI

First PR? You are welcome here.

Small fixes and docs updates are great contributions.

## 1) Make your change

From repo root:

```powershell
git checkout -b my-change
```

Edit files, then run tests.

## 2) Run tests

Pester 5 or later. Run the whole suite on PowerShell 7 **and** on Windows PowerShell 5.1:

```powershell
Invoke-Pester -Path .\Tests\Unit, .\Tests\Integration -Output Detailed
```

GitHub runs the same suite on both versions for every push and pull request.

## 3) Commit and push

```powershell
git add .
git commit -m "short summary of change"
git push -u origin my-change
```

## 4) Open a pull request

On GitHub, open a PR from `my-change` into `main`.

Include:

- What changed
- Why it changed
- What tests you ran

## Project rules (short version)

- Keep PowerShell 5.1 compatibility, and test on 5.1 and 7.
- Use ASCII in string literals.
- Do not use `Invoke-Expression`.
- Keep path/root-jail protections intact.
- Where the module does something PowerShell also does (binding `params`, prompting for mandatory parameters, converting values, asking for confirmation), copy PowerShell's behavior and messages exactly rather than improving on them.
- The C# files in `Source/lib/` (`PSYamlTUI.Native.cs`, `PSYamlTUI.JobHost.cs`) are compiled with `Add-Type`, and a compiled class cannot be replaced in a running session. They must compile with the C# 5 compiler of Windows PowerShell 5.1. When you change `PSYamlTUI.JobHost.cs`, raise its `Revision` constant and the expected value in `Initialize-AsyncJobHost` together.
- Do not edit the bundled `Source/lib/Microsoft.PowerShell.ThreadJob/` files: they are signed and must stay byte-for-byte as Microsoft ships them. To update the bundled version, follow the issue the weekly ThreadJob check opens.
- New public parameters and commands need comment-based help and a row in the README tables; a test checks this.
- After changing `Docs/ai-guide.md`, regenerate the installed help topic: `. .\Build\ConvertTo-AboutHelp.ps1; Update-AboutHelp`. A test fails when they differ.
- Add a line under "Unreleased" in [CHANGELOG.md](CHANGELOG.md) for anything users will notice.

AI coding agents: [AGENTS.md](AGENTS.md) has the same rules plus the details an agent needs (layout, commands, test patterns).

## Need help?

Open an issue with your question and we can help you scope the change.

# AGENTS.md

Instructions for AI coding agents working on the PSYamlTUI module itself. To *use* the module (write menus and launchers), read [Docs/ai-guide.md](Docs/ai-guide.md) instead.

PSYamlTUI is a PowerShell module that turns a YAML file into a terminal menu. Public commands: `Start-Menu` (interactive) and `Test-MenuFile` (checks a menu without opening it).

## Rules

- **PowerShell 5.1 and 7+.** Everything must work on Windows PowerShell 5.1: no `??`, `?.`, ternaries, `&&`/`||` pipeline chains, `-Parallel`, or other 7-only syntax and APIs. Run the tests on both.
- **ASCII only** in string literals and source text (no smart quotes, dashes or arrows in strings).
- **No `Invoke-Expression`**, and no building code from strings except where it already exists (the `-JobSession` Import text, function definitions copied into jobs).
- **Keep the root-jail.** Script and import paths resolve against the root menu's folder and must stay inside it unless the launcher passes `-AllowExternalScripts`. A YAML file must never be able to turn this off.
- **Copy PowerShell, do not improve on it.** Binding `params`, prompting for mandatory parameters, converting typed values and asking for confirmation follow PowerShell's own rules and messages (`Get-RequiredParams.ps1`, `Show-AsyncJobPrompt.ps1`). When unsure, test what PowerShell does and match it.
- **C# in `Source/lib/`** (`PSYamlTUI.Native.cs`, loaded at import; `PSYamlTUI.JobHost.cs`, compiled the first time an async item starts) goes through `Add-Type`. It must compile with the C# 5 compiler of Windows PowerShell 5.1 (no `=>` members, `$""`, `?.`, `nameof`, out vars). A compiled class cannot be replaced in a running session: when you change `PSYamlTUI.JobHost.cs`, raise its `Revision` constant and the matching value in `Initialize-AsyncJobHost`. Test such changes in a fresh `pwsh`/`powershell.exe` process.
- **Do not edit** `Source/lib/Microsoft.PowerShell.ThreadJob/` (signed, byte-exact; `.gitattributes` keeps it binary) or `Source/lib/YamlDotNet.dll`.
- **Messages for users** are plain sentences that say what happened and what to do, e.g. "Script not found: <path>" or "... use Start-Menu -AllowExternalScripts to allow it."
- **Docs go with the change.** New or changed behavior: update `README.md`, `Docs/menu-yaml-reference.md`, `Docs/ai-guide.md`, comment-based help, and `menu.schema.json` for new YAML keys, plus a line under "Unreleased" in `CHANGELOG.md`. After changing `Docs/ai-guide.md`, regenerate the installed help topic with `. .\Build\ConvertTo-AboutHelp.ps1; Update-AboutHelp` (writes `Source/en-US/about_PSYamlTUI.help.txt`). `Tests/Unit/Documentation.Tests.ps1` fails when a public parameter has no help or README row, or when the schema and the known YAML keys differ.

## Layout

```
Source/
  PSYamlTUI.psd1 / .psm1     manifest; psm1 loads lib/ and dot-sources Private, then Public
  Public/Start-Menu.ps1      the menu
  Public/Test-MenuFile.ps1   checks a menu without opening it
  Private/
    Read-MenuFile.ps1        YAML -> validated node tree (tokens, imports, node types, hooks)
    Get-MenuFileUnknownKey.ps1  keys Read-MenuFile ignores (for Test-MenuFile)
    Show-MenuFrame.ps1       menu loop, key bindings, frame drawing, Read-ConsoleKey
    Invoke-MenuAction.ps1    runs a SCRIPT/FUNCTION item in the foreground
    Invoke-BeforeHook.ps1    before hooks
    Get-RequiredParams.ps1   collects parameters the way PowerShell's binder does
    Start-AsyncMenuAction.ps1  thread jobs for async items, job registry, job host, -JobSession
    Show-AsyncJobScreen.ps1  Started screen, jobs screen, output view, quit question
    Show-AsyncJobPrompt.ps1  asks the user the questions a job asks while it runs
    Get-ColorTheme / Get-CharacterSet / Get-TerminalProfile
  lib/                        YamlDotNet.dll, PSYamlTUI.Native.cs, PSYamlTUI.JobHost.cs, bundled ThreadJob
Tests/Unit, Tests/Integration  Pester 5+ tests
Docs/                          user docs; Docs/Examples has runnable menus and launchers
.build.ps1                     InvokeBuild: builds Output/PSYamlTUI with ModuleBuilder
```

Module state lives in `$script:YamlTUI_*` variables (theme, key dispatch, quit/home flags, job registry).

ModuleBuilder inlines every Private and Public file into one psm1 and exports one function per Public file, named after the file: keep one public function per Public file. Code that must run at import (like loading `lib/`) is in `Source/PSYamlTUI.psm1` *and* in the loader `.build.ps1` injects into the built psm1; change both.

## Commands

Run from the repo root.

```powershell
# All tests (PowerShell 7)
Invoke-Pester -Path .\Tests\Unit, .\Tests\Integration -Output Detailed

# The same on Windows PowerShell 5.1
powershell.exe -NoProfile -Command "Invoke-Pester -Path .\Tests\Unit, .\Tests\Integration -Output Detailed"

# One file
Invoke-Pester -Path .\Tests\Unit\Show-AsyncJobPrompt.Tests.ps1 -Output Detailed

# Build into Output/PSYamlTUI (needs InvokeBuild and ModuleBuilder; see Install-Requirements.ps1)
Invoke-Build -File .\.build.ps1 -Type Local -Version 1.0.0

# Try the examples
pwsh -NoProfile -File .\Docs\Examples\MenuLaunchers\Advanced-Example.ps1

# Check every example menu without opening it
Import-Module .\Source\PSYamlTUI.psd1 -Force; Test-MenuFile .\Docs\Examples\Fixtures\menus\simple.menu.yaml
```

The menu itself needs a real console; do not run `Start-Menu` from an agent's shell expecting output. Use `Test-MenuFile`, the tests, or call the private functions through `& (Get-Module PSYamlTUI) { ... }`.

Releases are made by the maintainer with `Publish-Release.ps1` (pushes main and a `vX.Y.Z` tag; the tag publishes to the PowerShell Gallery). Do not push, tag or publish.

## Tests

- Most test files import `Source/PSYamlTUI.psd1` at script level and use `InModuleScope PSYamlTUI` so private functions can be called and mocked. Some (e.g. `Start-AsyncMenuAction.Tests.ps1`) dot-source single files instead.
- Console input is mocked through thin wrappers: `Read-ConsoleKey` (menu keys, with `-NonBlocking`), `Read-RequiredParamKey` (parameter prompts), `Read-AsyncAnswerLine` (answers to a job's questions), `Invoke-UIPrompt`, `Invoke-CredentialPrompt`, `Test-RequiredParamConsole`. Drawing is mocked with `Write-Host`, `Write-MenuFrame`, `Write-BorderedText`, `Clear-ConsoleSafe`. See the `Set-KeyQueue` helper in `Show-AsyncJobScreen.Tests.ps1`.
- Async tests start **real thread jobs** (the job host, -JobSession and prompt forwarding cannot be faked). Always clean up with `Remove-AsyncMenuJob -Force` in `AfterEach`/`AfterAll`, and wait with timeouts, never forever.
- Use `$TestDrive` for files. Functions a job must find go in a module file on disk or in `global:` scope.
- Tests run on Pester 5 and 6, on PowerShell 7 and Windows PowerShell 5.1 (CI: `.github/workflows/test.yml`). A test that depends on a console encoding or a Windows-only API must work on GitHub's `windows-latest` runner too.

## Commits

Prefix the subject with the kind of change: `[feat]`, `[fix]`, `[docs]`, `[test]`, `[ci]`, `[build]`. One line summary, then a short body when the reason is not obvious.

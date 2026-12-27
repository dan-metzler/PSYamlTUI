# PSYamlTUI guide for AI assistants

Everything needed to write PSYamlTUI menus and launchers in one file. People can read it too. The same text ships inside the module: `Get-Help about_PSYamlTUI` shows it offline, for the installed version. For the full detail see [menu-yaml-reference.md](menu-yaml-reference.md); for working on the module's own code see [AGENTS.md](../AGENTS.md).

## What it is

PSYamlTUI is a PowerShell module (Windows PowerShell 5.1 and PowerShell 7+) that turns a YAML file into an interactive terminal menu. Each menu item opens a submenu, runs a `.ps1` script, or calls a PowerShell function or cmdlet. Install with `Install-Module PSYamlTUI -Scope CurrentUser`; nothing else is needed.

It exports two commands:

| Command | Purpose |
|---|---|
| `Start-Menu` | Opens the menu (interactive; it reads keys until the user quits) |
| `Test-MenuFile` | Checks a menu and its imports without opening it, and lists problems. **Use this to verify a menu you wrote**: `Start-Menu` needs a person at the keyboard. |

## The usual layout

```
my-tool/
  Start-MyTool.ps1        # launcher: imports modules, defines hook functions, calls Start-Menu
  menu.yaml               # root menu (needs the top-level 'menu:' key)
  vars.yaml               # optional {{token}} values, read automatically when next to menu.yaml
  menus/reports.yaml      # optional submenu file (top-level 'items:' only)
  scripts/Get-Report.ps1  # scripts the items run
```

All `call:` script paths and `import:` paths are relative to the folder of the **root** menu file, also inside imported files, and must stay inside that folder (the root-jail) unless the launcher passes `-AllowExternalScripts`.

## Minimal example

`menu.yaml`:

```yaml
menu:
  title: "Ops Tools"
  items:
    - label: "Service status"
      description: "Shows the services on this machine"
      hotkey: "S"
      call: "Get-Service"

    - label: "Reports"
      children:
        - label: "Disk report"
          call: './scripts/Get-DiskReport.ps1'
          params:
            MinFreeGB: 10
            Detailed: true          # a [switch] parameter: true turns it on

    - label: "Admin"
      import: './menus/admin.yaml'
      before: "Test-IsAdmin"        # hook: must return $true to open the submenu

    - label: "Quit"
      exit: true
```

`menus/admin.yaml`:

```yaml
items:
  - label: "Restart spooler"
    confirm: true
    call: './scripts/Restart-Spooler.ps1'
```

`Start-MyTool.ps1`:

```powershell
Import-Module PSYamlTUI

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

$menu = Join-Path $PSScriptRoot 'menu.yaml'
Start-Menu -Path $menu -Context @{ currentUser = $env:USERNAME } -BorderStyle Rounded
```

Check it (same session, after the same imports and function definitions as the launcher):

```powershell
$result = Test-MenuFile -Path .\menu.yaml
$result.IsValid      # $true when there are no errors
$result.Errors       # problems that break the menu or an item
$result.Warnings     # likely mistakes: unknown keys, functions not loaded, hidden hotkeys
```

## File structure

| File | Top level | Notes |
|---|---|---|
| Root menu | `menu:` with `title:` (optional) and `items:` (required) | Passed to `Start-Menu -Path` |
| Imported submenu | `items:` only | Referenced by `import:` |
| Vars | `vars:` map of key/value | `vars.yaml` next to the root menu is read automatically, or `-VarsPath` |

## Item keys

Keys are lower case. Unknown keys are ignored without an error (`Test-MenuFile` warns about them).

| Key | Type | Meaning |
|---|---|---|
| `label` | string | **Required.** Text shown in the menu |
| `description` | string | One line shown under the selected item |
| `details` | string | Longer text shown when a script or function item runs |
| `hotkey` | string | One character that selects the item (case-insensitive) |
| `call` | string | A script (`.ps1`, or anything with `/` or `\`) or a function/cmdlet name |
| `params` | map | Parameters for `call`, by name without the dash. Strings, numbers and booleans only; no nested maps or lists |
| `confirm` | bool | Ask "Are you sure? [Y/N]" before running |
| `async` | bool | Run the call in the background (see below) |
| `exit` | bool | Quits the whole menu |
| `children` | list | Inline submenu items |
| `import` | string | Relative path to a submenu file |
| `before` | string, map or list | Hook function(s) run first (see below) |

What an item is, in this order: `exit: true` quits; `children` or `import` opens a submenu; a `call` ending in `.ps1` or containing a path separator runs a script; any other `call` calls a function or cmdlet.

## Rules that make a menu fail to load

- `call` must not contain `|`, `;`, `&` or `>`. Put pipelines in a script file and call the script.
- `hotkey` must be exactly one character.
- An item cannot have both `import` and `children`, or both `import` and `call`.
- `import` paths must be relative and stay inside the root menu folder.
- `params` values must be single values (string, number, true/false).

## Parameters (`params`)

- `params` are passed to the call by name: `params: { Server: web01 }` is `-Server web01`.
- `[switch]` and `[bool]` parameters: `true` or `false` only (not `yes`, `on`, `1`).
- A mandatory parameter missing from `params` is asked for on the console when the item runs.
- Names follow PowerShell's own rules: a unique prefix or an alias works; an unknown name is an error (`Test-MenuFile` reports it).

## Tokens (`{{key}}`)

`{{key}}` is replaced before the YAML is read, in any value (`label`, `call`, `import`, `params` values, hook params...). Values come from `vars.yaml` and from `Start-Menu -Context @{...}`; `-Context` wins. Unknown tokens stay as written, without an error.

Put token values that may hold backslashes (paths) in **single quotes**: `call: '{{scriptsPath}}/Deploy.ps1'`. In double quotes YAML treats backslashes as escapes. See [vars-vs-context.md](vars-vs-context.md).

## Hooks (`before`)

```yaml
before: "Test-Connected"                     # one hook, no params
before:                                      # one hook with params
  hook: "Test-Role"
  params: { Role: "admin" }
before:                                      # several, run in order
  - hook: "Test-Connected"
  - hook: "Test-Role"
    params: { Role: "admin" }
```

- A hook is a PowerShell **function** (not a script path) defined before `Start-Menu` runs, usually in the launcher.
- It must return `$true` to go on; `$false` stops quietly; throwing stops and shows the message.
- On a submenu item, the hook runs before the submenu opens and also before every item inside it.
- See [hook-function-best-practices.md](hook-function-best-practices.md).

## Background items (`async: true`)

```yaml
- label: "Rebuild index"
  async: true
  call: './scripts/Rebuild-Index.ps1'
  params: { Full: true }
```

- Hooks and `confirm` run first, then the item's parameters are collected (missing mandatory ones are asked for), then it runs as a thread job and the menu is usable again at once. **J** opens the jobs screen.
- If the job asks something while it runs (`Read-Host`, `Get-Credential`, `pause`, an "Are you sure?" confirmation), it pauses and the menu asks the user, then the job carries on.
- Not allowed: an async script or function whose own code reads the console directly (`[Console]::ReadKey()`, `[Console]::ReadLine()`, `$Host.UI.RawUI.ReadKey()`). It is refused before starting. Use `Read-Host`.
- The job is a separate runspace: launcher variables and session-only helper functions are not there. Module functions work (the module is imported in the job). Environment variables and files are shared with the menu.
- Sign-ins kept inside a module (for example psPAS `New-PASSession`) are not in the job unless the launcher hands them over:

```powershell
Start-Menu -Path .\menu.yaml -JobSession @{
    Modules = 'psPAS'                                          # imported in each job (same version as the menu's)
    Export = { Get-PASSession }                                # runs in the menu when a job starts
    Import = { param($State) Use-PASSession -Session $State }  # runs in the job before the item
}
```

- `Modules` takes names or paths (`.psd1`/`.psm1` or the module folder). Without it, Import must import modules itself, by name or by the module file path (`(Get-Module X).Path`), never `ModuleBase`.
- Check the handoff without opening the menu: `Test-MenuFile -Path .\menu.yaml -JobSession $jobSession` (sign in first).
- Not shared with jobs: modules imported by path, a pinned module version, `$PSDefaultParameterValues`, profile and session variables. Installed modules autoload. Set the rest up in Import.
- The jobs screen shows output in the order written and adds new lines while a job runs; the selected job's `Write-Progress` shows as a line under the jobs list (no progress bar). For verbose output, set `Verbose: true` under `params`.

At most 5 jobs run at once; more are queued.

## Start-Menu parameters

| Parameter | Type | Notes |
|---|---|---|
| `-Path` | string | Root menu file. Default `.\menu.yaml` |
| `-VarsPath` | string | Vars file. Default: `vars.yaml` next to the menu, if present |
| `-Context` | hashtable | Runtime token values; win over vars |
| `-KeyBindings` | hashtable | Actions `Up`, `Down`, `Select`, `Back`, `Quit`, `Home`, `Jobs`. Values: a `[System.ConsoleKey]`, a one-letter string, or an array of them. Defaults: arrows, Enter, Esc or B, Q, H, and J for Jobs when the menu has async items |
| `-BorderStyle` | string | `Single`, `Double`, `Rounded`, `Heavy`, `ASCII` |
| `-Theme` | hashtable | Colors by key (`Border`, `Title`, `Breadcrumb`, `ItemDefault`, `ItemSelected`, `ItemHotkey`, `ItemDescription`, `StatusLabel`, `StatusValue`, `FooterText`): ConsoleColor names or `''` |
| `-ThemePath` | string | YAML or JSON theme file (not with `-Theme`) |
| `-StatusData` | hashtable | Label/value pairs shown in a status bar |
| `-Timer` | switch | Shows how long each item ran |
| `-IndexNavigation` | switch | Number the items; select by typing the number |
| `-AllowExternalScripts` | switch | Allow script paths outside the menu folder. Only for trusted menus |
| `-JobSession` | hashtable | `@{ Modules = '...'; Export = {...}; Import = { param($State) ... } }` for async items |

## Test-MenuFile

```powershell
Test-MenuFile [[-Path] <string>] [-VarsPath <string>] [-Context <hashtable>] [-KeyBindings <hashtable>] [-AllowExternalScripts] [-JobSession <hashtable>] [-Quiet]
```

Returns `Path`, `IsValid`, `ItemCount`, `Errors`, `Warnings` and `Issues` (objects with `Severity`, `Item`, `Message`). `-Quiet` returns `$true` or `$false`. Pass the same `-VarsPath`, `-Context`, `-KeyBindings`, `-AllowExternalScripts` and `-JobSession` as the launcher: without `-AllowExternalScripts`, a script outside the menu folder is an error even when the launcher allows it. With `-JobSession` it runs Export once and Modules and Import in one test background job.

| Errors | Warnings |
|---|---|
| File does not load (YAML, structure, rules above) | Unknown key (typo) |
| Script missing or outside the menu folder | Function or hook not loaded in this session |
| `params` key that is not a parameter | Two items at one level with the same hotkey |
| Async item that reads the console directly | Hotkey that is also a bound key (Q, H, B, J ...) |
| Invalid `-KeyBindings` | |

## Common mistakes

| Mistake | Fix |
|---|---|
| `call: "Get-Process \| Sort-Object CPU"` | Put the pipeline in a script; call the script |
| `call: '{{root}}\scripts\x.ps1'` in double quotes | Use single quotes for paths with tokens |
| `hotkey: "Q"` (or H, B, J) | Bound keys win; choose another letter |
| `params: { Force: yes }` | Use `true` / `false` |
| `Async: true` or `asynch: true` | Keys are lower case and spelled exactly; run `Test-MenuFile` |
| Hook defined after `Start-Menu`, or in a script the launcher does not dot-source | Define hook functions before calling `Start-Menu` |
| `exit: true` used as "Back" in a submenu | `exit` quits everything; Back is a key (Esc or B) |
| A script path relative to an imported file's folder | Paths are relative to the root menu's folder |
| `[Console]::ReadKey()` in an async script | Use `Read-Host`, or remove `async` |

## More

- [menu-yaml-reference.md](menu-yaml-reference.md): every key and feature in detail
- [root-jail-security.md](root-jail-security.md): script path rules
- [Examples](Examples/README.md): runnable simple, intermediate and advanced menus
- [menu.schema.json](../menu.schema.json): JSON schema for editor checks of menu, import and vars files

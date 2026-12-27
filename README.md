# **PSYamlTUI**

> Terminal menus that don't make you want to quit. (Unless you press Q.)

PSYamlTUI turns a simple YAML file into a fully navigable terminal UI - recursive submenus, automatic terminal detection, and safe script execution included.

| Build | Tests | Gallery | Downloads | License | PowerShell |
|-------|-------|---------|-----------|---------|------------|
| [![build][]][build-site] | [![tests][]][build-site] | [![psgallery][]][ps-site] | [![downloads][]][ps-site] | [![license][]][license-link] | [![ps-version][]][ps-site] |

[build]:https://github.com/dan-metzler/PSYamlTUI/actions/workflows/publish.yml/badge.svg
[build-site]:https://github.com/dan-metzler/PSYamlTUI/actions/workflows/publish.yml
[tests]:https://img.shields.io/badge/tests-853%20passing-brightgreen
[psgallery]:https://img.shields.io/powershellgallery/v/PSYamlTUI.svg
[ps-site]:https://www.powershellgallery.com/packages/PSYamlTUI
[downloads]:https://img.shields.io/badge/dynamic/xml?url=https%3A%2F%2Fwww.powershellgallery.com%2Fapi%2Fv2%2FFindPackagesById()%3Fid%3D'PSYamlTUI'&query=sum(%2F%2F*%5Blocal-name()%3D'VersionDownloadCount'%5D)&label=downloads&color=blue
[license]:https://img.shields.io/github/license/dan-metzler/PSYamlTUI.svg
[license-link]:https://github.com/dan-metzler/PSYamlTUI/blob/main/LICENSE
[ps-version]:https://img.shields.io/badge/powershell-5.1%2B-blue.svg

---

![PSYamlTUI Demo](Docs/Assets/demoloop.gif)

---

- [Features](#features)
- [Installation](#installation)
- [Quick start](#quick-start)
- [VS Code setup](#vs-code-setup)
- [Parameter reference](#start-menu-parameter-reference)
- [Checking a menu file](#checking-a-menu-file-test-menufile)
- [YAML schema](#yaml-schema)
- [Guides](#guides)
- [Navigation](#navigation)
- [Themes](#themes)
- [Contributing](#contributing)
- [License](#license)
- [Author](#author)

---

## Features

| Feature | What it gives you |
|---|---|
| YAML-driven menus | Define your menu once in YAML and launch it anywhere with a single command. |
| Recursive submenus | Nest as deep as needed via inline `children` or external `import` files. |
| Three rendering tiers | ANSI+Unicode, Write-Host+Unicode, and Write-Host+ASCII for modern and legacy terminals. |
| Automatic terminal detection | PSYamlTUI detects terminal capabilities automatically. |
| Five border styles | Choose Single, Double, Rounded, Heavy, or ASCII. |
| Fully customizable themes | Pass a theme hashtable or point `-ThemePath` to a YAML/JSON theme file. |
| Remappable key bindings | Map navigation keys to match your workflow. |
| Token substitution | Use `{{key}}` placeholders with values from `vars.yaml`, `-VarsPath`, or `-Context`. |
| Before hooks | Gate branch access or leaf execution with reusable hook functions. |
| Background items | Mark an item `async: true` to run it in the background, with a jobs screen to follow its output. If the job asks something (`Read-Host`, `Get-Credential`, a confirmation), it pauses and the menu asks you. |
| Menu checks | `Test-MenuFile` checks a menu and its imports without opening it: missing scripts, unknown parameter names, key typos, hidden hotkeys. Handy in CI and for AI agents writing menus. |
| Status bar | Show context such as connected user, environment, or any runtime metadata. |
| Safe execution | Calls scripts/functions via `&` with path validation, root-jail enforcement, and injection checks. |
| PowerShell 5.1 and 7+ | Works on both Windows PowerShell and PowerShell Core. |

---

## Installation

PowerShell 5.1 or higher is required. No other dependencies needed → everything is bundled.
```powershell
# Install from PowerShell Gallery
Install-Module -Name PSYamlTUI -Scope CurrentUser

# Import
Import-Module PSYamlTUI

# Verify
Get-Command -Module PSYamlTUI
```

---

## Quick start

### Step 1: Create a basic menu file

Create `menu.yaml` in your current folder:

```yaml
menu:
  title: "Main Menu"
  items:
    - label: "Show date"
      call: "Get-Date"
    - label: "Exit"
      exit: true
```

### Step 2: Define optional status and key bindings

```powershell
$statusData = @{
    'Connected As' = ([System.Security.Principal.WindowsIdentity]::GetCurrent().Name -split '\\')[-1]
    'Environment'  = 'Production'
}

$keyBindings = @{
    Up     = [System.ConsoleKey]::UpArrow
    Down   = [System.ConsoleKey]::DownArrow
    Select = [System.ConsoleKey]::RightArrow
    Back   = [System.ConsoleKey]::LeftArrow
    Quit   = 'X'
    Home   = 'H'
}
```

### Step 3: Launch the menu

```powershell
Start-Menu -Path .\menu.yaml -BorderStyle Rounded -StatusData $statusData -KeyBindings $keyBindings
```

### Run the included launchers from repo root

This is optional and intended for testing or demos. It is not a required setup step.

If you cloned the repository and your terminal is at the root of the cloned folder,
you can run the example launchers directly with full relative paths:

```powershell
# From repo root
.\Docs\Examples\MenuLaunchers\Simple-Example.ps1
.\Docs\Examples\MenuLaunchers\Intermediate-Example.ps1
.\Docs\Examples\MenuLaunchers\Advanced-Example.ps1
```

If you create your own launcher in this folder (for example `menus.ps1`), run it the same way:

```powershell
.\Docs\Examples\MenuLaunchers\menus.ps1
```

---

## VS Code setup

Install the **Red Hat YAML** extension (`redhat.vscode-yaml`) from the VS Code marketplace.

Without it the YAML files open as plain text -- no validation, no autocompletion, no hover docs.
With it, the extension reads `menu.schema.json` at the repo root and gives you:

- **Validation** -- unknown keys, missing required keys, and wrong value types are flagged inline
- **Autocompletion** -- `Ctrl+Space` offers valid properties at any point in a menu or vars file
- **Hover documentation** -- hover over any key to see what it does

The extension is already configured via `.vscode/settings.json` checked into the repo.
No manual setup is needed beyond installing the extension.

### What menu.schema.json covers

The schema applies to menu files, submenu import files, and vars files:

| File pattern | What it validates |
|---|---|
| `*.menu.yaml` | Root menu files -- requires `menu:` wrapper with `title:` and `items:` |
| `**/import-*.yaml` | Submenu import files -- top-level `items:` only, no `menu:` wrapper |
| `vars.yaml` / `*.vars.yaml` | Vars files -- top-level `vars:` map, scalar values only |

Theme files (`*.theme.yaml`) use a flat key/value structure and are not covered by this schema.

### Why single quotes matter

`.vscode/settings.json` sets `yaml.format.singleQuote: true` so the YAML formatter always
uses single-quoted strings. This is important because YAML processes the two quote styles differently:

| Quote style | Escape processing | Safe for Windows paths? |
|---|---|---|
| `'single'` | None -- every character is literal | Yes |
| `"double"` | Yes -- `\n`, `\t`, `\\`, etc. are interpreted | No -- bare `\` can corrupt silently |

Always use single quotes for values in your menu and vars files. Backslashes, curly braces,
and other special characters are passed through exactly as written:

```yaml
# Safe -- single-quoted, backslash is literal
scriptsPath: 'C:\scripts\myapp'

# Unsafe -- double-quoted, \s and \m are undefined escape sequences
scriptsPath: "C:\scripts\myapp"
```

The formatter enforces this automatically on save, so you generally do not need to think about it.

---

## Start-Menu Parameter reference

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| `-Path` | string | `.\menu.yaml` | Root menu YAML path |
| `-VarsPath` | string | auto `.\vars.yaml` | Vars YAML path (`vars:` map) |
| `-Context` | hashtable | none | Runtime token values (wins over vars) |
| `-BorderStyle` | string | `Single` | `Single`, `Double`, `Rounded`, `Heavy`, `ASCII` |
| `-KeyBindings` | hashtable | defaults | Key map for Up/Down/Select/Back/Quit/Home, plus Jobs (default `J`, bound only when the menu has `async` items) |
| `-Theme` | hashtable | defaults | Theme overrides as ConsoleColor values |
| `-ThemePath` | string | none | YAML/JSON theme file path |
| `-StatusData` | hashtable | none | Status bar key/value pairs |
| `-Timer` | switch | off | Shows elapsed execution time after leaf actions |
| `-IndexNavigation` | switch | off | Number the items and select by typing the number, for slow or remote terminals ([details](#index-navigation-mode)) |
| `-JobSession` | hashtable | none | Hands a sign-in session to background (`async`) jobs: `@{ Modules = 'psPAS'; Export = { Get-PASSession }; Import = { param($State) Use-PASSession -Session $State } }` ([details](Docs/menu-yaml-reference.md#sign-ins-and-sessions--jobsession)) |
| `-AllowExternalScripts` | switch | off | Lets `call` run scripts outside the root menu folder. Only use with menus you trust ([details](Docs/root-jail-security.md#allowing-external-scripts)) |

---

## Checking a menu file (Test-MenuFile)

`Test-MenuFile` loads a menu the way `Start-Menu` does (vars.yaml, imports and `{{tokens}}` included) and reports problems without opening the menu or running anything:

```powershell
Test-MenuFile -Path .\menu.yaml

# Path      : C:\menus\menu.yaml
# IsValid   : False
# ItemCount : 12
# Errors    : {Tools > Deploy: params: 'Servr' is not a parameter of './scripts/Deploy.ps1'.}
# Warnings  : {Tools > Cleanup: unknown key 'asynch' in menu.yaml is ignored. ...}

# In a build or CI step:
if (-not (Test-MenuFile -Path .\menu.yaml -Quiet)) { throw 'menu.yaml has errors' }
```

**Errors** mean the menu or an item will not work: the file does not load, a script is missing or outside the menu folder, a `params` key is not a parameter of the script, function or hook, an `async` item reads the console directly, or `-KeyBindings` is invalid. **Warnings** are worth a look: unknown keys (typos are otherwise ignored), functions or hooks not loaded in this session, two items with the same hotkey, and hotkeys hidden by a bound key.

Pass the same parameters the launcher passes to `Start-Menu` (`-VarsPath`, `-Context`, `-KeyBindings`, `-AllowExternalScripts`, `-JobSession`). For example, if the launcher uses `-AllowExternalScripts`, run `Test-MenuFile -AllowExternalScripts` too; otherwise scripts outside the menu folder are reported as errors.

Run it after the same `Import-Module` and dot-sourcing as your launcher, so functions and hooks can be found.

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| `-Path` | string | `.\menu.yaml` | Root menu YAML path |
| `-VarsPath` | string | auto `.\vars.yaml` | Vars YAML path, as for `Start-Menu` |
| `-Context` | hashtable | none | Runtime token values, as for `Start-Menu` |
| `-KeyBindings` | hashtable | defaults | The bindings your launcher uses, to check them and the hotkeys they hide |
| `-AllowExternalScripts` | switch | off | Allow script paths outside the menu folder, as for `Start-Menu` |
| `-JobSession` | hashtable | none | The launcher's `-JobSession`: runs Export here and Modules and Import in one test background job, to check the handoff before anyone starts a job |
| `-Quiet` | switch | off | Return only `$true` (no errors) or `$false` |

---

## Guides

- [Docs/menu-yaml-reference.md](Docs/menu-yaml-reference.md) → schema, tokens, imports, hooks, and examples
- [Docs/vars-vs-context.md](Docs/vars-vs-context.md) → when to use vars.yaml vs runtime context values
- [Docs/hook-function-best-practices.md](Docs/hook-function-best-practices.md) → how to write reliable hook functions
- [Docs/root-jail-security.md](Docs/root-jail-security.md) → how script path security and root-jail enforcement work
- [Docs/Examples/README.md](Docs/Examples/README.md) → runnable simple, intermediate, and advanced examples
- [Docs/ai-guide.md](Docs/ai-guide.md) → everything an AI assistant needs to write menus and launchers, in one file (index: [llms.txt](llms.txt)). The same guide is installed with the module: `Get-Help about_PSYamlTUI`
- [CHANGELOG.md](CHANGELOG.md) → what changed in each version

---

## YAML schema

PSYamlTUI infers the node type from the keys present -- you never have to declare it explicitly.
```yaml
menu:
  title: "Main Menu"
  items:
    - label: "Reports"
      description: "Run system reports"
      children:
        - label: "System Info"
          call: "./scripts/Show-SystemInfo.ps1"
          confirm: true
        - label: "Process Report"
          call: "./scripts/Get-ProcessReport.ps1"
    - label: "Settings"
      import: "./menus/settings.yaml"
    - label: "Exit"
      exit: true
```

### Node types

| Keys present | Node type | Behavior |
|---|---|---|
| `exit: true` | EXIT | Cleanly quits the menu |
| `children` or `import` | BRANCH | Drills into a submenu |
| `call` with `.ps1` or path chars | SCRIPT | Executes a script via safe `&` call |
| `call` with no extension | FUNCTION | Calls a whitelisted PowerShell function |

### Valid node properties

| Key | Required | Notes |
|---|---|---|
| `label` | yes | Display text shown in the menu |
| `exit` | no | Set to `true` to signal a clean quit |
| `children` | no | Inline list of submenu items |
| `import` | no | Relative path to an external YAML submenu file |
| `call` | no | Script path or function name to execute |
| `params` | no | Hashtable of parameters splatted to `call`. For a `[switch]`, use `true` or `false` ([example](Docs/menu-yaml-reference.md#switch-and-boolean-parameters)) |
| `confirm` | no | If `true`, prompts Y/N before executing |
| `async` | no | If `true`, collects the call's parameters and then runs it in the background ([details](Docs/menu-yaml-reference.md#background-async-items)) |
| `description` | no | Brief subtitle shown under the item while navigating the menu |
| `details` | no | Longer text shown in the action banner just before the script or function runs. SCRIPT and FUNCTION nodes only. Supports multi-line YAML block scalars (`\|`) |
| `hotkey` | no | Single character shortcut, case-insensitive |
| `before` | no | Pre-execution hook, hook object, or ordered list of hooks |

---

## Navigation

All keys are remappable via the `-KeyBindings` parameter -- see the Quick Start section for an example.

| Key | Action |
|-----|--------|
| `Up` / `Down` | Navigate items |
| `Enter` / `Right Arrow` | Select / drill into submenu |
| `Left Arrow` / `Escape` | Go back one level |
| `Q` | Quit |
| `H` | Jump to home / root menu |
| `J` | Open the background jobs screen (only when the menu has `async` items) |
| `Home` / `End` | Jump to first / last item |
| `PageUp` / `PageDown` | Scroll long menus |


---

## Index Navigation Mode

For users on high-latency connections, slow hardware, or remote/VDI sessions, the default keybinding navigation (using arrow keys to move the selection) can feel sluggish because the UI re-renders on every navigation keypress.

**Index Navigation Mode** eliminates this by letting you select menu items directly by number:

- Each menu item is prefixed with its 1-based index (e.g., `1.`, `2.`, ...)
- Just type the number of the item you want and press Enter (or wait a moment)
- The menu does not re-render as you type; it only updates when you make a selection or use a control key
- Back, Home, and Quit keys still work as usual
- Hotkeys and description sub-lines are suppressed in this mode for clarity
- The selected highlight is not shown—your choice is immediate
- Only the Back, Quit, and Home key bindings are shown in the footer in this mode. Up, Down, and Select bindings are ignored and not displayed.

**When to use it:**

- If you notice too much lag or flicker when navigating with arrow keys
- If you're on a remote desktop, SSH, or VDI session
- If your terminal is slow to redraw

**How to enable:**

Pass the `-IndexNavigation` switch to `Start-Menu`:

```powershell
Start-Menu -Path .\menu.yaml -IndexNavigation
```

You can combine this with custom key bindings, status data, or themes as usual.

**Example:**

```powershell
Start-Menu -Path .\menu.yaml -IndexNavigation -KeyBindings $keyBindings -StatusData $statusData
```

In index mode, the UI is more responsive on slow systems because it avoids unnecessary TUI refreshing while you are choosing an item.


## Themes

![PSYamlTUI Demo](Docs/Assets/themesloop.gif)

PSYamlTUI always starts from its built-in default theme values. You can either pass a hashtable to `-Theme` or pass a YAML/JSON file to `-ThemePath`.

The runnable examples in [Docs/Examples/README.md](Docs/Examples/README.md) use external YAML theme files in:

- [Docs/Examples/Fixtures/themes/simple.theme.yaml](Docs/Examples/Fixtures/themes/simple.theme.yaml)
- [Docs/Examples/Fixtures/themes/intermediate.theme.yaml](Docs/Examples/Fixtures/themes/intermediate.theme.yaml)
- [Docs/Examples/Fixtures/themes/advanced.theme.yaml](Docs/Examples/Fixtures/themes/advanced.theme.yaml)

### Theme hashtable shape

Any key you omit falls back to the `Default` theme value, so partial overrides are totally fine.
```powershell
@{
    Border          = 'DarkCyan'   # box-drawing characters and frame
    Title           = 'White'      # menu title text
    Breadcrumb      = 'DarkGray'   # breadcrumb trail
    ItemDefault     = ''           # unselected items -- empty string uses terminal default
    ItemSelected    = 'Yellow'     # highlighted item
    ItemHotkey      = 'DarkGray'   # hotkey character
    ItemDescription = 'DarkGray'   # subtitle shown under selected item
    StatusLabel     = 'DarkGray'   # status bar key names
    StatusValue     = 'Cyan'       # status bar values
    FooterText      = 'DarkGray'   # footer separator and label text
}
```

All values are `[System.ConsoleColor]` names.

Simplest YAML theme file:

```yaml
Border: "DarkGreen"
Title: "White"
Breadcrumb: "Gray"
ItemDefault: ""
ItemSelected: "Yellow"
ItemHotkey: "Cyan"
ItemDescription: "Gray"
StatusLabel: "DarkGray"
StatusValue: "Cyan"
FooterText: "Gray"
```

Also supported:

```yaml
theme:
  Border: "DarkGreen"
  Title: "White"
```

Hashtable example:

```powershell
$theme = @{
    Border       = 'DarkCyan'
    Title        = 'White'
    ItemSelected = 'Yellow'
}

Start-Menu -Path .\menu.yaml -Theme $theme
```

Theme file example:

```powershell
Start-Menu -Path .\menu.yaml -ThemePath .\theme.yaml
```

---

## Contributing


If you found a bug or have an idea, opening an issue first is helpful (but not required) so we can align on scope.

See [CONTRIBUTING.md](CONTRIBUTING.md) for more details. AI coding agents: see [AGENTS.md](AGENTS.md).

---

## License

This project is licensed under the [MIT License](LICENSE).

It bundles two MIT-licensed components in `lib/`: [YamlDotNet](https://github.com/aaubry/YamlDotNet) for reading YAML, and Microsoft's [ThreadJob](https://github.com/PowerShell/ThreadJob) module, which background (`async`) items use on Windows PowerShell 5.1 (PowerShell 7 has it built in). ThreadJob's license and notices are in `lib/Microsoft.PowerShell.ThreadJob/`.

---

## Author

Built by [Dan Metzler](https://github.com/dan-metzler).

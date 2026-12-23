# PSYamlTUI `menu.yaml` Feature Reference

See also:

- `Docs/root-jail-security.md`
- `Docs/hook-function-best-practices.md`
- `Docs/vars-vs-context.md`

## File Structure

```yaml
# Root file -- must have a top-level `menu:` wrapper
menu:
  title: "My Menu"
  items:
    - ...

# Submenu files (referenced via import:) -- top-level `items:` key only, no wrapper
items:
  - ...
```

---

## Node Types

| What you put in the node | What it does |
|---|---|
| `exit: true` | Clean quit -- exits the menu system |
| `children:` or `import:` | Branch -- opens a submenu |
| `call: "./script.ps1"` | Script -- executes a `.ps1` file |
| `call: "My-Function"` | Function -- calls a loaded PS function |

---

## All Node Properties

| Key | Type | Notes |
|---|---|---|
| `label` | string | **Required.** Display text |
| `exit` | bool | Marks as EXIT node |
| `children` | list | Inline submenu items |
| `import` | string | Path to an external `.yaml` submenu file (relative only) |
| `call` | string | Script path or PS function name |
| `params` | map | Key/value pairs splatted to the call. Strings, bools, numbers only. See [Switch and Boolean Parameters](#switch-and-boolean-parameters) |
| `confirm` | bool | Prompts Y/N before executing |
| `async` | bool | Runs the call in the background after collecting its parameters. See [Background (async) Items](#background-async-items) |
| `description` | string | Brief subtitle shown under the item when selected in the menu |
| `details` | string | Longer text shown in the action banner before the script/function runs. SCRIPT and FUNCTION nodes only |
| `hotkey` | string | Single character shortcut (case-insensitive) |
| `before` | string or map or list | Pre-execution hook(s) -- see hooks section |

---

## Switch and Boolean Parameters

To pass a `[switch]` or `[bool]` parameter, set it to `true` or `false` under `params`. Leave the dash off the parameter name.

```yaml
- label: "Clear Event Log"
  call:  "./scripts/Clear-EventLog.ps1"
  params:
    activate: true
    message:  "Hello there"
```

This is the same as running:

```powershell
& ./scripts/Clear-EventLog.ps1 -Activate -Message "Hello there"
```

| YAML value | Result for a `[switch]` |
|---|---|
| `true` | Switch is on |
| `false`, or parameter omitted | Switch is off |
| blank (`activate:`) | Switch is off -- a name with no value does not turn it on |
| `yes`, `on`, `1` | Error -- only `true` and `false` are converted |

The same rules apply to `params` on `before` hooks.

---

## Token Substitution

Tokens in `{{key}}` form are replaced before parsing. Works in: `label`, `description`, `details`, `call`, `import`, `params` values, `before` params values.

**Source 1 -- `vars.yaml`** (auto-discovered next to `menu.yaml`, or via `-VarsPath`):
```yaml
vars:
  scriptsPath: "./scripts"
  environment: "prod"
  apiBase:     "https://api.internal.com"
```

**Source 2 -- `-Context` hashtable** (runtime values, wins over `vars.yaml` on conflict):
```powershell
Start-Menu -Context @{ currentUser = $env:USERNAME }
```

Usage in YAML:
```yaml
- label:  "Deploy to {{environment}}"
  call:   '{{scriptsPath}}/Deploy.ps1'   # single quotes -- safe with backslash paths
  params:
    env:  "{{environment}}"
    user: "{{currentUser}}"
```

Unknown tokens are left as-is -- no error thrown.

---

## description vs details

These two fields serve different purposes at different points in the UI:

| Field | Where it appears | Length | Available on |
|---|---|---|---|
| `description` | Subtitle line under the item in the menu, while navigating | Keep it brief -- it is truncated to one line | Any node type |
| `details` | Action banner rendered before the script or function runs | Can be as long as needed -- wraps automatically | SCRIPT and FUNCTION nodes only |

Use `description` to help users identify what an item does while browsing. Use `details` when the action warrants a fuller explanation -- prerequisites, estimated runtime, side effects, etc.

If `details` is not set, the action banner shows the item label only with no secondary text. `description` is never used as a fallback for `details`.

```yaml
- label:       "Deploy to Production"
  description: "Blue/green deployment pipeline"       # shown in the menu while navigating
  details: |
    Runs the blue/green deployment against the prod ECS cluster.
    Traffic is swapped only after all health checks pass.
    Requires AWS_PROFILE to be set in the current session.
    Estimated runtime: 3-8 minutes.
  confirm: true
  call: './scripts/Deploy-App.ps1'
```

---

## Quoting Best Practices

Both single quotes and double quotes are valid in YAML values, but they are not equally safe for every use case.

### Recommended rule of thumb

- Use single quotes for `call:` and `import:` values when tokens or backslash-heavy paths may appear
- Use double quotes for plain display text such as `label:` and `description:`

Why:

- Token substitution happens before YAML parsing
- Double-quoted YAML treats some backslash sequences as escapes
- A substituted value containing backslashes can parse differently than intended or fail to parse
- Single-quoted YAML treats the value more literally

Recommended:

```yaml
call: '{{scriptsPath}}/Deploy.ps1'
import: './menus/{{environment}}/reports.yaml'
```

Usually fine:

```yaml
label: "Deploy to Production"
description: "Runs the deployment plan"
call: "./scripts/Get-Report.ps1"
call: "Get-Process"
```

If a tokenized value may contain backslashes, prefer single quotes.

Example:

```yaml
call: '{{scriptsPath}}/Run-Task.ps1'
```

This is especially important for path-like values in:

- `call`
- `import`
- `params` values that may later be treated as file paths by your scripts

---

## Importing Submenu Files

```yaml
- label:  "Accounts"
  import: "./menus/accounts.yaml"        # always relative to root menu.yaml
```

- The imported file uses `items:` at root (no `menu:` wrapper)
- Import chains are supported (imported files can themselves import further)
- Token substitution applies to `import:` paths before the file is loaded

---

## Inline Submenus

```yaml
- label: "Tools"
  children:
    - label: "Run Diagnostics"
      call:  "./scripts/Run-Diag.ps1"
    - label: "Back"
      exit:  true
```

A node cannot have both `children:` and `import:`.

---

## Before Hooks

Gates that run before a leaf executes or a branch renders. Must return `$true` to proceed, `$false` to abort silently, or throw to abort with a message.

```yaml
# Shorthand -- single hook, no params
before: "Assert-ApiSession"

# Single hook with params
before:
  hook:   "Assert-ApiSession"
  params:
    role:   "admin"
    tenant: "{{environment}}"

# Multiple hooks -- run in order, first failure stops the chain
before:
  - hook: "Assert-ApiSession"
    params:
      role: "admin"
  - hook: "Assert-NetworkAccess"
    params:
      target: "prod-cluster"
```

- Defined on a **branch node** -- inherited by every descendant node
- Defined on a **leaf node** -- runs before that node's `call`
- Inherited hooks run first (outermost to innermost), then node-level hooks
- Hook names must be plain PS function names -- no path chars, no extension

---

## Confirm Prompt

```yaml
- label:   "Delete All Logs"
  confirm: true
  call:    "./scripts/Remove-Logs.ps1"
```

Presents a Y/N prompt before executing. Hooks run before the confirm prompt.

---

## Background (async) Items

```yaml
- label:  "Rebuild Search Index"
  async:  true
  call:   "./scripts/Rebuild-Index.ps1"
  params:
    Full: true
```

With `async: true` the call runs in the background and the menu is ready again straight away. When the item is selected:

1. Before hooks run, then the confirm prompt if `confirm: true` is set.
2. Every parameter the call needs is collected first, in the menu. Values from `params` are checked the same way PowerShell checks them when it runs the call, with the same error messages, so a wrong value is reported now instead of failing in the background. Anything mandatory that `params` does not supply is asked for; passwords are masked. **Ctrl+C or Esc at a prompt cancels**: nothing starts, and you are back in the menu.
3. The call starts as a background thread job.

### Questions a job asks while it runs

A background job can still ask for input. When the script or function calls `Read-Host`, `Get-Credential` or `pause`, asks **"Are you sure?"** (a command with `ConfirmImpact = 'High'`, `Remove-Item` on a folder that still has files in it), or calls a command without one of its mandatory parameters, **the job pauses and the menu asks you**. Your answer goes back to the job, which carries on in the background.

- **Right after starting**, while the "Started" screen is up, a question is asked there at once. So a script that begins with `Read-Host` feels the same as in the foreground: answer, and it runs on in the background.
- **Later**, the menu footer shows `! 1 background job is waiting for input - press [J] to answer`, and the job shows as **Waiting for input** on the jobs screen. Select it and press Enter to answer.
- **Any number of questions** work, in any order: a script that asks again after a value it did not accept is simply asked again. Each question shows the job's latest output above it, so a message such as "Can't reach web01, try again" is right there.
- Answers work as in the console: passwords and `-AsSecureString` are masked, typed values are converted to the type asked for (and asked again if they cannot be), arrays are asked one element at a time until an empty line, `!?` shows a parameter's help message, and confirmations show their choices with the default (`[Y] Yes  [A] Yes to All  [N] No  [L] No to All  [?] Help`). Suspend is not offered: a background job cannot open a nested prompt.
- **Esc** leaves the question for later; the job stays paused. **S** on the jobs screen stops a paused job right away.
- `Confirm: false` under `params` still runs a command without its "Are you sure?" question.

Nobody can answer once the menu has closed. A job that is waiting when the menu closes, or that asks a question afterwards (after **Leave them running**), ends with an error saying so; it never carries on with an empty answer. The quit screen points this out before you leave jobs waiting. Opening the menu again with `Start-Menu` lets jobs that are still running ask again.

Code that reads keys from the console itself (`[Console]::ReadKey()`, `[Console]::ReadLine()`, `[Console]::Read()`, `$Host.UI.RawUI.ReadKey()`) cannot be passed to the menu, and would compete with the menu for the keyboard. An item whose own script or function does this is refused before it starts, with the line it found; use `Read-Host` instead, or run the item in the foreground. Commands it calls from other files are not checked. Windows such as `Out-GridView` are not supported in background jobs.

### Jobs screen

Press **J** in the menu to open the jobs screen. It lists the jobs started from the menu, newest first, with their state and run time, and refreshes while any are running. When there are more jobs than fit in the window, the list scrolls with the selection and shows how many more are above or below.

States are colored so they can be told apart at a glance:

| State | Color | Meaning |
|---|---|---|
| Queued | gray | Waiting for a free slot (see below) |
| Running | yellow | Running now |
| Waiting for input | cyan | Paused until you answer its question (select it and press Enter) |
| Stopping | dark yellow | Asked to stop; stops as soon as the current command lets it |
| Completed | green | Finished |
| Stopped | dark yellow | Stopped with `S` or when quitting |
| Failed, Completed (errors) | red | Ended with an error, or finished but wrote errors |

The time shown is how long the job has been running (or, while queued, how long it has been waiting). A running job that uses `Write-Progress` shows its latest progress under the list when it is selected, for example `Progress of #12: Processing safes: safe 12 of 40 35%`. Progress bars are not drawn over the menu.

Verbose and debug messages show only when the job writes them, as in the foreground: add `Verbose: true` under `params` to turn on `-Verbose` for an item whose script or function supports it.

At most 5 background jobs run at the same time (the thread job default). Jobs started beyond that show as **Queued** and start on their own as earlier ones finish, so starting many jobs cannot overload the machine.

| Key | Action |
|---|---|
| `Up` / `Down` | Select a job |
| `Enter` | Show the job's output, messages, warnings and errors, in the order the job wrote them. While the job runs, new lines are added as they come; any key returns. For a job waiting for input, ask its question. |
| `S` | Stop the selected job. The menu does not wait: the job shows **Stopping** until it has stopped. A job inside a command that cannot be interrupted (a long web request, for example) stops when that command returns. |
| `C` | Clear finished jobs from the list |
| `Esc` / `J` | Back to the menu |

The J key is only bound when the menu has async items, so menus without them keep J free for item hotkeys. To use another key, add `Jobs` to `-KeyBindings`, for example `Jobs = 'K'`.

Bound keys (J for Jobs, Q for Quit, H for Home, B for Back, and any you set with `-KeyBindings`) are checked before item hotkeys. If an item's `hotkey` is one of them, `Start-Menu` warns, naming the item, and repeats the warning after the menu closes; change the hotkey or move the action to another key.

### Quitting with jobs still running

Quitting (the Quit key or an `exit` item) while jobs are running asks what to do:

- **Wait** for them to finish, then quit. Questions the jobs ask meanwhile are asked as they come.
- **Stop** them and quit.
- **Leave** them running and quit. They keep running in the same PowerShell session; use `Get-Job` and `Receive-Job` to see them. Closing that session stops them. A job that needs an answer after this ends with an error, as nobody can answer it.
- **Esc** goes back to the menu.

If the menu ends any other way (Ctrl+C, or an error) while jobs are running, a note after it closes says how many are still running and where to find them.

### Requirements and limits

- **Nothing to install.** PowerShell 7 has thread jobs built in. On Windows PowerShell 5.1, PSYamlTUI uses the ThreadJob module if it is installed, and otherwise loads its own bundled copy (Microsoft.PowerShell.ThreadJob 2.2.0) when a menu with async items opens (`Start-Menu -Verbose` says so). Before that, `Get-Command Start-ThreadJob` and `Get-Module -ListAvailable ThreadJob` find nothing; that is expected, not a missing dependency.
- **Questions** are asked by the menu (see above). With an old ThreadJob module (before 2.0) installed on Windows PowerShell 5.1, jobs cannot pass questions on and a question fails in the job; the bundled copy, or any newer ThreadJob, supports it.
- **Functions** from modules work as usual: the job imports the module. A function defined only in your session (for example in a hooks file) is copied into the job, but other functions it calls are not. Put such functions in a module or call a script file instead.
- **Parameter types that cannot be typed at a prompt**, such as a mandatory `[switch]`, `[scriptblock]`, or hashtable, must be set under `params`.
- **Dynamic parameters** (parameters a command adds depending on other values, such as `-File` for a disk path in `Get-ChildItem`) come from the values under `params`, exactly as in PowerShell. A value typed at a prompt does not add more.
- `-Timer` does not apply to async items; the jobs screen shows how long each job ran.
- Script paths follow the same root-jail rules as other items.

### What background jobs share

Each job runs separately from the menu, with its own variables, functions, and modules, so a job cannot change the menu or another job's variables. Some things are shared by the whole PowerShell session, though:

- **Modules are loaded again in each job.** Installed modules load on their own when a command is called (`Get-ADUser` loads ActiveDirectory). Modules imported in the menu by path, a specific version imported in the menu, `$PSDefaultParameterValues`, profile settings and session variables are not there: list such modules in `-JobSession` Modules, or set things up in Import (next section).
- **Sign-ins are not shared on their own.** A sign-in made in the menu's session, by the launcher or a before hook (for example `New-PASSession`, or a token an API module keeps), is not in the job: the job loads fresh copies of modules. Hand it over with `Start-Menu -JobSession` (next section), or sign in inside the script itself.
- **Environment variables are shared.** A job that sets `$env:NAME` changes it for the menu and every other job too. Avoid changing environment variables in jobs, or use plain variables instead.
- **Files are shared.** Two jobs (or a job and a foreground item) writing the same file at the same time can clash. Give each job its own output file.
- **The console is shared.** Normal output and `Write-Host` are captured for the jobs screen, but a script that writes straight to the console (for example `[Console]::Write`) or clears it would draw over the menu.
- **Finished jobs keep their output** in memory until they are cleared with **C** on the jobs screen or the PowerShell session closes.

### Sign-ins and sessions (`-JobSession`)

Many API modules keep their sign-in inside the module: psPAS stores the session from `New-PASSession` there, and every other psPAS command uses it. A background job starts with a fresh copy of the module, so without help every call in the job fails as signed out.

`Start-Menu -JobSession` hands the session over. It works with any module that can read out its session and put one back:

```powershell
New-PASSession -Credential $cred -BaseURI 'https://pvwa.example.com'

Start-Menu -Path .\menu.yaml -JobSession @{
    # Imported in each job first. A module loaded in the menu comes from the same file (same version).
    Modules = 'psPAS'
    # Runs in the menu each time a background job starts. What it returns goes to Import.
    Export = { Get-PASSession }
    # Runs inside the job, after the item's own module is loaded and before the item runs.
    Import = { param($State) Use-PASSession -Session $State }
}
```

- **Modules** is optional: module names or paths to import in each job before Import runs. A module loaded in the menu is imported from the file it was loaded from, so the job gets the same version; an installed module that is not loaded is imported by name. A path can be the `.psd1` or `.psm1` file or the module's folder, also a versioned one (`...\psPAS\7.0.242`). Each entry is checked when the menu starts. If one cannot be imported in a job, the job fails with "Job session module import failed", naming it.
- **Export** is optional. It runs in the menu at the moment each job starts (after any parameter prompts), so a session that was refreshed after launch is the one the job gets. If it throws, the job is not started and the menu says why. If it returns nothing (nobody signed in) and Import then fails, the error says so.
- **Import** runs inside every background job before the item, whether the item is a script or a function. It needs Modules or Import, or both. It is re-created inside the job from its text, so it cannot use the launcher's variables. Pass what it needs through Export; Export can return several things at once, for example `@{ PAS = Get-PASSession; Token = $apiToken }`.
- **If Import fails** (an error, even one that would normally only be written), the job fails with "Job session import failed" and the item does not run.
- A module that is not on the module path: list its path in Modules, or return its path from Export (`(Get-Module MyApi).Path`, the module file, not `ModuleBase`, which is a folder) and `Import-Module` it in Import. The advanced example launcher uses Modules.
- Import can also set what the job should have from the menu's session, for example `$global:PSDefaultParameterValues['Get-ADUser:Server'] = 'dc01'`.
- **Check it before starting a job:** `Test-MenuFile -Path .\menu.yaml -JobSession $jobSession` (after signing in, as the launcher does) runs Export once and Modules and Import in one test background job, and reports what fails.

Keep in mind:

- The job gets the session **as it was when the job started**. If the session expires while a long job runs, the job fails as it would in the foreground. For psPAS, `(Get-PASSession).Refresh()` resets the idle timer.
- **Jobs running at the same time share one session** object. That is normally fine for REST sessions such as psPAS's, but a module that does not allow it needs a session per job.
- A module that keeps its sign-in for the **whole process** rather than inside the module needs no handoff: the job is in the same process.

---

## Security Rules

Enforced when the menu loads:

- `import:` paths must be relative -- absolute paths are rejected
- `call:` values containing `|`, `;`, `&`, `>` are rejected
- Hook names must not contain path separators or file extensions
- `params` values must be strings, bools, or numbers -- no nested objects
- `hotkey` must be a single character

Enforced when an item runs:

- `call:` script paths must stay inside the root menu directory, unless the menu is launched with `Start-Menu -AllowExternalScripts`. See `Docs/root-jail-security.md`

---

## Full Example

```yaml
menu:
  title: "{{appName}} Admin"
  items:

    - label:       "Cloud Accounts"
      description: "Manage cloud account provisioning"
      before:
        hook:   "Assert-ApiSession"
        params:
          tenant: "{{environment}}"
      children:

        - label:       "Create Account"
          hotkey:      "C"
          description: "Provision a new cloud2 account"
          details:     "Creates a new account in the {{environment}} tenant. Requires the ApiSession hook to have run successfully."
          call:        '{{scriptsPath}}/New-Account.ps1'
          params:
            type:  "cloud2"
            env:   "{{environment}}"

        - label:   "Delete Account"
          hotkey:  "D"
          confirm: true
          before:
            hook:   "Assert-ApiSession"
            params:
              role: "admin"
          call:    '{{scriptsPath}}/Remove-Account.ps1'

    - label:  "Reports"
      import: "./menus/reports.yaml"

    - label: "Exit"
      exit:  true
```

# PSYamlTUI Examples

This folder contains simple, intermediate, and advanced launch examples.

## Run The Launchers

- .\Docs\Examples\MenuLaunchers\Simple-Example.ps1
- .\Docs\Examples\MenuLaunchers\Intermediate-Example.ps1
- .\Docs\Examples\MenuLaunchers\Advanced-Example.ps1

## Visual Theme Profiles

Each launcher now uses a different theme profile for a clear visual identity:

- Simple: clean blue/cyan style for quick read-only actions
- Intermediate: amber/green operations style with stronger status contrast
- Advanced: deeper green/yellow style for power-user flows and hook demos

Theme files:

- Docs/Examples/Fixtures/themes/simple.theme.yaml
- Docs/Examples/Fixtures/themes/intermediate.theme.yaml
- Docs/Examples/Fixtures/themes/advanced.theme.yaml

Each launcher now passes its theme file directly through `-ThemePath`.

## Background (async) Items Demo

The advanced example has an **Async Examples** menu (hotkey A) whose items are marked
`async: true`. Each one collects its parameters in the menu, then runs as a background
thread job while the menu stays usable. Press **J** to open the jobs screen.

Try:
- Slow count: starts at once; open the jobs screen (J) to watch it run and see its output (Enter).
- Greet someone: Name is not in the YAML, so it is asked for. Press Ctrl+C or Esc at the prompt to cancel: nothing starts.
- Use a password: a masked prompt for a SecureString parameter.
- Deployment plan in the background: the before hook and the confirm prompt run first.
- Session function: a function defined by Register-ExampleHooks.ps1 runs inside the job.
- Bad value in the YAML: refuses to start and shows PowerShell's own error.
- Job that fails: shows as Failed on the jobs screen, with its error.
- Asks questions while it runs: the script calls Read-Host. The first question is asked on the Started screen; give a name that does not start with "web" and it is asked again, with the script's message above it. The second question comes a few seconds later: the footer says a job is waiting, and J then Enter answers it.
- Asks "Are you sure?" while it runs: the confirmation is asked by the menu, with Yes/No choices; "Same command with Confirm: false" does not ask.
- Jobs screen colors: Queued gray, Running yellow, Waiting for input cyan, Completed green, errors red. Press S on a running job: it shows Stopping, then Stopped.
- Signed-in API call: the launcher signs in to a stand-in API module (Modules/ExampleApi) before the menu starts, the way New-PASSession does, and hands the session to the job with `Start-Menu -JobSession`. "Script that uses the API session" does the same from a script.
- Start Slow count six times in a row: 5 run at once, the sixth shows as Queued and starts when one finishes.
- Quit (X) while a job is still running: choose to wait, stop it, leave it running, or go back.

Works on PowerShell 7 and Windows PowerShell 5.1 with nothing to install: on 5.1 the
module loads its bundled copy of ThreadJob when it is not already installed.

Related files:
- Docs/Examples/Fixtures/menus/advanced.async.menu.yaml
- Docs/Examples/Modules/ExampleApi/ExampleApi.psm1 and Docs/Examples/MenuLaunchers/Advanced-Example.ps1 (-JobSession)
- Docs/menu-yaml-reference.md (Background (async) Items)

## Advanced Hook Behavior Demo

Note on script paths in advanced fixtures:
- The module enforces a root-jail for script execution by default.
- Advanced menu script calls use ./scripts under Fixtures/menus.
- This keeps all advanced call targets inside the root menu directory.

The advanced menu includes an intentional blocked action to demonstrate before hook behavior.

It also includes an auth recovery action to demonstrate hook-driven remediation that can
return true and allow execution to continue.

Auth recovery path in menu:
- Platform Operations
- Auth Recovery Demo - Hook resolves to true

What to expect for auth recovery:
- The before hook Test-ExampleAuthRecovery starts with IsAuthenticated set to false.
- The hook prompts for credentials.
- If a non-empty password is entered, the hook returns true.
- The target action executes after the hook returns true.
- If credential input is cancelled or empty, the hook returns false and action is blocked.

Path in menu:
- Platform Operations
- Blocked Demo - Hook returns false

What to expect:
- The before hook Test-ExampleBlockedAction returns false.
- The target call does not run.
- No exception is shown.
- Control returns to the menu normally.

Related files:
- Docs/Examples/Fixtures/menus/advanced.operations.menu.yaml
- Docs/Examples/Scripts/Register-ExampleHooks.ps1

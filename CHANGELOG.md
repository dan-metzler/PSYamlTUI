# Changelog

Changes that users of PSYamlTUI will notice, newest first. Versions follow [semantic versioning](https://semver.org/). Releases before 1.6.0 are listed on the [GitHub releases page](https://github.com/dan-metzler/PSYamlTUI/releases).

## 1.10.1

### Changed

- `Test-MenuFile` reports a script outside the menu folder with its full path and says to pass `-AllowExternalScripts` to `Test-MenuFile` when the launcher passes it to `Start-Menu` (it named only `Start-Menu`, so the error looked wrong when the menu ran fine). The docs say to pass `Test-MenuFile` the same parameters as the launcher.

## 1.10.0

### Added

- **`-JobSession` Modules:** `Modules = 'psPAS'` imports modules in each background job before Import runs. A module loaded in the menu is imported from the same file, so the job gets the same version; a module folder, also a versioned one (`...\psPAS\7.0.242`), works too. Entries are checked when the menu opens.
- **`Test-MenuFile -JobSession`** tries the handoff without opening the menu: Export runs once, and Modules and Import run in one test background job. Problems that showed only when a job started are found in advance.
- **Job output in order, updated live.** The output view shows output, messages, warnings, verbose and error lines in the order the job wrote them (before, grouped by kind), and adds new lines while the job runs.
- **Progress on the jobs screen.** The selected job's latest `Write-Progress` shows under the jobs list, for example `Progress of #12: Processing safes: safe 12 of 40 35%`.

### Fixed

- A job's progress bar could stay drawn over the menu on Windows PowerShell 5.1 after its output was viewed. Job output is now read without replaying it on the console.
- Jobs that finished but wrote errors now show **Completed (errors)**; the check looked in the wrong place.
- When Import fails because `Import-Module` was given a module folder, or because Export returned nothing (nobody signed in), the error says so.
- On Windows PowerShell 5.1, the bundled ThreadJob is loaded when a menu with async items opens, not when the first job starts (`Start-Menu -Verbose` says so), and the docs explain why `Start-ThreadJob` is not found before that.

## 1.9.1

### Added

- The AI guide is installed with the module as a help topic: `Get-Help about_PSYamlTUI` shows it offline, matching the installed version.

### Changed

- `llms.txt` links to the raw files on GitHub, so tools that fetch them get the plain text instead of a web page.

## 1.9.0

### Added

- **`Test-MenuFile`** checks a menu file and the files it imports without opening the menu, and lists every problem it finds. Errors: the file does not load, a script is missing or outside the menu folder, a `params` key is not a parameter of the script, function or hook, an `async` item reads the console directly, invalid `-KeyBindings`. Warnings: unknown keys (a typo such as `asynch` was ignored without a word before), functions or hooks not loaded in the session, two items with the same hotkey, hotkeys hidden by a bound key. `-Quiet` returns only `$true` or `$false`, for build and CI steps.
- **Docs for AI assistants:** [Docs/ai-guide.md](Docs/ai-guide.md) (everything needed to write menus and launchers, in one file), [llms.txt](llms.txt) (an index of the docs), and [AGENTS.md](AGENTS.md) (for agents working on the module's code).

### Fixed

- The editor hint for `async` in `menu.schema.json` no longer says Windows PowerShell 5.1 needs the ThreadJob module installed (it is bundled), and mentions that jobs can ask questions.
- The README parameter table now lists `-IndexNavigation`.

## 1.8.0

### Added

- **`Start-Menu -JobSession`** hands a sign-in session from the menu to background (`async: true`) jobs. Modules such as psPAS keep the session from `New-PASSession` inside the module, and a background job starts with a fresh copy of the module, so every call in the job failed as signed out. `-JobSession @{ Export = { Get-PASSession }; Import = { param($State) Use-PASSession -Session $State } }` reads the session in the menu as each job starts and puts it back inside the job before the item runs. It works for any module that can read out and restore its session. If Import fails, the job fails with "Job session import failed" and the item does not run. See [Sign-ins and sessions](Docs/menu-yaml-reference.md#sign-ins-and-sessions--jobsession).
- **Background jobs can ask questions.** When a background item calls `Read-Host`, `Get-Credential` or `pause`, asks "Are you sure?", or calls a command without one of its mandatory parameters, the job pauses and the menu asks the user; the job then carries on with the answer. A question is asked straight away while the "Started" screen is up; later ones show as **Waiting for input** (cyan) on the jobs screen and in a menu footer notice (`! 1 background job is waiting for input - press [J] to answer`). Any number of questions work, so a script that asks again after a value it did not accept is simply asked again, with its latest output shown above the question. Answers work as on the console: masked passwords, typed values converted to the type asked for, arrays one item at a time, `!?` for help, and confirmation choices with their default. Esc leaves a question for later; S on the jobs screen stops a paused job at once. While quitting with **Wait**, questions are asked as they come.
- Examples: a stand-in API module (`Docs/Examples/Modules/ExampleApi`) used with `-JobSession` by the advanced launcher, and an async item that asks questions while it runs.

### Changed

- Async items whose command asks "Are you sure?" (`ConfirmImpact = 'High'`, or `Confirm: true`) are **no longer refused**: the question is asked in the menu when the job gets there. `Confirm: false` under `params` still runs without asking.
- An async item whose own script or function reads keys from the console directly (`[Console]::ReadKey()`, `[Console]::ReadLine()`, `[Console]::Read()`, `$Host.UI.RawUI.ReadKey()`) is refused before it starts, naming the line. Such code cannot be passed to the menu and would compete with it for the keyboard; use `Read-Host`.
- A job that is waiting for an answer when the menu closes, or that asks after the menu has closed (after **Leave them running**), ends with an error saying nobody could answer. Before, `Read-Host` in a background job wrote an error and the script carried on with an empty value. The quit screen and the exit notice point this out.

### Notes

- After updating in a PowerShell session that had an older version loaded, start a new session: compiled helper types cannot be replaced in a running session.
- With an old ThreadJob module (before 2.0) installed on Windows PowerShell 5.1, jobs cannot pass questions on and run as in 1.7.0. The bundled ThreadJob, used when none is installed, supports it.

## 1.7.0

### Added

- **Background items:** `async: true` runs an item's call as a thread job. Hooks and `confirm` run first and the call's parameters are collected in the menu (checked the way PowerShell checks them; missing mandatory ones are asked for, Ctrl+C or Esc cancels), then the menu is usable again at once.
- **Jobs screen** (J, bound only when the menu has async items): jobs newest first with colored states (Queued, Running, Stopping, Completed, Stopped, Failed), run time, output view, S to stop without freezing the menu, C to clear finished jobs, and scrolling for long lists.
- **Quitting with jobs running** asks whether to wait, stop them, leave them running, or go back. A note after the menu closes says how many jobs are still running.
- **Microsoft.PowerShell.ThreadJob 2.2.0 is bundled** for Windows PowerShell 5.1 and loaded only when no ThreadJob module is installed. PowerShell 7 uses its built-in thread jobs.
- `Start-Menu` warns about item hotkeys that a bound key hides (for example an item with hotkey Q), naming the item, and repeats the warning after the menu closes.

## 1.6.0

### Added

- **`Start-Menu -AllowExternalScripts`** lets `call` run scripts outside the root menu folder, for menus you trust. It is a launcher parameter, not a YAML key, so a menu file cannot turn off its own root-jail. See [Allowing external scripts](Docs/root-jail-security.md#allowing-external-scripts).

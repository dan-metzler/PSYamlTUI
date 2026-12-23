function Start-Menu {
    <#
    .SYNOPSIS
        Launches a YAML-driven terminal UI menu from a menu.yaml file.
    .DESCRIPTION
        The only exported function in PSYamlTUI. Loads and validates the menu tree from
        the specified YAML file, detects terminal capabilities, and starts the interactive
        navigation loop. Navigation is fully recursive — each submenu level is a function
        call, so going Back simply returns from that call.
    .PARAMETER Path
        Path to the root menu.yaml file. Defaults to 'menu.yaml' in the current directory.
    .PARAMETER VarsPath
        Optional path to a vars.yaml file. Must have a top-level 'vars' map. Any
        {{key}} tokens in the YAML are replaced with matching values before parsing.
        Defaults to vars.yaml in the same directory as menu.yaml if that file exists.
    .PARAMETER Context
        Optional hashtable of runtime values merged over vars.yaml. Context wins on
        any key conflict. Use for values only known at launch time: current user,
        session tokens, live environment variable values.
    .PARAMETER Theme
        Optional theme override hashtable. Any omitted keys fall back to the built-in
        default theme values.
    .PARAMETER ThemePath
        Optional path to a YAML or JSON theme file. The file may be a flat mapping of
        theme keys or contain a top-level 'theme' map.
    .EXAMPLE
        Start-Menu
        # Looks for ./menu.yaml in the current directory, auto-discovers ./vars.yaml
    .PARAMETER StatusData
        Optional hashtable of label/value pairs shown in a status bar above the footer.
        Useful for displaying session context such as connected user, environment name, or
        API state. Values are display-only and never executed or parsed.
    .PARAMETER Timer
        When set, a stopwatch runs for each action executed and the elapsed time is
        displayed in a bordered box after the action completes.
    .PARAMETER KeyBindings
        Keys for the menu actions: Up, Down, Select, Back, Quit, Home and Jobs. Jobs
        opens the background jobs screen; when the menu has 'async: true' items and
        no Jobs key is given, it defaults to J.
    .PARAMETER AllowExternalScripts
        Allows menu items to run scripts located outside the root menu directory, using
        absolute paths or paths such as '../other/Do-Thing.ps1'. Off by default. Only use
        this with menu and vars files you trust. Submenu 'import' paths are not affected
        and must still stay inside the root menu directory.
    .PARAMETER JobSession
        Carries a sign-in session (or other state) from the menu into each background
        ('async: true') job. A background job starts with fresh copies of modules, so
        a session made in the menu's PowerShell session (New-PASSession, a token kept
        by an API module, ...) is not there unless it is handed over. A hashtable:
          Modules Optional module names or paths to import in each job before
                  Import runs. A module loaded in the menu is imported from the same
                  file, so the job gets the same version. Checked when the menu starts.
          Export  Optional scriptblock, run in the menu each time a job starts. What
                  it returns is passed to Import.
          Import  Scriptblock run inside the job, after the call's own module and
                  Modules are loaded and before the call, given Export's result as
                  its first argument. It is re-created inside the job from its text,
                  so it cannot use the launcher's variables: pass what it needs via
                  Export.
        Modules or Import is needed. If a module or Import fails, the job fails with
        a message saying so. Test-MenuFile -JobSession tries the handoff in advance.
    .EXAMPLE
        Start-Menu -Path 'C:\MyApp\menu.yaml' -VarsPath 'C:\MyApp\vars.yaml'
    .EXAMPLE
        Start-Menu -VarsPath .\production.vars.yaml -Context @{ currentUser = $env:USERNAME }
    .EXAMPLE
        Start-Menu -Path .\menu.yaml -ThemePath .\theme.yaml
    .EXAMPLE
        Start-Menu -Path .\menu.yaml -AllowExternalScripts
        # Menu items may call scripts in any folder
    .EXAMPLE
        New-PASSession -Credential $cred -BaseURI https://pvwa.example.com
        Start-Menu -Path .\menu.yaml -JobSession @{
            Modules = 'psPAS'
            Export = { Get-PASSession }
            Import = { param($State) Use-PASSession -Session $State }
        }
        # Background items use the psPAS session made before the menu started
    #>
    [CmdletBinding(DefaultParameterSetName = 'ThemeHashtable')]
    param(
        [Parameter()]
        [string]$Path = '.\menu.yaml',

        [Parameter()]
        [string]$VarsPath,

        # Runtime key/value pairs merged over vars.yaml for {{key}} token substitution.
        # Context wins on any key conflict. Use for values only known at launch time:
        # current username, session tokens, live environment variable values.
        [Parameter()]
        [hashtable]$Context,

        # Key bindings hashtable. Keys are action names; values are either a
        # [System.ConsoleKey] enum for special keys, a single-char [string] for
        # letter keys, or an array of either to allow multiple triggers per action.
        # Actions: Up, Down, Select, Back, Quit, Home, Jobs (Jobs defaults to 'J'
        # when the menu has 'async: true' items)
        [Parameter()]
        # Default: Up/Down arrows, Enter, Esc or B for Back, Q, H (Get-DefaultKeyBinding).
        [hashtable]$KeyBindings = (Get-DefaultKeyBinding),

        # Border style for the menu frame. Single, Double, Rounded, Heavy, or ASCII.
        # Falls back to ASCII automatically on terminals that do not support Unicode.
        [Parameter()]
        [ValidateSet('Single', 'Double', 'Rounded', 'Heavy', 'ASCII')]
        [string]$BorderStyle = 'Single',

        # Color theme hashtable. Any key omitted falls back to the Default theme.
        # Valid keys: Border, Title, Breadcrumb, ItemDefault, ItemSelected,
        # ItemHotkey, ItemDescription, StatusLabel, StatusValue, FooterText.
        # All values must be ConsoleColor names (e.g. 'Cyan') or '' for terminal default.
        # Pass $null or omit entirely to use the Default theme.
        [Parameter(ParameterSetName = 'ThemeHashtable')]
        [hashtable]$Theme,

        # Path to a YAML or JSON theme file. The file may be a flat mapping of theme
        # keys or contain a top-level 'theme' mapping. Internally loaded and merged
        # over the built-in defaults.
        [Parameter(ParameterSetName = 'ThemeFile')]
        [string]$ThemePath,

        # Optional key/value pairs displayed in a status bar above the footer.
        # Evaluated once at Start-Menu call time; values are never executed or parsed.
        [Parameter()]
        [hashtable]$StatusData,

        # When set, a stopwatch runs for each action and the elapsed time is
        # displayed after the action completes.
        [switch]$Timer,

        # When set, menu items are prefixed with a 1-based number and the user
        # navigates by typing the item number instead of using arrow keys.
        # Designed for high-latency environments (VDI, remote sessions) where
        # minimising re-renders per navigation action improves UX.
        # Back, Quit, and Home keys remain active. Up/Down/Select are no-ops.
        [switch]$IndexNavigation,

        # When set, script calls may resolve outside the root menu directory.
        # Deliberately a launcher parameter and not a YAML key, so a menu file
        # cannot turn off its own root-jail.
        [switch]$AllowExternalScripts,

        # Hands a session from the menu to each background job: @{ Export = {...}; Import = {...} }.
        [hashtable]$JobSession
    )

    # -- Validate key bindings --------------------------------------------------
    try { Assert-KeyBindings -Bindings $KeyBindings }
    catch { throw $_ }

    # -- Validate and keep the job session handoff (used by async items) --------
    Assert-JobSession -JobSession $JobSession
    # A module name or path that cannot work is reported now, not when a job starts.
    if ($null -ne $JobSession -and $JobSession.ContainsKey('Modules')) {
        $null = Resolve-JobSessionModule -Modules @($JobSession['Modules'])
    }
    $script:YamlTUI_JobSession = $JobSession

    # Build the dispatch table once per Start-Menu session. Show-MenuFrame
    # recursion will reuse it instead of rebuilding at every menu level.
    $script:YamlTUI_KeyDispatch       = Build-KeyDispatch -Bindings $KeyBindings
    $script:YamlTUI_KeyDispatchSource = $KeyBindings

    # -- Resolve path using PS location, not .NET working dir (they can differ) --
    $resolvedPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    if (-not (Test-Path -LiteralPath $resolvedPath)) {
        throw "menu.yaml not found at: $resolvedPath"
    }

    # -- Terminal detection (once per Start-Menu call) -------------------------
    # Cached in module scope so Show-MenuFrame sub-calls reuse the same profile
    $script:YamlTUI_TermProfile = Get-TerminalProfile
    $script:YamlTUI_CharSet = Get-CharacterSet -TerminalProfile $script:YamlTUI_TermProfile -Style $BorderStyle
    if (-not [string]::IsNullOrWhiteSpace($ThemePath)) {
        $resolvedThemePath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ThemePath)
        $script:YamlTUI_Theme = Get-ColorTheme -ThemePath $resolvedThemePath
    }
    else {
        $script:YamlTUI_Theme = Get-ColorTheme -Theme $Theme
    }

    # Pre-compute ANSI escape codes for all theme colors once per session.
    # Build-AnsiFrame and Write-AnsiNavUpdate read from this cache instead of
    # calling Get-AnsiCode (switch lookup) on every keystroke.
    $_esc = [char]27
    $script:YamlTUI_AnsiCodes = @{
        Border          = Get-AnsiCode -Color $script:YamlTUI_Theme.Border          -Esc $_esc
        Title           = Get-AnsiCode -Color $script:YamlTUI_Theme.Title           -Esc $_esc -Bold
        Breadcrumb      = Get-AnsiCode -Color $script:YamlTUI_Theme.Breadcrumb      -Esc $_esc
        ItemDefault     = Get-AnsiCode -Color $script:YamlTUI_Theme.ItemDefault     -Esc $_esc
        ItemSelected    = Get-AnsiCode -Color $script:YamlTUI_Theme.ItemSelected    -Esc $_esc -Bold
        ItemHotkey      = Get-AnsiCode -Color $script:YamlTUI_Theme.ItemHotkey      -Esc $_esc
        ItemDescription = Get-AnsiCode -Color $script:YamlTUI_Theme.ItemDescription -Esc $_esc
        StatusLabel     = Get-AnsiCode -Color $script:YamlTUI_Theme.StatusLabel     -Esc $_esc
        StatusValue     = Get-AnsiCode -Color $script:YamlTUI_Theme.StatusValue     -Esc $_esc
        FooterText      = Get-AnsiCode -Color $script:YamlTUI_Theme.FooterText      -Esc $_esc
        Reset           = "${_esc}[0m"
    }

    # -- Navigation signal flags ------------------------------------------------
    # These propagate Quit and Home events up through the recursion tree
    $script:YamlTUI_Quit = $false
    $script:YamlTUI_Home = $false
    $script:YamlTUI_ImportCache = @{}

    # -- Parse and validate the menu tree --------------------------------------
    try {
        $readParams = @{ Path = $resolvedPath }
        # Resolve VarsPath: explicit parameter takes priority; otherwise auto-discover
        # vars.yaml sitting next to menu.yaml (the common case requires no parameter).
        if (-not [string]::IsNullOrWhiteSpace($VarsPath)) {
            $readParams['VarsPath'] = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($VarsPath)
        }
        else {
            $autoVars = [System.IO.Path]::Combine(
                [System.IO.Path]::GetDirectoryName($resolvedPath), 'vars.yaml'
            )
            if (Test-Path -LiteralPath $autoVars) {
                $readParams['VarsPath'] = $autoVars
            }
        }
        if ($null -ne $Context) {
            $readParams['Context'] = $Context
        }
        $menuData = Read-MenuFile @readParams
    }
    catch {
        Write-Host "Failed to load menu [$($resolvedPath)]: $_" -ForegroundColor Red
        return
    }

    # -- Background jobs ('async: true' items) ---------------------------------
    # The Jobs key (default J) opens the jobs screen. It is bound only when the menu
    # has async items, so menus without them keep J free for item hotkeys.
    # Setup warnings are written now and repeated after the menu closes: the
    # menu clears the screen (scrollback included) as soon as it starts.
    $setupWarnings = [System.Collections.Generic.List[string]]::new()
    $jobsWarning = $null
    $withJobs = Add-AsyncJobsBinding -KeyBindings $KeyBindings -Items @($menuData.Items) -WarningVariable jobsWarning
    foreach ($w in @($jobsWarning)) { if ($null -ne $w) { $setupWarnings.Add([string]$w.Message) } }
    if (-not [object]::ReferenceEquals($withJobs, $KeyBindings)) {
        $KeyBindings = $withJobs
        $script:YamlTUI_KeyDispatch       = Build-KeyDispatch -Bindings $KeyBindings
        $script:YamlTUI_KeyDispatchSource = $KeyBindings
    }
    $script:YamlTUI_JobsLeftRunning = 0
    # Load thread jobs now (on Windows PowerShell 5.1 without an installed ThreadJob
    # module, the bundled copy), so Start-ThreadJob is there before the first job.
    if (Test-MenuHasAsync -Items @($menuData.Items)) {
        try { Assert-ThreadJobAvailable }
        catch {
            $message = "PSYamlTUI: $($_.Exception.Message)"
            Write-Warning $message
            $setupWarnings.Add($message)
        }
    }

    # Bound keys win over item hotkeys, so say so rather than leave a dead hotkey.
    foreach ($conflict in @(Get-HotkeyBindingConflict -Items @($menuData.Items) -Bindings $KeyBindings)) {
        $message = "PSYamlTUI: item '{0}' has hotkey '{1}', but {1} is bound to {2}, so the hotkey does nothing. Choose another hotkey, or move {2} to another key with -KeyBindings." -f $conflict.Label, $conflict.Hotkey, $conflict.Action
        Write-Warning $message
        $setupWarnings.Add($message)
    }

    # -- Hide cursor for the duration of the menu interaction ------------------
    # Saved so it can be restored exactly as it was, even on early exit or error.
    # Wrapped in try/catch because [Console]::CursorVisible throws on some
    # non-Windows pseudo-TTYs that do not support the property.
    $cursorWasVisible = $true
    try { $cursorWasVisible = [Console]::CursorVisible } catch {}
    try { [Console]::CursorVisible = $false } catch {}

    # Jobs from an earlier run in this session can ask their questions here again.
    Set-AsyncJobPromptAttached -Attached $true

    $closedNormally = $false
    try {
        # -- Start the interactive loop -----------------------------------------
        Show-MenuFrame -MenuData $menuData `
            -RootDir ([System.IO.Path]::GetDirectoryName($resolvedPath)) `
            -TermProfile $script:YamlTUI_TermProfile `
            -Chars $script:YamlTUI_CharSet `
            -Breadcrumb @() `
            -KeyBindings $KeyBindings `
            -StatusData $StatusData `
            -Theme $script:YamlTUI_Theme `
            -Timer:$Timer `
            -IndexNavigation:$IndexNavigation `
            -AllowExternalScripts:$AllowExternalScripts `
            -IsRoot

        $closedNormally = $true

        # Clear screen on clean exit
        [Console]::Clear()
    }
    finally {
        # Always restore cursor -- user typed input will re-enable it anyway,
        # but restoring explicitly keeps the terminal clean for any follow-up commands.
        try { [Console]::CursorVisible = $cursorWasVisible } catch {}

        # Also runs when the menu is ended by Ctrl+C or an error, so jobs still
        # running are never left without a word.
        # Nobody can answer a job's question once the menu is closed: a job waiting
        # for input, or asking later, ends with an error that says so.
        $waitingAtClose = Get-AsyncWaitingCount
        Set-AsyncJobPromptAttached -Attached $false

        $notice = [System.Collections.Generic.List[string]]::new()
        $runningCount = if ($closedNormally) { $script:YamlTUI_JobsLeftRunning } else { @(Get-AsyncMenuJob -Running).Count }
        if ($runningCount -gt 0) {
            $notice.Add("PSYamlTUI: $runningCount background job(s) from the menu are still running in this PowerShell session.")
            $notice.Add('See them with Get-Job, and their output with Receive-Job. Closing this session stops them.')
        }
        if ($waitingAtClose -gt 0) {
            $notice.Add("PSYamlTUI: $waitingAtClose background job(s) were waiting for input and end with an error, as the menu is closed.")
        }
        foreach ($w in $setupWarnings) { $notice.Add("WARNING: $w") }
        if ($notice.Count -gt 0) { Write-MenuExitNotice -Lines $notice.ToArray() }
    }
}


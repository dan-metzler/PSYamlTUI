function Test-MenuFile {
    <#
    .SYNOPSIS
        Checks a menu file without opening the menu, and lists every problem found.
    .DESCRIPTION
        Loads the menu exactly as Start-Menu does (vars.yaml next to the menu is used
        automatically, imports are followed, {{tokens}} are replaced) and then checks
        what Start-Menu would otherwise only find when an item is selected. Nothing is
        run: scripts, functions and hooks are only looked up.

        Errors (the menu or an item will not work):
          - the file cannot be loaded: YAML syntax, missing 'menu' or 'items', a bad
            hotkey, a 'call' with | ; & or >, an import outside the menu folder ...
          - a script path that does not exist, or resolves outside the menu folder
            (unless -AllowExternalScripts)
          - a 'params' key the called script, function or hook does not have
          - an 'async: true' item whose own code reads the console directly
          - -KeyBindings that Start-Menu would reject
          - with -JobSession: a value Start-Menu would reject, a Modules entry that
            cannot be found, an Export that fails, or an Import that fails in a
            test background job

        Warnings (worth a look):
          - a key that PSYamlTUI does not know (a typo such as 'asynch' is
            otherwise ignored without a word)
          - a function or hook that is not loaded in this session (load it before
            calling Start-Menu, as the launcher does)
          - two items at the same level with the same hotkey (only one can work)
          - an item hotkey that is also a bound key (Q, H, B, J ...), so it does nothing

          - with -JobSession: Export returned nothing, so jobs would get no session

        Run it in the same session, after the same Import-Module and dot-sourcing
        as the launcher, so functions and hooks can be found, and pass the same
        -VarsPath, -Context, -KeyBindings, -AllowExternalScripts and -JobSession
        as the launcher passes to Start-Menu.

        With -JobSession, Export is run once here and its result is passed to Import
        in one test background job, as when an item starts: this checks the handoff
        before anyone starts a job. Sign in first, as the launcher does.
    .PARAMETER Path
        Path to the root menu file. Defaults to 'menu.yaml' in the current directory.
    .PARAMETER VarsPath
        Optional vars.yaml path, as for Start-Menu. When omitted, vars.yaml next to
        the menu file is used if it exists.
    .PARAMETER Context
        Optional runtime values for {{tokens}}, as for Start-Menu.
    .PARAMETER KeyBindings
        The key bindings the launcher passes to Start-Menu, to check them and to find
        hotkeys they hide. Defaults to Start-Menu's defaults.
    .PARAMETER AllowExternalScripts
        Same as on Start-Menu: script paths outside the menu folder are allowed.
        Pass it when the launcher passes it to Start-Menu; without it, such scripts
        are reported as errors.
    .PARAMETER JobSession
        The -JobSession value the launcher passes to Start-Menu. Export runs once
        here, and Modules and Import run once in a test background job.
    .PARAMETER Quiet
        Return only $true (no errors) or $false.
    .OUTPUTS
        An object with Path, IsValid (no errors), ItemCount, Errors, Warnings and
        Issues (every problem, each with Severity, Item and Message). With -Quiet,
        a boolean.
    .EXAMPLE
        Test-MenuFile -Path .\menu.yaml

        Lists the problems in menu.yaml and its imports.
    .EXAMPLE
        if (-not (Test-MenuFile -Path .\menu.yaml -Quiet)) { throw 'menu.yaml has errors' }

        Fails a build or CI run when the menu has errors.
    .EXAMPLE
        (Test-MenuFile -Path .\menu.yaml).Issues | Format-Table Severity, Item, Message -Wrap

        Shows every problem in a table.
    .EXAMPLE
        New-PASSession -Credential $cred -BaseURI $pvwa
        Test-MenuFile -Path .\menu.yaml -JobSession @{ Modules = 'psPAS'; Export = { Get-PASSession }; Import = { param($S) Use-PASSession -Session $S } }

        Also checks that background jobs can get the sign-in session.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Position = 0)]
        [string]$Path = '.\menu.yaml',

        [Parameter()]
        [string]$VarsPath,

        [Parameter()]
        [hashtable]$Context,

        [Parameter()]
        [hashtable]$KeyBindings = (Get-DefaultKeyBinding),

        [switch]$AllowExternalScripts,

        [Parameter()]
        [hashtable]$JobSession,

        [switch]$Quiet
    )

    $issues = [System.Collections.Generic.List[object]]::new()
    $addIssue = {
        param([string]$Severity, [string]$Item, [string]$Message)
        $issues.Add([PSCustomObject]@{
                PSTypeName = 'PSYamlTUI.MenuIssue'
                Severity   = $Severity
                Item       = $Item
                Message    = $Message
            })
    }

    $resolvedPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    $itemCount = 0
    $menuData = $null

    # -- Load, as Start-Menu does ----------------------------------------------
    $savedCache = $script:YamlTUI_ImportCache
    $script:YamlTUI_ImportCache = @{}
    try {
        if (-not (Test-Path -LiteralPath $resolvedPath -PathType Leaf)) {
            throw "Menu file not found: $resolvedPath"
        }
        $readParams = @{ Path = $resolvedPath }
        if (-not [string]::IsNullOrWhiteSpace($VarsPath)) {
            $readParams['VarsPath'] = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($VarsPath)
        }
        else {
            $autoVars = [System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($resolvedPath), 'vars.yaml')
            if (Test-Path -LiteralPath $autoVars) { $readParams['VarsPath'] = $autoVars }
        }
        if ($null -ne $Context) { $readParams['Context'] = $Context }
        $menuData = Read-MenuFile @readParams
    }
    catch {
        & $addIssue 'Error' '' $_.Exception.Message
    }
    finally {
        $script:YamlTUI_ImportCache = $savedCache
    }

    try {
        Assert-KeyBindings -Bindings $KeyBindings
    }
    catch {
        & $addIssue 'Error' '' "-KeyBindings: $($_.Exception.Message)"
    }

    if ($null -ne $menuData) {
        $rootDir = [System.IO.Path]::GetDirectoryName([System.IO.Path]::GetFullPath($resolvedPath))

        # -- Keys PSYamlTUI does not know ---------------------------------------
        foreach ($unknown in @(Get-MenuFileUnknownKey -Path $resolvedPath -RootDir $rootDir)) {
            & $addIssue 'Warning' $unknown.Item $unknown.Message
        }

        # -- Every item ----------------------------------------------------------
        $checkParams = {
            param([System.Management.Automation.CommandInfo]$Command, $Params, [string]$Where, [string]$What)
            if ($null -eq $Params -or $Params.Count -eq 0) { return }
            if (Test-RequiredParamDynamic -Command $Command) { return }
            foreach ($key in $Params.Keys) {
                try {
                    $name = Resolve-RequiredParamName -Command $Command -Key ([string]$key)
                    if ($null -eq $name) {
                        & $addIssue 'Error' $Where "params: '$key' is not a parameter of $What."
                    }
                }
                catch {
                    & $addIssue 'Error' $Where "params: $($_.Exception.Message)"
                }
            }
        }

        $stack = [System.Collections.Generic.Stack[object]]::new()
        $stack.Push([PSCustomObject]@{ Items = @($menuData.Items); Trail = '' })
        while ($stack.Count -gt 0) {
            $level = $stack.Pop()
            $hotkeys = @{}
            foreach ($node in $level.Items) {
                if ($null -eq $node) { continue }
                $itemCount++
                $where = if ($level.Trail) { "$($level.Trail) > $($node.Label)" } else { [string]$node.Label }

                if (-not [string]::IsNullOrEmpty($node.Hotkey)) {
                    $hk = $node.Hotkey.ToUpperInvariant()
                    if ($hotkeys.ContainsKey($hk)) {
                        & $addIssue 'Warning' $where "hotkey '$($node.Hotkey)' is also used by '$($hotkeys[$hk])' at the same level; only one of them can work."
                    }
                    else { $hotkeys[$hk] = $node.Label }
                }

                foreach ($hook in @($node.Before)) {
                    if ($null -eq $hook) { continue }
                    $hookCmd = Get-Command -Name $hook.Hook -CommandType Function -ErrorAction SilentlyContinue | Select-Object -First 1
                    if ($null -eq $hookCmd) {
                        & $addIssue 'Warning' $where "before hook '$($hook.Hook)' is not loaded in this session. Define it before calling Start-Menu."
                    }
                    else {
                        & $checkParams $hookCmd $hook.Params $where "hook '$($hook.Hook)'"
                    }
                }

                if ($node.NodeType -eq 'BRANCH') {
                    $stack.Push([PSCustomObject]@{ Items = @($node.Children); Trail = $where })
                    continue
                }
                if ($node.NodeType -ne 'SCRIPT' -and $node.NodeType -ne 'FUNCTION') { continue }

                $command = $null
                if ($node.NodeType -eq 'SCRIPT') {
                    try {
                        $resolved = Resolve-AsyncMenuTarget -Node $node -RootDir $rootDir -AllowExternalScripts:$AllowExternalScripts
                        $command = Get-Command -Name $resolved.Target -ErrorAction Stop
                    }
                    catch {
                        $message = $_.Exception.Message
                        if (-not $AllowExternalScripts -and $message -like 'Security: script path*') {
                            # Start-Menu's message names Start-Menu; here the switch is missing on Test-MenuFile.
                            $outside = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($rootDir, $node.Call))
                            $message = "Security: script path '$($node.Call)' resolves outside the menu folder ($outside). Start-Menu refuses it unless the launcher passes -AllowExternalScripts. If your launcher does, pass -AllowExternalScripts to Test-MenuFile too."
                        }
                        & $addIssue 'Error' $where $message
                        continue
                    }
                    $scriptPath = $resolved.Target
                }
                else {
                    $command = Get-Command -Name $node.Call -CommandType Function, Cmdlet -ErrorAction SilentlyContinue | Select-Object -First 1
                    if ($null -eq $command) {
                        & $addIssue 'Warning' $where "function '$($node.Call)' is not loaded in this session. Load it (Import-Module or dot-source) before calling Start-Menu."
                        continue
                    }
                }

                & $checkParams $command $node.Params $where "'$($node.Call)'"

                if ($node.Async) {
                    $read = if ($node.NodeType -eq 'SCRIPT') { Get-AsyncConsoleRead -Path $scriptPath } else { Get-AsyncConsoleRead -Command $command }
                    if ($null -ne $read) {
                        & $addIssue 'Error' $where "async item reads keys from the console directly ($($read.Text) on line $($read.Line)), which a background job cannot do. Use Read-Host, or remove 'async: true'."
                    }
                }
            }
        }

        # -- Hotkeys hidden by bound keys -----------------------------------------
        try {
            $bindings = $KeyBindings
            if (-not $bindings.ContainsKey('Jobs') -and (Test-MenuHasAsync -Items @($menuData.Items))) {
                $bindings = $bindings.Clone()
                $bindings['Jobs'] = 'J'
            }
            foreach ($conflict in @(Get-HotkeyBindingConflict -Items @($menuData.Items) -Bindings $bindings)) {
                & $addIssue 'Warning' $conflict.Label ("hotkey '{0}' is bound to {1}, so the hotkey does nothing. Choose another hotkey, or move {1} with -KeyBindings." -f $conflict.Hotkey, $conflict.Action)
            }
        }
        catch {
            Write-Verbose "Hotkey check skipped: $($_.Exception.Message)"
        }
    }

    # -- -JobSession: the handoff to background jobs ------------------------------
    if ($null -ne $JobSession) {
        foreach ($problem in @(Test-JobSessionHandoff -JobSession $JobSession)) {
            & $addIssue $problem.Severity '' $problem.Message
        }
    }

    $errors = @($issues | Where-Object { $_.Severity -eq 'Error' })
    $warnings = @($issues | Where-Object { $_.Severity -eq 'Warning' })
    if ($Quiet) { return ($errors.Count -eq 0) }

    [PSCustomObject]@{
        PSTypeName = 'PSYamlTUI.MenuTestResult'
        Path       = $resolvedPath
        IsValid    = ($errors.Count -eq 0)
        ItemCount  = $itemCount
        Errors     = [string[]]@($errors | ForEach-Object { if ($_.Item) { "$($_.Item): $($_.Message)" } else { $_.Message } })
        Warnings   = [string[]]@($warnings | ForEach-Object { if ($_.Item) { "$($_.Item): $($_.Message)" } else { $_.Message } })
        Issues     = $issues.ToArray()
    }
}

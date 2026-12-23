# Menu screens for items marked 'async: true': starting one, the jobs screen,
# one job's output, and the question asked on Quit while jobs are still running.

function Write-AsyncLine {
    # Write-Host with an optional theme color. Theme colors may be '' (terminal
    # default), which Write-Host would reject as a color name.
    param(
        [string]$Text = '',
        [string]$Color,
        [switch]$NoNewline
    )
    $hostArgs = @{ Object = $Text; NoNewline = $NoNewline }
    if (-not [string]::IsNullOrEmpty($Color)) { $hostArgs['ForegroundColor'] = $Color }
    Write-Host @hostArgs
}

function Write-MenuExitNotice {
    # Yellow lines printed as the menu closes. Writes to the console directly:
    # after Ctrl+C the pipeline is stopping and Write-Host would be refused.
    param([string[]]$Lines)
    $previous = $null
    try { $previous = [Console]::ForegroundColor; [Console]::ForegroundColor = [ConsoleColor]::Yellow } catch {}
    try {
        foreach ($line in $Lines) { [Console]::WriteLine($line) }
    }
    finally {
        if ($null -ne $previous) { try { [Console]::ForegroundColor = $previous } catch {} }
    }
}

function Format-AsyncElapsed {
    param([timespan]$Elapsed)
    return ('{0:00}:{1:00}:{2:00}' -f [Math]::Floor($Elapsed.TotalHours), $Elapsed.Minutes, $Elapsed.Seconds)
}

function Get-AsyncWindowHeight {
    # Console rows, or 25 where the host cannot say (redirected output, some hosts).
    $height = 0
    try { $height = [Console]::WindowHeight } catch {}
    if ($height -le 0) { $height = 25 }
    return $height
}

function Get-AsyncWindowWidth {
    # Console columns, or 80 where the host cannot say.
    $width = 0
    try { $width = [Console]::WindowWidth } catch {}
    if ($width -le 0) { $width = 80 }
    return $width
}

function Format-AsyncProgressText {
    # A job's progress text cut to fit Width, or empty.
    param([string]$Text, [int]$Width)
    if ([string]::IsNullOrEmpty($Text) -or $Width -lt 8) { return '' }
    if ($Text.Length -le $Width) { return $Text }
    return $Text.Substring(0, $Width - 3) + '...'
}

function Get-AsyncStateColor {
    # Color for a job state on the jobs screen.
    param([string]$State)
    switch ($State) {
        'Queued' { return 'DarkGray' }
        'Running' { return 'Yellow' }
        'Waiting for input' { return 'Cyan' }
        'Stopping' { return 'DarkYellow' }
        'Completed' { return 'Green' }
        'Stopped' { return 'DarkYellow' }
        'Failed' { return 'Red' }
        'Completed (errors)' { return 'Red' }
    }
    return ''
}

function Get-AsyncListTop {
    <#
    .SYNOPSIS
        First row to show so the selected row stays inside a window of Rows rows.
    #>
    param(
        [int]$Count,
        [int]$Selected,
        [int]$Rows,
        [int]$Top
    )
    if ($Rows -lt 1 -or $Count -le $Rows) { return 0 }
    if ($Selected -lt $Top) { $Top = $Selected }
    if ($Selected -ge $Top + $Rows) { $Top = $Selected - $Rows + 1 }
    return [Math]::Max(0, [Math]::Min($Top, $Count - $Rows))
}

function Get-AsyncKeyLabel {
    # Display label for the first key bound to an action, e.g. 'J' or 'Esc'.
    param(
        [hashtable]$Bindings,
        [string]$Action,
        [string]$Default
    )
    if ($null -eq $Bindings -or -not $Bindings.ContainsKey($Action)) { return $Default }
    $first = @($Bindings[$Action])[0]
    if ($first -is [System.ConsoleKey]) {
        if ($first -eq [System.ConsoleKey]::Escape) { return 'Esc' }
        if ($first -eq [System.ConsoleKey]::Enter) { return 'Enter' }
        return "$first"
    }
    return ([string]$first).ToUpperInvariant()
}

function Test-AsyncJobsActive {
    # True when a job started from the menu is running and can ask questions.
    foreach ($entry in (Get-AsyncJobRegistry).ToArray()) {
        if ($null -ne $entry.JobHost -and [string]$entry.Job.State -in @('NotStarted', 'Running')) { return $true }
    }
    return $false
}

function Get-AsyncWaitingNotice {
    # The menu footer while background jobs wait for input.
    param(
        [int]$Count,
        [string]$JobsKey
    )
    $what = if ($Count -eq 1) { '1 background job is waiting for input' } else { "$Count background jobs are waiting for input" }
    if ([string]::IsNullOrEmpty($JobsKey)) { return "! $what (bind a Jobs key with -KeyBindings to answer)" }
    return "! $what - press [$JobsKey] to answer"
}

function Test-MenuHasAsync {
    <#
    .SYNOPSIS
        True when any item in the menu tree (imports included) is marked async.
    #>
    param([object[]]$Items)
    foreach ($item in $Items) {
        if ($null -eq $item) { continue }
        if ($item.Async -eq $true) { return $true }
        if ($null -ne $item.Children -and (Test-MenuHasAsync -Items @($item.Children))) { return $true }
    }
    return $false
}

function Add-AsyncJobsBinding {
    <#
    .SYNOPSIS
        Returns the key bindings with Jobs = 'J' added when the menu needs it.
    .DESCRIPTION
        The jobs screen key is bound only when the menu has async items, so menus
        without them keep J free for item hotkeys. A Jobs entry the caller already
        gave is kept. When J is taken by another action, a warning explains how to
        choose a key and the bindings are returned unchanged. The caller's hashtable
        is never modified: a changed copy is returned instead.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [hashtable]$KeyBindings,

        [object[]]$Items
    )
    if ($KeyBindings.ContainsKey('Jobs')) { return $KeyBindings }
    if (-not (Test-MenuHasAsync -Items $Items)) { return $KeyBindings }

    $withJobs = $KeyBindings.Clone()
    $withJobs['Jobs'] = 'J'
    try {
        Assert-KeyBindings -Bindings $withJobs
    }
    catch {
        Write-Warning "PSYamlTUI: J is already bound to another action, so the jobs screen has no key. Add a Jobs entry to -KeyBindings to choose one."
        return $KeyBindings
    }
    return $withJobs
}

function Invoke-AsyncMenuSelection {
    <#
    .SYNOPSIS
        Starts an async menu item: collects its parameters, then starts its job.
    .DESCRIPTION
        Runs after the item's before hooks and confirm prompt. The item's own
        parameters are collected here, in the foreground, by Get-RequiredParams --
        prompting for anything the YAML did not supply. Ctrl+C or Esc at a prompt
        cancels and returns to the menu at once. Any other problem (a bad value, a
        missing script, code that reads the console directly, thread jobs
        unavailable) is shown before anything starts.

        Once the job runs, this screen stays until a key is pressed, and any
        question the job asks meanwhile (Read-Host at the top of a script, say) is
        asked right here. Questions asked later are answered from the jobs screen.
    .OUTPUTS
        The new job's registry entry, or $null when nothing was started.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Node,

        [Parameter(Mandatory)]
        [string]$RootDir,

        [switch]$AllowExternalScripts,

        [Parameter(Mandatory)]
        [hashtable]$Theme,

        [Parameter(Mandatory)]
        [hashtable]$Chars,

        [PSCustomObject]$TermProfile,

        [string]$JobsKey = 'J',

        # Start-Menu -JobSession (see Assert-JobSession). Read from module scope by default.
        [hashtable]$JobSession = $script:YamlTUI_JobSession
    )

    Clear-ConsoleSafe -TermProfile $TermProfile -Full
    $banner = @{ Title = 'Start in background'; Text = "$($Node.Label)"; TextColor = $Theme.Title; BorderColor = $Theme.Border; Chars = $Chars }
    if (-not [string]::IsNullOrEmpty($Node.Details)) { $banner['Details'] = $Node.Details }
    Write-BorderedText @banner
    Write-Host ''

    $entry = $null
    $failure = $null
    try { [Console]::CursorVisible = $true } catch {}
    try {
        Assert-ThreadJobAvailable
        $resolved = Resolve-AsyncMenuTarget -Node $Node -RootDir $RootDir -AllowExternalScripts:$AllowExternalScripts
        $preSupplied = @{}
        if ($null -ne $Node.Params) {
            foreach ($k in $Node.Params.Keys) { $preSupplied[[string]$k] = $Node.Params[$k] }
        }
        $consoleRead = if ($Node.NodeType -eq 'SCRIPT') { Get-AsyncConsoleRead -Path $resolved.Target } else { Get-AsyncConsoleRead -Command $resolved.Command }
        if ($null -ne $consoleRead) {
            $where = "line $($consoleRead.Line)"
            if (-not [string]::IsNullOrEmpty($consoleRead.File)) { $where += " of $($consoleRead.File)" }
            throw ("'{0}' reads keys from the console directly ({1} on {2}), which a background job cannot do. " +
                "Use Read-Host instead (the menu asks the job's questions for it), or remove 'async: true' to run it in the foreground.") -f $Node.Label, $consoleRead.Text, $where
        }
        $splat = Get-RequiredParams -Name $resolved.Target -PreSupplied $preSupplied

        # Read the session now, after any prompts, so the job gets the current one.
        $startArgs = @{ Node = $Node; RootDir = $RootDir; Splat = $splat; AllowExternalScripts = $AllowExternalScripts }
        if ($null -ne $JobSession -and $JobSession.ContainsKey('Modules')) {
            $startArgs['SessionModules'] = @(Resolve-JobSessionModule -Modules @($JobSession['Modules']))
        }
        if ($null -ne $JobSession -and $JobSession['Import'] -is [scriptblock]) {
            $startArgs['SessionImport'] = $JobSession['Import'].ToString()
            if ($JobSession['Export'] -is [scriptblock]) {
                try {
                    $startArgs['SessionState'] = & $JobSession['Export']
                }
                catch {
                    throw "Could not read the session to pass to the job (Start-Menu -JobSession Export): $($_.Exception.Message)"
                }
                if ($null -eq $startArgs['SessionState']) { $startArgs['SessionExportEmpty'] = $true }
            }
        }
        $entry = Start-AsyncMenuAction @startArgs
    }
    catch [System.OperationCanceledException] {
        # Cancelled at a prompt: straight back to the menu, nothing started.
        return $null
    }
    catch {
        $failure = $_.Exception.Message
    }
    finally {
        try { [Console]::CursorVisible = $false } catch {}
    }

    Write-Host ''
    if ($null -ne $failure) {
        Write-AsyncLine -Text "  Not started: $failure" -Color 'Red'
        Write-Host ''
        Write-AsyncLine -Text '  Press any key to return to menu...' -Color $Theme.FooterText
        try { while ([Console]::KeyAvailable) { $null = [Console]::ReadKey($true) } } catch {}
        $null = Read-ConsoleKey
        return $null
    }

    # A job that has not started after a moment is waiting for a free slot:
    # thread jobs run a few at a time (5 by default) and the rest queue.
    for ($wait = 0; $wait -lt 4 -and [string]$entry.Job.State -eq 'NotStarted' -and -not (Test-AsyncEntryWaiting -Entry $entry); $wait++) {
        Start-Sleep -Milliseconds 50
    }
    if ([string]$entry.Job.State -eq 'NotStarted') {
        Write-AsyncLine -Text "  Queued as job #$($entry.Job.Id): background jobs run 5 at a time, so it starts when one finishes." -Color $Theme.Title
    }
    else {
        Write-AsyncLine -Text "  Started in the background as job #$($entry.Job.Id)." -Color $Theme.Title
    }
    Write-AsyncLine -Text "  Press [$JobsKey] in the menu to follow it and see its output." -Color $Theme.ItemDescription
    Write-Host ''
    Write-AsyncLine -Text '  Press any key to return to menu...' -Color $Theme.FooterText
    try { while ([Console]::KeyAvailable) { $null = [Console]::ReadKey($true) } } catch {}

    # Wait for a key, asking any question the job asks meanwhile.
    while ($true) {
        if (Test-AsyncEntryWaiting -Entry $entry) {
            $answer = Invoke-AsyncJobQuestion -Id $entry.Job.Id -Theme $Theme -Chars $Chars -TermProfile $TermProfile
            if ($answer -eq 'Later') { return $entry }
            Clear-ConsoleSafe -TermProfile $TermProfile -Full
            Write-BorderedText -Title 'Running in background' -Text "$($Node.Label)" -TextColor $Theme.Title -BorderColor $Theme.Border -Chars $Chars
            Write-Host ''
            $note = if ([string]$entry.Job.State -in @('NotStarted', 'Running')) { "  Job #$($entry.Job.Id) carries on in the background with your answer." } else { "  Job #$($entry.Job.Id) has finished." }
            Write-AsyncLine -Text $note -Color $Theme.Title
            Write-AsyncLine -Text "  Press [$JobsKey] in the menu to follow it and see its output." -Color $Theme.ItemDescription
            Write-Host ''
            Write-AsyncLine -Text '  Press any key to return to menu...' -Color $Theme.FooterText
            continue
        }
        $key = Read-ConsoleKey -NonBlocking
        if ($null -ne $key) { break }
        Start-Sleep -Milliseconds 50
    }
    return $entry
}

function Test-AsyncEntryWaiting {
    # True when the registry entry's job is waiting for an answer.
    param([object]$Entry)
    return ($null -ne $Entry -and $null -ne $Entry.JobHost -and $null -ne $Entry.JobHost.JobUI.Pending -and -not $Entry.StopRequested)
}

function Show-AsyncJobOutput {
    <#
    .SYNOPSIS
        Shows one job's output, messages and errors; any key returns.
    .DESCRIPTION
        Lines are shown in the order the job wrote them (grouped by stream when the
        job has no stream log; see Receive-AsyncMenuJob). While the job runs, new
        lines are added as they come, checked every RefreshMs, until it finishes or
        a key is pressed.
    .PARAMETER RefreshMs
        How often to look for new output while the job runs.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [int]$Id,

        [Parameter(Mandatory)]
        [hashtable]$Theme,

        [Parameter(Mandatory)]
        [hashtable]$Chars,

        [PSCustomObject]$TermProfile,

        [int]$RefreshMs = 500
    )

    $info = Get-AsyncMenuJob | Where-Object { $_.Id -eq $Id } | Select-Object -First 1
    if ($null -eq $info) { return }
    $ordered = Test-AsyncJobOrdered -Id $Id
    $wasRunning = $info.IsRunning

    # Header and every line so far. Returns how many records were shown.
    $drawAll = {
        Clear-ConsoleSafe -TermProfile $TermProfile -Full
        Write-BorderedText -Title "Job #$Id" -Text $info.Label -Details "$($info.State), $(Format-AsyncElapsed -Elapsed $info.Elapsed)" `
            -TextColor $Theme.Title -BorderColor $Theme.Border -Chars $Chars
        Write-Host ''
        if ($info.IsRunning) {
            Write-AsyncLine -Text '  New output is added as the job writes it. Press any key to return to the jobs list.' -Color $Theme.ItemDescription
            Write-Host ''
        }
        $all = @(Receive-AsyncMenuJob -Id $Id)
        if ($all.Count -eq 0 -and -not $info.IsRunning) {
            Write-AsyncLine -Text '  (no output)' -Color $Theme.ItemDescription
        }
        foreach ($l in @(ConvertTo-AsyncOutputLine -Records $all)) { Write-AsyncLine -Text $l.Text -Color $l.Color }
        $all.Count
    }

    $shown = [int](@(& $drawAll) | Select-Object -Last 1)
    $waitingNoticeShown = $false
    $lastCheck = [datetime]::Now
    while ($info.IsRunning) {
        $key = Read-ConsoleKey -NonBlocking
        if ($null -ne $key) { return }
        Start-Sleep -Milliseconds 50
        if (([datetime]::Now - $lastCheck).TotalMilliseconds -lt $RefreshMs) { continue }
        $lastCheck = [datetime]::Now

        $info = Get-AsyncMenuJob | Where-Object { $_.Id -eq $Id } | Select-Object -First 1
        if ($null -eq $info) { return }
        if ($ordered) {
            $new = @(Receive-AsyncMenuJob -Id $Id -Skip $shown)
            foreach ($l in @(ConvertTo-AsyncOutputLine -Records $new)) { Write-AsyncLine -Text $l.Text -Color $l.Color }
            $shown += $new.Count
        }
        elseif (@(Receive-AsyncMenuJob -Id $Id).Count -ne $shown) {
            # Grouped by stream: a new line can belong anywhere, so draw it all again.
            $shown = [int](@(& $drawAll) | Select-Object -Last 1)
        }
        if ($null -ne $info.Prompt -and -not $waitingNoticeShown) {
            Write-Host ''
            Write-AsyncLine -Text '  The job is waiting for input: return to the jobs list to answer it.' -Color 'Cyan'
            $waitingNoticeShown = $true
        }
    }

    Write-Host ''
    if ($wasRunning) {
        $state = if ($info.HasErrors -and $info.State -eq 'Completed') { 'Completed (errors)' } else { $info.State }
        Write-AsyncLine -Text "  Job finished: $state, $(Format-AsyncElapsed -Elapsed $info.Elapsed)." -Color (Get-AsyncStateColor -State $state)
        Write-Host ''
    }
    Write-AsyncLine -Text '  Press any key to return to the jobs list...' -Color $Theme.FooterText
    $null = Read-ConsoleKey
}

function Show-AsyncJobScreen {
    <#
    .SYNOPSIS
        Lists the jobs started from the menu, newest first, and acts on them.
    .DESCRIPTION
        Up/Down select a job, Select (Enter) shows its output -- or, for a job
        waiting for input, asks its question -- S stops it, C clears finished
        jobs, and Back, Jobs or Quit return to the menu. The list redraws
        every second while a job is running, so states and times stay current.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Theme,

        [Parameter(Mandatory)]
        [hashtable]$Chars,

        [PSCustomObject]$TermProfile,

        [hashtable]$KeyBindings
    )

    $dispatch = if ($null -ne $KeyBindings) { Build-KeyDispatch -Bindings $KeyBindings } else { @{ ByEnum = @{}; ByChar = @{} } }
    $selectKey = Get-AsyncKeyLabel -Bindings $KeyBindings -Action 'Select' -Default 'Enter'
    $backKey = Get-AsyncKeyLabel -Bindings $KeyBindings -Action 'Back' -Default 'Esc'

    $selected = 0
    $top = 0
    $redraw = $true
    $lastDraw = [datetime]::MinValue
    $lastStates = ''

    while ($true) {
        $jobs = @(Get-AsyncMenuJob)
        [array]::Reverse($jobs)
        if ($selected -ge $jobs.Count) { $selected = [Math]::Max(0, $jobs.Count - 1) }
        $anyRunning = $null -ne ($jobs | Where-Object { $_.IsRunning } | Select-Object -First 1)
        # Redraw at once when any job changes state. Otherwise the last job to
        # finish would stay 'Running' on screen: the timed redraw below stops as
        # soon as nothing is running.
        $states = ($jobs | ForEach-Object { "$($_.Id)=$($_.State)/$($_.HasErrors)/$($_.Progress)" }) -join ';'
        if ($states -ne $lastStates) { $redraw = $true }

        if ($redraw -or ($anyRunning -and ([datetime]::Now - $lastDraw).TotalMilliseconds -ge 1000)) {
            Clear-ConsoleSafe -TermProfile $TermProfile -Full
            $runningCount = @($jobs | Where-Object { $_.IsRunning }).Count
            $waitingCount = @($jobs | Where-Object { $null -ne $_.Prompt }).Count
            $summary = "$runningCount running, $($jobs.Count - $runningCount) finished"
            if ($waitingCount -gt 0) { $summary += ", $waitingCount waiting for input" }
            Write-BorderedText -Title 'Background jobs' -Text $summary `
                -TextColor $Theme.Title -BorderColor $Theme.Border -Chars $Chars
            Write-Host ''
            if ($jobs.Count -eq 0) {
                Write-AsyncLine -Text '  No background jobs yet.' -Color $Theme.ItemDescription
            }
            # Show only the rows that fit (header 4 lines, footer 2, a spare line),
            # following the selection, so the header never scrolls away.
            # One line fewer when the "waiting for input" hint is shown, and one for
            # the selected job's progress.
            $reserved = if ($waitingCount -gt 0) { 9 } else { 8 }
            $width = Get-AsyncWindowWidth
            $fit = [Math]::Max(3, (Get-AsyncWindowHeight) - $reserved)
            $rows = if ($jobs.Count -gt $fit) { [Math]::Max(1, $fit - 2) } else { $jobs.Count }
            $top = Get-AsyncListTop -Count $jobs.Count -Selected $selected -Rows $rows -Top $top
            $last = [Math]::Min($jobs.Count, $top + $rows) - 1
            if ($jobs.Count -gt $rows) {
                $above = if ($top -gt 0) { "  ... $top more above" } else { '' }
                Write-AsyncLine -Text $above -Color $Theme.ItemDescription
            }
            for ($i = $top; $i -le $last; $i++) {
                $j = $jobs[$i]
                $marker = if ($i -eq $selected) { $Chars.Selected } else { ' ' }
                $label = if ($j.Label.Length -gt 40) { $j.Label.Substring(0, 37) + '...' } else { $j.Label }
                $state = if ($j.HasErrors -and -not $j.IsRunning -and $j.State -eq 'Completed') { 'Completed (errors)' } else { $j.State }
                $rowColor = if ($i -eq $selected) { $Theme.ItemSelected } else { $Theme.ItemDefault }
                Write-AsyncLine -Text (' {0} #{1,-4} {2,-40}  ' -f $marker, $j.Id, $label) -Color $rowColor -NoNewline
                Write-AsyncLine -Text ('{0,-18}' -f $state) -Color (Get-AsyncStateColor -State $state) -NoNewline
                Write-AsyncLine -Text (' ' + (Format-AsyncElapsed -Elapsed $j.Elapsed)) -Color $rowColor
            }
            if ($jobs.Count -gt $rows) {
                $below = $jobs.Count - 1 - $last
                $belowText = if ($below -gt 0) { "  ... $below more below" } else { '' }
                Write-AsyncLine -Text $belowText -Color $Theme.ItemDescription
            }
            # The selected job's progress (its latest Write-Progress), on its own line.
            $selectedProgress = ''
            if ($jobs.Count -gt 0) { $selectedProgress = Format-AsyncProgressText -Text ([string]$jobs[$selected].Progress) -Width ($width - 22) }
            if ($selectedProgress -ne '') {
                Write-AsyncLine -Text ("  Progress of #{0}: {1}" -f $jobs[$selected].Id, $selectedProgress) -Color $Theme.ItemDescription
            }
            else {
                Write-Host ''
            }
            if ($waitingCount -gt 0) {
                Write-AsyncLine -Text "  A job waiting for input is paused: select it and press [$selectKey] to answer." -Color 'Cyan'
            }
            Write-AsyncLine -Text "  [Up/Dn] Select  [$selectKey] Output / answer  [S] Stop  [C] Clear finished  [$backKey] Back" -Color $Theme.FooterText
            $redraw = $false
            $lastDraw = [datetime]::Now
            $lastStates = $states
        }

        $key = Read-ConsoleKey -NonBlocking
        if ($null -eq $key) {
            Start-Sleep -Milliseconds 50
            continue
        }

        $action = $dispatch.ByEnum[$key.Key]
        if ($null -eq $action -and $key.KeyChar -ne [char]0) {
            $action = $dispatch.ByChar[[char]::ToUpperInvariant($key.KeyChar)]
        }
        if ($null -eq $action) {
            if ($key.Key -eq [System.ConsoleKey]::UpArrow) { $action = 'Up' }
            elseif ($key.Key -eq [System.ConsoleKey]::DownArrow) { $action = 'Down' }
            elseif ($key.Key -eq [System.ConsoleKey]::Enter) { $action = 'Select' }
            elseif ($key.Key -eq [System.ConsoleKey]::Escape) { $action = 'Back' }
            elseif ([string]$key.KeyChar -ieq 's') { $action = '_Stop' }
            elseif ([string]$key.KeyChar -ieq 'c') { $action = '_Clear' }
        }

        switch ($action) {
            'Up' { if ($jobs.Count -gt 0) { $selected = ($selected - 1 + $jobs.Count) % $jobs.Count } }
            'Down' { if ($jobs.Count -gt 0) { $selected = ($selected + 1) % $jobs.Count } }
            'Select' {
                if ($jobs.Count -gt 0) {
                    $answered = 'None'
                    if ($null -ne $jobs[$selected].Prompt) {
                        $answered = Invoke-AsyncJobQuestion -Id $jobs[$selected].Id -Theme $Theme -Chars $Chars -TermProfile $TermProfile
                    }
                    if ($answered -eq 'None') {
                        Show-AsyncJobOutput -Id $jobs[$selected].Id -Theme $Theme -Chars $Chars -TermProfile $TermProfile
                    }
                }
            }
            '_Stop' { if ($jobs.Count -gt 0) { Stop-AsyncMenuJob -Id $jobs[$selected].Id } }
            '_Clear' { Remove-AsyncMenuJob }
            { $_ -in @('Back', 'Jobs', 'Quit', 'Home') } { return }
        }
        $redraw = $true
    }
}

function Confirm-AsyncMenuQuit {
    <#
    .SYNOPSIS
        Asks what to do with running jobs before the menu quits.
    .DESCRIPTION
        Returns $true to quit, $false to stay in the menu. With no running jobs it
        returns $true without asking. Otherwise the user chooses: wait for the jobs
        to finish, stop them, leave them running in this PowerShell session, or go
        back to the menu. While waiting, questions the jobs ask are asked as they
        come. A job waiting for input cannot be answered once the menu has closed,
        so leaving it running ends it with an error; the screen says so. Leaving them sets $script:YamlTUI_JobsLeftRunning so
        Start-Menu can say where to find them after the menu closes.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Theme,

        [Parameter(Mandatory)]
        [hashtable]$Chars,

        [PSCustomObject]$TermProfile
    )

    if (@(Get-AsyncMenuJob -Running).Count -eq 0) { return $true }

    while ($true) {
        $running = @(Get-AsyncMenuJob -Running)
        if ($running.Count -eq 0) { return $true }

        Clear-ConsoleSafe -TermProfile $TermProfile -Full
        Write-BorderedText -Title 'Quit' -Text "$($running.Count) background job(s) still running" `
            -TextColor $Theme.Title -BorderColor $Theme.Border -Chars $Chars
        Write-Host ''
        $fit = [Math]::Max(1, (Get-AsyncWindowHeight) - 12)
        foreach ($j in @($running | Select-Object -First $fit)) {
            $waitingNote = if ($null -ne $j.Prompt) { '  (waiting for input)' } else { '' }
            Write-AsyncLine -Text ('  #{0,-4} {1}{2}' -f $j.Id, $j.Label, $waitingNote) -Color $Theme.ItemDefault
        }
        if ($running.Count -gt $fit) {
            Write-AsyncLine -Text "  ... and $($running.Count - $fit) more" -Color $Theme.ItemDescription
        }
        Write-Host ''
        Write-AsyncLine -Text '  [W] Wait for them to finish, then quit' -Color $Theme.ItemDefault
        Write-AsyncLine -Text '  [S] Stop them and quit' -Color $Theme.ItemDefault
        Write-AsyncLine -Text '  [L] Leave them running in this PowerShell session and quit' -Color $Theme.ItemDefault
        Write-AsyncLine -Text '  [Esc] Back to the menu' -Color $Theme.ItemDefault
        $waiting = @($running | Where-Object { $null -ne $_.Prompt }).Count
        if ($waiting -gt 0) {
            Write-Host ''
            Write-AsyncLine -Text "  $waiting job(s) are waiting for input. [W] asks their questions; if left running they end with an error, as nobody can answer once the menu has closed." -Color 'Cyan'
        }

        $key = Read-ConsoleKey
        $choice = if ($key.Key -eq [System.ConsoleKey]::Escape) { 'Esc' } else { ([string]$key.KeyChar).ToUpperInvariant() }
        switch ($choice) {
            'W' {
                $lastDraw = [datetime]::MinValue
                while ($true) {
                    $still = @(Get-AsyncMenuJob -Running)
                    if ($still.Count -eq 0) { return $true }
                    $asking = $still | Where-Object { $null -ne $_.Prompt } | Select-Object -First 1
                    if ($null -ne $asking) {
                        $answer = Invoke-AsyncJobQuestion -Id $asking.Id -Theme $Theme -Chars $Chars -TermProfile $TermProfile
                        if ($answer -eq 'Later') { break }
                        $lastDraw = [datetime]::MinValue
                        continue
                    }
                    if (([datetime]::Now - $lastDraw).TotalMilliseconds -ge 1000) {
                        Clear-ConsoleSafe -TermProfile $TermProfile -Full
                        Write-BorderedText -Title 'Quit' -Text "Waiting for $($still.Count) background job(s) to finish..." `
                            -TextColor $Theme.Title -BorderColor $Theme.Border -Chars $Chars
                        Write-Host ''
                        $fit = [Math]::Max(1, (Get-AsyncWindowHeight) - 8)
                        foreach ($j in @($still | Select-Object -First $fit)) {
                            Write-AsyncLine -Text ('  #{0,-4} {1,-40} ' -f $j.Id, $j.Label) -Color $Theme.ItemDefault -NoNewline
                            Write-AsyncLine -Text ('{0,-17}' -f $j.State) -Color (Get-AsyncStateColor -State $j.State) -NoNewline
                            Write-AsyncLine -Text (' ' + (Format-AsyncElapsed -Elapsed $j.Elapsed)) -Color $Theme.ItemDefault
                        }
                        if ($still.Count -gt $fit) {
                            Write-AsyncLine -Text "  ... and $($still.Count - $fit) more" -Color $Theme.ItemDescription
                        }
                        Write-Host ''
                        Write-AsyncLine -Text '  [Esc] Stop waiting' -Color $Theme.FooterText
                        $lastDraw = [datetime]::Now
                    }
                    $waitKey = Read-ConsoleKey -NonBlocking
                    if ($null -ne $waitKey -and $waitKey.Key -eq [System.ConsoleKey]::Escape) { break }
                    if ($null -eq $waitKey) { Start-Sleep -Milliseconds 100 }
                }
            }
            'S' {
                Stop-AsyncMenuJob
                return $true
            }
            'L' {
                $script:YamlTUI_JobsLeftRunning = @(Get-AsyncMenuJob -Running).Count
                return $true
            }
            'Esc' { return $false }
            'B' { return $false }
        }
    }
}

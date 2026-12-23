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

function Get-AsyncStateColor {
    # Color for a job state on the jobs screen.
    param([string]$State)
    switch ($State) {
        'Queued' { return 'DarkGray' }
        'Running' { return 'Yellow' }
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
        Runs after the item's before hooks and confirm prompt. Every parameter the
        call needs is collected here, in the foreground, by Get-RequiredParams --
        prompting for anything the YAML did not supply -- because the job has no
        console. Ctrl+C or Esc at a prompt cancels and returns to the menu at once.
        Any other problem (a bad value, a missing script, thread jobs unavailable) is
        shown before anything starts.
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

        [string]$JobsKey = 'J'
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
        $command = if ($null -ne $resolved.Command) { $resolved.Command } else { Get-Command -Name $resolved.Target -ErrorAction Stop }
        Assert-AsyncNoConfirmPrompt -Command $command -Values $preSupplied
        $splat = Get-RequiredParams -Name $resolved.Target -PreSupplied $preSupplied
        $entry = Start-AsyncMenuAction -Node $Node -RootDir $RootDir -Splat $splat -AllowExternalScripts:$AllowExternalScripts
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
    }
    else {
        # A job that has not started after a moment is waiting for a free slot:
        # thread jobs run a few at a time (5 by default) and the rest queue.
        $queued = $false
        for ($wait = 0; $wait -lt 4 -and [string]$entry.Job.State -eq 'NotStarted'; $wait++) {
            Start-Sleep -Milliseconds 50
        }
        if ([string]$entry.Job.State -eq 'NotStarted') { $queued = $true }

        if ($queued) {
            Write-AsyncLine -Text "  Queued as job #$($entry.Job.Id): background jobs run 5 at a time, so it starts when one finishes." -Color $Theme.Title
        }
        else {
            Write-AsyncLine -Text "  Started in the background as job #$($entry.Job.Id)." -Color $Theme.Title
        }
        Write-AsyncLine -Text "  Press [$JobsKey] in the menu to follow it and see its output." -Color $Theme.ItemDescription
    }
    Write-Host ''
    Write-AsyncLine -Text '  Press any key to return to menu...' -Color $Theme.FooterText
    try { while ([Console]::KeyAvailable) { $null = [Console]::ReadKey($true) } } catch {}
    $null = Read-ConsoleKey
    return $entry
}

function Show-AsyncJobOutput {
    <#
    .SYNOPSIS
        Shows one job's output, messages and errors so far. Any key returns.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [int]$Id,

        [Parameter(Mandatory)]
        [hashtable]$Theme,

        [Parameter(Mandatory)]
        [hashtable]$Chars,

        [PSCustomObject]$TermProfile
    )

    $info = Get-AsyncMenuJob | Where-Object { $_.Id -eq $Id } | Select-Object -First 1
    if ($null -eq $info) { return }

    Clear-ConsoleSafe -TermProfile $TermProfile -Full
    Write-BorderedText -Title "Job #$Id" -Text $info.Label -Details "$($info.State), $(Format-AsyncElapsed -Elapsed $info.Elapsed)" `
        -TextColor $Theme.Title -BorderColor $Theme.Border -Chars $Chars
    Write-Host ''

    # A job keeps each stream separately, so the order between streams is lost.
    # Show them grouped: messages (Write-Host), then output, then warnings and
    # other notes, then errors.
    $records = @(Receive-AsyncMenuJob -Id $Id)
    if ($records.Count -eq 0) {
        $none = if ($info.IsRunning) { '  (no output yet)' } else { '  (no output)' }
        Write-AsyncLine -Text $none -Color $Theme.ItemDescription
    }
    $messages = @($records | Where-Object { $_ -is [System.Management.Automation.InformationRecord] })
    $notes = @($records | Where-Object {
            $_ -is [System.Management.Automation.WarningRecord] -or
            $_ -is [System.Management.Automation.VerboseRecord] -or
            $_ -is [System.Management.Automation.DebugRecord]
        })
    $errors = @($records | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
    $outputs = @($records | Where-Object {
            $_ -isnot [System.Management.Automation.InformationRecord] -and
            $_ -isnot [System.Management.Automation.WarningRecord] -and
            $_ -isnot [System.Management.Automation.VerboseRecord] -and
            $_ -isnot [System.Management.Automation.DebugRecord] -and
            $_ -isnot [System.Management.Automation.ErrorRecord]
        })

    foreach ($m in $messages) { Write-Host ([string]$m.MessageData) }
    if ($outputs.Count -gt 0) {
        if ($messages.Count -gt 0) { Write-Host '' }
        ($outputs | Out-String).TrimEnd() -split "`r?`n" | ForEach-Object { Write-Host $_ }
    }
    if ($notes.Count -gt 0) { Write-Host '' }
    foreach ($n in $notes) {
        if ($n -is [System.Management.Automation.WarningRecord]) { Write-AsyncLine -Text "WARNING: $($n.Message)" -Color 'Yellow' }
        elseif ($n -is [System.Management.Automation.VerboseRecord]) { Write-AsyncLine -Text "VERBOSE: $($n.Message)" -Color 'DarkGray' }
        else { Write-AsyncLine -Text "DEBUG: $($n.Message)" -Color 'DarkGray' }
    }
    if ($errors.Count -gt 0) { Write-Host '' }
    foreach ($e in $errors) { Write-AsyncLine -Text "Error: $e" -Color 'Red' }
    if ($info.IsRunning) {
        Write-Host ''
        Write-AsyncLine -Text '  Still running: this is the output so far.' -Color $Theme.ItemDescription
    }

    Write-Host ''
    Write-AsyncLine -Text '  Press any key to return to the jobs list...' -Color $Theme.FooterText
    $null = Read-ConsoleKey
}

function Show-AsyncJobScreen {
    <#
    .SYNOPSIS
        Lists the jobs started from the menu, newest first, and acts on them.
    .DESCRIPTION
        Up/Down select a job, Select (Enter) shows its output, S stops it, C clears
        finished jobs, and Back, Jobs or Quit return to the menu. The list redraws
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
        $states = ($jobs | ForEach-Object { "$($_.Id)=$($_.State)/$($_.HasErrors)" }) -join ';'
        if ($states -ne $lastStates) { $redraw = $true }

        if ($redraw -or ($anyRunning -and ([datetime]::Now - $lastDraw).TotalMilliseconds -ge 1000)) {
            Clear-ConsoleSafe -TermProfile $TermProfile -Full
            $runningCount = @($jobs | Where-Object { $_.IsRunning }).Count
            Write-BorderedText -Title 'Background jobs' -Text "$runningCount running, $($jobs.Count - $runningCount) finished" `
                -TextColor $Theme.Title -BorderColor $Theme.Border -Chars $Chars
            Write-Host ''
            if ($jobs.Count -eq 0) {
                Write-AsyncLine -Text '  No background jobs yet.' -Color $Theme.ItemDescription
            }
            # Show only the rows that fit (header 4 lines, footer 2, a spare line),
            # following the selection, so the header never scrolls away.
            $fit = [Math]::Max(3, (Get-AsyncWindowHeight) - 7)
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
            Write-Host ''
            Write-AsyncLine -Text "  [Up/Dn] Select  [$selectKey] Output  [S] Stop  [C] Clear finished  [$backKey] Back" -Color $Theme.FooterText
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
                    Show-AsyncJobOutput -Id $jobs[$selected].Id -Theme $Theme -Chars $Chars -TermProfile $TermProfile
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
        back to the menu. Leaving them sets $script:YamlTUI_JobsLeftRunning so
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
            Write-AsyncLine -Text ('  #{0,-4} {1}' -f $j.Id, $j.Label) -Color $Theme.ItemDefault
        }
        if ($running.Count -gt $fit) {
            Write-AsyncLine -Text "  ... and $($running.Count - $fit) more" -Color $Theme.ItemDescription
        }
        Write-Host ''
        Write-AsyncLine -Text '  [W] Wait for them to finish, then quit' -Color $Theme.ItemDefault
        Write-AsyncLine -Text '  [S] Stop them and quit' -Color $Theme.ItemDefault
        Write-AsyncLine -Text '  [L] Leave them running in this PowerShell session and quit' -Color $Theme.ItemDefault
        Write-AsyncLine -Text '  [Esc] Back to the menu' -Color $Theme.ItemDefault

        $key = Read-ConsoleKey
        $choice = if ($key.Key -eq [System.ConsoleKey]::Escape) { 'Esc' } else { ([string]$key.KeyChar).ToUpperInvariant() }
        switch ($choice) {
            'W' {
                $lastDraw = [datetime]::MinValue
                while ($true) {
                    $still = @(Get-AsyncMenuJob -Running)
                    if ($still.Count -eq 0) { return $true }
                    if (([datetime]::Now - $lastDraw).TotalMilliseconds -ge 1000) {
                        Clear-ConsoleSafe -TermProfile $TermProfile -Full
                        Write-BorderedText -Title 'Quit' -Text "Waiting for $($still.Count) background job(s) to finish..." `
                            -TextColor $Theme.Title -BorderColor $Theme.Border -Chars $Chars
                        Write-Host ''
                        $fit = [Math]::Max(1, (Get-AsyncWindowHeight) - 8)
                        foreach ($j in @($still | Select-Object -First $fit)) {
                            Write-AsyncLine -Text ('  #{0,-4} {1,-40} ' -f $j.Id, $j.Label) -Color $Theme.ItemDefault -NoNewline
                            Write-AsyncLine -Text ('{0,-10}' -f $j.State) -Color (Get-AsyncStateColor -State $j.State) -NoNewline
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

# Background runner for menu items marked 'async: true'.
#
# Flow (see Invoke-AsyncMenuSelection):
#   before hooks -> confirm -> Get-RequiredParams (all prompts happen here, on the
#   console) -> Start-AsyncMenuAction (no console from here on).
#
# Jobs run as thread jobs. The jobs screen lists them and shows their output; on
# Quit with jobs still running the user chooses to wait, stop them, or leave them.

function Get-AsyncJobRegistry {
    # Module-scoped list of jobs started from the menu, oldest first. Created on
    # first use, so it survives between Start-Menu calls in the same session.
    if ($null -eq $script:YamlTUI_AsyncJobs) {
        $script:YamlTUI_AsyncJobs = [System.Collections.Generic.List[object]]::new()
    }
    return , $script:YamlTUI_AsyncJobs
}

function Resolve-AsyncMenuTarget {
    <#
    .SYNOPSIS
        Resolves what a SCRIPT or FUNCTION node calls, with the same checks as Invoke-MenuAction.
    .DESCRIPTION
        SCRIPT nodes: the path is made absolute against RootDir and root-jailed
        (unless -AllowExternalScripts), and must exist. FUNCTION nodes: the name must
        be a loaded function or cmdlet. Returns the absolute script path or the
        command's name -- what Get-RequiredParams and the job both call.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Node,

        [Parameter(Mandatory)]
        [string]$RootDir,

        [switch]$AllowExternalScripts
    )

    if ($Node.NodeType -eq 'SCRIPT') {
        $scriptPath = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($RootDir, $Node.Call))
        $rootPrefix = if ($RootDir.EndsWith([System.IO.Path]::DirectorySeparatorChar)) { $RootDir } else { $RootDir + [System.IO.Path]::DirectorySeparatorChar }
        if (-not $AllowExternalScripts -and -not $scriptPath.StartsWith($rootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "Security: script path '$($Node.Call)' resolves outside the root directory. If you trust this menu, use Start-Menu -AllowExternalScripts to allow it."
        }
        if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) {
            throw "Script not found: $scriptPath"
        }
        return [PSCustomObject]@{ Target = $scriptPath; Command = $null }
    }
    if ($Node.NodeType -eq 'FUNCTION') {
        $cmd = Get-Command -Name $Node.Call -CommandType Function, Cmdlet -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -eq $cmd) {
            throw "Function '$($Node.Call)' was not found. Ensure it is loaded in the current session before starting the menu."
        }
        return [PSCustomObject]@{ Target = $cmd.Name; Command = $cmd }
    }
    throw "Unexpected NodeType '$($Node.NodeType)'. Expected SCRIPT or FUNCTION."
}

function Assert-ThreadJobAvailable {
    <#
    .SYNOPSIS
        Throws a clear message when Start-ThreadJob is not available.
    .DESCRIPTION
        PowerShell 7 ships ThreadJob. Windows PowerShell 5.1 needs it installed:
        Install-Module Microsoft.PowerShell.ThreadJob -Scope CurrentUser
    #>
    [CmdletBinding()]
    param()

    if ($null -eq (Get-Command -Name 'Start-ThreadJob' -ErrorAction SilentlyContinue)) {
        throw "Async menu actions need the ThreadJob module, which is built into PowerShell 7 but not Windows PowerShell 5.1. Install it with: Install-Module Microsoft.PowerShell.ThreadJob -Scope CurrentUser"
    }
}

function Start-AsyncMenuAction {
    <#
    .SYNOPSIS
        Starts a SCRIPT or FUNCTION menu node in a thread job and records it.
    .DESCRIPTION
        The splat must already hold every mandatory parameter (see Get-RequiredParams):
        a thread job has no console, so a missing mandatory parameter would fail
        instead of prompting.

        SCRIPT nodes are resolved and root-jailed exactly like Invoke-MenuAction.

        A thread job runs in a new runspace, so functions defined in the caller's
        session are not visible there. Module functions are loaded by importing
        their module by path; other functions are re-created from their definition.
        A plain session function that calls other session-only helpers will not
        find them -- put such functions in a module instead.
    .PARAMETER Node
        The SCRIPT or FUNCTION node to run.
    .PARAMETER RootDir
        The root menu directory, used to resolve and root-jail script paths.
    .PARAMETER Splat
        Complete, already converted parameter values for the call.
    .PARAMETER AllowExternalScripts
        Same meaning as on Start-Menu: allow script paths outside RootDir.
    .OUTPUTS
        The registry entry for the new job.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Node,

        [Parameter(Mandatory)]
        [string]$RootDir,

        [Parameter()]
        [hashtable]$Splat = @{},

        [switch]$AllowExternalScripts
    )

    Assert-ThreadJobAvailable
    if ($null -eq $Splat) { $Splat = @{} }

    $target = $null
    $functionDefinition = $null
    $modulePath = $null

    if ($Node.NodeType -ne 'SCRIPT' -and $Node.NodeType -ne 'FUNCTION') {
        throw "Start-AsyncMenuAction: unexpected NodeType '$($Node.NodeType)'. Expected SCRIPT or FUNCTION."
    }
    $resolved = Resolve-AsyncMenuTarget -Node $Node -RootDir $RootDir -AllowExternalScripts:$AllowExternalScripts
    $target = $resolved.Target

    if ($Node.NodeType -eq 'FUNCTION') {
        $cmd = $resolved.Command
        # Import the module only when it exports the command: a function defined from
        # inside a module (into the global scope, say) still names that module, but
        # importing it in the job would not bring the function back.
        $exportedByModule = $null -ne $cmd.Module -and
            -not [string]::IsNullOrEmpty($cmd.Module.Path) -and
            $cmd.Module.ExportedCommands.ContainsKey($cmd.Name)
        if ($exportedByModule) {
            # Prefer the module's manifest so the job loads the module as a whole.
            $manifest = [System.IO.Path]::ChangeExtension($cmd.Module.Path, '.psd1')
            $modulePath = if (Test-Path -LiteralPath $manifest) { $manifest } else { $cmd.Module.Path }
        }
        elseif ($cmd.CommandType -eq 'Function') {
            $functionDefinition = $cmd.Definition
        }
    }

    # ThreadJob passes live objects (same process), so SecureString and PSCredential
    # values arrive intact -- nothing is serialized.
    $job = Start-ThreadJob -Name "PSYamlTUI: $($Node.Label)" -ArgumentList @(
        $Node.NodeType, $target, $Splat, $modulePath, $functionDefinition
    ) -ScriptBlock {
        param($NodeType, $Target, $Splat, $ModulePath, $FunctionDefinition)
        # Setup failures stop the job. The call itself keeps the default error
        # handling, so a non-terminating error behaves as it does in the foreground.
        if ($NodeType -eq 'FUNCTION') {
            if ($ModulePath) {
                Import-Module -Name $ModulePath -Force -ErrorAction Stop
            }
            elseif ($FunctionDefinition) {
                Set-Item -Path "function:global:$Target" -Value ([scriptblock]::Create($FunctionDefinition)) -ErrorAction Stop
            }
        }
        & $Target @Splat
    }

    $entry = [PSCustomObject]@{
        Label   = $Node.Label
        Call    = $Node.Call
        Job     = $job
        Started = [datetime]::Now
        # ThreadJob reports a job stopped right after it starts as Failed, not
        # Stopped. Remember the request so the jobs screen shows what the user did.
        StopRequested = $false
    }
    (Get-AsyncJobRegistry).Add($entry)
    return $entry
}

function Get-AsyncMenuJob {
    <#
    .SYNOPSIS
        Lists jobs started from the menu, for the jobs screen.
    .PARAMETER Running
        Only jobs that have not finished.
    #>
    [CmdletBinding()]
    param(
        [switch]$Running
    )

    foreach ($entry in (Get-AsyncJobRegistry).ToArray()) {
        $state = [string]$entry.Job.State
        if ($entry.StopRequested -and $state -eq 'Failed') { $state = 'Stopped' }
        $isRunning = $state -in @('NotStarted', 'Running', 'Stopping')
        # Thread jobs run a few at a time (5 by default); the rest wait their turn.
        if ($state -eq 'NotStarted') { $state = 'Queued' }
        if ($Running -and -not $isRunning) { continue }

        $end = if ($null -ne $entry.Job.PSEndTime) { $entry.Job.PSEndTime } else { [datetime]::Now }
        # Time spent running, not time spent waiting in the queue. A queued job
        # shows how long it has been waiting.
        $begin = if ($state -ne 'Queued' -and $null -ne $entry.Job.PSBeginTime) { $entry.Job.PSBeginTime } else { $entry.Started }
        [PSCustomObject]@{
            Id        = $entry.Job.Id
            Label     = $entry.Label
            State     = $state
            IsRunning = $isRunning
            HasErrors = $null -ne ($entry.Job.ChildJobs | Where-Object { $_.Error.Count -gt 0 } | Select-Object -First 1)
            Started   = $entry.Started
            Elapsed   = $end - $begin
        }
    }
}

function Receive-AsyncMenuJob {
    <#
    .SYNOPSIS
        Returns everything a job wrote, without consuming it or showing it.
    .DESCRIPTION
        Uses -Keep so the jobs screen can show the same output more than once.
        Every stream is redirected into the result, so nothing is written to the
        console here (receiving a job otherwise replays its Write-Host text on the
        host, over the menu). Normal output comes back as itself; errors, warnings,
        verbose and debug messages as their record objects; Write-Host text and
        Write-Information messages as InformationRecord objects. Streams come back
        one after another (output, errors, warnings, ...), not interleaved: a job
        does not record the order between them.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [int]$Id
    )

    $entry = (Get-AsyncJobRegistry).ToArray() | Where-Object { $_.Job.Id -eq $Id } | Select-Object -First 1
    if ($null -eq $entry) {
        throw "No menu job with id $Id."
    }
    # Local to this function: with 'Stop' (from the caller or a profile) the job's
    # error records would throw here instead of being returned.
    $ErrorActionPreference = 'Continue'
    Receive-Job -Job $entry.Job -Keep *>&1
}

function Stop-AsyncMenuJob {
    <#
    .SYNOPSIS
        Stops running menu jobs (all, or one by id).
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [int]$Id
    )

    foreach ($entry in (Get-AsyncJobRegistry).ToArray()) {
        if ($PSBoundParameters.ContainsKey('Id') -and $entry.Job.Id -ne $Id) { continue }
        if ([string]$entry.Job.State -in @('NotStarted', 'Running')) {
            $entry.StopRequested = $true
            Stop-Job -Job $entry.Job
        }
    }
}

function Remove-AsyncMenuJob {
    <#
    .SYNOPSIS
        Removes finished jobs from the registry and the session.
    .PARAMETER Force
        Also stop and remove jobs that are still running.
    #>
    [CmdletBinding()]
    param(
        [switch]$Force
    )

    foreach ($entry in (Get-AsyncJobRegistry).ToArray()) {
        $running = [string]$entry.Job.State -in @('NotStarted', 'Running', 'Stopping')
        if ($running -and -not $Force) { continue }
        Remove-Job -Job $entry.Job -Force
        [void](Get-AsyncJobRegistry).Remove($entry)
    }
}

# Background runner for menu items marked 'async: true'.
#
# Flow (see Invoke-AsyncMenuSelection):
#   before hooks -> confirm -> Get-RequiredParams (the item's own parameters are
#   asked for here, on the console) -> Start-AsyncMenuAction.
#
# Jobs run as thread jobs, each with a PSYamlTUI.JobHost (lib/PSYamlTUI.JobHost.cs).
# A question the job asks while it runs (Read-Host, Get-Credential, pause, a
# confirmation) waits in that host until the menu asks the user and passes the
# answer back (see Show-AsyncJobPrompt.ps1). The jobs screen lists the jobs and
# shows their output; on Quit with jobs still running the user chooses to wait,
# stop them, or leave them.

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

function Assert-JobSession {
    <#
    .SYNOPSIS
        Checks the -JobSession value given to Start-Menu.
    .DESCRIPTION
        -JobSession carries a sign-in session (or anything else) from the menu into
        each background job. It is a hashtable with:
          Import  (required) A scriptblock run inside the job before the item's
                  call, given what Export returned as its first argument.
          Export  (optional) A scriptblock run in the menu each time a job starts;
                  whatever it returns is passed to Import.
        Import is re-created inside the job from its text, so it cannot see the
        launcher's variables: pass anything it needs through Export.
    #>
    [CmdletBinding()]
    param(
        [hashtable]$JobSession
    )

    if ($null -eq $JobSession) { return }
    foreach ($key in $JobSession.Keys) {
        if ([string]$key -notin @('Export', 'Import')) {
            throw "-JobSession: unknown key '$key'. Use Export (runs in the menu when a job starts) and Import (runs inside the job)."
        }
    }
    if (-not $JobSession.ContainsKey('Import') -or $JobSession['Import'] -isnot [scriptblock]) {
        throw "-JobSession needs Import = { param(`$State) ... }: a scriptblock run inside each background job, for example { param(`$State) Use-PASSession -Session `$State }."
    }
    if ($JobSession.ContainsKey('Export') -and $JobSession['Export'] -isnot [scriptblock]) {
        throw "-JobSession: Export must be a scriptblock, for example { Get-PASSession }."
    }
}

function Get-BundledThreadJobPath {
    <#
    .SYNOPSIS
        Path of the bundled Microsoft.PowerShell.ThreadJob manifest, or $null.
    .DESCRIPTION
        The module ships a copy in lib/ for Windows PowerShell 5.1.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    return (Get-ModuleLibFile -RelativePath (Join-Path -Path 'Microsoft.PowerShell.ThreadJob' -ChildPath 'Microsoft.PowerShell.ThreadJob.psd1'))
}

function Get-ModuleLibFile {
    <#
    .SYNOPSIS
        Full path of a file in the module's lib/ folder, or $null.
    .DESCRIPTION
        lib/ sits next to the module manifest both in Source/ and in the built
        module; the $PSScriptRoot candidates cover this file being dot-sourced on
        its own.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$RelativePath
    )

    $relative = Join-Path -Path 'lib' -ChildPath $RelativePath
    $bases = [System.Collections.Generic.List[string]]::new()
    $module = $MyInvocation.MyCommand.Module
    if ($null -ne $module -and -not [string]::IsNullOrEmpty($module.ModuleBase)) { $bases.Add($module.ModuleBase) }
    if (-not [string]::IsNullOrEmpty($PSScriptRoot)) {
        $bases.Add((Split-Path -Path $PSScriptRoot -Parent))
        $bases.Add($PSScriptRoot)
    }
    foreach ($base in $bases) {
        $candidate = Join-Path -Path $base -ChildPath $relative
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return [System.IO.Path]::GetFullPath($candidate)
        }
    }
    return $null
}

function Assert-ThreadJobAvailable {
    <#
    .SYNOPSIS
        Makes Start-ThreadJob available, loading the bundled copy if needed.
    .DESCRIPTION
        PowerShell 7 has thread jobs built in, and a 5.1 session may already have
        the ThreadJob module installed: either is used as it is. Otherwise the
        copy of Microsoft.PowerShell.ThreadJob bundled in lib/ is imported, once,
        the first time a background item is started. Throws a clear message only
        if neither works.
    #>
    [CmdletBinding()]
    param()

    if ($null -ne (Get-Command -Name 'Start-ThreadJob' -ErrorAction SilentlyContinue)) { return }

    $reason = $null
    $bundled = Get-BundledThreadJobPath
    if ($null -eq $bundled) {
        $reason = 'its bundled copy is missing from the lib folder'
    }
    else {
        try {
            Import-Module -Name $bundled -ErrorAction Stop
        }
        catch {
            $reason = "its bundled copy could not be loaded: $($_.Exception.Message)"
        }
    }
    if ($null -ne (Get-Command -Name 'Start-ThreadJob' -ErrorAction SilentlyContinue)) { return }
    if ($null -eq $reason) { $reason = 'its bundled copy did not provide Start-ThreadJob' }

    throw "Background menu items need thread jobs, and $reason. Install the module with: Install-Module Microsoft.PowerShell.ThreadJob -Scope CurrentUser"
}

function Initialize-AsyncJobHost {
    <#
    .SYNOPSIS
        Compiles PSYamlTUI.JobHost (lib/PSYamlTUI.JobHost.cs) once per session.
    .DESCRIPTION
        Done the first time a background item starts, not when the module loads,
        so menus without async items never pay for the compile. Returns $true when
        the host can be used. A compiled type cannot be replaced in a running
        session, so a copy from an older version of this module (different
        Revision) is not used: jobs then run without one, as before, and a
        question in a job fails there instead of being asked.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    $expectedRevision = 1
    $type = 'PSYamlTUI.JobHost' -as [type]
    if ($null -eq $type) {
        $source = Get-ModuleLibFile -RelativePath 'PSYamlTUI.JobHost.cs'
        if ($null -eq $source) {
            Write-Verbose 'PSYamlTUI: lib/PSYamlTUI.JobHost.cs is missing; background jobs cannot ask questions.'
            return $false
        }
        try {
            Add-Type -Path $source -ErrorAction Stop
        }
        catch {
            Write-Verbose "PSYamlTUI: could not compile the job host: $($_.Exception.Message)"
            return $false
        }
        $type = 'PSYamlTUI.JobHost' -as [type]
    }
    if ($null -eq $type) { return $false }
    $revision = $type.GetField('Revision')
    return ($null -ne $revision -and [int]$revision.GetValue($null) -eq $expectedRevision)
}

function Test-ThreadJobStreamingHost {
    # Older ThreadJob versions (before 2.0) have no -StreamingHost; jobs then run
    # without a job host.
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    $cmd = Get-Command -Name 'Start-ThreadJob' -ErrorAction SilentlyContinue
    return ($null -ne $cmd -and $cmd.Parameters.ContainsKey('StreamingHost'))
}

function Get-AsyncConsoleRead {
    <#
    .SYNOPSIS
        Finds code that reads keys from the console directly, which a background job cannot do.
    .DESCRIPTION
        Read-Host, Get-Credential, pause and confirmations go through the job's
        host and are asked by the menu. [Console]::ReadKey(), [Console]::ReadLine(),
        [Console]::Read() and $Host.UI.RawUI.ReadKey() do not: in a job they would
        fail, or compete with the menu for the keyboard. Only the code of the script
        or function itself is searched (functions it defines included), not the
        commands it calls. Returns the first finding as Text, Line and File (the
        file the code is in, when known), or nothing.
    #>
    [CmdletBinding()]
    param(
        [string]$Path,

        [System.Management.Automation.CommandInfo]$Command
    )

    $ast = $null
    if (-not [string]::IsNullOrEmpty($Path)) {
        $tokens = $null
        $parseErrors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$parseErrors)
    }
    elseif ($Command -is [System.Management.Automation.FunctionInfo] -and $null -ne $Command.ScriptBlock) {
        $ast = $Command.ScriptBlock.Ast
    }
    if ($null -eq $ast) { return }

    $found = $ast.FindAll({
            param($node)
            if ($node -isnot [System.Management.Automation.Language.InvokeMemberExpressionAst]) { return $false }
            $member = $node.Member -as [System.Management.Automation.Language.StringConstantExpressionAst]
            if ($null -eq $member) { return $false }
            $name = $member.Value
            if ($node.Static -and $node.Expression -is [System.Management.Automation.Language.TypeExpressionAst]) {
                $typeName = $node.Expression.TypeName.FullName
                return ($typeName -in @('Console', 'System.Console') -and $name -in @('ReadKey', 'ReadLine', 'Read'))
            }
            return ($name -eq 'ReadKey' -and $node.Expression.Extent.Text -match '^\$host\.UI\.RawUI$')
        }, $true) | Select-Object -First 1
    if ($null -eq $found) { return }
    [PSCustomObject]@{
        Text = $found.Extent.Text
        Line = $found.Extent.StartLineNumber
        File = $found.Extent.File
    }
}

function Get-AsyncJobHosts {
    # The job hosts of the menu's jobs (jobs started without one are skipped).
    foreach ($entry in (Get-AsyncJobRegistry).ToArray()) {
        if ($null -ne $entry.JobHost) { $entry.JobHost }
    }
}

function Set-AsyncJobPromptAttached {
    <#
    .SYNOPSIS
        Tells the menu's jobs whether a menu is open to answer their questions.
    .DESCRIPTION
        Start-Menu attaches when it opens and detaches when it closes (also after
        Ctrl+C or an error). While detached nobody can answer, so a question a job
        is waiting on, and any new one, ends that job with an error saying so,
        instead of leaving it waiting forever.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [bool]$Attached
    )
    # Jobs started while detached (by a script calling the module directly) start detached too.
    $script:YamlTUI_PromptsDetached = -not $Attached
    foreach ($jobHost in @(Get-AsyncJobHosts)) {
        $jobHost.JobUI.SetDetached(-not $Attached)
    }
}

function Get-AsyncWaitingCount {
    # How many of the menu's jobs are waiting for an answer right now.
    [CmdletBinding()]
    [OutputType([int])]
    param()
    $count = 0
    foreach ($entry in (Get-AsyncJobRegistry).ToArray()) {
        if ($null -ne $entry.JobHost -and $null -ne $entry.JobHost.JobUI.Pending -and -not $entry.StopRequested) { $count++ }
    }
    return $count
}

function Start-AsyncMenuAction {
    <#
    .SYNOPSIS
        Starts a SCRIPT or FUNCTION menu node in a thread job and records it.
    .DESCRIPTION
        The splat should already hold every mandatory parameter (see
        Get-RequiredParams), collected before the job starts. A question the job
        asks while it runs (Read-Host and the like) is passed to the menu by the
        job's PSYamlTUI.JobHost, kept in the registry entry as JobHost.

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
    .PARAMETER SessionImport
        Text of a scriptblock run inside the job before the call (from Start-Menu
        -JobSession Import), given SessionState as its first argument. It runs after
        the call's own module is loaded, so it can hand that module its session.
    .PARAMETER SessionState
        What -JobSession Export returned in the menu, for SessionImport.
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

        [switch]$AllowExternalScripts,

        [string]$SessionImport,

        [object]$SessionState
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

    # Questions the job asks go to this host, for the menu to answer.
    $jobHost = $null
    if ((Test-ThreadJobStreamingHost) -and (Initialize-AsyncJobHost)) {
        $jobHost = [PSYamlTUI.JobHost]::new()
        if ($script:YamlTUI_PromptsDetached -eq $true) { $jobHost.JobUI.SetDetached($true) }
    }

    # ThreadJob passes live objects (same process), so SecureString and PSCredential
    # values arrive intact -- nothing is serialized.
    $threadJobArgs = @{ Name = "PSYamlTUI: $($Node.Label)" }
    if ($null -ne $jobHost) { $threadJobArgs['StreamingHost'] = $jobHost }
    $job = Start-ThreadJob @threadJobArgs -ArgumentList @(
        $Node.NodeType, $target, $Splat, $modulePath, $functionDefinition, $SessionImport, $SessionState
    ) -ScriptBlock {
        param($NodeType, $Target, $Splat, $ModulePath, $FunctionDefinition, $SessionImport, $SessionState)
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
        # Start-Menu -JobSession: hand the session over after the call's module is
        # loaded (importing it afterwards with -Force would wipe the session).
        # Any error here, terminating or not, stops the job with a clear message.
        if (-not [string]::IsNullOrEmpty($SessionImport)) {
            try {
                $importBlock = [scriptblock]::Create($SessionImport)
                & {
                    $ErrorActionPreference = 'Stop'
                    $null = & $importBlock $SessionState
                }
            }
            catch {
                throw "Job session import failed (Start-Menu -JobSession Import): $($_.Exception.Message)"
            }
        }
        & $Target @Splat
    }

    $entry = [PSCustomObject]@{
        Label   = $Node.Label
        Call    = $Node.Call
        Job     = $job
        # Holds the question the job is waiting on, if any (null without a job host).
        JobHost = $jobHost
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
        # Stopping is asynchronous: the job can still say Running for a moment
        # (or longer, inside a call that cannot be interrupted) after S.
        if ($entry.StopRequested -and $state -in @('NotStarted', 'Running')) { $state = 'Stopping' }
        $isRunning = $state -in @('NotStarted', 'Running', 'Stopping')
        # Thread jobs run a few at a time (5 by default); the rest wait their turn.
        if ($state -eq 'NotStarted') { $state = 'Queued' }
        $prompt = $null
        if ($state -eq 'Running' -and $null -ne $entry.JobHost) { $prompt = $entry.JobHost.JobUI.Pending }
        if ($null -ne $prompt) { $state = 'Waiting for input' }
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
            # The question the job is waiting on (a PSYamlTUI.JobPromptRequest), or $null.
            Prompt    = $prompt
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
        Asks running menu jobs to stop (all, or one by id), without waiting.
    .DESCRIPTION
        Stop-Job waits until the job has stopped, and a job inside a call that
        cannot be interrupted (a long web request, a .NET wait) only stops when
        that call returns -- which would freeze the menu. The stop is requested
        here and happens in the background; the jobs screen shows 'Stopping'
        until it is done.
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
            # A job waiting for an answer would not notice the stop: end the question.
            if ($null -ne $entry.JobHost) { $entry.JobHost.JobUI.Stop() }
            if ($entry.Job -is [System.Management.Automation.Job2]) {
                $entry.Job.StopJobAsync()
            }
            else {
                Stop-Job -Job $entry.Job
            }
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
        # Remove-Job -Force stops the job and waits: end any question first.
        if ($null -ne $entry.JobHost) { $entry.JobHost.JobUI.Stop() }
        Remove-Job -Job $entry.Job -Force
        [void](Get-AsyncJobRegistry).Remove($entry)
    }
}

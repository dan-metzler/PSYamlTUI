BeforeAll {
    . (Join-Path $PSScriptRoot "..\..\Source\Private\Get-RequiredParams.ps1")
    . (Join-Path $PSScriptRoot "..\..\Source\Private\Start-AsyncMenuAction.ps1")

    $script:Root = Join-Path -Path $TestDrive -ChildPath 'menu'
    $null = New-Item -Path (Join-Path $script:Root 'scripts') -ItemType Directory -Force

    Set-Content -Path (Join-Path $script:Root 'scripts\Get-Greeting.ps1') -Encoding UTF8 -Value @'
param([Parameter(Mandatory)][string]$Name, [switch]$Loud)
Write-Host "info line"
if ($Loud) { "HELLO $Name" } else { "hello $Name" }
'@
    Set-Content -Path (Join-Path $script:Root 'scripts\Fail.ps1') -Encoding UTF8 -Value @'
throw "script failed on purpose"
'@
    Set-Content -Path (Join-Path $script:Root 'scripts\Slow.ps1') -Encoding UTF8 -Value @'
Start-Sleep -Seconds 30
'@
    Set-Content -Path (Join-Path $script:Root 'scripts\Block.ps1') -Encoding UTF8 -Value @'
# A .NET wait cannot be interrupted: Stop-Job would wait for it to return.
[System.Threading.Thread]::Sleep(3000)
'done'
'@
    # A module that keeps its sign-in in its own scope, the way psPAS does.
    $script:ApiModule = Join-Path $TestDrive 'TestApi\TestApi.psm1'
    $null = New-Item -Path (Split-Path $script:ApiModule) -ItemType Directory -Force
    Set-Content -Path $script:ApiModule -Encoding UTF8 -Value @'
function New-TestApiSession { param([string]$User) $script:Session = [PSCustomObject]@{ User = $User; Token = 'tok-' + $User } }
function Get-TestApiSession { $script:Session }
function Use-TestApiSession { param([Parameter(Mandatory)]$Session) $script:Session = $Session }
function Get-TestApiData { if ($null -eq $script:Session) { throw 'Not signed in to TestApi.' } "data for $($script:Session.User) with $($script:Session.Token)" }
Export-ModuleMember -Function *
'@
    Set-Content -Path (Join-Path $script:Root 'scripts\Use-Api.ps1') -Encoding UTF8 -Value @'
Get-TestApiData
'@
    Set-Content -Path (Join-Path $TestDrive 'Outside.ps1') -Encoding UTF8 -Value '"outside ran"'

    # Session-only function: does not exist in a new runspace unless re-created there.
    function global:Get-AsyncTestSecret {
        param([Parameter(Mandatory)][System.Security.SecureString]$Secret, [int]$Times = 1)
        $plain = [System.Net.NetworkCredential]::new('', $Secret).Password
        ($plain * $Times)
    }

    function New-TestNode {
        param([string]$Type, [string]$Call, [string]$Label = 'Test')
        [PSCustomObject]@{ NodeType = $Type; Label = $Label; Call = $Call; Params = @{} }
    }

    function Wait-TestJob {
        param($Entry)
        $null = Wait-Job -Job $Entry.Job -Timeout 30
        $Entry.Job.State | Should -Not -Be 'Running' -Because 'the job should finish within 30 seconds'
    }
}

AfterAll {
    Remove-AsyncMenuJob -Force
    Remove-Item -Path Function:\Get-AsyncTestSecret -ErrorAction SilentlyContinue
}

Describe 'Start-AsyncMenuAction' {
    AfterEach {
        Remove-AsyncMenuJob -Force
    }

    Context 'ThreadJob availability' {
        It 'uses Start-ThreadJob as it is when the session has it, without loading the bundled copy' {
            Assert-ThreadJobAvailable    # first call may load the bundled copy (5.1 without ThreadJob)
            Mock Import-Module {}
            Assert-ThreadJobAvailable
            Should -Invoke Import-Module -Times 0
        }

        It 'loads the bundled copy when Start-ThreadJob is missing' {
            $script:lookups = 0
            Mock Get-Command { $script:lookups++; if ($script:lookups -eq 1) { $null } else { [PSCustomObject]@{ Name = 'Start-ThreadJob' } } } -ParameterFilter { $Name -eq 'Start-ThreadJob' }
            Mock Import-Module {}
            { Assert-ThreadJobAvailable } | Should -Not -Throw
            Should -Invoke Import-Module -Times 1 -ParameterFilter { $Name -like '*lib*Microsoft.PowerShell.ThreadJob*Microsoft.PowerShell.ThreadJob.psd1' }
        }

        It 'explains, with install instructions, when the bundled copy cannot be loaded' {
            Mock Get-Command { $null } -ParameterFilter { $Name -eq 'Start-ThreadJob' }
            Mock Import-Module { throw 'blocked by policy' }
            { Start-AsyncMenuAction -Node (New-TestNode SCRIPT './scripts/Get-Greeting.ps1') -RootDir $script:Root -Splat @{ Name = 'x' } } |
            Should -Throw -ExpectedMessage '*could not be loaded: blocked by policy*Install-Module Microsoft.PowerShell.ThreadJob*'
        }

        It 'explains when the bundled copy is missing' {
            Mock Get-Command { $null } -ParameterFilter { $Name -eq 'Start-ThreadJob' }
            Mock Get-BundledThreadJobPath { $null }
            { Assert-ThreadJobAvailable } | Should -Throw -ExpectedMessage '*bundled copy is missing*Install-Module*'
        }

        It 'ships a complete bundled copy (version 2.2.0, license and notices)' {
            $manifest = Get-BundledThreadJobPath
            $manifest | Should -Not -BeNullOrEmpty
            $dir = Split-Path -Parent $manifest
            (Import-PowerShellDataFile -Path $manifest).ModuleVersion | Should -Be '2.2.0'
            foreach ($file in 'Microsoft.PowerShell.ThreadJob.dll', 'LICENSE', 'ThirdPartyNotices.txt') {
                Join-Path $dir $file | Should -Exist
            }
        }

        It 'keeps the bundled files exactly as Microsoft signed them' -Skip:($null -eq (Get-Command -Name 'Get-AuthenticodeSignature' -ErrorAction SilentlyContinue)) {
            $dir = Split-Path -Parent (Get-BundledThreadJobPath)
            foreach ($file in 'Microsoft.PowerShell.ThreadJob.dll', 'Microsoft.PowerShell.ThreadJob.psd1') {
                (Get-AuthenticodeSignature -FilePath (Join-Path $dir $file)).Status | Should -Be 'Valid' -Because "$file must not be changed (line endings included)"
            }
        }

        It 'runs a job in a Windows PowerShell 5.1 session that has no ThreadJob installed' -Skip:($PSVersionTable.PSEdition -ne 'Desktop') {
            $modulePath = (Resolve-Path (Join-Path $PSScriptRoot '..\..\Source\PSYamlTUI.psd1')).Path
            $probe = Join-Path $TestDrive 'bundled-probe.ps1'
            Set-Content -Path $probe -Encoding UTF8 -Value @"
if (Get-Command -Name 'Start-ThreadJob' -ErrorAction SilentlyContinue) { 'ALREADY-INSTALLED'; return }
Import-Module -Name '$modulePath'
& (Get-Module PSYamlTUI) {
    `$node = [PSCustomObject]@{ NodeType = 'FUNCTION'; Label = 'probe'; Call = 'Get-Date' }
    `$entry = Start-AsyncMenuAction -Node `$node -RootDir `$env:TEMP -Splat @{ Year = 2001; Month = 2; Day = 3 }
    `$null = Wait-Job -Job `$entry.Job -Timeout 30
    'FROM ' + (Get-Command -Name 'Start-ThreadJob').Module.ModuleBase
    'YEAR ' + (Receive-AsyncMenuJob -Id `$entry.Job.Id | Where-Object { `$_ -is [datetime] }).Year
}
"@
            # Only the system module folder: no ThreadJob the user may have installed.
            $saved = $env:PSModulePath
            try {
                $env:PSModulePath = Join-Path $PSHOME 'Modules'
                $out = @(& (Join-Path $PSHOME 'powershell.exe') -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $probe 2>&1 | ForEach-Object { "$_" })
            }
            finally { $env:PSModulePath = $saved }

            if ($out -contains 'ALREADY-INSTALLED') {
                Set-ItResult -Skipped -Because 'ThreadJob is installed system-wide on this machine'
                return
            }
            ($out -join "`n") | Should -Match 'FROM .*\\lib\\Microsoft\.PowerShell\.ThreadJob'
            $out | Should -Contain 'YEAR 2001'
        }
    }

    Context 'SCRIPT nodes' {
        It 'runs a script in the background with the splat and returns its output' {
            $entry = Start-AsyncMenuAction -Node (New-TestNode SCRIPT './scripts/Get-Greeting.ps1') -RootDir $script:Root -Splat @{ Name = 'Ann'; Loud = $true }
            Wait-TestJob $entry
            $out = Receive-AsyncMenuJob -Id $entry.Job.Id
            $out | Where-Object { $_ -is [string] } | Should -Be 'HELLO Ann'
        }

        It 'returns Write-Host text as information records' {
            $entry = Start-AsyncMenuAction -Node (New-TestNode SCRIPT './scripts/Get-Greeting.ps1') -RootDir $script:Root -Splat @{ Name = 'Ann' }
            Wait-TestJob $entry
            $info = Receive-AsyncMenuJob -Id $entry.Job.Id | Where-Object { $_ -is [System.Management.Automation.InformationRecord] }
            ($info | ForEach-Object { [string]$_.MessageData }) | Should -Contain 'info line'
        }

        It 'returns warnings and errors as records, without writing them to the console' {
            Set-Content -Path (Join-Path $script:Root 'scripts\Mixed.ps1') -Encoding UTF8 -Value @'
Write-Host 'host text'
'output'
Write-Warning 'careful'
Write-Error 'soft error'
'@
            $entry = Start-AsyncMenuAction -Node (New-TestNode SCRIPT './scripts/Mixed.ps1') -RootDir $script:Root
            Wait-TestJob $entry
            # Anything written to the host while receiving would land in this transcript-free
            # capture as well; 6>&1 catches host text, *>&1 the rest.
            $leaked = & { $null = Receive-AsyncMenuJob -Id $entry.Job.Id } *>&1
            $leaked | Should -BeNullOrEmpty
            $all = Receive-AsyncMenuJob -Id $entry.Job.Id
            ($all | Where-Object { $_ -is [System.Management.Automation.WarningRecord] }).Message | Should -Be 'careful'
            ($all | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }).Exception.Message | Should -Be 'soft error'
            ($all | Where-Object { $_ -is [System.Management.Automation.InformationRecord] }).MessageData | Should -Be 'host text'
            $all | Where-Object { $_ -is [string] } | Should -Be 'output'
        }

        It 'returns a failed job''s error even when the caller has ErrorActionPreference Stop' {
            $entry = Start-AsyncMenuAction -Node (New-TestNode SCRIPT './scripts/Fail.ps1') -RootDir $script:Root
            $null = Wait-Job -Job $entry.Job -Timeout 30
            $ErrorActionPreference = 'Stop'
            $errors = Receive-AsyncMenuJob -Id $entry.Job.Id | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }
            $ErrorActionPreference = 'Continue'
            ($errors | ForEach-Object { $_.ToString() }) -join ' ' | Should -Match 'failed on purpose'
        }

        It 'returns records in the order the job wrote them, across streams' {
            Set-Content -Path (Join-Path $script:Root 'scripts\Ordered.ps1') -Encoding UTF8 -Value @'
'out1'
Write-Verbose 'verbose1' -Verbose
Write-Host 'host1'
Write-Warning 'warn1'
'out2'
Write-Error 'err1'
$DebugPreference = 'Continue'; Write-Debug 'debug1'
'out3'
'@
            $entry = Start-AsyncMenuAction -Node (New-TestNode SCRIPT './scripts/Ordered.ps1') -RootDir $script:Root
            Wait-TestJob $entry
            Test-AsyncJobOrdered -Id $entry.Job.Id | Should -BeTrue
            $text = @(Receive-AsyncMenuJob -Id $entry.Job.Id | ForEach-Object {
                    if ($_ -is [System.Management.Automation.InformationRecord]) { [string]$_.MessageData }
                    elseif ($_.PSObject.Properties['Message'] -and $_ -isnot [string]) { [string]$_.Message }
                    else { [string]$_ }
                })
            $text -join ',' | Should -Be 'out1,verbose1,host1,warn1,out2,err1,debug1,out3'
            # -Skip returns only what comes after.
            @(Receive-AsyncMenuJob -Id $entry.Job.Id -Skip 6).Count | Should -Be 2
        }

        It 'does not use Receive-Job, so a job''s progress bars and host text are not replayed on the menu' {
            Set-Content -Path (Join-Path $script:Root 'scripts\Progress.ps1') -Encoding UTF8 -Value @'
Write-Progress -Activity 'Processing safes' -Status 'safe 12 of 40' -PercentComplete 35
'done'
'@
            $entry = Start-AsyncMenuAction -Node (New-TestNode SCRIPT './scripts/Progress.ps1') -RootDir $script:Root
            Wait-TestJob $entry
            Mock Receive-Job {}
            Receive-AsyncMenuJob -Id $entry.Job.Id | Should -Be 'done'
            Should -Invoke Receive-Job -Times 0
        }

        It 'reports the progress of a running job, and none once the activity completes' {
            Set-Content -Path (Join-Path $script:Root 'scripts\Progressing.ps1') -Encoding UTF8 -Value @'
Write-Progress -Activity 'Processing safes' -Status 'safe 12 of 40' -PercentComplete 35
while (-not (Test-Path -LiteralPath $env:PSYAMLTUI_TEST_GO)) { Start-Sleep -Milliseconds 50 }
Write-Progress -Activity 'Processing safes' -Completed
while (Test-Path -LiteralPath $env:PSYAMLTUI_TEST_GO) { Start-Sleep -Milliseconds 50 }
'@
            $go = Join-Path $TestDrive 'go.flag'
            $env:PSYAMLTUI_TEST_GO = $go
            try {
                $entry = Start-AsyncMenuAction -Node (New-TestNode SCRIPT './scripts/Progressing.ps1') -RootDir $script:Root
                $sw = [System.Diagnostics.Stopwatch]::StartNew()
                $info = $null
                while ($sw.Elapsed.TotalSeconds -lt 20) {
                    $info = Get-AsyncMenuJob | Where-Object Id -eq $entry.Job.Id
                    if ($info.Progress) { break }
                    Start-Sleep -Milliseconds 50
                }
                $info.Progress | Should -Be 'Processing safes: safe 12 of 40 35%'
                Set-Content -Path $go -Value 'x'
                $sw.Restart()
                while ($sw.Elapsed.TotalSeconds -lt 20 -and (Get-AsyncMenuJob | Where-Object Id -eq $entry.Job.Id).Progress) { Start-Sleep -Milliseconds 50 }
                (Get-AsyncMenuJob | Where-Object Id -eq $entry.Job.Id).Progress | Should -BeNullOrEmpty
                Remove-Item -LiteralPath $go
                Wait-TestJob $entry
            }
            finally {
                Remove-Item -LiteralPath $go -ErrorAction SilentlyContinue
                Remove-Item Env:\PSYAMLTUI_TEST_GO -ErrorAction SilentlyContinue
            }
        }

        It 'marks a finished job that wrote errors' {
            $entry = Start-AsyncMenuAction -Node (New-TestNode SCRIPT './scripts/Mixed.ps1') -RootDir $script:Root
            Wait-TestJob $entry
            (Get-AsyncMenuJob | Where-Object Id -eq $entry.Job.Id).HasErrors | Should -BeTrue
        }

        It 'can receive the same output more than once' {
            $entry = Start-AsyncMenuAction -Node (New-TestNode SCRIPT './scripts/Get-Greeting.ps1') -RootDir $script:Root -Splat @{ Name = 'Ann' }
            Wait-TestJob $entry
            $first = Receive-AsyncMenuJob -Id $entry.Job.Id | Where-Object { $_ -is [string] }
            $second = Receive-AsyncMenuJob -Id $entry.Job.Id | Where-Object { $_ -is [string] }
            $second | Should -Be $first
        }

        It 'reports a failing script as Failed with its error' {
            $entry = Start-AsyncMenuAction -Node (New-TestNode SCRIPT './scripts/Fail.ps1') -RootDir $script:Root
            $null = Wait-Job -Job $entry.Job -Timeout 30
            (Get-AsyncMenuJob | Where-Object Id -eq $entry.Job.Id).State | Should -Be 'Failed'
            $errors = Receive-AsyncMenuJob -Id $entry.Job.Id | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }
            ($errors | ForEach-Object { $_.ToString() }) -join ' ' | Should -Match 'failed on purpose'
        }

        It 'root-jails the script path before starting a job' {
            { Start-AsyncMenuAction -Node (New-TestNode SCRIPT '../Outside.ps1') -RootDir $script:Root } |
            Should -Throw -ExpectedMessage '*Security*'
            @(Get-AsyncMenuJob).Count | Should -Be 0
        }

        It 'runs an external script when AllowExternalScripts is set' {
            $entry = Start-AsyncMenuAction -Node (New-TestNode SCRIPT '../Outside.ps1') -RootDir $script:Root -AllowExternalScripts
            Wait-TestJob $entry
            Receive-AsyncMenuJob -Id $entry.Job.Id | Should -Contain 'outside ran'
        }

        It 'throws when the script does not exist' {
            { Start-AsyncMenuAction -Node (New-TestNode SCRIPT './scripts/Nope.ps1') -RootDir $script:Root } |
            Should -Throw -ExpectedMessage '*Script not found*'
        }
    }

    Context 'FUNCTION nodes' {
        It 're-creates a session-only function in the job and passes a SecureString intact' {
            $secret = ConvertTo-SecureString -String 'ab' -AsPlainText -Force
            $entry = Start-AsyncMenuAction -Node (New-TestNode FUNCTION 'Get-AsyncTestSecret') -RootDir $script:Root -Splat @{ Secret = $secret; Times = 2 }
            Wait-TestJob $entry
            Receive-AsyncMenuJob -Id $entry.Job.Id | Should -Be 'abab'
        }

        It 'runs a cmdlet' {
            $entry = Start-AsyncMenuAction -Node (New-TestNode FUNCTION 'Get-Date') -RootDir $script:Root -Splat @{ Year = 2001; Month = 2; Day = 3 }
            Wait-TestJob $entry
            (Receive-AsyncMenuJob -Id $entry.Job.Id | Where-Object { $_ -is [datetime] }).Year | Should -Be 2001
        }

        It 'throws when the function is not loaded' {
            { Start-AsyncMenuAction -Node (New-TestNode FUNCTION 'Invoke-NoSuchAsyncFn') -RootDir $script:Root } |
            Should -Throw -ExpectedMessage "*'Invoke-NoSuchAsyncFn' was not found*"
        }
    }

    Context 'Job registry' {
        It 'asks a job to stop without waiting, and shows Stopping until it has' {
            $entry = Start-AsyncMenuAction -Node (New-TestNode SCRIPT './scripts/Block.ps1') -RootDir $script:Root
            $deadline = [datetime]::Now.AddSeconds(10)
            while ([string]$entry.Job.State -ne 'Running' -and [datetime]::Now -lt $deadline) { Start-Sleep -Milliseconds 50 }
            Start-Sleep -Milliseconds 300

            $timer = [System.Diagnostics.Stopwatch]::StartNew()
            Stop-AsyncMenuJob -Id $entry.Job.Id
            $timer.Elapsed.TotalMilliseconds | Should -BeLessThan 1000 -Because 'stopping must not freeze the menu'
            (Get-AsyncMenuJob | Where-Object Id -eq $entry.Job.Id).State | Should -BeIn @('Stopping', 'Stopped')

            $null = Wait-Job -Job $entry.Job -Timeout 15
            (Get-AsyncMenuJob | Where-Object Id -eq $entry.Job.Id).State | Should -Be 'Stopped'
        }

        It 'shows jobs waiting for a free slot as Queued, and counts them as running' {
            $entries = 1..7 | ForEach-Object {
                Start-AsyncMenuAction -Node (New-TestNode FUNCTION 'Start-Sleep') -RootDir $script:Root -Splat @{ Seconds = 20 }
            }
            Start-Sleep -Milliseconds 500
            $queued = @(Get-AsyncMenuJob | Where-Object State -eq 'Queued')
            $queued.Count | Should -BeGreaterOrEqual 2
            $queued | ForEach-Object { $_.IsRunning | Should -BeTrue }
            @(Get-AsyncMenuJob | Where-Object State -eq 'NotStarted').Count | Should -Be 0
            # A queued job's time is its wait; once it runs, the clock restarts.
            $first = $queued[0]
            Stop-AsyncMenuJob
            $done = Get-AsyncMenuJob | Where-Object Id -eq $first.Id
            $done.Elapsed.TotalSeconds | Should -BeLessThan 5
            Remove-AsyncMenuJob -Force
        }

        It 'times a job from when it started running, not from when it was queued' {
            $blockers = 1..5 | ForEach-Object {
                Start-AsyncMenuAction -Node (New-TestNode FUNCTION 'Start-Sleep') -RootDir $script:Root -Splat @{ Seconds = 2 }
            }
            $late = Start-AsyncMenuAction -Node (New-TestNode FUNCTION 'Start-Sleep') -RootDir $script:Root -Splat @{ Seconds = 1 }
            $null = Wait-Job -Job $late.Job -Timeout 30
            $info = Get-AsyncMenuJob | Where-Object Id -eq $late.Job.Id
            $info.State | Should -Be 'Completed'
            $info.Elapsed.TotalSeconds | Should -BeLessThan 1.9 -Because 'the 2 seconds it waited in the queue are not run time'
            Remove-AsyncMenuJob -Force
        }

        It 'lists started jobs with their label, and filters to running ones' {
            $slow = Start-AsyncMenuAction -Node (New-TestNode SCRIPT './scripts/Slow.ps1' 'Slow one') -RootDir $script:Root
            $fast = Start-AsyncMenuAction -Node (New-TestNode SCRIPT './scripts/Get-Greeting.ps1' 'Fast one') -RootDir $script:Root -Splat @{ Name = 'x' }
            Wait-TestJob $fast

            $all = @(Get-AsyncMenuJob)
            $all.Count | Should -Be 2
            ($all | Where-Object Id -eq $slow.Job.Id).Label | Should -Be 'Slow one'

            $running = @(Get-AsyncMenuJob -Running)
            $running.Count | Should -Be 1
            $running[0].Label | Should -Be 'Slow one'
        }

        It 'stops running jobs' {
            $slow = Start-AsyncMenuAction -Node (New-TestNode SCRIPT './scripts/Slow.ps1') -RootDir $script:Root
            Stop-AsyncMenuJob
            $null = Wait-Job -Job $slow.Job -Timeout 10
            # Checked through the registry: ThreadJob can report an early stop as Failed.
            (Get-AsyncMenuJob | Where-Object Id -eq $slow.Job.Id).State | Should -Be 'Stopped'
            @(Get-AsyncMenuJob -Running).Count | Should -Be 0
        }

        It 'removes only finished jobs unless -Force is used' {
            $slow = Start-AsyncMenuAction -Node (New-TestNode SCRIPT './scripts/Slow.ps1') -RootDir $script:Root
            $fast = Start-AsyncMenuAction -Node (New-TestNode SCRIPT './scripts/Get-Greeting.ps1') -RootDir $script:Root -Splat @{ Name = 'x' }
            Wait-TestJob $fast

            Remove-AsyncMenuJob
            @(Get-AsyncMenuJob).Count | Should -Be 1
            Get-Job -Id $fast.Job.Id -ErrorAction SilentlyContinue | Should -BeNullOrEmpty

            Remove-AsyncMenuJob -Force
            @(Get-AsyncMenuJob).Count | Should -Be 0
            Get-Job -Id $slow.Job.Id -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        }

        It 'throws for an unknown job id' {
            { Receive-AsyncMenuJob -Id 999999 } | Should -Throw -ExpectedMessage '*No menu job*'
        }
    }

    Context 'Job session handoff (Start-Menu -JobSession)' {
        BeforeAll {
            Import-Module -Name $script:ApiModule -Force
            New-TestApiSession -User 'dan'
            # What Export would return, and the Import text, as Invoke-AsyncMenuSelection passes them.
            $script:State = @{ Session = (Get-TestApiSession); Module = $script:ApiModule }
            $script:ImportText = { param($State) Import-Module -Name $State.Module; Use-TestApiSession -Session $State.Session }.ToString()
        }
        AfterAll {
            Remove-Module -Name TestApi -ErrorAction SilentlyContinue
        }

        It 'without a handoff the job has no session (the problem this solves)' {
            $entry = Start-AsyncMenuAction -Node (New-TestNode FUNCTION 'Get-TestApiData') -RootDir $script:Root
            $null = Wait-Job -Job $entry.Job -Timeout 30
            (Receive-AsyncMenuJob -Id $entry.Job.Id | ForEach-Object { "$_" }) -join ' ' | Should -Match 'Not signed in'
        }

        It 'a module function gets the session, and loading its module first does not wipe it' {
            $entry = Start-AsyncMenuAction -Node (New-TestNode FUNCTION 'Get-TestApiData') -RootDir $script:Root `
                -SessionImport $script:ImportText -SessionState $script:State
            Wait-TestJob $entry
            $entry.Job.State | Should -Be 'Completed'
            Receive-AsyncMenuJob -Id $entry.Job.Id | Should -Be 'data for dan with tok-dan'
        }

        It 'a script that uses the module gets the session' {
            $entry = Start-AsyncMenuAction -Node (New-TestNode SCRIPT './scripts/Use-Api.ps1') -RootDir $script:Root `
                -SessionImport $script:ImportText -SessionState $script:State
            Wait-TestJob $entry
            Receive-AsyncMenuJob -Id $entry.Job.Id | Should -Be 'data for dan with tok-dan'
        }

        It 'fails the job with a clear message when Import throws' {
            $entry = Start-AsyncMenuAction -Node (New-TestNode FUNCTION 'Get-Date') -RootDir $script:Root `
                -SessionImport { throw 'token expired' }.ToString()
            $null = Wait-Job -Job $entry.Job -Timeout 30
            $entry.Job.State | Should -Be 'Failed'
            (Receive-AsyncMenuJob -Id $entry.Job.Id | ForEach-Object { "$_" }) -join ' ' | Should -Match 'Job session import failed.*token expired'
        }

        It 'fails the job when Import only writes an error, and does not run the call' {
            $entry = Start-AsyncMenuAction -Node (New-TestNode FUNCTION 'Write-Output') -RootDir $script:Root -Splat @{ InputObject = 'call ran' } `
                -SessionImport { Write-Error 'no such session' }.ToString()
            $null = Wait-Job -Job $entry.Job -Timeout 30
            $entry.Job.State | Should -Be 'Failed'
            $out = @(Receive-AsyncMenuJob -Id $entry.Job.Id | ForEach-Object { "$_" })
            ($out -join ' ') | Should -Match 'Job session import failed.*no such session'
            $out | Should -Not -Contain 'call ran'
        }

        It 'imports the -JobSession Modules in the job before Import runs' {
            $entry = Start-AsyncMenuAction -Node (New-TestNode SCRIPT './scripts/Use-Api.ps1') -RootDir $script:Root `
                -SessionModules @($script:ApiModule) -SessionImport { param($State) Use-TestApiSession -Session $State }.ToString() -SessionState (Get-TestApiSession)
            Wait-TestJob $entry
            Receive-AsyncMenuJob -Id $entry.Job.Id | Should -Be 'data for dan with tok-dan'
        }

        It 'fails the job naming the module when a -JobSession module cannot be imported' {
            $entry = Start-AsyncMenuAction -Node (New-TestNode FUNCTION 'Get-Date') -RootDir $script:Root -SessionModules @('No.Such.Module.Anywhere')
            $null = Wait-Job -Job $entry.Job -Timeout 30
            $entry.Job.State | Should -Be 'Failed'
            (Receive-AsyncMenuJob -Id $entry.Job.Id | ForEach-Object { "$_" }) -join ' ' | Should -Match "Job session module import failed \(Start-Menu -JobSession Modules, 'No.Such.Module.Anywhere'\)"
        }

        It 'explains an Import that imports a module folder instead of its file' {
            $versioned = Join-Path $TestDrive 'Versioned\1.2.3'
            $null = New-Item -Path $versioned -ItemType Directory -Force
            Set-Content -Path (Join-Path $versioned 'Versioned.psd1') -Value "@{ ModuleVersion = '1.2.3' }"
            $entry = Start-AsyncMenuAction -Node (New-TestNode FUNCTION 'Get-Date') -RootDir $script:Root `
                -SessionImport { param($State) Import-Module $State }.ToString() -SessionState $versioned
            $null = Wait-Job -Job $entry.Job -Timeout 30
            (Receive-AsyncMenuJob -Id $entry.Job.Id | ForEach-Object { "$_" }) -join ' ' | Should -Match 'not its folder'
        }

        It 'says Export returned nothing when Import then fails' {
            $entry = Start-AsyncMenuAction -Node (New-TestNode FUNCTION 'Get-Date') -RootDir $script:Root `
                -SessionImport { param($State) Use-TestApiSession -Session $State }.ToString() -SessionState $null -SessionExportEmpty
            $null = Wait-Job -Job $entry.Job -Timeout 30
            (Receive-AsyncMenuJob -Id $entry.Job.Id | ForEach-Object { "$_" }) -join ' ' | Should -Match 'Export returned nothing in the menu.*signed in'
        }

        It 'does not pass Import''s own output to the call''s output' {
            $entry = Start-AsyncMenuAction -Node (New-TestNode FUNCTION 'Write-Output') -RootDir $script:Root -Splat @{ InputObject = 'only this' } `
                -SessionImport { 'import chatter' }.ToString()
            Wait-TestJob $entry
            Receive-AsyncMenuJob -Id $entry.Job.Id | Should -Be 'only this'
        }
    }

    Context '-JobSession Modules' {
        BeforeAll {
            $script:Versioned = Join-Path $TestDrive 'Mods\Versioned\1.2.3'
            $null = New-Item -Path $script:Versioned -ItemType Directory -Force
            Set-Content -Path (Join-Path $script:Versioned 'Versioned.psd1') -Value "@{ ModuleVersion = '1.2.3' }"
            $script:Plain = Join-Path $TestDrive 'Mods\Plain'
            $null = New-Item -Path $script:Plain -ItemType Directory -Force
            Set-Content -Path (Join-Path $script:Plain 'Plain.psm1') -Value 'function Get-Plain { 1 }'
        }

        It 'accepts Modules alone, and Modules with Import' {
            { Assert-JobSession -JobSession @{ Modules = @('psPAS') } } | Should -Not -Throw
            { Assert-JobSession -JobSession @{ Modules = 'psPAS'; Import = { } } } | Should -Not -Throw
        }

        It 'rejects <Desc>' -TestCases @(
            @{ Desc = 'neither Modules nor Import'; Value = @{ }; Message = '*needs Import*or Modules*' }
            @{ Desc = 'Export without Import'; Value = @{ Modules = 'x'; Export = { 1 } }; Message = '*Export needs Import*' }
            @{ Desc = 'a Modules entry that is not a string'; Value = @{ Modules = @(1) }; Message = '*Modules must be module names or paths*' }
            @{ Desc = 'an unknown key'; Value = @{ Module = 'x'; Import = { } }; Message = "*unknown key 'Module'*" }
        ) {
            param($Value, $Message)
            { Assert-JobSession -JobSession $Value } | Should -Throw -ExpectedMessage $Message
        }

        It 'resolves a versioned module folder to its manifest' {
            Resolve-JobSessionModule -Modules @($script:Versioned) | Should -Be (Join-Path $script:Versioned 'Versioned.psd1')
        }

        It 'resolves a module folder to its module file, and keeps a file path' {
            Resolve-JobSessionModule -Modules @($script:Plain) | Should -Be (Join-Path $script:Plain 'Plain.psm1')
            Resolve-JobSessionModule -Modules @((Join-Path $script:Plain 'Plain.psm1')) | Should -Be (Join-Path $script:Plain 'Plain.psm1')
        }

        It 'resolves a loaded module to the file it was loaded from, so the job gets the same version' {
            Import-Module -Name $script:ApiModule -Force
            try { Resolve-JobSessionModule -Modules @('TestApi') | Should -Be $script:ApiModule }
            finally { Remove-Module -Name TestApi -ErrorAction SilentlyContinue }
        }

        It 'keeps the name of an installed module that is not loaded' {
            $saved = $env:PSModulePath
            try {
                $env:PSModulePath = (Join-Path $TestDrive 'Mods') + [System.IO.Path]::PathSeparator + $saved
                Resolve-JobSessionModule -Modules @('Plain') | Should -Be 'Plain'
            }
            finally { $env:PSModulePath = $saved }
        }

        It 'says what is wrong with <Desc>' -TestCases @(
            @{ Desc = 'an unknown name'; Value = 'No.Such.Module.Anywhere'; Message = "*no module named 'No.Such.Module.Anywhere' is loaded or installed*" }
            @{ Desc = 'a missing path'; Value = 'C:\nope\Missing.psd1'; Message = '*was not found*' }
            @{ Desc = 'a folder without a module file'; Value = 'FOLDER'; Message = '*has no module file named*' }
        ) {
            param($Value, $Message)
            if ($Value -eq 'FOLDER') { $Value = (New-Item -Path (Join-Path $TestDrive 'Mods\Empty') -ItemType Directory -Force).FullName }
            { Resolve-JobSessionModule -Modules @($Value) } | Should -Throw -ExpectedMessage $Message
        }
    }

    Context 'End to end with Get-RequiredParams' {
        It 'collects a missing mandatory param, converts YAML values, then runs in the background' {
            Mock Write-Host {}
            Mock Invoke-UIPrompt { @{ Name = 'Bea' } }
            $scriptPath = Join-Path $script:Root 'scripts\Get-Greeting.ps1'
            # Loud comes from YAML as the string 'true'.
            $splat = Get-RequiredParams -Name $scriptPath -PreSupplied @{ Loud = 'true' }

            $entry = Start-AsyncMenuAction -Node (New-TestNode SCRIPT './scripts/Get-Greeting.ps1') -RootDir $script:Root -Splat $splat
            Wait-TestJob $entry
            Receive-AsyncMenuJob -Id $entry.Job.Id | Where-Object { $_ -is [string] } | Should -Be 'HELLO Bea'
            Should -Invoke Invoke-UIPrompt -Times 1
        }
    }
}

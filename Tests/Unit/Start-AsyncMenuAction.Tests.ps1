BeforeDiscovery {
    # Windows PowerShell 5.1 needs Microsoft.PowerShell.ThreadJob installed; without
    # it only the 'not available' message can be tested.
    $script:NoThreadJob = $null -eq (Get-Command -Name 'Start-ThreadJob' -ErrorAction SilentlyContinue)
}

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
        It 'throws with install instructions when Start-ThreadJob is missing' {
            Mock Get-Command { $null } -ParameterFilter { $Name -eq 'Start-ThreadJob' }
            { Start-AsyncMenuAction -Node (New-TestNode SCRIPT './scripts/Get-Greeting.ps1') -RootDir $script:Root -Splat @{ Name = 'x' } } |
            Should -Throw -ExpectedMessage '*Install-Module Microsoft.PowerShell.ThreadJob*'
        }
    }

    Context 'SCRIPT nodes' -Skip:$script:NoThreadJob {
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

    Context 'FUNCTION nodes' -Skip:$script:NoThreadJob {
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

    Context 'Job registry' -Skip:$script:NoThreadJob {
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

    Context 'End to end with Get-RequiredParams' -Skip:$script:NoThreadJob {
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

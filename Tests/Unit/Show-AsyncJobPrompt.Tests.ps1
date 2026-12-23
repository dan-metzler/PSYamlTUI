#Requires -Version 5.1
<#
    Show-AsyncJobPrompt.Tests.ps1

    Questions a background job asks while it runs (Read-Host, Get-Credential,
    pause, confirmations, mandatory parameters of commands it calls) are passed
    to the menu by the job's PSYamlTUI.JobHost and answered there. These tests run
    real thread jobs; only the console (Read-AsyncAnswerLine, the credential
    prompt, drawing) is mocked.
#>
# Import at script level -- runs during Pester discovery so InModuleScope finds the module.
$script:_repoRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
$script:_modulePath = Join-Path -Path (Join-Path -Path $script:_repoRoot -ChildPath 'Source') -ChildPath 'PSYamlTUI.psd1'
Import-Module -Name $script:_modulePath -Force

AfterAll {
    Remove-Module -Name PSYamlTUI -ErrorAction SilentlyContinue
}

InModuleScope PSYamlTUI {
    Describe 'Questions from background jobs' {

        BeforeAll {
            $script:root = Join-Path $TestDrive 'menu'
            $null = New-Item -Path (Join-Path $script:root 'scripts') -ItemType Directory -Force
            $script:termProfile = [PSCustomObject]@{ UseUnicode = $false; UseAnsi = $false; ColorMethod = 'WriteHost'; Width = 80 }
            $script:chars = Get-CharacterSet -TerminalProfile $script:termProfile -Style 'ASCII'
            $script:theme = Get-ColorTheme

            # Starts a script, written from the given text, as an async menu job.
            function Start-AskingJob {
                param([string]$Code, [string]$Label = 'Asker')
                $name = 'job' + [guid]::NewGuid().ToString('N') + '.ps1'
                Set-Content -Path (Join-Path $script:root "scripts\$name") -Encoding UTF8 -Value $Code
                $node = [PSCustomObject]@{ NodeType = 'SCRIPT'; Label = $Label; Call = "./scripts/$name"; Params = @{} }
                Start-AsyncMenuAction -Node $node -RootDir $script:root
            }

            # Waits until the job asks something (returns the question) or ends ($null).
            function Wait-ForQuestion {
                param($Entry, [int]$Seconds = 20)
                $until = [datetime]::Now.AddSeconds($Seconds)
                while ([datetime]::Now -lt $until) {
                    $pending = $Entry.JobHost.JobUI.Pending
                    if ($null -ne $pending) { return $pending }
                    if ([string]$Entry.Job.State -notin @('NotStarted', 'Running')) { return $null }
                    Start-Sleep -Milliseconds 25
                }
                return $null
            }

            function Wait-JobEnd {
                param($Entry, [int]$Seconds = 20)
                $null = Wait-Job -Job $Entry.Job -Timeout $Seconds
                [string]$Entry.Job.State | Should -Not -BeIn @('NotStarted', 'Running') -Because 'the job should have finished'
            }

            function Get-JobText {
                param($Entry)
                (Receive-AsyncMenuJob -Id $Entry.Job.Id | ForEach-Object { "$_" }) -join ' | '
            }

            # Answers for Read-AsyncAnswerLine, in order. An exception is thrown instead.
            function Set-Answers {
                param([object[]]$Answers)
                $script:answers = [System.Collections.Queue]::new()
                foreach ($a in $Answers) { $script:answers.Enqueue($a) }
            }

            function Invoke-Questions {
                param($Entry, [int]$FollowUpMs = 3000)
                Invoke-AsyncJobQuestion -Id $Entry.Job.Id -Theme $script:theme -Chars $script:chars -TermProfile $script:termProfile -FollowUpMs $FollowUpMs
            }
        }

        BeforeEach {
            $script:shown = [System.Collections.Generic.List[string]]::new()
            $script:asked = [System.Collections.Generic.List[string]]::new()
            Mock Write-Host { $script:shown.Add([string]$Object) }
            Mock Write-BorderedText { $script:shown.Add("[box] $Title :: $Text") }
            Mock Clear-ConsoleSafe {}
            Mock Read-AsyncAnswerLine {
                $script:asked.Add($Prompt + $(if ($AsSecureString) { ' (masked)' } else { '' }))
                if ($script:answers.Count -eq 0) { throw 'the test ran out of answers' }
                $a = $script:answers.Dequeue()
                if ($a -is [System.Exception]) { throw $a }
                if ($AsSecureString) { return (ConvertTo-SecureString -String $a -AsPlainText -Force) }
                return $a
            }
            Set-Answers @()
        }

        AfterEach {
            Set-AsyncJobPromptAttached -Attached $true
            Remove-AsyncMenuJob -Force
        }

        Context 'The job host' {
            It 'gives each job its own host' {
                $a = Start-AskingJob '"a"'
                $b = Start-AskingJob '"b"'
                $a.JobHost | Should -Not -BeNullOrEmpty
                $a.JobHost | Should -BeOfType ([PSYamlTUI.JobHost])
                [object]::ReferenceEquals($a.JobHost, $b.JobHost) | Should -BeFalse
                Wait-JobEnd $a
                Wait-JobEnd $b
            }

            It 'keeps Write-Host text in the job''s output, as before' {
                $e = Start-AskingJob 'Write-Host "host text"; "output text"'
                Wait-JobEnd $e
                $records = @(Receive-AsyncMenuJob -Id $e.Job.Id)
                ($records | Where-Object { $_ -is [System.Management.Automation.InformationRecord] }).MessageData | Should -Be 'host text'
                $records -contains 'output text' | Should -BeTrue
            }

            It 'shows Waiting for input, with the question, while a job waits' {
                $e = Start-AskingJob '$n = Read-Host "Server name"; "got $n"'
                $q = Wait-ForQuestion $e
                $q.Kind | Should -Be 'Fields'
                $q.Fields[0].Name | Should -Be 'Server name'
                $info = Get-AsyncMenuJob | Where-Object { $_.Id -eq $e.Job.Id }
                $info.State | Should -Be 'Waiting for input'
                $info.IsRunning | Should -BeTrue
                $info.Prompt | Should -Be $q
                Get-AsyncWaitingCount | Should -Be 1
                @(Get-AsyncMenuJob -Running).Count | Should -Be 1
            }

            It 'carries on with the answer it is given' {
                $e = Start-AskingJob '$n = Read-Host "Server name"; "got $n"'
                $q = Wait-ForQuestion $e
                $e.JobHost.JobUI.Answer($q, @{ 'Server name' = 'web01' }) | Should -BeTrue
                Wait-JobEnd $e
                $e.Job.State | Should -Be 'Completed'
                Get-JobText $e | Should -Be 'got web01'
                Get-AsyncWaitingCount | Should -Be 0
            }

            It 'refuses an answer to a question that is no longer pending' {
                $e = Start-AskingJob '$a = Read-Host "First"; $b = Read-Host "Second"; "$a $b"'
                $first = Wait-ForQuestion $e
                $e.JobHost.JobUI.Answer($first, @{ First = '1' }) | Should -BeTrue
                $e.JobHost.JobUI.Answer($first, @{ First = 'again' }) | Should -BeFalse
                $second = $null
                for ($i = 0; $i -lt 400 -and ($null -eq $second -or [object]::ReferenceEquals($second, $first)); $i++) {
                    Start-Sleep -Milliseconds 25; $second = $e.JobHost.JobUI.Pending
                }
                $e.JobHost.JobUI.Answer($second, @{ Second = '2' }) | Should -BeTrue
                Wait-JobEnd $e
                Get-JobText $e | Should -Be '1 2'
                $e.JobHost.JobUI.AskedCount | Should -Be 2
            }

            It 'stops a job that is waiting for input, promptly, from the jobs screen' {
                $e = Start-AskingJob '$n = Read-Host "Name"; "after"'
                $null = Wait-ForQuestion $e
                Stop-AsyncMenuJob -Id $e.Job.Id
                $null = Wait-Job -Job $e.Job -Timeout 10
                (Get-AsyncMenuJob | Where-Object { $_.Id -eq $e.Job.Id }).State | Should -Be 'Stopped'
                Get-JobText $e | Should -Not -Match 'after'
            }

            It 'removes a waiting job with -Force without hanging' {
                $e = Start-AskingJob '$n = Read-Host "Name"; "after"'
                $null = Wait-ForQuestion $e
                $sw = [System.Diagnostics.Stopwatch]::StartNew()
                Remove-AsyncMenuJob -Force
                $sw.Elapsed.TotalSeconds | Should -BeLessThan 10
                @(Get-AsyncMenuJob).Count | Should -Be 0
            }

            It 'ends a waiting job with a clear error when the menu closes, instead of going on without the value' {
                $e = Start-AskingJob '$n = Read-Host "Name"; "went on with <$n>"'
                $null = Wait-ForQuestion $e
                Set-AsyncJobPromptAttached -Attached $false
                Wait-JobEnd $e
                $e.Job.State | Should -Be 'Failed'
                $text = Get-JobText $e
                $text | Should -Match "asked for input \('Name'\) after the menu closed"
                $text | Should -Not -Match 'went on'
            }

            It 'fails a question asked after the menu closed at once, and asks again once a menu is open' {
                Set-AsyncJobPromptAttached -Attached $false
                $closed = Start-AskingJob 'Start-Sleep -Milliseconds 200; $n = Read-Host "Name"; "went on"'
                Wait-JobEnd $closed
                $closed.Job.State | Should -Be 'Failed'

                Set-AsyncJobPromptAttached -Attached $true
                $open = Start-AskingJob '$n = Read-Host "Name"; "got $n"'
                $q = Wait-ForQuestion $open
                $q | Should -Not -BeNullOrEmpty
                $null = $open.JobHost.JobUI.Answer($q, @{ Name = 'x' })
                Wait-JobEnd $open
                Get-JobText $open | Should -Be 'got x'
            }

            It 'lets a script catch the error and carry on, as with any terminating error' {
                Set-AsyncJobPromptAttached -Attached $false
                $e = Start-AskingJob 'try { $n = Read-Host "Name" } catch { "no answer: handled" }; "after"'
                Wait-JobEnd $e
                Get-JobText $e | Should -Be 'no answer: handled | after'
            }

            It 'runs jobs without a host, as before, when ThreadJob has no -StreamingHost' {
                Mock Test-ThreadJobStreamingHost { $false }
                $e = Start-AskingJob '"plain"'
                $e.JobHost | Should -BeNullOrEmpty
                Wait-JobEnd $e
                Get-JobText $e | Should -Be 'plain'
                (Get-AsyncMenuJob | Where-Object { $_.Id -eq $e.Job.Id }).Prompt | Should -BeNullOrEmpty
            }

            It 'works for a function item from a module' {
                $modulePath = Join-Path $TestDrive 'AskMod\AskMod.psm1'
                $null = New-Item -Path (Split-Path $modulePath) -ItemType Directory -Force
                Set-Content -Path $modulePath -Encoding UTF8 -Value 'function Invoke-AskMod { $n = Read-Host "Module asks"; "module got $n" }'
                Import-Module $modulePath -Force
                try {
                    $node = [PSCustomObject]@{ NodeType = 'FUNCTION'; Label = 'Mod'; Call = 'Invoke-AskMod'; Params = @{} }
                    $e = Start-AsyncMenuAction -Node $node -RootDir $script:root
                    $q = Wait-ForQuestion $e
                    $q.Fields[0].Name | Should -Be 'Module asks'
                    $null = $e.JobHost.JobUI.Answer($q, @{ 'Module asks' = 'yes' })
                    Wait-JobEnd $e
                    Get-JobText $e | Should -Be 'module got yes'
                }
                finally { Remove-Module AskMod -ErrorAction SilentlyContinue }
            }
        }

        Context 'Asking the user (Invoke-AsyncJobQuestion)' {
            It 'asks a Read-Host question and the job gets the answer' {
                $e = Start-AskingJob '$n = Read-Host "Server name"; "got $n"'
                $null = Wait-ForQuestion $e
                Set-Answers @('web01')
                Invoke-Questions $e | Should -Be 'Answered'
                $script:asked | Should -Be @('Server name')
                Wait-JobEnd $e
                Get-JobText $e | Should -Be 'got web01'
            }

            It 'asks again, on the same screen, when the job did not accept the answer, with the job''s message above' {
                $e = Start-AskingJob @'
do {
    $server = Read-Host 'Server name'
    $ok = $server -like 'web*'
    if (-not $ok) { Write-Host "Can't reach $server, try again." }
} until ($ok)
"using $server"
'@
                $null = Wait-ForQuestion $e
                Set-Answers @('db99', 'web01')
                Invoke-Questions $e | Should -Be 'Answered'
                $script:asked | Should -Be @('Server name', 'Server name')
                $retryNote = $script:shown.IndexOf("  Can't reach db99, try again.")
                $retryNote | Should -BeGreaterThan -1 -Because 'the job''s message is shown above the repeated question'
                Wait-JobEnd $e
                Get-JobText $e | Should -Match 'using web01'
            }

            It 'shows only the last lines of a long output' {
                $e = Start-AskingJob '1..20 | ForEach-Object { Write-Host "line $_" }; $n = Read-Host "Go"; "ok"'
                $null = Wait-ForQuestion $e
                Set-Answers @('y')
                $null = Invoke-AsyncJobQuestion -Id $e.Job.Id -Theme $script:theme -Chars $script:chars -OutputLines 3 -FollowUpMs 0
                $script:shown | Should -Contain '  line 20'
                $script:shown | Should -Contain '  line 18'
                $script:shown | Should -Not -Contain '  line 17'
                ($script:shown -join "`n") | Should -Match '17 earlier line'
            }

            It 'leaves the question waiting on Esc' {
                $e = Start-AskingJob '$n = Read-Host "Name"; "got $n"'
                $null = Wait-ForQuestion $e
                Set-Answers @([System.OperationCanceledException]::new('Esc'))
                Invoke-Questions $e | Should -Be 'Later'
                (Get-AsyncMenuJob | Where-Object { $_.Id -eq $e.Job.Id }).State | Should -Be 'Waiting for input'

                Set-Answers @('later answer')
                Invoke-Questions $e | Should -Be 'Answered'
                Wait-JobEnd $e
                Get-JobText $e | Should -Be 'got later answer'
            }

            It 'returns None for a job that is not waiting' {
                $e = Start-AskingJob '"quiet"'
                Wait-JobEnd $e
                Invoke-Questions $e -FollowUpMs 0 | Should -Be 'None'
            }

            It 'reads Read-Host -AsSecureString masked' {
                $e = Start-AskingJob '$s = Read-Host "PIN" -AsSecureString; "pin " + [System.Net.NetworkCredential]::new("", $s).Password'
                $null = Wait-ForQuestion $e
                Set-Answers @('1234')
                $null = Invoke-Questions $e -FollowUpMs 0
                $script:asked | Should -Be @('PIN (masked)')
                Wait-JobEnd $e
                Get-JobText $e | Should -Be 'pin 1234'
            }

            It 'asks for a credential (Get-Credential) with the credential prompt' {
                Mock Invoke-CredentialPrompt { [pscredential]::new('ann', (ConvertTo-SecureString 'pw' -AsPlainText -Force)) }
                $e = Start-AskingJob '$c = Get-Credential -UserName "ann" -Message "Sign in to the API"; "cred " + $c.UserName + "/" + $c.GetNetworkCredential().Password'
                $null = Wait-ForQuestion $e
                $null = Invoke-Questions $e -FollowUpMs 0
                Should -Invoke Invoke-CredentialPrompt -Times 1 -ParameterFilter { $UserName -eq 'ann' }
                ($script:shown -join "`n") | Should -Match 'Sign in to the API'
                Wait-JobEnd $e
                Get-JobText $e | Should -Be 'cred ann/pw'
            }

            It 'answers pause' {
                $e = Start-AskingJob 'pause; "after pause"'
                $q = Wait-ForQuestion $e
                $q.Fields[0].Name | Should -Match 'Press Enter to continue'
                Set-Answers @('')
                $null = Invoke-Questions $e -FollowUpMs 0
                Wait-JobEnd $e
                Get-JobText $e | Should -Be 'after pause'
            }

            It 'answers $Host.UI.ReadLine()' {
                $e = Start-AskingJob '$t = $Host.UI.ReadLine(); "read $t"'
                $q = Wait-ForQuestion $e
                $q.Kind | Should -Be 'Line'
                Set-Answers @('raw text')
                $null = Invoke-Questions $e -FollowUpMs 0
                Wait-JobEnd $e
                Get-JobText $e | Should -Be 'read raw text'
            }

            It 'asks a mandatory parameter of a command the job calls, converting to its type and asking again on a bad value' {
                $e = Start-AskingJob 'function Get-Twice { param([Parameter(Mandatory)][int]$Count) $Count * 2 }; "twice " + (Get-Twice)'
                $q = Wait-ForQuestion $e
                $q.Fields[0].TypeName | Should -Be 'System.Int32'
                Set-Answers @('abc', '21')
                $null = Invoke-Questions $e -FollowUpMs 0
                $script:asked | Should -Be @('Count', 'Count')
                $script:shown | Should -Contain "  Cannot convert 'abc' to Int32."
                Wait-JobEnd $e
                Get-JobText $e | Should -Be 'twice 42'
            }

            It 'asks an array parameter one element at a time until an empty line' {
                $e = Start-AskingJob 'function Get-Sum { param([Parameter(Mandatory)][int[]]$N) ($N | Measure-Object -Sum).Sum }; "sum " + (Get-Sum)'
                $null = Wait-ForQuestion $e
                Set-Answers @('1', '2', '4', '')
                $null = Invoke-Questions $e -FollowUpMs 0
                $script:asked | Should -Be @('N[0]', 'N[1]', 'N[2]', 'N[3]')
                Wait-JobEnd $e
                Get-JobText $e | Should -Be 'sum 7'
            }

            It 'shows a parameter''s help message on !?' {
                $e = Start-AskingJob 'function Get-Env { param([Parameter(Mandatory, HelpMessage = "dev, test or prod")][string]$Name) "env $Name" }; Get-Env'
                $null = Wait-ForQuestion $e
                Set-Answers @('!?', 'prod')
                $null = Invoke-Questions $e -FollowUpMs 0
                $script:shown | Should -Contain '(Type !? for Help.)'
                $script:shown | Should -Contain 'dev, test or prod'
                Wait-JobEnd $e
                Get-JobText $e | Should -Be 'env prod'
            }
        }

        Context 'Confirmations (PromptForChoice)' {
            BeforeAll {
                $script:confirmCode = @'
function Remove-Thing {
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param()
    if ($PSCmdlet.ShouldProcess('thing')) { 'removed' } else { 'kept' }
}
Remove-Thing
'@
            }

            It 'answers <Answers> -> <Expected>' -TestCases @(
                @{ Answers = @('y'); Expected = 'removed' }
                @{ Answers = @('N'); Expected = 'kept' }
                @{ Answers = @(''); Expected = 'removed' }            # the default (Yes)
                @{ Answers = @('No'); Expected = 'kept' }             # the whole label
                @{ Answers = @('z', 'y'); Expected = 'removed' }      # not a choice: asked again
                @{ Answers = @('?', 'n'); Expected = 'kept' }         # help, then a choice
            ) {
                param($Answers, $Expected)
                $e = Start-AskingJob $script:confirmCode
                $q = Wait-ForQuestion $e
                $q.Kind | Should -Be 'Choice'
                Set-Answers $Answers
                $null = Invoke-Questions $e -FollowUpMs 0
                Wait-JobEnd $e
                Get-JobText $e | Should -Be $Expected
            }

            It 'shows the choices like the console does, without Suspend' {
                $e = Start-AskingJob $script:confirmCode
                $null = Wait-ForQuestion $e
                Set-Answers @('y')
                $null = Invoke-Questions $e -FollowUpMs 0
                $hint = $script:shown | Where-Object { $_ -like '`[Y`] Yes*' } | Select-Object -First 1
                $hint | Should -Be '[Y] Yes  [A] Yes to All  [N] No  [L] No to All  [?] Help (default is "Y")'
                ($script:shown -join "`n") | Should -Match 'Are you sure you want to perform this action\?'
                ($script:shown -join "`n") | Should -Not -Match 'Suspend'
            }

            It 'asks the confirmation Remove-Item makes for a folder with files' {
                $dir = Join-Path $TestDrive ('full' + [guid]::NewGuid().ToString('N'))
                $null = New-Item -Path (Join-Path $dir 'f.txt') -ItemType File -Force
                $e = Start-AskingJob "Remove-Item -LiteralPath '$dir'; 'removed: ' + -not (Test-Path -LiteralPath '$dir')"
                $null = Wait-ForQuestion $e
                Set-Answers @('a')
                $null = Invoke-Questions $e -FollowUpMs 0
                Wait-JobEnd $e
                Get-JobText $e | Should -Be 'removed: True'
            }
        }

        Context 'Code that reads the console directly (Get-AsyncConsoleRead)' {
            It 'finds <Code>' -TestCases @(
                @{ Code = '$k = [Console]::ReadKey($true)'; Text = '[Console]::ReadKey($true)' }
                @{ Code = '$l = [System.Console]::ReadLine()'; Text = '[System.Console]::ReadLine()' }
                @{ Code = '$c = [console]::Read()'; Text = '[console]::Read()' }
                @{ Code = '$null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")'; Text = '$Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")' }
                @{ Code = "function Wait-Key {`n  [Console]::ReadKey()`n}`nWait-Key"; Text = '[Console]::ReadKey()' }
            ) {
                param($Code, $Text)
                $path = Join-Path $TestDrive 'reads.ps1'
                Set-Content -Path $path -Value "'start'`n$Code" -Encoding UTF8
                $found = Get-AsyncConsoleRead -Path $path
                $found.Text | Should -Be $Text
                $found.Line | Should -BeGreaterThan 1
            }

            It 'finds nothing in <Desc>' -TestCases @(
                @{ Desc = 'Read-Host, Get-Credential and pause'; Code = '$n = Read-Host "x"; $c = Get-Credential; pause' }
                @{ Desc = 'console writes and KeyAvailable'; Code = '[Console]::WriteLine("x"); if ([Console]::KeyAvailable) { }' }
                @{ Desc = '$Host.UI.ReadLine()'; Code = '$t = $Host.UI.ReadLine()' }
                @{ Desc = 'a ReadKey method on another object'; Code = '$reader.ReadKey()' }
            ) {
                param($Code)
                $path = Join-Path $TestDrive 'clean.ps1'
                Set-Content -Path $path -Value $Code -Encoding UTF8
                Get-AsyncConsoleRead -Path $path | Should -BeNullOrEmpty
            }

            It 'searches a function''s own code, and skips cmdlets' {
                function global:Wait-AsyncTestKey { $null = [Console]::ReadKey($true) }
                try {
                    (Get-AsyncConsoleRead -Command (Get-Command Wait-AsyncTestKey)).Text | Should -Be '[Console]::ReadKey($true)'
                    Get-AsyncConsoleRead -Command (Get-Command Get-Date) | Should -BeNullOrEmpty
                }
                finally { Remove-Item Function:\Wait-AsyncTestKey -ErrorAction SilentlyContinue }
            }
        }

        Context 'Helpers' {
            It 'labels <Label> as <Plain> with key <Key>' -TestCases @(
                @{ Label = '&Yes'; Plain = 'Yes'; Key = 'Y' }
                @{ Label = 'Yes to &All'; Plain = 'Yes to All'; Key = 'A' }
                @{ Label = 'No'; Plain = 'No'; Key = 'N' }
                @{ Label = 'R&&D'; Plain = 'R&D'; Key = 'R' }
            ) {
                param($Label, $Plain, $Key)
                Get-AsyncPromptLabel -Label $Label | Should -Be $Plain
                Get-AsyncChoiceHotkey -Label $Label | Should -Be $Key
            }

            It 'converts typed text to the asked type: <Text> as <TypeName>' -TestCases @(
                @{ Text = '42'; TypeName = 'System.Int32'; Expected = 42 }
                @{ Text = 'abc'; TypeName = 'System.String'; Expected = 'abc' }
                @{ Text = 'x'; TypeName = 'Some.Unknown.Type'; Expected = 'x' }
                @{ Text = 'true'; TypeName = 'System.Boolean'; Expected = $true }
            ) {
                param($Text, $TypeName, $Expected)
                $value = ConvertTo-AsyncPromptValue -Text $Text -TypeName $TypeName
                $value | Should -Be $Expected
                if ($TypeName -eq 'System.Int32') { $value | Should -BeOfType ([int]) }
            }

            It 'says when text cannot be converted' {
                { ConvertTo-AsyncPromptValue -Text 'abc' -TypeName 'System.Int32' } | Should -Throw -ExpectedMessage "Cannot convert 'abc' to Int32."
            }

            It 'compiles the job host once and reports it usable' {
                Initialize-AsyncJobHost | Should -BeTrue
                Initialize-AsyncJobHost | Should -BeTrue
                [PSYamlTUI.JobHost]::Revision | Should -Be 2
            }
        }
    }
}

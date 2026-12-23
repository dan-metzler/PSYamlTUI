#Requires -Version 5.1
# Import at script level -- this runs during Pester discovery so InModuleScope finds the module.
$script:_repoRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
$script:_modulePath = Join-Path -Path (Join-Path -Path $script:_repoRoot -ChildPath 'Source') -ChildPath 'PSYamlTUI.psd1'
Import-Module -Name $script:_modulePath -Force

AfterAll {
    Remove-Module -Name PSYamlTUI -ErrorAction SilentlyContinue
}

InModuleScope PSYamlTUI {
    Describe 'Async menu items' {

        BeforeAll {
            $script:bindings = @{
                Up     = [System.ConsoleKey]::UpArrow
                Down   = [System.ConsoleKey]::DownArrow
                Select = [System.ConsoleKey]::Enter
                Back   = @([System.ConsoleKey]::Escape, 'B')
                Quit   = 'Q'
                Home   = 'H'
            }
            $script:termProfile = [PSCustomObject]@{ UseUnicode = $false; UseAnsi = $false; ColorMethod = 'WriteHost'; Width = 80 }
            $script:chars = Get-CharacterSet -TerminalProfile $script:termProfile -Style 'ASCII'
            $script:theme = Get-ColorTheme

            function New-Key {
                param([char]$Char = [char]0, [System.ConsoleKey]$Key)
                [System.ConsoleKeyInfo]::new($Char, $Key, $false, $false, $false)
            }
            function New-CharKey {
                param([char]$Char)
                [System.ConsoleKeyInfo]::new($Char, [System.ConsoleKey]([int][char]::ToUpperInvariant($Char)), $false, $false, $false)
            }
            # Feeds Read-ConsoleKey (blocking and -NonBlocking) from a queue.
            function Set-KeyQueue {
                param([object[]]$Keys)
                $script:KeyQueue = [System.Collections.Queue]::new()
                foreach ($k in $Keys) { $script:KeyQueue.Enqueue($k) }
            }
            function New-AsyncNode {
                param([string]$Label = 'Slow job', [hashtable]$Params = @{})
                [PSCustomObject]@{
                    NodeType = 'FUNCTION'; Label = $Label; Description = $null; Details = $null; Hotkey = $null
                    Call = 'Invoke-SlowThing'; Params = $Params; Confirm = $false; Async = $true; Before = @()
                }
            }
            function New-JobInfo {
                param([int]$Id, [string]$Label, [string]$State = 'Running')
                [PSCustomObject]@{
                    Id = $Id; Label = $Label; State = $State; IsRunning = ($State -eq 'Running')
                    HasErrors = $false; Started = [datetime]::Now; Elapsed = [timespan]::FromSeconds(5)
                }
            }
        }

        BeforeEach {
            Mock Write-Host {}
            Mock Write-BorderedText {}
            Mock Clear-ConsoleSafe {}
            Mock Start-Sleep {}
            Mock Read-ConsoleKey {
                if ($script:KeyQueue.Count -eq 0) {
                    if ($NonBlocking) { return $null }
                    throw 'test ran out of keys'
                }
                $script:KeyQueue.Dequeue()
            }
            Set-KeyQueue @()
        }

        Describe 'Test-MenuHasAsync' {
            It 'finds an async item nested in a branch' {
                $tree = @([PSCustomObject]@{ NodeType = 'BRANCH'; Children = @((New-AsyncNode)) })
                Test-MenuHasAsync -Items $tree | Should -BeTrue
            }

            It 'is false for a menu without async items' {
                $tree = @([PSCustomObject]@{ NodeType = 'FUNCTION'; Async = $false }, [PSCustomObject]@{ NodeType = 'EXIT' })
                Test-MenuHasAsync -Items $tree | Should -BeFalse
            }
        }

        Describe 'Add-AsyncJobsBinding' {
            It 'adds J when the menu has async items' {
                $result = Add-AsyncJobsBinding -KeyBindings $script:bindings -Items @((New-AsyncNode))
                $result['Jobs'] | Should -Be 'J'
                $script:bindings.ContainsKey('Jobs') | Should -BeFalse -Because 'the caller hashtable must not change'
            }

            It 'adds nothing when the menu has no async items' {
                $result = Add-AsyncJobsBinding -KeyBindings $script:bindings -Items @([PSCustomObject]@{ NodeType = 'EXIT' })
                $result.ContainsKey('Jobs') | Should -BeFalse
            }

            It 'keeps a Jobs key the caller chose' {
                $custom = $script:bindings.Clone()
                $custom['Jobs'] = 'K'
                (Add-AsyncJobsBinding -KeyBindings $custom -Items @((New-AsyncNode)))['Jobs'] | Should -Be 'K'
            }

            It 'warns and adds nothing when J is already bound' {
                $taken = $script:bindings.Clone()
                $taken['Home'] = 'J'
                Mock Write-Warning {}
                $result = Add-AsyncJobsBinding -KeyBindings $taken -Items @((New-AsyncNode))
                $result.ContainsKey('Jobs') | Should -BeFalse
                Should -Invoke Write-Warning -Times 1
            }
        }

        Describe 'Key bindings and footer' {
            It 'accepts Jobs as a key binding action' {
                $b = $script:bindings.Clone()
                $b['Jobs'] = 'J'
                { Assert-KeyBindings -Bindings $b } | Should -Not -Throw
            }

            It 'shows the Jobs key in the footer only when bound' {
                $b = $script:bindings.Clone()
                Get-FooterText -Bindings $b | Should -Not -Match 'Jobs'
                $b['Jobs'] = 'J'
                Get-FooterText -Bindings $b | Should -Match '\[J\] Jobs'
                Get-FooterText -Bindings $b -IndexNavigation | Should -Match '\[J\] Jobs'
            }
        }

        Describe 'Invoke-AsyncMenuSelection' {
            BeforeEach {
                Mock Assert-ThreadJobAvailable {}
                Mock Resolve-AsyncMenuTarget { [PSCustomObject]@{ Target = 'Invoke-SlowThing'; Command = $null } }
            }

            It 'collects parameters from the YAML values, then starts the job' {
                Mock Get-RequiredParams { @{ Server = 'web01'; Count = 3 } }
                Mock Start-AsyncMenuAction { [PSCustomObject]@{ Label = 'Slow job'; Job = [PSCustomObject]@{ Id = 7 } } }
                Set-KeyQueue @((New-CharKey 'x'))

                $entry = Invoke-AsyncMenuSelection -Node (New-AsyncNode -Params @{ Server = 'web01' }) -RootDir $TestDrive `
                    -Theme $script:theme -Chars $script:chars -TermProfile $script:termProfile

                $entry.Job.Id | Should -Be 7
                Should -Invoke Get-RequiredParams -Times 1 -ParameterFilter { $Name -eq 'Invoke-SlowThing' -and $PreSupplied['Server'] -eq 'web01' }
                Should -Invoke Start-AsyncMenuAction -Times 1 -ParameterFilter { $Splat['Count'] -eq 3 }
                Should -Invoke Write-Host -ParameterFilter { $Object -like '*job #7*' }
            }

            It 'says the job is queued when it has to wait for a free slot' {
                Mock Get-RequiredParams { @{} }
                Mock Start-AsyncMenuAction { [PSCustomObject]@{ Label = 'Slow job'; Job = [PSCustomObject]@{ Id = 8; State = 'NotStarted' } } }
                Mock Start-Sleep {}
                Set-KeyQueue @((New-CharKey 'x'))

                $null = Invoke-AsyncMenuSelection -Node (New-AsyncNode) -RootDir $TestDrive `
                    -Theme $script:theme -Chars $script:chars -TermProfile $script:termProfile

                Should -Invoke Write-Host -ParameterFilter { $Object -like '*Queued as job #8*5 at a time*' }
                Should -Invoke Write-Host -Times 0 -ParameterFilter { $Object -like '*Started in the background*' }
            }

            It 'returns to the menu at once, without starting anything, when a prompt is cancelled' {
                Mock Get-RequiredParams { throw [System.OperationCanceledException]::new('Cancelled at the prompt for ''Server''.') }
                Mock Start-AsyncMenuAction {}

                $entry = Invoke-AsyncMenuSelection -Node (New-AsyncNode) -RootDir $TestDrive `
                    -Theme $script:theme -Chars $script:chars -TermProfile $script:termProfile

                $entry | Should -BeNullOrEmpty
                Should -Invoke Start-AsyncMenuAction -Times 0
                Should -Invoke Read-ConsoleKey -Times 0 -Because 'cancelling needs no extra key press'
            }

            It 'shows the error and starts nothing when a value is invalid' {
                Mock Get-RequiredParams { throw "Cannot validate argument on parameter 'Color'." }
                Mock Start-AsyncMenuAction {}
                Set-KeyQueue @((New-CharKey 'x'))

                $entry = Invoke-AsyncMenuSelection -Node (New-AsyncNode) -RootDir $TestDrive `
                    -Theme $script:theme -Chars $script:chars -TermProfile $script:termProfile

                $entry | Should -BeNullOrEmpty
                Should -Invoke Start-AsyncMenuAction -Times 0
                Should -Invoke Write-Host -ParameterFilter { $Object -like "*Not started: Cannot validate argument on parameter 'Color'*" }
            }

            It 'shows the ThreadJob install message when ThreadJob is missing' {
                Mock Assert-ThreadJobAvailable { throw 'Async menu actions need the ThreadJob module.' }
                Mock Get-RequiredParams {}
                Set-KeyQueue @((New-CharKey 'x'))

                $null = Invoke-AsyncMenuSelection -Node (New-AsyncNode) -RootDir $TestDrive `
                    -Theme $script:theme -Chars $script:chars -TermProfile $script:termProfile

                Should -Invoke Get-RequiredParams -Times 0 -Because 'nothing should be asked when the job cannot start'
                Should -Invoke Write-Host -ParameterFilter { $Object -like '*Not started: Async menu actions need the ThreadJob module.*' }
            }
        }

        Describe 'Confirm-AsyncMenuQuit' {
            It 'quits without asking when no job is running' {
                Mock Get-AsyncMenuJob { }
                Confirm-AsyncMenuQuit -Theme $script:theme -Chars $script:chars | Should -BeTrue
                Should -Invoke Read-ConsoleKey -Times 0
            }

            It 'goes back to the menu on Esc' {
                Mock Get-AsyncMenuJob { New-JobInfo -Id 1 -Label 'A' }
                Set-KeyQueue @((New-Key -Key Escape))
                Confirm-AsyncMenuQuit -Theme $script:theme -Chars $script:chars | Should -BeFalse
            }

            It 'stops the jobs and quits on S' {
                Mock Get-AsyncMenuJob { New-JobInfo -Id 1 -Label 'A' }
                Mock Stop-AsyncMenuJob {}
                Set-KeyQueue @((New-CharKey 's'))
                Confirm-AsyncMenuQuit -Theme $script:theme -Chars $script:chars | Should -BeTrue
                Should -Invoke Stop-AsyncMenuJob -Times 1
            }

            It 'leaves the jobs running, notes how many, and quits on L' {
                Mock Get-AsyncMenuJob { New-JobInfo -Id 1 -Label 'A'; New-JobInfo -Id 2 -Label 'B' }
                Mock Stop-AsyncMenuJob {}
                $script:YamlTUI_JobsLeftRunning = 0
                Set-KeyQueue @((New-CharKey 'l'))
                Confirm-AsyncMenuQuit -Theme $script:theme -Chars $script:chars | Should -BeTrue
                $script:YamlTUI_JobsLeftRunning | Should -Be 2
                Should -Invoke Stop-AsyncMenuJob -Times 0
            }

            It 'waits on W until the jobs finish, then quits' {
                $script:polls = 0
                Mock Get-AsyncMenuJob {
                    $script:polls++
                    if ($script:polls -le 3) { New-JobInfo -Id 1 -Label 'A' }
                }
                Set-KeyQueue @((New-CharKey 'w'))
                Confirm-AsyncMenuQuit -Theme $script:theme -Chars $script:chars | Should -BeTrue
            }

            It 'stops waiting on Esc and asks again' {
                Mock Get-AsyncMenuJob { New-JobInfo -Id 1 -Label 'A' }
                # W starts waiting, Esc stops waiting, Esc again goes back to the menu.
                Set-KeyQueue @((New-CharKey 'w'), (New-Key -Key Escape), (New-Key -Key Escape))
                Confirm-AsyncMenuQuit -Theme $script:theme -Chars $script:chars | Should -BeFalse
            }
        }

        Describe 'Show-AsyncJobScreen' {
            BeforeEach {
                # Registry order is oldest first; the screen lists newest first.
                Mock Get-AsyncMenuJob { New-JobInfo -Id 1 -Label 'Old'; New-JobInfo -Id 2 -Label 'New' -State 'Completed' }
                Mock Show-AsyncJobOutput {}
                Mock Stop-AsyncMenuJob {}
                Mock Remove-AsyncMenuJob {}
            }

            It 'shows the output of the selected job (newest first)' {
                Set-KeyQueue @((New-Key -Key Enter), (New-Key -Key DownArrow), (New-Key -Key Enter), (New-Key -Key Escape))
                Show-AsyncJobScreen -Theme $script:theme -Chars $script:chars -KeyBindings $script:bindings
                Should -Invoke Show-AsyncJobOutput -Times 1 -ParameterFilter { $Id -eq 2 }
                Should -Invoke Show-AsyncJobOutput -Times 1 -ParameterFilter { $Id -eq 1 }
            }

            It 'redraws when the last running job finishes, without a key press' {
                $script:listCalls = 0
                Mock Get-AsyncMenuJob {
                    $script:listCalls++
                    $state = if ($script:listCalls -le 3) { 'Running' } else { 'Completed' }
                    New-JobInfo -Id 1 -Label 'Only' -State $state
                }
                $script:polls = 0
                Mock Read-ConsoleKey {
                    $script:polls++
                    if ($script:polls -lt 10) { return $null }
                    New-Key -Key Escape
                }
                Mock Start-Sleep {}
                $script:headers = [System.Collections.Generic.List[string]]::new()
                Mock Write-BorderedText { $script:headers.Add($Text) }

                Show-AsyncJobScreen -Theme $script:theme -Chars $script:chars -KeyBindings $script:bindings

                $script:headers[-1] | Should -Be '0 running, 1 finished'
            }

            It 'stops the selected job on S' {
                Set-KeyQueue @((New-Key -Key DownArrow), (New-CharKey 's'), (New-Key -Key Escape))
                Show-AsyncJobScreen -Theme $script:theme -Chars $script:chars -KeyBindings $script:bindings
                Should -Invoke Stop-AsyncMenuJob -Times 1 -ParameterFilter { $Id -eq 1 }
            }

            It 'clears finished jobs on C' {
                Set-KeyQueue @((New-CharKey 'c'), (New-CharKey 'b'))
                Show-AsyncJobScreen -Theme $script:theme -Chars $script:chars -KeyBindings $script:bindings
                Should -Invoke Remove-AsyncMenuJob -Times 1
            }

            It 'returns on the Jobs key too' {
                $b = $script:bindings.Clone()
                $b['Jobs'] = 'J'
                Set-KeyQueue @((New-CharKey 'j'))
                { Show-AsyncJobScreen -Theme $script:theme -Chars $script:chars -KeyBindings $b } | Should -Not -Throw
            }

            It 'says when there are no jobs' {
                Mock Get-AsyncMenuJob { }
                Set-KeyQueue @((New-Key -Key Enter), (New-Key -Key Escape))
                Show-AsyncJobScreen -Theme $script:theme -Chars $script:chars -KeyBindings $script:bindings
                Should -Invoke Show-AsyncJobOutput -Times 0
                Should -Invoke Write-Host -ParameterFilter { $Object -like '*No background jobs yet*' }
            }
        }

        Describe 'Show-AsyncJobOutput' {
            It 'shows messages, output, warnings and errors' {
                Mock Get-AsyncMenuJob { New-JobInfo -Id 4 -Label 'Mixed' -State 'Completed' }
                Mock Receive-AsyncMenuJob {
                    'the output'
                    [System.Management.Automation.ErrorRecord]::new([System.Exception]::new('it broke'), 'Id', 'NotSpecified', $null)
                    [System.Management.Automation.WarningRecord]::new('careful')
                    [System.Management.Automation.InformationRecord]::new('host text', 'src')
                }
                $script:shown = [System.Collections.Generic.List[string]]::new()
                Mock Write-Host { $script:shown.Add([string]$Object) }
                Set-KeyQueue @((New-CharKey 'x'))
                Show-AsyncJobOutput -Id 4 -Theme $script:theme -Chars $script:chars
                $text = $script:shown -join "`n"
                $text | Should -Match 'host text'
                $text | Should -Match 'the output'
                $text | Should -Match 'WARNING: careful'
                $text | Should -Match 'Error: it broke'
                $text.IndexOf('host text') | Should -BeLessThan $text.IndexOf('the output')
                $text.IndexOf('the output') | Should -BeLessThan $text.IndexOf('Error: it broke')
            }

            It 'says when a finished job wrote nothing' {
                Mock Get-AsyncMenuJob { New-JobInfo -Id 5 -Label 'Quiet' -State 'Completed' }
                Mock Receive-AsyncMenuJob { }
                Set-KeyQueue @((New-CharKey 'x'))
                Show-AsyncJobOutput -Id 5 -Theme $script:theme -Chars $script:chars
                Should -Invoke Write-Host -ParameterFilter { $Object -like '*(no output)*' }
            }
        }

        Describe 'Show-MenuFrame with async items' {
            BeforeAll {
                $script:jobBindings = $script:bindings.Clone()
                $script:jobBindings['Jobs'] = 'J'
            }

            BeforeEach {
                Mock Write-MenuFrame {}
                Mock Invoke-MenuAction {}
                Mock Invoke-AsyncMenuSelection {}
                Mock Show-AsyncJobScreen {}
                $script:YamlTUI_Quit = $false
                $script:YamlTUI_Home = $false
            }

            It 'starts an async item in the background instead of running it' {
                $menu = [PSCustomObject]@{ Title = 'T'; Items = @((New-AsyncNode)) }
                Set-KeyQueue @((New-Key -Key Enter), (New-CharKey 'q'))
                Show-MenuFrame -MenuData $menu -RootDir $TestDrive -TermProfile $script:termProfile -Chars $script:chars `
                    -KeyBindings $script:jobBindings -Theme $script:theme -IsRoot
                Should -Invoke Invoke-AsyncMenuSelection -Times 1 -ParameterFilter { $JobsKey -eq 'J' }
                Should -Invoke Invoke-MenuAction -Times 0
            }

            It 'runs the before hooks and the confirm prompt first' {
                $node = New-AsyncNode
                $node.Confirm = $true
                $menu = [PSCustomObject]@{ Title = 'T'; Items = @($node) }
                # Enter selects, N declines the confirm prompt, Q quits.
                Set-KeyQueue @((New-Key -Key Enter), (New-CharKey 'n'), (New-CharKey 'q'))
                Show-MenuFrame -MenuData $menu -RootDir $TestDrive -TermProfile $script:termProfile -Chars $script:chars `
                    -KeyBindings $script:jobBindings -Theme $script:theme -IsRoot
                Should -Invoke Invoke-AsyncMenuSelection -Times 0
            }

            It 'still runs items without async in the foreground' {
                $node = New-AsyncNode
                $node.Async = $false
                $menu = [PSCustomObject]@{ Title = 'T'; Items = @($node) }
                Set-KeyQueue @((New-Key -Key Enter), (New-CharKey 'x'), (New-CharKey 'q'))
                Show-MenuFrame -MenuData $menu -RootDir $TestDrive -TermProfile $script:termProfile -Chars $script:chars `
                    -KeyBindings $script:jobBindings -Theme $script:theme -IsRoot
                Should -Invoke Invoke-MenuAction -Times 1
                Should -Invoke Invoke-AsyncMenuSelection -Times 0
            }

            It 'opens the jobs screen on the Jobs key' {
                $menu = [PSCustomObject]@{ Title = 'T'; Items = @((New-AsyncNode)) }
                Set-KeyQueue @((New-CharKey 'j'), (New-CharKey 'q'))
                Show-MenuFrame -MenuData $menu -RootDir $TestDrive -TermProfile $script:termProfile -Chars $script:chars `
                    -KeyBindings $script:jobBindings -Theme $script:theme -IsRoot
                Should -Invoke Show-AsyncJobScreen -Times 1
            }

            It 'stays in the menu when the quit question is answered with Esc' {
                $menu = [PSCustomObject]@{ Title = 'T'; Items = @((New-AsyncNode)) }
                $script:quitAnswers = [System.Collections.Queue]::new(@($false, $true))
                Mock Confirm-AsyncMenuQuit { $script:quitAnswers.Dequeue() }
                Set-KeyQueue @((New-CharKey 'q'), (New-CharKey 'q'))
                Show-MenuFrame -MenuData $menu -RootDir $TestDrive -TermProfile $script:termProfile -Chars $script:chars `
                    -KeyBindings $script:jobBindings -Theme $script:theme -IsRoot
                Should -Invoke Confirm-AsyncMenuQuit -Times 2
                $script:YamlTUI_Quit | Should -BeTrue
            }

            It 'asks before an EXIT item quits too' {
                $exit = [PSCustomObject]@{ NodeType = 'EXIT'; Label = 'Exit'; Description = $null; Hotkey = $null; Before = @() }
                $menu = [PSCustomObject]@{ Title = 'T'; Items = @($exit) }
                Mock Confirm-AsyncMenuQuit { $true }
                Set-KeyQueue @((New-Key -Key Enter))
                Show-MenuFrame -MenuData $menu -RootDir $TestDrive -TermProfile $script:termProfile -Chars $script:chars `
                    -KeyBindings $script:jobBindings -Theme $script:theme -IsRoot
                Should -Invoke Confirm-AsyncMenuQuit -Times 1
                $script:YamlTUI_Quit | Should -BeTrue
            }
        }
    }
}

#Requires -Version 5.1
<#
    AsyncActions.Tests.ps1

    End to end: a menu file with 'async: true' items is read, items are selected
    through Show-MenuFrame (key presses fed through the Read-ConsoleKey wrapper),
    parameters are collected by Get-RequiredParams, and real thread jobs run the
    calls. Only the console input and drawing are mocked.
#>
# Import at script level -- runs during Pester discovery so InModuleScope finds the module.
$script:_repoRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
$script:_modulePath = Join-Path -Path (Join-Path -Path $script:_repoRoot -ChildPath 'Source') -ChildPath 'PSYamlTUI.psd1'
Import-Module -Name $script:_modulePath -Force

AfterAll {
    Remove-Item -Path Function:\Invoke-AsyncIntegrationTarget -ErrorAction SilentlyContinue
    Remove-Module -Name PSYamlTUI -ErrorAction SilentlyContinue
}

InModuleScope PSYamlTUI {
    # Windows PowerShell 5.1 needs Microsoft.PowerShell.ThreadJob installed. (Checked
    # inline: InModuleScope does not see the test file's own variables.)
    Describe 'Async menu items, end to end' -Skip:($null -eq (Get-Command -Name 'Start-ThreadJob' -ErrorAction SilentlyContinue)) {

        BeforeAll {
            function global:Invoke-AsyncIntegrationTarget {
                [CmdletBinding()]
                param([Parameter(Mandatory)][string]$Server, [switch]$Loud)
                "deploy $Server loud=$($Loud.IsPresent)"
            }

            $script:menuRoot = Join-Path -Path $TestDrive -ChildPath 'menu'
            $null = New-Item -Path (Join-Path $script:menuRoot 'scripts') -ItemType Directory -Force
            Set-Content -Path (Join-Path $script:menuRoot 'scripts\Greet.ps1') -Encoding UTF8 -Value @'
param([Parameter(Mandatory)][string]$Name, [int]$Times = 1)
(1..$Times | ForEach-Object { "hello $Name" }) -join ' '
'@
            $script:menuPath = Join-Path $script:menuRoot 'menu.yaml'
            Set-Content -Path $script:menuPath -Encoding UTF8 -Value @'
menu:
  title: "Async"
  items:
    - label: "Deploy"
      async: true
      call: "Invoke-AsyncIntegrationTarget"
      params:
        Loud: true
    - label: "Greet"
      async: true
      call: "./scripts/Greet.ps1"
      params:
        Name: "Ann"
        Times: "2"
    - label: "Exit"
      exit: true
'@

            $script:termProfile = [PSCustomObject]@{ UseUnicode = $false; UseAnsi = $false; ColorMethod = 'WriteHost'; Width = 80 }
            $script:chars = Get-CharacterSet -TerminalProfile $script:termProfile -Style 'ASCII'
            $script:theme = Get-ColorTheme
            $script:bindings = @{
                Up     = [System.ConsoleKey]::UpArrow
                Down   = [System.ConsoleKey]::DownArrow
                Select = [System.ConsoleKey]::Enter
                Back   = @([System.ConsoleKey]::Escape, 'B')
                Quit   = 'Q'
                Home   = 'H'
            }

            function New-Key {
                param([char]$Char = [char]0, [System.ConsoleKey]$Key)
                [System.ConsoleKeyInfo]::new($Char, $Key, $false, $false, $false)
            }

            function Invoke-TestMenu {
                param([object[]]$Keys)
                $script:KeyQueue = [System.Collections.Queue]::new()
                foreach ($k in $Keys) { $script:KeyQueue.Enqueue($k) }
                $menuData = Read-MenuFile -Path $script:menuPath
                $bindings = Add-AsyncJobsBinding -KeyBindings $script:bindings -Items @($menuData.Items)
                Show-MenuFrame -MenuData $menuData -RootDir $script:menuRoot -TermProfile $script:termProfile `
                    -Chars $script:chars -KeyBindings $bindings -Theme $script:theme -IsRoot
            }
        }

        BeforeEach {
            Mock Write-Host {}
            Mock Write-MenuFrame {}
            Mock Write-BorderedText {}
            Mock Clear-ConsoleSafe {}
            Mock Test-RequiredParamConsole { $false }
            Mock Invoke-MenuAction { throw 'async items must not run in the foreground' }
            Mock Read-ConsoleKey {
                if ($script:KeyQueue.Count -eq 0) {
                    if ($NonBlocking) { return $null }
                    throw 'test ran out of keys'
                }
                $k = $script:KeyQueue.Dequeue()
                # Before quitting, let the jobs finish so the quit question is not needed.
                if ([string]$k.KeyChar -eq 'q') {
                    foreach ($e in (Get-AsyncJobRegistry).ToArray()) { $null = Wait-Job -Job $e.Job -Timeout 30 }
                }
                $k
            }
            $script:YamlTUI_Quit = $false
            $script:YamlTUI_Home = $false
        }

        AfterEach {
            Remove-AsyncMenuJob -Force
        }

        It 'binds the Jobs key because the menu has async items' {
            $menuData = Read-MenuFile -Path $script:menuPath
            (Add-AsyncJobsBinding -KeyBindings $script:bindings -Items @($menuData.Items))['Jobs'] | Should -Be 'J'
        }

        It 'prompts for a missing value, converts YAML values, and runs both items as jobs' {
            Mock Invoke-UIPrompt { @{ Server = 'web01' } }
            Invoke-TestMenu -Keys @(
                (New-Key -Key Enter)                      # Deploy: prompts for Server
                (New-Key -Char 'x' -Key X)                # dismiss "Started ..."
                (New-Key -Key DownArrow)
                (New-Key -Key Enter)                      # Greet: everything supplied
                (New-Key -Char 'x' -Key X)
                (New-Key -Char 'q' -Key Q)
            )

            Should -Invoke Invoke-UIPrompt -Times 1
            $jobs = @(Get-AsyncMenuJob)
            $jobs.Count | Should -Be 2
            foreach ($j in $jobs) {
                $j.State | Should -Be 'Completed' -Because "job '$($j.Label)' said: $((Receive-AsyncMenuJob -Id $j.Id) -join ' | ')"
            }
            (Receive-AsyncMenuJob -Id $jobs[0].Id) | Should -Be 'deploy web01 loud=True'
            (Receive-AsyncMenuJob -Id $jobs[1].Id) | Should -Be 'hello Ann hello Ann'
            $script:YamlTUI_Quit | Should -BeTrue
        }

        It 'starts nothing and goes straight back to the menu when a prompt is cancelled' {
            Mock Invoke-UIPrompt { throw [System.OperationCanceledException]::new('Cancelled at the prompt for ''Server''.') }
            Invoke-TestMenu -Keys @(
                (New-Key -Key Enter)                      # Deploy: the prompt is cancelled
                (New-Key -Char 'q' -Key Q)                # no extra key press needed first
            )
            @(Get-AsyncMenuJob).Count | Should -Be 0
            $script:YamlTUI_Quit | Should -BeTrue
        }

        It 'shows the binder error and starts nothing for a bad YAML value' {
            $bad = (Get-Content -Path $script:menuPath -Raw) -replace 'Times: "2"', 'Times: "two"'
            $badPath = Join-Path $script:menuRoot 'bad.menu.yaml'
            Set-Content -Path $badPath -Value $bad -Encoding UTF8
            $script:KeyQueue = [System.Collections.Queue]::new(@(
                    (New-Key -Key DownArrow), (New-Key -Key Enter), (New-Key -Char 'x' -Key X), (New-Key -Char 'q' -Key Q)))
            $menuData = Read-MenuFile -Path $badPath
            Show-MenuFrame -MenuData $menuData -RootDir $script:menuRoot -TermProfile $script:termProfile `
                -Chars $script:chars -KeyBindings $script:bindings -Theme $script:theme -IsRoot

            @(Get-AsyncMenuJob).Count | Should -Be 0
            Should -Invoke Write-Host -ParameterFilter { $Object -like "*Not started: Cannot process argument transformation on parameter 'Times'*" }
        }
    }
}

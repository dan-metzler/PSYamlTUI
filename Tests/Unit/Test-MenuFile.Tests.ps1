#Requires -Version 5.1
# Import at script level -- runs during Pester discovery so InModuleScope finds the module.
$script:_repoRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
$script:_modulePath = Join-Path -Path (Join-Path -Path $script:_repoRoot -ChildPath 'Source') -ChildPath 'PSYamlTUI.psd1'
Import-Module -Name $script:_modulePath -Force

AfterAll {
    Remove-Item -Path Function:\Invoke-TmfThing, Function:\Test-TmfHook -ErrorAction SilentlyContinue
    Remove-Module -Name PSYamlTUI -ErrorAction SilentlyContinue
}

Describe 'Test-MenuFile' {
    BeforeAll {
        # Again at run time: other test files remove the module when they finish.
        $script:repoRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
        Import-Module -Name (Join-Path $script:repoRoot 'Source\PSYamlTUI.psd1') -Force

        function global:Invoke-TmfThing { param([string]$Server, [string]$Source, [switch]$Force) "$Server" }
        function global:Test-TmfHook { param([string]$Role) $true }

        # Writes a menu (and any extra files) into a new folder; returns the menu path.
        function New-TestMenu {
            param([string]$Yaml, [hashtable]$Files = @{})
            $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $null = New-Item -Path (Join-Path $dir 'scripts') -ItemType Directory -Force
            Set-Content -Path (Join-Path $dir 'scripts\Ok.ps1') -Encoding UTF8 -Value 'param([string]$Name, [int]$Count = 1) "hi $Name"'
            foreach ($f in $Files.Keys) {
                $target = Join-Path $dir $f
                $null = New-Item -Path (Split-Path $target) -ItemType Directory -Force
                Set-Content -Path $target -Encoding UTF8 -Value $Files[$f]
            }
            $path = Join-Path $dir 'menu.yaml'
            Set-Content -Path $path -Encoding UTF8 -Value $Yaml
            return $path
        }

        function Get-IssueText {
            param($Result, [string]$Severity)
            @($Result.Issues | Where-Object { $_.Severity -eq $Severity } | ForEach-Object { "$($_.Item): $($_.Message)" })
        }
    }

    Context 'A clean menu' {
        It 'is valid with no issues, and counts every item at every level' {
            $path = New-TestMenu @'
menu:
  title: T
  items:
    - label: Script
      call: ./scripts/Ok.ps1
      params:
        Name: x
        Count: 2
    - label: Tools
      children:
        - label: Function
          call: Invoke-TmfThing
          params:
            Server: web01
            Force: true
          before:
            hook: Test-TmfHook
            params:
              Role: admin
    - label: Exit
      exit: true
'@
            $r = Test-MenuFile -Path $path
            $r.IsValid | Should -BeTrue
            $r.Issues | Should -BeNullOrEmpty
            $r.ItemCount | Should -Be 4
            $r.Path | Should -Be $path
            $r.PSObject.TypeNames | Should -Contain 'PSYamlTUI.MenuTestResult'
            Test-MenuFile -Path $path -Quiet | Should -BeTrue
        }

        It 'accepts a parameter prefix or alias, as PowerShell does' {
            $path = New-TestMenu "menu:`n  items:`n    - label: D`n      call: Get-Date`n      params:`n        Form: 'yyyy'`n    - label: P`n      call: Get-Process`n      params:`n        ProcessName: x"
            # -Form is a unique prefix of -Format; -ProcessName is an alias of Get-Process -Name.
            (Test-MenuFile -Path $path).IsValid | Should -BeTrue
        }

        It 'skips the parameter check for commands with dynamic parameters' {
            $path = New-TestMenu "menu:`n  items:`n    - label: L`n      call: Get-ChildItem`n      params:`n        File: true"
            (Test-MenuFile -Path $path).IsValid | Should -BeTrue
        }

        It 'uses vars.yaml next to the menu and -Context for tokens' {
            $path = New-TestMenu -Yaml "menu:`n  items:`n    - label: '{{who}}'`n      call: '{{dir}}/Ok.ps1'" -Files @{ 'vars.yaml' = "vars:`n  dir: ./scripts`n  who: vars" }
            $r = Test-MenuFile -Path $path -Context @{ who = 'context' }
            $r.IsValid | Should -BeTrue
        }

        It 'does not leave the import cache of a running session changed' {
            InModuleScope PSYamlTUI { $script:YamlTUI_ImportCache = @{ marker = 1 } }
            $null = Test-MenuFile -Path (New-TestMenu "menu:`n  items:`n    - label: E`n      exit: true")
            InModuleScope PSYamlTUI { $script:YamlTUI_ImportCache['marker'] | Should -Be 1 }
        }
    }

    Context 'Errors' {
        It 'reports a menu file that does not load, as one error' {
            $path = New-TestMenu "items:`n  - label: x"
            $r = Test-MenuFile -Path $path
            $r.IsValid | Should -BeFalse
            $r.Errors.Count | Should -Be 1
            $r.Errors[0] | Should -Match "must have a top-level 'menu' key"
            Test-MenuFile -Path $path -Quiet | Should -BeFalse
        }

        It 'reports a missing file' {
            (Test-MenuFile -Path (Join-Path $TestDrive 'nope.yaml')).Errors[0] | Should -Match 'Menu file not found'
        }

        It 'reports <Desc>' -TestCases @(
            @{ Desc = 'a call with a pipeline'; Item = "label: P`n      call: 'Get-Process | Sort-Object'"; Match = 'pipeline or shell operator' }
            @{ Desc = 'a two-character hotkey'; Item = "label: H`n      hotkey: ab`n      call: Get-Date"; Match = 'hotkey must be a single character' }
            @{ Desc = 'a missing script'; Item = "label: M`n      call: ./scripts/Missing.ps1"; Match = 'M: Script not found' }
            @{ Desc = 'a script outside the menu folder'; Item = "label: O`n      call: ../Outside.ps1"; Match = "O: Security: script path '../Outside.ps1' resolves outside" }
            @{ Desc = 'an unknown parameter of a script'; Item = "label: S`n      call: ./scripts/Ok.ps1`n      params:`n        Nmae: x"; Match = "S: params: 'Nmae' is not a parameter of './scripts/Ok.ps1'" }
            @{ Desc = 'an unknown parameter of a function'; Item = "label: F`n      call: Invoke-TmfThing`n      params:`n        Servr: x"; Match = "F: params: 'Servr' is not a parameter of 'Invoke-TmfThing'" }
            @{ Desc = 'an unknown parameter of a cmdlet'; Item = "label: C`n      call: Get-Date`n      params:`n        Formt: x"; Match = "C: params: 'Formt' is not a parameter" }
            @{ Desc = 'an ambiguous parameter prefix'; Item = "label: A`n      call: Invoke-TmfThing`n      params:`n        S: x"; Match = 'A: params: .*ambiguous' }
            @{ Desc = 'an unknown parameter of a hook'; Item = "label: K`n      call: Get-Date`n      before:`n        hook: Test-TmfHook`n        params:`n          Rank: x"; Match = "K: params: 'Rank' is not a parameter of hook 'Test-TmfHook'" }
            @{ Desc = 'an async script that reads the console'; Item = "label: R`n      async: true`n      call: ./scripts/Keys.ps1"; Match = 'R: async item reads keys from the console directly \(\[Console\]::ReadKey\(\) on line 2\)' }
        ) {
            param($Item, $Match)
            $path = New-TestMenu -Yaml "menu:`n  items:`n    - $Item" -Files @{ 'scripts\Keys.ps1' = "'start'`n[Console]::ReadKey()" }
            $r = Test-MenuFile -Path $path
            $r.IsValid | Should -BeFalse
            ($r.Errors -join "`n") | Should -Match $Match
        }

        It 'tells to pass -AllowExternalScripts to Test-MenuFile for a script outside the menu folder' {
            $path = New-TestMenu "menu:`n  items:`n    - label: O`n      call: ../Outside.ps1"
            $outside = Join-Path (Split-Path (Split-Path $path)) 'Outside.ps1'
            Set-Content -Path $outside -Value '"out"'
            $message = (Test-MenuFile -Path $path).Errors[0]
            $message | Should -BeLike "*($outside)*"
            $message | Should -BeLike '*pass -AllowExternalScripts to Test-MenuFile too.'
        }

        It 'allows a script outside the menu folder with -AllowExternalScripts' {
            $path = New-TestMenu "menu:`n  items:`n    - label: O`n      call: ../Outside.ps1"
            Set-Content -Path (Join-Path (Split-Path (Split-Path $path)) 'Outside.ps1') -Value '"out"'
            (Test-MenuFile -Path $path -AllowExternalScripts).IsValid | Should -BeTrue
        }

        It 'reports key bindings Start-Menu would reject' {
            $path = New-TestMenu "menu:`n  items:`n    - label: E`n      exit: true"
            $r = Test-MenuFile -Path $path -KeyBindings @{ Up = 'U'; Jump = 'J' }
            $r.IsValid | Should -BeFalse
            ($r.Errors -join ' ') | Should -Match '-KeyBindings:'
        }

        It 'does not flag a console read in an item that is not async' {
            $path = New-TestMenu -Yaml "menu:`n  items:`n    - label: R`n      call: ./scripts/Keys.ps1" -Files @{ 'scripts\Keys.ps1' = '[Console]::ReadKey()' }
            (Test-MenuFile -Path $path).IsValid | Should -BeTrue
        }
    }

    Context 'Warnings' {
        It 'reports unknown keys, with a hint for wrong case, at every level and in imported files' {
            $path = New-TestMenu -Yaml @'
menu:
  title: T
  colour: red
  items:
    - label: A
      call: Get-Date
      asynch: true
      Hotkey: x
      before:
        - hook: Test-TmfHook
          parms: {}
    - label: Sub
      import: ./menus/sub.yaml
extra: 1
'@ -Files @{ 'menus\sub.yaml' = "items:`n  - label: Inner`n    call: Get-Date`n    cofirm: true`nother: 2" }
            $r = Test-MenuFile -Path $path
            $r.IsValid | Should -BeTrue -Because 'unknown keys are warnings'
            $w = Get-IssueText $r 'Warning'
            $w | Should -Contain ": unknown top-level key 'extra' in menu.yaml; only 'menu' is read."
            $w | Should -Contain ": unknown key 'colour' under 'menu' in menu.yaml; only 'title' and 'items' are read."
            ($w -join "`n") | Should -Match "A: unknown key 'asynch' in menu.yaml is ignored\. Known keys: label, "
            $w | Should -Contain "A: unknown key 'Hotkey' in menu.yaml is ignored. Keys are lower case: use 'hotkey'."
            $w | Should -Contain "A: unknown key 'parms' in a 'before' hook in menu.yaml is ignored. Hook keys: hook, params."
            ($w -join "`n") | Should -Match "Sub > Inner: unknown key 'cofirm' in sub.yaml"
            ($w -join "`n") | Should -Match "Sub: unknown top-level key 'other' in imported file sub.yaml"
        }

        It 'reads keys of a file with unquoted tokens' {
            $path = New-TestMenu -Yaml "menu:`n  items:`n    - label: T`n      call: {{fn}}`n      typo: 1" -Files @{ 'vars.yaml' = "vars:`n  fn: Get-Date" }
            ((Test-MenuFile -Path $path).Warnings -join ' ') | Should -Match "unknown key 'typo'"
        }

        It 'reports functions and hooks not loaded in this session' {
            $path = New-TestMenu "menu:`n  items:`n    - label: F`n      call: Invoke-NotLoadedAnywhere`n    - label: H`n      call: Get-Date`n      before: Test-NotLoadedHook"
            $r = Test-MenuFile -Path $path
            $r.IsValid | Should -BeTrue
            $w = Get-IssueText $r 'Warning'
            ($w -join "`n") | Should -Match "F: function 'Invoke-NotLoadedAnywhere' is not loaded in this session"
            ($w -join "`n") | Should -Match "H: before hook 'Test-NotLoadedHook' is not loaded in this session"
        }

        It 'reports two items at one level with the same hotkey, not the same hotkey at different levels' {
            $path = New-TestMenu @'
menu:
  items:
    - label: One
      hotkey: a
      call: Get-Date
    - label: Two
      hotkey: A
      call: Get-Date
    - label: Sub
      children:
        - label: Three
          hotkey: a
          call: Get-Date
'@
            $w = @(Get-IssueText (Test-MenuFile -Path $path) 'Warning')
            $w | Should -HaveCount 1
            $w[0] | Should -Be "Two: hotkey 'A' is also used by 'One' at the same level; only one of them can work."
        }

        It 'reports a hotkey hidden by a bound key, the Jobs key included when the menu has async items' {
            $path = New-TestMenu "menu:`n  items:`n    - label: Quitter`n      hotkey: q`n      call: Get-Date`n    - label: Jumper`n      hotkey: j`n      call: Get-Date`n    - label: Bg`n      async: true`n      call: Get-Date"
            $w = Get-IssueText (Test-MenuFile -Path $path) 'Warning'
            ($w -join "`n") | Should -Match "Quitter: hotkey 'q' is bound to Quit"
            ($w -join "`n") | Should -Match "Jumper: hotkey 'j' is bound to Jobs"
        }

        It 'checks hotkeys against the launcher''s own bindings' {
            $path = New-TestMenu "menu:`n  items:`n    - label: Back up`n      hotkey: b`n      call: Get-Date"
            (Test-MenuFile -Path $path).Warnings | Should -HaveCount 1
            $own = @{ Up = [ConsoleKey]::UpArrow; Down = [ConsoleKey]::DownArrow; Select = [ConsoleKey]::Enter; Back = [ConsoleKey]::Escape; Quit = 'Q'; Home = 'H' }
            (Test-MenuFile -Path $path -KeyBindings $own).Warnings | Should -BeNullOrEmpty
        }
    }

    Context '-JobSession' {
        BeforeAll {
            $script:apiModule = Join-Path $TestDrive 'TmfApi\TmfApi.psm1'
            $null = New-Item -Path (Split-Path $script:apiModule) -ItemType Directory -Force
            Set-Content -Path $script:apiModule -Encoding UTF8 -Value @'
function New-TmfSession { param([string]$User) $script:Session = [PSCustomObject]@{ User = $User } }
function Get-TmfSession { $script:Session }
function Use-TmfSession { param([Parameter(Mandatory)][object]$Session) $script:Session = $Session }
Export-ModuleMember -Function *
'@
            $script:menu = New-TestMenu "menu:`n  items:`n    - label: E`n      exit: true"
        }
        AfterEach {
            Remove-Module -Name TmfApi -ErrorAction SilentlyContinue
        }

        It 'finds nothing wrong with a handoff that works' {
            Import-Module $script:apiModule -Force
            New-TmfSession -User 'dan'
            $r = Test-MenuFile -Path $script:menu -JobSession @{ Modules = @('TmfApi'); Export = { Get-TmfSession }; Import = { param($S) Use-TmfSession -Session $S } }
            $r.Issues | ForEach-Object { "$($_.Severity): $($_.Message)" } | Should -BeNullOrEmpty
            InModuleScope PSYamlTUI { @(Get-AsyncMenuJob).Count | Should -Be 0 -Because 'the test job is removed' }
        }

        It 'warns when Export returns nothing, and reports the Import that then fails' {
            Import-Module $script:apiModule -Force
            $r = Test-MenuFile -Path $script:menu -JobSession @{ Modules = @('TmfApi'); Export = { Get-TmfSession }; Import = { param($S) Use-TmfSession -Session $S } }
            ($r.Warnings -join ' ') | Should -Match 'Export returned nothing'
            ($r.Errors -join ' ') | Should -Match 'did not work in a test background job: Job session import failed.*Export returned nothing'
        }

        It 'reports <Desc>' -TestCases @(
            @{ Desc = 'a value Start-Menu would reject'; Value = @{ Export = { 1 } }; Match = 'needs Import' }
            @{ Desc = 'a module that is not installed'; Value = @{ Modules = 'No.Such.Module.Anywhere' }; Match = "no module named 'No.Such.Module.Anywhere'" }
            @{ Desc = 'an Export that throws'; Value = @{ Export = { throw 'not signed in' }; Import = { } }; Match = '-JobSession Export failed: not signed in' }
            @{ Desc = 'an Import that asks a question'; Value = @{ Import = { $null = Read-Host 'Token' } }; Match = 'did not work in a test background job' }
        ) {
            param($Value, $Match)
            $r = Test-MenuFile -Path $script:menu -JobSession $Value
            $r.IsValid | Should -BeFalse
            ($r.Errors -join ' ') | Should -Match $Match
        }
    }

    Context 'The example menus' {
        It 'finds nothing wrong with <Name> when loaded as its launcher does' -TestCases @(
            @{ Name = 'simple'; Launcher = 'Simple-Example.ps1' }
            @{ Name = 'intermediate'; Launcher = 'Intermediate-Example.ps1' }
            @{ Name = 'advanced'; Launcher = 'Advanced-Example.ps1' }
        ) {
            param($Name, $Launcher)
            $fixtures = Join-Path $script:repoRoot 'Docs\Examples\Fixtures'
            $menu = Join-Path $fixtures "menus\$Name.menu.yaml"
            $testArgs = @{ Path = $menu; Context = @{ currentUser = 'tester' } }
            $vars = Join-Path $fixtures "vars\$Name.vars.yaml"
            if (Test-Path $vars) { $testArgs['VarsPath'] = $vars }

            # The key bindings the launcher passes, read from its own text.
            $launcherText = Get-Content -Path (Join-Path $script:repoRoot "Docs\Examples\MenuLaunchers\$Launcher") -Raw
            $m = [regex]::Match($launcherText, '(?s)\$keyBindings\s*=\s*(@\{.*?\n\})')
            if ($m.Success) { $testArgs['KeyBindings'] = & ([scriptblock]::Create($m.Groups[1].Value)) }

            if ($Name -eq 'advanced') {
                . (Join-Path $script:repoRoot 'Docs\Examples\Scripts\Register-ExampleHooks.ps1')
                Import-Module (Join-Path $script:repoRoot 'Docs\Examples\Modules\ExampleApi\ExampleApi.psm1') -Force
            }
            try {
                $r = Test-MenuFile @testArgs
                $r.Issues | ForEach-Object { "$($_.Severity) $($_.Item): $($_.Message)" } | Should -BeNullOrEmpty
                $r.ItemCount | Should -BeGreaterThan 2
            }
            finally {
                if ($Name -eq 'advanced') {
                    Remove-Module ExampleApi -ErrorAction SilentlyContinue
                    if (Get-Command Unregister-ExampleHooks -ErrorAction SilentlyContinue) { Unregister-ExampleHooks }
                }
            }
        }
    }
}

#Requires -Version 5.1
# Import at script level -- this runs during Pester discovery so InModuleScope finds the module.
$script:_repoRoot   = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
$script:_modulePath = Join-Path -Path (Join-Path -Path $script:_repoRoot -ChildPath 'Source') -ChildPath 'PSYamlTUI.psd1'
Import-Module -Name $script:_modulePath -Force

AfterAll {
    Remove-Module -Name PSYamlTUI -ErrorAction SilentlyContinue
}

InModuleScope PSYamlTUI {

    Describe 'Build-KeyDispatch' {

        Context 'returned shape' {

            It 'returns a hashtable with ByEnum and ByChar entries' {
                $d = Build-KeyDispatch -Bindings @{ Quit = 'Q' }
                $d                  | Should -BeOfType [hashtable]
                $d.ContainsKey('ByEnum') | Should -BeTrue
                $d.ContainsKey('ByChar') | Should -BeTrue
                $d.ByEnum           | Should -BeOfType [hashtable]
                $d.ByChar           | Should -BeOfType [hashtable]
            }

            It 'produces empty lookup tables for an empty bindings hashtable' {
                $d = Build-KeyDispatch -Bindings @{}
                $d.ByEnum.Count | Should -Be 0
                $d.ByChar.Count | Should -Be 0
            }
        }

        Context 'enum bindings populate ByEnum' {

            It 'maps a [ConsoleKey] enum binding to its action name' {
                $d = Build-KeyDispatch -Bindings @{ Back = [System.ConsoleKey]::Escape }
                $d.ByEnum[[System.ConsoleKey]::Escape] | Should -Be 'Back'
            }

            It 'does not place enum bindings into ByChar' {
                $d = Build-KeyDispatch -Bindings @{ Up = [System.ConsoleKey]::UpArrow }
                $d.ByChar.Count | Should -Be 0
            }
        }

        Context 'char bindings populate ByChar with uppercase normalization' {

            It 'maps a single uppercase char binding to its action name under the uppercase key' {
                $d = Build-KeyDispatch -Bindings @{ Quit = 'Q' }
                $d.ByChar[[char]'Q'] | Should -Be 'Quit'
            }

            It 'normalizes a lowercase char binding to uppercase' {
                $d = Build-KeyDispatch -Bindings @{ Quit = 'q' }
                $d.ByChar[[char]'Q']           | Should -Be 'Quit'
                $d.ByChar.ContainsKey([char]'q') | Should -BeFalse
            }

            It 'does not place char bindings into ByEnum' {
                $d = Build-KeyDispatch -Bindings @{ Home = 'H' }
                $d.ByEnum.Count | Should -Be 0
            }
        }

        Context 'array-form bindings expand into multiple entries' {

            It 'maps every entry in an enum+char array to the same action' {
                $d = Build-KeyDispatch -Bindings @{ Back = @([System.ConsoleKey]::Escape, 'B') }
                $d.ByEnum[[System.ConsoleKey]::Escape] | Should -Be 'Back'
                $d.ByChar[[char]'B']                   | Should -Be 'Back'
            }

            It 'supports multiple char triggers for one action' {
                $d = Build-KeyDispatch -Bindings @{ Quit = @('Q', 'X') }
                $d.ByChar[[char]'Q'] | Should -Be 'Quit'
                $d.ByChar[[char]'X'] | Should -Be 'Quit'
            }
        }

        Context 'mixed full key-binding set' {

            It 'populates both lookup tables for a realistic Start-Menu default set' {
                $d = Build-KeyDispatch -Bindings @{
                    Up     = [System.ConsoleKey]::UpArrow
                    Down   = [System.ConsoleKey]::DownArrow
                    Select = [System.ConsoleKey]::Enter
                    Back   = @([System.ConsoleKey]::Escape, 'B')
                    Quit   = 'Q'
                    Home   = 'H'
                }
                $d.ByEnum[[System.ConsoleKey]::UpArrow]   | Should -Be 'Up'
                $d.ByEnum[[System.ConsoleKey]::DownArrow] | Should -Be 'Down'
                $d.ByEnum[[System.ConsoleKey]::Enter]     | Should -Be 'Select'
                $d.ByEnum[[System.ConsoleKey]::Escape]    | Should -Be 'Back'
                $d.ByChar[[char]'B']                      | Should -Be 'Back'
                $d.ByChar[[char]'Q']                      | Should -Be 'Quit'
                $d.ByChar[[char]'H']                      | Should -Be 'Home'
            }
        }
    }
}

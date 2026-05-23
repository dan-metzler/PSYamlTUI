#Requires -Version 5.1
# Import at script level -- this runs during Pester discovery so InModuleScope finds the module.
$script:_repoRoot   = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
$script:_modulePath = Join-Path -Path (Join-Path -Path $script:_repoRoot -ChildPath 'Source') -ChildPath 'PSYamlTUI.psd1'
Import-Module -Name $script:_modulePath -Force

AfterAll {
    Remove-Module -Name PSYamlTUI -ErrorAction SilentlyContinue
}

InModuleScope PSYamlTUI {

    Describe 'ConvertTo-MenuNodeForRender' {

        Context 'MenuNode input is returned by identity' {

            It 'returns the same instance when given a MenuNode (no allocation)' {
                $orig          = [PSYamlTUI.MenuNode]::new()
                $orig.NodeType = 'FUNCTION'
                $orig.Label    = 'Run'
                $result        = ConvertTo-MenuNodeForRender -Item $orig
                # Reference equality: the adapter must short-circuit for production
                # callers so the hot render path pays zero conversion overhead.
                [object]::ReferenceEquals($result, $orig) | Should -BeTrue
            }
        }

        Context 'PSCustomObject input is converted to a new MenuNode' {

            It 'returns a MenuNode instance (not a PSCustomObject)' {
                $src = [PSCustomObject]@{
                    NodeType    = 'FUNCTION'
                    Label       = 'Run'
                    Description = $null
                    Hotkey      = $null
                }
                $r = ConvertTo-MenuNodeForRender -Item $src
                $r | Should -BeOfType [PSYamlTUI.MenuNode]
            }

            It 'copies NodeType, Label, Description, and Hotkey faithfully' {
                $src = [PSCustomObject]@{
                    NodeType    = 'BRANCH'
                    Label       = 'Reports'
                    Description = 'Generate daily reports'
                    Hotkey      = 'R'
                }
                $r = ConvertTo-MenuNodeForRender -Item $src
                $r.NodeType    | Should -Be 'BRANCH'
                $r.Label       | Should -Be 'Reports'
                $r.Description | Should -Be 'Generate daily reports'
                $r.Hotkey      | Should -Be 'R'
            }

            It 'leaves Description and Hotkey as $null when the source has $null' {
                $src = [PSCustomObject]@{
                    NodeType    = 'FUNCTION'
                    Label       = 'Plain'
                    Description = $null
                    Hotkey      = $null
                }
                $r = ConvertTo-MenuNodeForRender -Item $src
                $r.Description | Should -BeNullOrEmpty
                $r.Hotkey      | Should -BeNullOrEmpty
            }

            It 'does not populate fields the render path never reads (Call, Params, Children)' {
                # The adapter intentionally copies only the four render-relevant fields.
                # Confirm the others stay at MenuNode defaults so this contract is locked in
                # (and any future field addition is a deliberate, reviewable change).
                $src = [PSCustomObject]@{
                    NodeType    = 'SCRIPT'
                    Label       = 'X'
                    Description = $null
                    Hotkey      = $null
                    Call        = './scripts/X.ps1'
                    Params      = @{ Verbose = $true }
                }
                $r = ConvertTo-MenuNodeForRender -Item $src
                $r.Call     | Should -BeNullOrEmpty
                $r.Params   | Should -BeNullOrEmpty
                $r.Children | Should -BeNullOrEmpty
            }
        }
    }
}

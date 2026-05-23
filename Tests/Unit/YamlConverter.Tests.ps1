#Requires -Version 5.1
# Import at script level so the PSYamlTUI.YamlConverter C# type is loaded
# into the current AppDomain before the test discovery phase resolves it.
$script:_repoRoot   = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
$script:_modulePath = Join-Path -Path (Join-Path -Path $script:_repoRoot -ChildPath 'Source') -ChildPath 'PSYamlTUI.psd1'
Import-Module -Name $script:_modulePath -Force

AfterAll {
    Remove-Module -Name PSYamlTUI -ErrorAction SilentlyContinue
}

# The YamlConverter is a public C# static class so it does not need InModuleScope.
Describe 'PSYamlTUI.YamlConverter.ToNative' {

    Context 'null and primitive passthrough' {

        It 'returns $null for a $null input' {
            [PSYamlTUI.YamlConverter]::ToNative($null) | Should -BeNullOrEmpty
        }

        It 'returns the same string for a string input' {
            [PSYamlTUI.YamlConverter]::ToNative('hello') | Should -Be 'hello'
        }

        It 'returns the same integer for an int input' {
            [PSYamlTUI.YamlConverter]::ToNative(42) | Should -Be 42
        }

        It 'returns the same boolean for a bool input' {
            [PSYamlTUI.YamlConverter]::ToNative($true) | Should -BeTrue
        }
    }

    Context 'Dictionary[object,object] becomes Hashtable' {

        It 'converts an empty Dictionary into an empty Hashtable' {
            $dict = [System.Collections.Generic.Dictionary[object, object]]::new()
            $r = [PSYamlTUI.YamlConverter]::ToNative($dict)
            $r       | Should -BeOfType [hashtable]
            $r.Count | Should -Be 0
        }

        It 'converts a single-entry Dictionary into a Hashtable with the same string key' {
            $dict = [System.Collections.Generic.Dictionary[object, object]]::new()
            $dict['title'] = 'Main Menu'
            $r = [PSYamlTUI.YamlConverter]::ToNative($dict)
            $r       | Should -BeOfType [hashtable]
            $r.Count | Should -Be 1
            $r['title'] | Should -Be 'Main Menu'
        }

        It 'preserves null values inside a Dictionary' {
            $dict = [System.Collections.Generic.Dictionary[object, object]]::new()
            $dict['empty'] = $null
            $r = [PSYamlTUI.YamlConverter]::ToNative($dict)
            $r.ContainsKey('empty') | Should -BeTrue
            $r['empty']             | Should -BeNullOrEmpty
        }

        It 'coerces a non-string Dictionary key to its string representation' {
            # YAML in the wild can produce integer or boolean map keys; the original
            # PS Convert-YamlNode did [string]$key so consumers always saw string keys.
            $dict = [System.Collections.Generic.Dictionary[object, object]]::new()
            $dict.Add(7, 'seven')
            $r = [PSYamlTUI.YamlConverter]::ToNative($dict)
            $r.ContainsKey('7') | Should -BeTrue
            $r['7']             | Should -Be 'seven'
        }
    }

    Context 'List[object] becomes object[]' {

        It 'converts an empty List into an empty object[]' {
            $list = [System.Collections.Generic.List[object]]::new()
            $r = [PSYamlTUI.YamlConverter]::ToNative($list)
            # Pester unwraps single-element arrays through the pipeline, so we
            # assert the type via GetType() instead of Should -BeOfType.
            $r.GetType().FullName | Should -Be 'System.Object[]'
            $r.Length             | Should -Be 0
        }

        It 'converts a list of primitives into an object[] of the same values' {
            $list = [System.Collections.Generic.List[object]]::new()
            $list.Add('a')
            $list.Add(2)
            $list.Add($null)
            $r = [PSYamlTUI.YamlConverter]::ToNative($list)
            $r.GetType().FullName | Should -Be 'System.Object[]'
            $r.Length             | Should -Be 3
            $r[0]                 | Should -Be 'a'
            $r[1]                 | Should -Be 2
            $r[2]                 | Should -BeNullOrEmpty
        }
    }

    Context 'nested structures' {

        It 'recursively converts a map -> list -> map tree' {
            # Mirror YAML like:
            #   menu:
            #     items:
            #       - label: Run
            $inner = [System.Collections.Generic.Dictionary[object, object]]::new()
            $inner['label'] = 'Run'

            $list = [System.Collections.Generic.List[object]]::new()
            $list.Add($inner)

            $middle = [System.Collections.Generic.Dictionary[object, object]]::new()
            $middle['items'] = $list

            $outer = [System.Collections.Generic.Dictionary[object, object]]::new()
            $outer['menu'] = $middle

            $r = [PSYamlTUI.YamlConverter]::ToNative($outer)

            $r                              | Should -BeOfType [hashtable]
            $r['menu']                      | Should -BeOfType [hashtable]
            $r['menu']['items'].GetType().FullName | Should -Be 'System.Object[]'
            $r['menu']['items'][0]          | Should -BeOfType [hashtable]
            $r['menu']['items'][0]['label'] | Should -Be 'Run'
        }
    }
}

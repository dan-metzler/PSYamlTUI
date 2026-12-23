#Requires -Version 5.1
<#
    Documentation.Tests.ps1

    Keeps the docs in step with the code: every public command and parameter has
    help and a README row, every YAML key the module reads is in the schema and the
    docs (and the other way round), and links between the docs point at files that
    exist.
#>
$script:_repoRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
$script:_modulePath = Join-Path -Path (Join-Path -Path $script:_repoRoot -ChildPath 'Source') -ChildPath 'PSYamlTUI.psd1'
Import-Module -Name $script:_modulePath -Force

# Discovery-time data for the test cases.
$script:_commands = @((Get-Module -Name PSYamlTUI).ExportedFunctions.Keys | Sort-Object)
$script:_common = @([System.Management.Automation.PSCmdlet]::CommonParameters) + @([System.Management.Automation.PSCmdlet]::OptionalCommonParameters)
$script:_paramCases = foreach ($c in $script:_commands) {
    foreach ($p in (Get-Command -Name $c).Parameters.Keys) {
        if ($p -notin $script:_common) { @{ Command = $c; Parameter = $p } }
    }
}
$script:_docFiles = @('README.md', 'AGENTS.md', 'CHANGELOG.md', 'CONTRIBUTING.md', 'llms.txt', 'Docs\ai-guide.md', 'Docs\menu-yaml-reference.md', 'Docs\Examples\README.md') |
    ForEach-Object { @{ File = $_ } }

AfterAll {
    Remove-Module -Name PSYamlTUI -ErrorAction SilentlyContinue
}

Describe 'Documentation' {
    BeforeAll {
        # Again at run time: other test files remove the module when they finish.
        $script:repoRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
        Import-Module -Name (Join-Path $script:repoRoot 'Source\PSYamlTUI.psd1') -Force
        $script:readme = Get-Content -Path (Join-Path $script:repoRoot 'README.md') -Raw
        $script:aiGuide = Get-Content -Path (Join-Path $script:repoRoot 'Docs\ai-guide.md') -Raw
        $script:reference = Get-Content -Path (Join-Path $script:repoRoot 'Docs\menu-yaml-reference.md') -Raw
        $script:schema = Get-Content -Path (Join-Path $script:repoRoot 'menu.schema.json') -Raw | ConvertFrom-Json
        $script:known = & (Get-Module PSYamlTUI) { Get-MenuKnownKey }

        # The README section that holds a command's parameter table.
        $script:readmeSections = @{
            'Start-Menu'    = '## Start-Menu Parameter reference'
            'Test-MenuFile' = '## Checking a menu file (Test-MenuFile)'
        }
        function Get-ReadmeSection {
            param([string]$Heading)
            $start = $script:readme.IndexOf($Heading)
            if ($start -lt 0) { return '' }
            $next = $script:readme.IndexOf("`n## ", $start + $Heading.Length)
            if ($next -lt 0) { $next = $script:readme.Length }
            return $script:readme.Substring($start, $next - $start)
        }
    }

    Context 'Public commands' {
        It '<_> has a synopsis, a description and examples' -TestCases $script:_commands {
            $help = Get-Help -Name $_ -Full
            [string]$help.Synopsis | Should -Not -BeNullOrEmpty
            $help.Synopsis | Should -Not -Match "^\s*$([regex]::Escape($_))\s*\[" -Because 'a synopsis that is only the syntax means the help is missing'
            ($help.Description | Out-String).Trim() | Should -Not -BeNullOrEmpty
            @($help.Examples.Example).Count | Should -BeGreaterThan 0
        }

        It '<_> is in the README, the AI guide and llms.txt' -TestCases $script:_commands {
            $script:readme | Should -Match ([regex]::Escape($_))
            $script:aiGuide | Should -Match ([regex]::Escape($_))
            (Get-Content -Path (Join-Path $script:repoRoot 'llms.txt') -Raw) | Should -Match ([regex]::Escape($_))
        }

        It '<_> has a parameter table in the README' -TestCases $script:_commands {
            $script:readmeSections.ContainsKey($_) | Should -BeTrue -Because "add the README heading for $_ to `$script:readmeSections in this test"
            Get-ReadmeSection -Heading $script:readmeSections[$_] | Should -Not -BeNullOrEmpty
        }

        It '<Command> -<Parameter> has help text and a README row' -TestCases $script:_paramCases {
            param($Command, $Parameter)
            $text = ((Get-Help -Name $Command -Parameter $Parameter).Description | Out-String).Trim()
            $text | Should -Not -BeNullOrEmpty -Because "-$Parameter needs a .PARAMETER entry in the help"
            Get-ReadmeSection -Heading $script:readmeSections[$Command] | Should -Match ([regex]::Escape("| ``-$Parameter`` |"))
        }

        It 'Start-Menu -<Parameter> is in the AI guide' -TestCases @($script:_paramCases | Where-Object { $_.Command -eq 'Start-Menu' }) {
            param($Parameter)
            $script:aiGuide | Should -Match ([regex]::Escape("``-$Parameter``"))
        }
    }

    Context 'YAML keys' {
        It 'the schema lists exactly the item keys the module reads' {
            $schemaKeys = @($script:schema.definitions.node.properties.PSObject.Properties.Name | Sort-Object)
            $schemaKeys | Should -Be @($script:known.Node | Sort-Object)
        }

        It 'the schema lists exactly the hook keys the module reads' {
            @($script:schema.definitions.hookMap.properties.PSObject.Properties.Name | Sort-Object) | Should -Be @($script:known.Hook | Sort-Object)
        }

        It 'item key <_> is in the README, the YAML reference and the AI guide' -TestCases @(& (Get-Module PSYamlTUI) { (Get-MenuKnownKey).Node }) {
            $row = [regex]::Escape("| ``$_`` |")
            $script:readme | Should -Match $row
            $script:reference | Should -Match $row
            $script:aiGuide | Should -Match $row
        }
    }

    Context 'Help topic about_PSYamlTUI' {
        It 'is generated from the current Docs/ai-guide.md' {
            . (Join-Path $script:repoRoot 'Build\ConvertTo-AboutHelp.ps1')
            $expected = ConvertTo-AboutHelp -MarkdownPath (Join-Path $script:repoRoot 'Docs\ai-guide.md')
            $actual = [System.IO.File]::ReadAllText((Join-Path $script:repoRoot 'Source\en-US\about_PSYamlTUI.help.txt'))
            ($actual -replace '\r\n', "`n") | Should -BeExactly ($expected -replace '\r\n', "`n") -Because 'after changing Docs/ai-guide.md run: . .\Build\ConvertTo-AboutHelp.ps1; Update-AboutHelp'
        }

        It 'is plain ASCII, so Windows PowerShell 5.1 shows it correctly' {
            $bytes = [System.IO.File]::ReadAllBytes((Join-Path $script:repoRoot 'Source\en-US\about_PSYamlTUI.help.txt'))
            @($bytes | Where-Object { $_ -gt 127 }).Count | Should -Be 0
        }

        It 'is found by Get-Help once the module is loaded' {
            (Get-Help -Name about_PSYamlTUI | Out-String) | Should -Match 'Test-MenuFile'
        }
    }

    Context 'Links' {
        It 'every relative link in <File> points at a file that exists' -TestCases $script:_docFiles {
            param($File)
            $path = Join-Path $script:repoRoot $File
            $text = Get-Content -Path $path -Raw
            $dir = Split-Path -Path $path -Parent
            $missing = foreach ($m in [regex]::Matches($text, '\]\(([^)\s]+)\)')) {
                $target = $m.Groups[1].Value
                if ($target -match '^(https?:|mailto:|#)') { continue }
                $target = ($target -split '#')[0]
                if ([string]::IsNullOrEmpty($target)) { continue }
                if (-not (Test-Path -LiteralPath (Join-Path $dir $target))) { $target }
            }
            $missing | Should -BeNullOrEmpty
        }

        It 'every repository link in llms.txt is a raw link to a file that exists' {
            $text = Get-Content -Path (Join-Path $script:repoRoot 'llms.txt') -Raw
            $text | Should -Not -Match 'github\.com/dan-metzler/PSYamlTUI/blob/' -Because 'raw links give agents the plain file instead of a web page'
            $links = [regex]::Matches($text, 'https://raw\.githubusercontent\.com/dan-metzler/PSYamlTUI/main/([^)\s#]+)')
            $links.Count | Should -BeGreaterThan 3
            $missing = foreach ($m in $links) {
                if (-not (Test-Path -LiteralPath (Join-Path $script:repoRoot $m.Groups[1].Value))) { $m.Groups[1].Value }
            }
            $missing | Should -BeNullOrEmpty
        }
    }
}

<#
.SYNOPSIS
    Turns Docs/ai-guide.md into the module's about_PSYamlTUI help topic.
.DESCRIPTION
    The help topic ships inside the module (Source/en-US/about_PSYamlTUI.help.txt,
    copied into the built module), so `Get-Help about_PSYamlTUI` works offline and
    always matches the installed version. Docs/ai-guide.md is the source; the help
    file is generated from it and committed. Tests/Unit/Documentation.Tests.ps1
    fails when the two are out of step.

    To regenerate after changing Docs/ai-guide.md, from the repo root:

        . .\Build\ConvertTo-AboutHelp.ps1; Update-AboutHelp

    Markdown is turned into plain text: headings become upper-case section
    titles, text is indented four spaces, code blocks eight, links become
    "text (URL)" with relative links pointing at the raw files on GitHub, and
    bold and inline-code marks are removed. Tables are kept as they are.
#>

function ConvertTo-AboutHelp {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$MarkdownPath,

        [string]$TopicName = 'about_PSYamlTUI',

        [string]$ShortDescription = 'How to write PSYamlTUI menus and launchers: files, item keys, rules, tokens, hooks, background items, Start-Menu and Test-MenuFile.',

        # Relative links are resolved against the markdown file's folder in the repo, then made absolute here.
        [string]$RawBaseUrl = 'https://raw.githubusercontent.com/dan-metzler/PSYamlTUI/main/'
    )

    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    $mdFull = (Resolve-Path -LiteralPath $MarkdownPath).Path
    $mdDirRel = (Split-Path -Path $mdFull -Parent).Substring($repoRoot.Length).TrimStart('\', '/') -replace '\\', '/'

    $convertLinks = {
        param([string]$Text)
        $Text = [regex]::Replace($Text, '\[([^\]]+)\]\(([^)\s]+)\)', {
                param($m)
                $label = $m.Groups[1].Value
                $target = $m.Groups[2].Value
                if ($target -notmatch '^(https?:|mailto:)') {
                    $parts = [System.Collections.Generic.List[string]]::new()
                    if ($mdDirRel) { foreach ($p in $mdDirRel.Split('/')) { $parts.Add($p) } }
                    foreach ($p in ($target -split '#')[0].Split('/')) {
                        if ($p -eq '..') { if ($parts.Count -gt 0) { $parts.RemoveAt($parts.Count - 1) } }
                        elseif ($p -ne '.' -and $p -ne '') { $parts.Add($p) }
                    }
                    $target = $RawBaseUrl + ($parts -join '/')
                }
                if ($label -eq $target) { return $target }
                return "$label ($target)"
            })
        $Text = $Text -replace '\*\*', ''
        # Inline code marks, but not inside table rows' pipes escapes.
        $Text = $Text -replace '`', ''
        return $Text
    }

    $sb = [System.Text.StringBuilder]::new()
    $null = $sb.AppendLine('TOPIC')
    $null = $sb.AppendLine("    $TopicName")
    $null = $sb.AppendLine('')
    $null = $sb.AppendLine('SHORT DESCRIPTION')
    $null = $sb.AppendLine("    $ShortDescription")
    $null = $sb.AppendLine('')
    $null = $sb.AppendLine('LONG DESCRIPTION')

    $inCode = $false
    foreach ($line in (Get-Content -LiteralPath $mdFull -Encoding UTF8)) {
        if ($line -match '^\s*```') {
            $inCode = -not $inCode
            if (-not $inCode) { $null = $sb.AppendLine('') }
            continue
        }
        if ($inCode) {
            $null = $sb.AppendLine(('        ' + $line).TrimEnd())
            continue
        }
        if ($line -match '^# ') { continue }       # the document title: the topic name replaces it
        if ($line -match '^#{2,}\s+(.*)$') {
            $null = $sb.AppendLine('')
            $null = $sb.AppendLine((& $convertLinks $Matches[1]).ToUpperInvariant())
            continue
        }
        if ([string]::IsNullOrWhiteSpace($line)) {
            $null = $sb.AppendLine('')
            continue
        }
        $null = $sb.AppendLine(('    ' + (& $convertLinks $line)).TrimEnd())
    }

    # Collapse runs of blank lines.
    $text = [regex]::Replace($sb.ToString(), '(\r?\n){3,}', [Environment]::NewLine + [Environment]::NewLine)
    return $text.TrimEnd() + [Environment]::NewLine
}

function Update-AboutHelp {
    # Regenerates Source/en-US/about_PSYamlTUI.help.txt from Docs/ai-guide.md.
    [CmdletBinding()]
    param()
    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    $target = Join-Path -Path $repoRoot -ChildPath 'Source\en-US\about_PSYamlTUI.help.txt'
    $null = New-Item -Path (Split-Path -Path $target -Parent) -ItemType Directory -Force
    $text = ConvertTo-AboutHelp -MarkdownPath (Join-Path -Path $repoRoot -ChildPath 'Docs\ai-guide.md')
    [System.IO.File]::WriteAllText($target, $text, [System.Text.UTF8Encoding]::new($false))
    Write-Verbose "Wrote $target" -Verbose
}

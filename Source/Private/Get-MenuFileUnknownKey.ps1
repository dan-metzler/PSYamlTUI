function Get-MenuKnownKey {
    # The keys PSYamlTUI reads in a menu item and in a 'before' hook map. Kept in
    # step with menu.schema.json and the docs by Tests/Unit/Documentation.Tests.ps1.
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()
    return @{
        Node = @('label', 'description', 'details', 'hotkey', 'call', 'params', 'confirm', 'async', 'exit', 'children', 'import', 'before')
        Hook = @('hook', 'params')
    }
}

function Get-MenuFileUnknownKey {
    <#
    .SYNOPSIS
        Lists keys in a menu file (and the files it imports) that PSYamlTUI does not know.
    .DESCRIPTION
        Read-MenuFile ignores keys it does not use, so a typo such as 'asynch' or
        'hotKey' changes nothing and says nothing. Used by Test-MenuFile. Returns
        objects with Item (where the key is) and Message. Files that cannot be
        parsed are skipped: Read-MenuFile reports those.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [string]$RootDir
    )

    $known = Get-MenuKnownKey
    $nodeKeys = $known.Node
    $hookKeys = $known.Hook
    $visited = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $files = [System.Collections.Generic.Queue[object]]::new()
    $files.Enqueue([PSCustomObject]@{ Path = [System.IO.Path]::GetFullPath($Path); IsRoot = $true; Trail = '' })

    while ($files.Count -gt 0) {
        $file = $files.Dequeue()
        if (-not $visited.Add($file.Path)) { continue }
        $fileName = [System.IO.Path]::GetFileName($file.Path)
        $raw = $null
        try {
            # Token values do not change key names; replace them so an unquoted
            # {{token}} does not read as a YAML mapping.
            $text = Get-Content -LiteralPath $file.Path -Raw -Encoding UTF8
            $text = [regex]::Replace($text, '\{\{[^{}\s]+\}\}', 'x')
            $raw = ConvertFrom-YamlText -Content $text
        }
        catch { continue }
        if ($raw -isnot [hashtable]) { continue }

        $items = $null
        if ($file.IsRoot) {
            foreach ($k in $raw.Keys) {
                if ([string]$k -ne 'menu') {
                    [PSCustomObject]@{ Item = ''; Message = "unknown top-level key '$k' in $fileName; only 'menu' is read." }
                }
            }
            if ($raw['menu'] -is [hashtable]) {
                foreach ($k in $raw['menu'].Keys) {
                    if ([string]$k -notin @('title', 'items')) {
                        [PSCustomObject]@{ Item = ''; Message = "unknown key '$k' under 'menu' in $fileName; only 'title' and 'items' are read." }
                    }
                }
                $items = $raw['menu']['items']
            }
        }
        else {
            foreach ($k in $raw.Keys) {
                if ([string]$k -ne 'items') {
                    [PSCustomObject]@{ Item = $file.Trail; Message = "unknown top-level key '$k' in imported file $fileName; only 'items' is read." }
                }
            }
            $items = $raw['items']
        }

        $stack = [System.Collections.Generic.Stack[object]]::new()
        $stack.Push([PSCustomObject]@{ Items = @($items); Trail = $file.Trail })
        while ($stack.Count -gt 0) {
            $level = $stack.Pop()
            foreach ($item in $level.Items) {
                if ($item -isnot [hashtable]) { continue }
                $label = [string]$item['label']
                $where = if ($level.Trail) { "$($level.Trail) > $label" } else { $label }
                foreach ($k in $item.Keys) {
                    if ([string]$k -cnotin $nodeKeys) {
                        $hint = $nodeKeys | Where-Object { $_ -eq ([string]$k).ToLowerInvariant() } | Select-Object -First 1
                        $more = if ($hint) { " Keys are lower case: use '$hint'." } else { " Known keys: $($nodeKeys -join ', ')." }
                        [PSCustomObject]@{ Item = $where; Message = "unknown key '$k' in $fileName is ignored.$more" }
                    }
                }
                foreach ($hook in @($item['before'])) {
                    if ($hook -isnot [hashtable]) { continue }
                    foreach ($k in $hook.Keys) {
                        if ([string]$k -cnotin $hookKeys) {
                            [PSCustomObject]@{ Item = $where; Message = "unknown key '$k' in a 'before' hook in $fileName is ignored. Hook keys: hook, params." }
                        }
                    }
                }
                if ($null -ne $item['children']) {
                    $stack.Push([PSCustomObject]@{ Items = @($item['children']); Trail = $where })
                }
                if ($item['import'] -is [string]) {
                    $importPath = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($RootDir, [string]$item['import']))
                    if (Test-Path -LiteralPath $importPath -PathType Leaf) {
                        $files.Enqueue([PSCustomObject]@{ Path = $importPath; IsRoot = $false; Trail = $where })
                    }
                }
            }
        }
    }
}

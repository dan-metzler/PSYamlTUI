# -- Load bundled YamlDotNet for YAML parsing ----------------------------------
$_libPath = Join-Path (Join-Path $PSScriptRoot 'lib') 'YamlDotNet.dll'
if (Test-Path -LiteralPath $_libPath) {
    # Check AppDomain before calling Add-Type — it throws a terminating error
    # (not catchable by -ErrorAction) if the assembly is already loaded in the session.
    $_loaded = [System.AppDomain]::CurrentDomain.GetAssemblies() |
    Where-Object { $_.GetName().Name -eq 'YamlDotNet' }
    if (-not $_loaded) {
        Add-Type -Path $_libPath
    }
}
else {
    Write-Warning "PSYamlTUI: YamlDotNet.dll not found at '$_libPath'. Download it and place it in the lib/ folder. See README for instructions."
}

# -- Compile bundled C# helpers (MenuNode + AnsiFrameBuilder) ------------------
# Type-existence guard mirrors the YamlDotNet pattern -- Add-Type throws when
# the type is already loaded into the AppDomain (e.g. Import-Module -Force
# during testing).
$_nativeCsPath = Join-Path (Join-Path $PSScriptRoot 'lib') 'PSYamlTUI.Native.cs'
if (Test-Path -LiteralPath $_nativeCsPath) {
    if ($null -eq ('PSYamlTUI.MenuNode' -as [type])) {
        Add-Type -Path $_nativeCsPath
    }
    elseif ($null -eq ('PSYamlTUI.MenuNode' -as [type]).GetProperty('Async')) {
        # A compiled type cannot be replaced in a running session. An older version
        # of this module loaded it earlier, so start a new PowerShell session.
        Write-Warning "PSYamlTUI: an older version of this module was loaded earlier in this session. Start a new PowerShell session to use this version."
    }
}
else {
    Write-Warning "PSYamlTUI: PSYamlTUI.Native.cs not found at '$_nativeCsPath'. The compiled render path is unavailable."
}

# -- Development dot-sourcing ---------------------------------------------------
# ModuleBuilder inlines these files into the compiled output.
# When running from Source/ directly (uncompiled), they are dot-sourced here.
Get-ChildItem -Path "$PSScriptRoot\Private\*.ps1" -ErrorAction SilentlyContinue |
ForEach-Object { . $_.FullName }

Get-ChildItem -Path "$PSScriptRoot\Public\*.ps1" -ErrorAction SilentlyContinue |
ForEach-Object { . $_.FullName }

# -- Module-scoped state (initialized per Start-Menu call) ---------------------
$script:YamlTUI_TermProfile = $null
$script:YamlTUI_CharSet = $null
$script:YamlTUI_Quit = $false
$script:YamlTUI_Home = $false
$script:YamlTUI_ImportCache = @{}
$script:YamlTUI_KeyDispatch       = $null
$script:YamlTUI_KeyDispatchSource = $null


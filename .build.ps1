[CmdletBinding()]
param(
    # Parameter help description
    [Parameter(Mandatory)]
    [ValidateSet("Local", "Full")]
    [string]$Type,

    [Parameter()]
    [string]$Version = $(
        $tag = git describe --tags --abbrev=0 2>$null
        if ($tag) { $tag.TrimStart('v') } else { '0.1.0' }
    )
)

<#
.SYNOPSIS
    Build orchestration script using InvokeBuild framework.

.DESCRIPTION
    This script defines the complete build pipeline for the PowerShell module project.
    It coordinates multiple build tasks: Git status validation, module compilation,
    module import verification, and automated testing via Pester.

.NOTES
    - Requires InvokeBuild module (dependency management for task-based builds)
    - Builds are restricted to the 'main' git branch
    - Returns exit code 0 on success; non-zero on task failures
#>

# ============================================================================
# Import Dependencies and Build Functions
# ============================================================================
#Requires -Module ModuleBuilder
#Requires -Module InvokeBuild

Import-Module InvokeBuild
. "$PSScriptRoot\Build\BuildFunctions.ps1"

# ============================================================================
# Script-Scoped Variables
# ============================================================================
# Shared across all tasks to avoid redundant module discovery and imports.
# Populated by the ModuleImport task and consumed by downstream tasks.

$script:moduleName    = $null
$script:pesterResult  = $null

# ============================================================================
# Define Build Tasks
# ============================================================================
task CheckGitStatus {
    Test-GitStatus -ExpectedBranch 'main' 
}

task BuildModule {
    $ok = & "$PSScriptRoot\Source\ModuleBuilder.ps1" -Version $Version
    if (-Not($ok)) { throw "ModuleBuilder.ps1 failed" }
}

# ============================================================================
# Task: CopyLibFiles
# ============================================================================
# ModuleBuilder only inlines .ps1 files - it does not copy bundled binaries.
# This task copies Source/lib/ (YamlDotNet.dll etc.) into the built output
# so the compiled module can load its dependencies at runtime.

task CopyLibFiles BuildModule, {
    $srcLib = Join-Path (Join-Path $PSScriptRoot 'Source') 'lib'
    $outDir = Get-ChildItem -Path "$PSScriptRoot\Output" -Filter '*.psd1' -Recurse |
    Select-Object -First 1 | ForEach-Object { $_.DirectoryName }

    if (-not $outDir) { throw "CopyLibFiles: could not locate Output module directory." }

    $destLib = Join-Path $outDir 'lib'

    if (Test-Path -LiteralPath $srcLib) {
        $null = New-Item -ItemType Directory -Path $destLib -Force

        # Per-file copy with skip-if-identical guard. Without this, rebuilding
        # from a pwsh session that already imported the module hard-fails on
        # YamlDotNet.dll because .NET locks loaded assemblies for the process
        # lifetime. Identical files are a no-op so the lock never matters.
        $copied = 0
        $skipped = 0
        foreach ($srcFile in (Get-ChildItem -Path $srcLib -File -Recurse)) {
            $rel        = $srcFile.FullName.Substring($srcLib.Length).TrimStart('\','/')
            $destFile   = Join-Path $destLib $rel
            $destParent = Split-Path -Parent $destFile
            if (-not (Test-Path -LiteralPath $destParent)) {
                $null = New-Item -ItemType Directory -Path $destParent -Force
            }
            if (Test-Path -LiteralPath $destFile) {
                $destInfo = Get-Item -LiteralPath $destFile
                # Size + mtime is fast and reliable enough here. Use SHA256 if
                # a stricter check is ever needed (e.g. NTFS time drift).
                if ($destInfo.Length -eq $srcFile.Length -and
                    $destInfo.LastWriteTimeUtc -eq $srcFile.LastWriteTimeUtc) {
                    $skipped++
                    continue
                }
            }
            Copy-Item -LiteralPath $srcFile.FullName -Destination $destFile -Force
            $copied++
        }
        Write-Verbose "Copied lib/ to $destLib ($copied changed, $skipped unchanged)" -Verbose
    }
    else {
        Write-Warning "CopyLibFiles: Source\lib\ not found — skipping. Run Install-Requirements.ps1 first."
    }

    # The about_PSYamlTUI help topic (generated from Docs/ai-guide.md by
    # Build/ConvertTo-AboutHelp.ps1) ships in en-US/ next to the manifest, so
    # Get-Help about_PSYamlTUI works offline for the installed version.
    $srcHelp = Join-Path (Join-Path $PSScriptRoot 'Source') 'en-US'
    if (Test-Path -LiteralPath $srcHelp) {
        $destHelp = Join-Path $outDir 'en-US'
        $null = New-Item -ItemType Directory -Path $destHelp -Force
        Copy-Item -Path (Join-Path $srcHelp '*') -Destination $destHelp -Force
        Write-Verbose "Copied en-US/ help to $destHelp" -Verbose
    }

    # ModuleBuilder replaces the entire psm1 with inlined functions, discarding
    # the DLL loader from Source/PSYamlTUI.psm1. Prepend an AppDomain-guard
    # loader so the assembly is loaded on first import and silently skipped on
    # subsequent Import-Module -Force calls in the same session.
    $moduleName = Split-Path $outDir -Leaf
    $compiledPsm1 = Join-Path $outDir "$moduleName.psm1"
    if (Test-Path -LiteralPath $compiledPsm1) {
        $loader = @'
# -- Load bundled YamlDotNet (injected by build pipeline) --------------------
$_yt_lib = Join-Path $PSScriptRoot (Join-Path 'lib' 'YamlDotNet.dll')
if (Test-Path -LiteralPath $_yt_lib) {
    $_yt_loaded = [System.AppDomain]::CurrentDomain.GetAssemblies() |
        Where-Object { $_.GetName().Name -eq 'YamlDotNet' }
    if (-not $_yt_loaded) { Add-Type -Path $_yt_lib }
}
# -- Compile bundled C# helpers (MenuNode + AnsiFrameBuilder) ---------------
$_ny_cs = Join-Path $PSScriptRoot (Join-Path 'lib' 'PSYamlTUI.Native.cs')
if (Test-Path -LiteralPath $_ny_cs) {
    if ($null -eq ('PSYamlTUI.MenuNode' -as [type])) { Add-Type -Path $_ny_cs }
    elseif ($null -eq ('PSYamlTUI.MenuNode' -as [type]).GetProperty('Async')) {
        Write-Warning "PSYamlTUI: an older version of this module was loaded earlier in this session. Start a new PowerShell session to use this version."
    }
}
# ---------------------------------------------------------------------------

'@
        $existing = Get-Content -Path $compiledPsm1 -Raw
        Set-Content -Path $compiledPsm1 -Value ($loader + $existing) -Encoding UTF8
        Write-Verbose "Injected YamlDotNet + PSYamlTUI.Native.cs loaders into compiled psm1" -Verbose
    }
}

# ============================================================================
# Task: ModuleImport
# ============================================================================
# Validates and imports the compiled module into the current session.
# Populates the script-scoped $moduleName variable for use by
# downstream tasks (e.g., GenerateMarkdownDocs, RunTests).
#
# Validations performed:
#   - Module manifest (.psd1) exists in the Output directory
#   - Module name is defined and non-empty in the manifest

task ModuleImport BuildModule, CopyLibFiles, {
    $getPsdFile = Get-ChildItem -Path "$PSScriptRoot\Output\*.psd1" -Recurse | Select-Object -First 1

    if (-not $getPsdFile) {
        throw "No .psd1 file found in the Output directory."
    }

    $script:moduleName = [System.IO.Path]::GetFileNameWithoutExtension($getPsdFile.Name)

    if ([string]::IsNullOrEmpty($script:moduleName)) {
        throw "Module name is missing in the .psd1 file."
    }

    Remove-Module -Name $script:moduleName -Force -ErrorAction SilentlyContinue
    Import-Module -Name $getPsdFile.FullName -Force -ErrorAction Stop
    Write-Verbose "Imported module: $script:moduleName" -Verbose
}

# ============================================================================
# Task: GenerateMarkdownDocs
# ============================================================================
# Generates markdown documentation for all exported module functions using platyPS.
# Depends on ModuleImport to ensure $moduleName is populated.
# Creates function reference documentation in the Docs directory.

task GenerateMarkdownDocs ModuleImport, {
    Import-Module platyPS -ErrorAction Stop
    Write-Verbose "Generating Function Markdown Documentation..."

    $docsPath = "$PSScriptRoot\Docs"
    if (-Not(Test-Path -Path $docsPath -PathType Container)) {
        throw "Could not find the Docs directory at $docsPath. Confirm the directory exists and try again."
    }

    if (New-MarkdownHelp -Module $script:moduleName -OutputFolder $docsPath -Force) {
        Write-Verbose "Done." -Verbose
    }
    else {
        throw $_.Exception.Message
    }
}

# ============================================================================
# Task: RunTests
# ============================================================================
# Executes all Pester test suites against the compiled module.
# Discovers and runs all .Tests.ps1 files in the Tests directory.
# Validates module functionality, command exports, and parameter sets.

task RunTests ModuleImport, {
    Import-Module Pester -ErrorAction Stop

    # Tests import the Source module in discovery for InModuleScope.
    # If the compiled module is still loaded from ModuleImport, Pester throws:
    # "Multiple script or manifest modules named 'PSYamlTUI' are currently loaded."
    Get-Module -Name PSYamlTUI -All | Remove-Module -Force -ErrorAction SilentlyContinue

    $config = New-PesterConfiguration
    $config.Run.Path = @(
        (Join-Path -Path $PSScriptRoot -ChildPath 'Tests\Unit'),
        (Join-Path -Path $PSScriptRoot -ChildPath 'Tests\Integration')
    )
    $config.Run.Exit     = $true
    $config.Run.PassThru = $true
    $config.Output.Verbosity = 'Detailed'

    $script:pesterResult = Invoke-Pester -Configuration $config
}

# ============================================================================
# Task: UpdateTestBadge
# ============================================================================
# Rewrites the tests badge in README.md with the passing count from the most
# recent Pester run. Depends on RunTests to populate $script:pesterResult.

task UpdateTestBadge RunTests, {
    $readmePath  = "$PSScriptRoot\README.md"
    $passedCount = $script:pesterResult.PassedCount
    $content     = Get-Content -Path $readmePath -Raw
    $content     = $content -replace '\[tests\]:https://img\.shields\.io/badge/tests-[^-]+-brightgreen', "[tests]:https://img.shields.io/badge/tests-$passedCount%20passing-brightgreen"
    Set-Content -Path $readmePath -Value $content -NoNewline
    Write-Verbose "Updated test badge: $passedCount passing" -Verbose
}


# ============================================================================
# Default Build Pipeline
# ============================================================================
# Defines the complete build orchestration sequence.
# Tasks execute in order; failure at any stage halts the pipeline.
#
# Execution sequence (Local):
#   1. BuildModule    - Compile and package the module
#   2. CopyLibFiles   - Copy required library files to the output directory
#   3. ModuleImport   - Validate and import module artifact
#
# Execution sequence (Full):
#   1. BuildModule       - Compile and package the module
#   2. CopyLibFiles      - Copy required library files to the output directory
#   3. ModuleImport      - Validate and import module artifact
#   4. RunTests          - Verify module functionality via Pester
#   5. UpdateTestBadge   - Rewrite README test badge with current passing count

switch ($Type) {
    "Local" {
        Write-Verbose "Executing local build pipeline..." -Verbose
        task . BuildModule, ModuleImport, CopyLibFiles
    }
    "Full" {
        Write-Verbose "Executing full build pipeline..." -Verbose
        task . BuildModule, CopyLibFiles, ModuleImport, RunTests, UpdateTestBadge
    }
    default {
        throw "Invalid build type specified. Use 'Local' or 'Full'."
    }
}
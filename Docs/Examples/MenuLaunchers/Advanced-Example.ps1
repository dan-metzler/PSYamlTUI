$here = Split-Path -Path $MyInvocation.MyCommand.Path -Parent
$repoRoot = Join-Path (Join-Path (Join-Path $here '..') '..') '..'
$moduleManifest = Join-Path -Path $repoRoot -ChildPath 'Source\PSYamlTUI.psd1'
$fixturesRoot = Join-Path (Join-Path $here '..') 'Fixtures'
$menuPath = Join-Path -Path $fixturesRoot -ChildPath 'menus\advanced.menu.yaml'
$varsPath = Join-Path -Path $fixturesRoot -ChildPath 'vars\advanced.vars.yaml'
$themePath = Join-Path -Path $fixturesRoot -ChildPath 'themes\advanced.theme.yaml'
$hooksPath = Join-Path (Join-Path $here '..') 'Scripts\Register-ExampleHooks.ps1'
$apiModulePath = Join-Path (Join-Path $here '..') 'Modules\ExampleApi\ExampleApi.psm1'

Import-Module -Name $moduleManifest -Force
. $hooksPath

$identityName = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
$currentUser = ($identityName -split '\\')[-1]

# Sign in to the stand-in API before the menu starts, as you would with
# New-PASSession. The session lives inside the ExampleApi module.
Import-Module -Name $apiModulePath -Force
New-ExampleApiSession -User $currentUser

# Background jobs load fresh copies of modules, without that session. -JobSession
# hands it over: Export runs in the menu when a job starts, Import runs inside the
# job, after Modules are imported there.
$jobSession = @{
    # ExampleApi is loaded by path, not installed: each job imports it from the same file.
    Modules = 'ExampleApi'
    Export  = { Get-ExampleApiSession }
    Import  = { param($State) Use-ExampleApiSession -Session $State }
}

$statusData = @{
    'Connected As' = $currentUser
    'Environment'  = 'Production'
    'Region'       = 'us-east-1'
}

$keyBindings = @{
    Up     = [System.ConsoleKey]::UpArrow
    Down   = [System.ConsoleKey]::DownArrow
    Select = [System.ConsoleKey]::RightArrow
    Back   = [System.ConsoleKey]::LeftArrow
    Quit   = 'X'
    Home   = 'H'
}

$context = @{
    currentUser = $currentUser
}

try {
    Start-Menu -Path $menuPath -VarsPath $varsPath -Context $context -StatusData $statusData -ThemePath $themePath -BorderStyle Rounded -KeyBindings $keyBindings -Timer -JobSession $jobSession
}
finally {
    Remove-Module -Name ExampleApi -ErrorAction SilentlyContinue
    if (Get-Command -Name 'Unregister-ExampleHooks' -CommandType Function -ErrorAction SilentlyContinue) {
        Unregister-ExampleHooks
    }
}

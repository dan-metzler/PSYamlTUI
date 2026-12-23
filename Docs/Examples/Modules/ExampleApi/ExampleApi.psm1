# A stand-in for an API module such as psPAS: signing in stores a session in the
# module's own scope, and every other command uses it. A background job loads a
# fresh copy of the module with no session, which is why the advanced launcher
# passes -JobSession to Start-Menu.

function New-ExampleApiSession {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$User)
    $script:Session = [PSCustomObject]@{
        User     = $User
        Id       = ([guid]::NewGuid().Guid).Substring(0, 8)
        SignedIn = [datetime]::Now
    }
}

function Get-ExampleApiSession {
    [CmdletBinding()]
    param()
    $script:Session
}

function Use-ExampleApiSession {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Session)
    $script:Session = $Session
}

function Get-ExampleApiData {
    [CmdletBinding()]
    param([int]$Count = 3)
    if ($null -eq $script:Session) {
        throw 'Not signed in to the example API. Run New-ExampleApiSession first (or pass the session to background jobs with Start-Menu -JobSession).'
    }
    Start-Sleep -Seconds 2   # pretend to call the API
    Write-Host "  Using session $($script:Session.Id) for $($script:Session.User) (signed in at $($script:Session.SignedIn.ToString('HH:mm:ss')))"
    1..$Count | ForEach-Object { [PSCustomObject]@{ Record = $_; Owner = $script:Session.User } }
}

Export-ModuleMember -Function New-ExampleApiSession, Get-ExampleApiSession, Use-ExampleApiSession, Get-ExampleApiData

# Example for async items: a script that asks for input while it runs.
# In a background job each Read-Host pauses the job and the menu asks it: at
# once if the "Started" screen is still up, or later from the jobs screen (J).
# A name that does not start with "web" is refused and asked for again.

Write-Host 'Looking up servers...'
Start-Sleep -Seconds 1

do {
    $server = Read-Host 'Server name (try one that does not start with web)'
    $ok = $server -like 'web*'
    if (-not $ok) {
        Write-Host "Can't reach '$server'. Server names start with 'web'; try again."
    }
} until ($ok)

Write-Host "Connecting to $server..."
Start-Sleep -Seconds 3

# A second question, asked a few seconds into the job: the menu footer shows
# that the job is waiting, and the jobs screen marks it Waiting for input.
$port = Read-Host 'Port (a number)'
"Connected to ${server}:$port (nothing was really contacted: this is an example)."

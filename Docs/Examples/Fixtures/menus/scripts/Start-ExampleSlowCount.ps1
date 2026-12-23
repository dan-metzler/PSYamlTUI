<#
    Counts for a while in the background, so the jobs screen can be watched:
    output lines are added live, in the order written, and the progress shows
    on the jobs list.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateRange(1, 600)]
    [int]$Seconds
)

Write-Verbose "Counting to $Seconds"
for ($i = 1; $i -le $Seconds; $i++) {
    Write-Progress -Activity 'Counting' -Status ('tick {0} of {1}' -f $i, $Seconds) -PercentComplete ([int](($i - 1) * 100 / $Seconds))
    Write-Host ('  tick {0} of {1}' -f $i, $Seconds)
    if ($i % 5 -eq 0) {
        "Reached $i."
        Write-Warning "Example warning at tick $i"
    }
    Start-Sleep -Seconds 1
}
Write-Progress -Activity 'Counting' -Completed
"Counted to $Seconds."

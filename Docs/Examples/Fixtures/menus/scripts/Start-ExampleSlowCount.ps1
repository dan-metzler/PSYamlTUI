param(
    [Parameter(Mandatory)]
    [ValidateRange(1, 600)]
    [int]$Seconds
)

for ($i = 1; $i -le $Seconds; $i++) {
    Write-Host ('  tick {0} of {1}' -f $i, $Seconds)
    Start-Sleep -Seconds 1
}
"Counted to $Seconds."

# Example for async items: a script that calls a signed-in API module. In a
# background job it works because the launcher hands the session over with
# Start-Menu -JobSession.
param(
    [int]$Count = 2
)

$records = Get-ExampleApiData -Count $Count
"Report: $(@($records).Count) record(s) for $(@($records)[0].Owner)."

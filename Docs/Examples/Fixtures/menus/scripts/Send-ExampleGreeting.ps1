param(
    [Parameter(Mandatory, HelpMessage = 'Who should be greeted?')]
    [string]$Name,

    [switch]$Loud
)

Start-Sleep -Seconds 3
$text = "Hello, $Name!"
if ($Loud) { $text.ToUpperInvariant() } else { $text }

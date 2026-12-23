# Example for async items: a command that asks "Are you sure?" before it acts.
# ConfirmImpact High means PowerShell asks for confirmation by default. In a
# background job the job pauses at the question and the menu asks it; with
# Confirm: false in the YAML it does not ask at all.
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [string]$CacheName = 'example-cache'
)

if ($PSCmdlet.ShouldProcess($CacheName, 'Clear cache')) {
    Start-Sleep -Seconds 2
    "Cleared $CacheName (nothing was really deleted: this is an example)."
}
else {
    "Left $CacheName as it was."
}

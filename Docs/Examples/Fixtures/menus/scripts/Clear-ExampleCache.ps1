# Example for async items: a command that asks "Are you sure?" before it acts.
# ConfirmImpact High means PowerShell asks for confirmation by default, which a
# background job cannot do, so the menu refuses to start it unless the YAML
# passes Confirm: false.
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [string]$CacheName = 'example-cache'
)

if ($PSCmdlet.ShouldProcess($CacheName, 'Clear cache')) {
    Start-Sleep -Seconds 2
    "Cleared $CacheName (nothing was really deleted: this is an example)."
}

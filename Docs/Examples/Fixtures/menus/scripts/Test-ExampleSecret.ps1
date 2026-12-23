param(
    [Parameter(Mandatory)]
    [securestring]$Password
)

# The password itself is never printed.
$length = [System.Net.NetworkCredential]::new('', $Password).Password.Length
"Received a password of $length characters."

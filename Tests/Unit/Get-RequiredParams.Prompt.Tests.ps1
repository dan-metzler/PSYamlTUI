#Requires -Version 5.1
<#
    Prompt parity: parameter sets and prompts versus PowerShell's real binder.

    The parity tests run the binder without a host, so they only see "this parameter
    is missing". These tests run it in a real console host instead (a child process
    whose typed answers come from redirected input), so PowerShell actually prompts.
    Get-RequiredParams gets the same answers, in order, through a mocked prompt.
    Both must end in the same parameter set with the same values, or the same error:
    so the prompts come in the same order, for the same set.
#>

BeforeDiscovery {
    $R = 'end { [pscustomobject]@{ Set = $PSCmdlet.ParameterSetName; Bound = $PSBoundParameters } }'
    $script:Cases = @(
 @{ Id='order-decl';   Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)]`$C,[Parameter(Mandatory)]`$A,[Parameter(Mandatory)]`$B) $R }"; Pre='@{}'; Answers=@('1','2','3') }
 @{ Id='order-pos';    Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory,Position=2)]`$C,[Parameter(Mandatory,Position=0)]`$A,[Parameter(Mandatory)]`$B) $R }"; Pre='@{}'; Answers=@('1','2','3') }
 @{ Id='order-sets';   Def="function Fn { [CmdletBinding(DefaultParameterSetName='S1')] param([Parameter(Mandatory,ParameterSetName='S2')]`$Z,[Parameter(Mandatory,ParameterSetName='S1')]`$Y,[Parameter(Mandatory)]`$X) $R }"; Pre='@{}'; Answers=@('1','2','3') }
 @{ Id='default-prompt'; Def="function Fn { [CmdletBinding(DefaultParameterSetName='ByName')] param([Parameter(Mandatory,ParameterSetName='ByName')]`$Name,[Parameter(Mandatory,ParameterSetName='ById')]`$Id) $R }"; Pre='@{}'; Answers=@('n1') }
 @{ Id='nodefault-prompt'; Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory,ParameterSetName='ByName')]`$Name,[Parameter(Mandatory,ParameterSetName='ById')]`$Id) $R }"; Pre='@{}'; Answers=@('n1') }
 @{ Id='nodefault-shared'; Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory,ParameterSetName='A')][Parameter(Mandatory,ParameterSetName='B')]`$S,[Parameter(Mandatory,ParameterSetName='A')]`$X,[Parameter(Mandatory,ParameterSetName='B')]`$Y) $R }"; Pre='@{S=1}'; Answers=@('v1') }
 @{ Id='mand-in-one-opt-other'; Def="function Fn { [CmdletBinding(DefaultParameterSetName='A')] param([Parameter(Mandatory,ParameterSetName='A')][Parameter(ParameterSetName='B')]`$P,[Parameter(Mandatory,ParameterSetName='B')]`$Q) $R }"; Pre='@{Q=1}'; Answers=@() }
 @{ Id='mand-in-one-opt-other-2'; Def="function Fn { [CmdletBinding(DefaultParameterSetName='A')] param([Parameter(Mandatory,ParameterSetName='A')][Parameter(ParameterSetName='B')]`$P,[Parameter(Mandatory,ParameterSetName='B')]`$Q) $R }"; Pre='@{}'; Answers=@('p1') }
 @{ Id='optional-set-vs-mand'; Def="function Fn { [CmdletBinding()] param([Parameter(ParameterSetName='A')]`$O,[Parameter(Mandatory,ParameterSetName='B')]`$M) $R }"; Pre='@{}'; Answers=@('m1') }
 @{ Id='pipeline-only-set'; Def="function Fn { [CmdletBinding(DefaultParameterSetName='Pipe')] param([Parameter(Mandatory,ValueFromPipeline,ParameterSetName='Pipe')]`$In,[Parameter(Mandatory,ParameterSetName='Named')]`$N) process { [pscustomobject]@{ Set = `$PSCmdlet.ParameterSetName; Bound = `$PSBoundParameters } } }"; Pre='@{}'; Answers=@('i1') }
 @{ Id='pipeline-mand-and-other'; Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory,ValueFromPipeline)]`$In,[Parameter(Mandatory)]`$N) process { [pscustomobject]@{ Set = `$PSCmdlet.ParameterSetName; Bound = `$PSBoundParameters } } }"; Pre='@{}'; Answers=@('i1','n1') }
 @{ Id='array-prompt';  Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][string[]]`$L,[Parameter(Mandatory)]`$Z) $R }"; Pre='@{}'; Answers=@('a','b','','z') }
 @{ Id='allsets-plus-set'; Def="function Fn { [CmdletBinding(DefaultParameterSetName='A')] param([Parameter(Mandatory)]`$Common,[Parameter(ParameterSetName='A')]`$AOpt,[Parameter(Mandatory,ParameterSetName='B')]`$BMand) $R }"; Pre='@{AOpt=1}'; Answers=@('c1') }
 @{ Id='three-sets-two-cand'; Def="function Fn { [CmdletBinding(DefaultParameterSetName='C')] param([Parameter(ParameterSetName='A')][Parameter(ParameterSetName='B')]`$Shared,[Parameter(Mandatory,ParameterSetName='A')]`$AM,[Parameter(Mandatory,ParameterSetName='B')]`$BM,[Parameter(ParameterSetName='C')]`$CO) $R }"; Pre='@{Shared=1}'; Answers=@('x1') }
 @{ Id='shouldprocess-whatif'; Def="function Fn { [CmdletBinding(SupportsShouldProcess,DefaultParameterSetName='A')] param([Parameter(Mandatory,ParameterSetName='A')]`$X,[Parameter(Mandatory,ParameterSetName='B')]`$Y) $R }"; Pre='@{WhatIf=$true}'; Answers=@('x1') }
 @{ Id='helpmessage-set'; Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory,HelpMessage='hm')]`$H) $R }"; Pre='@{}'; Answers=@('!?','h1') }
)
}

BeforeAll {
    . (Join-Path $PSScriptRoot "..\..\Source\Private\Get-RequiredParams.ps1")

    $script:FormatDef = @'
function Format-Bound($h) {
    ($h.GetEnumerator() | Sort-Object Key | ForEach-Object {
        $v = $_.Value
        if ($v -is [System.Management.Automation.SwitchParameter]) { $v = $v.IsPresent }
        $s = if ($v -is [array]) { '[' + ($v -join ',') + ']' } else { "$v" }
        "$($_.Key)=$s"
    }) -join ' '
}
'@
    . ([scriptblock]::Create($script:FormatDef))

    $script:Exe = (Get-Process -Id $PID).Path

    function Invoke-NativePrompted {
        # Runs Fn in a child console host of this same PowerShell, typing $Answers.
        param([string]$Def, [string]$Pre, [string[]]$Answers)
        $file = Join-Path $TestDrive ("case-{0}.ps1" -f [guid]::NewGuid().ToString('N'))
        Set-Content -Path $file -Encoding UTF8 -Value ($script:FormatDef + "`n" + $Def + "`n`$pre = " + $Pre + @'

try { $o = Fn @pre; "RESULT OK set=$($o.Set) " + (Format-Bound $o.Bound) } catch { "RESULT ERR " + $_.Exception.Message }
'@)
        $psi = [System.Diagnostics.ProcessStartInfo]::new($script:Exe)
        $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$file`""
        $psi.UseShellExecute = $false
        $psi.RedirectStandardInput = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.CreateNoWindow = $true
        # Do not hand one edition's module path to the other.
        $null = $psi.EnvironmentVariables.Remove('PSModulePath')
        # The answers must go in without a byte-order mark. The child's stdin is
        # written in the console's input encoding, and when that is UTF-8 (as on
        # GitHub's runners) .NET writes a BOM the moment the stream is opened; the
        # child then reads it as part of the first answer ('<BOM>!?' is not the help
        # request '!?'). PowerShell 7 can say which encoding to use; on 5.1 the
        # console's input encoding is switched to UTF-8 without a BOM while starting.
        $noBom = [System.Text.UTF8Encoding]::new($false)
        $savedInput = $null
        if ($null -ne $psi.PSObject.Properties['StandardInputEncoding']) {
            $psi.StandardInputEncoding = $noBom
        }
        else {
            try { $savedInput = [Console]::InputEncoding; [Console]::InputEncoding = $noBom } catch { $savedInput = $null }
        }
        try { $proc = [System.Diagnostics.Process]::Start($psi) }
        finally { if ($null -ne $savedInput) { try { [Console]::InputEncoding = $savedInput } catch { } } }
        foreach ($a in $Answers) { $proc.StandardInput.WriteLine($a) }
        $proc.StandardInput.Close()
        $stdout = $proc.StandardOutput.ReadToEnd()
        $null = $proc.StandardError.ReadToEnd()
        if (-not $proc.WaitForExit(60000)) { $proc.Kill(); throw 'native run timed out' }
        $line = ($stdout -split "`r?`n") | Where-Object { $_ -like 'RESULT *' } | Select-Object -First 1
        if ($null -eq $line) { throw "no result from the native run: $stdout" }
        return $line.TrimEnd()
    }
}

Describe 'Get-RequiredParams prompts like the PowerShell binder' {
    BeforeEach {
        Mock Write-Host {}
        Mock Test-RequiredParamConsole { $false }
    }

    It '<Id>' -ForEach $script:Cases {
        $native = Invoke-NativePrompted -Def $Def -Pre $Pre -Answers $Answers

        Remove-Item -Path Function:\Fn -ErrorAction SilentlyContinue
        . ([scriptblock]::Create($Def))
        $pre = & ([scriptblock]::Create($Pre))
        $script:AnswerQueue = [System.Collections.Queue]::new()
        foreach ($a in $Answers) { $script:AnswerQueue.Enqueue($a) }
        Mock Invoke-UIPrompt {
            $n = $Descriptions[0].Name
            if ($script:AnswerQueue.Count -eq 0) { throw "no answer left for $n" }
            @{ $n = $script:AnswerQueue.Dequeue() }
        }
        $ours = try {
            $splat = Get-RequiredParams -Name 'Fn' -PreSupplied $pre
            $o = Fn @splat
            ("RESULT OK set=$($o.Set) " + (Format-Bound $o.Bound)).TrimEnd()
        }
        catch {
            "RESULT ERR " + $_.Exception.Message
        }

        $ours | Should -BeExactly $native
    }
}

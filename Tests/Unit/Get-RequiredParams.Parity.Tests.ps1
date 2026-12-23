#Requires -Version 5.1
<#
    Parity tests: Get-RequiredParams versus PowerShell's real parameter binder.

    Each case defines a function Fn and a hashtable of supplied values. The same
    values are splatted onto Fn in a fresh runspace with no host, where PowerShell's
    own binder either binds them or fails; Get-RequiredParams must reach the same
    result -- the same bound values and types, or the same error text.

    Expected differences, each deliberate:
      Prompt      -- the binder reports a missing mandatory parameter (no host to ask);
                     Get-RequiredParams prompts for that same parameter instead.
      PassThrough -- a simple (non-advanced) command gets an unknown key in $args;
                     Get-RequiredParams passes the key through in the splat.
      YamlBool    -- menu YAML sends booleans as strings, so 'true'/'false' are
                     accepted for [switch] and [bool] where the binder refuses strings.

    [Credential()] string transformation is not covered here: it opens a credential
    prompt (a GUI window on Windows PowerShell 5.1).

    The dyn-* cases use a DynamicParam block whose parameters depend on the values
    bound to the static parameters.
#>

BeforeDiscovery {
    # $B is expanded into each Def as the function body.
    $B = '$PSBoundParameters'
    $script:Cases = @(
    @{Id='unknown-key-advanced'; Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][string]`$A) $B }"; Pre='@{A="x"; Nope=1}'; Expect='Same'}
    @{Id='unknown-key-simple';   Def="function Fn { param([Parameter(Mandatory)][string]`$A) $B }"; Pre='@{A="x"; Nope=1}'; Expect='Same'}
    @{Id='unknown-key-noattr';   Def="function Fn { param([string]`$A) `"A=`$A args=`$args`" }"; Pre='@{A="x"; Nope=1}'; Expect='PassThrough'}
    @{Id='prefix-key';           Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][string]`$Server) $B }"; Pre='@{Serv="x"}'; Expect='Same'}
    @{Id='ambiguous-prefix';     Def="function Fn { [CmdletBinding()] param([string]`$Server,[string]`$Service) $B }"; Pre='@{Serv="x"}'; Expect='Same'}
    @{Id='int-overflow';         Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][int]`$N) $B }"; Pre='@{N="99999999999"}'; Expect='Same'}
    @{Id='int-from-double';      Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][int]`$N) $B }"; Pre='@{N=1.6}'; Expect='Same'}
    @{Id='validaterange';        Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][ValidateRange(1,5)][int]`$N) $B }"; Pre='@{N=9}'; Expect='Same'}
    @{Id='validatepattern';      Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][ValidatePattern('^a')][string]`$S) $B }"; Pre='@{S="b"}'; Expect='Same'}
    @{Id='validatelength';       Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][ValidateLength(2,3)][string]`$S) $B }"; Pre='@{S="a"}'; Expect='Same'}
    @{Id='validatecount';        Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][ValidateCount(1,2)][string[]]`$S) $B }"; Pre='@{S=@("a","b","c")}'; Expect='Same'}
    @{Id='validateset-each';     Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][ValidateSet('a','b')][string[]]`$S) $B }"; Pre='@{S=@("a","z")}'; Expect='Same'}
    @{Id='validateset-case';     Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][ValidateSet('admin')][string]`$S) $B }"; Pre='@{S="ADMIN"}'; Expect='Same'}
    @{Id='notnullorempty-opt';   Def="function Fn { [CmdletBinding()] param([ValidateNotNullOrEmpty()][string]`$S) $B }"; Pre='@{S=""}'; Expect='Same'}
    @{Id='validatenotnull-opt';  Def="function Fn { [CmdletBinding()] param([ValidateNotNull()][object]`$S) $B }"; Pre='@{S=$null}'; Expect='Same'}
    @{Id='validatescript-fail';  Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][ValidateScript({`$_ -gt 3})][int]`$N) $B }"; Pre='@{N=1}'; Expect='Same'}
    @{Id='datetime';             Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][datetime]`$D) $B }"; Pre='@{D="2024-01-02"}'; Expect='Same'}
    @{Id='guid-bad';             Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][guid]`$G) $B }"; Pre='@{G="bad"}'; Expect='Same'}
    @{Id='char-two';             Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][char]`$C) $B }"; Pre='@{C="ab"}'; Expect='Same'}
    @{Id='intarray-csv';         Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][int[]]`$N) $B }"; Pre='@{N="1,2"}'; Expect='Same'}
    @{Id='switch-str-false';     Def="function Fn { [CmdletBinding()] param([switch]`$W) $B }"; Pre='@{W="false"}'; Expect='YamlBool'}
    @{Id='bool-yes';             Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][bool]`$F) $B }"; Pre='@{F="yes"}'; Expect='Same'}
    @{Id='bool-from-int2';       Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][bool]`$F) $B }"; Pre='@{F=2}'; Expect='Same'}
    @{Id='nullable-int-null';    Def="function Fn { [CmdletBinding()] param([Nullable[int]]`$N) $B }"; Pre='@{N=$null}'; Expect='Same'}
    @{Id='int-null-opt';         Def="function Fn { [CmdletBinding()] param([int]`$N) $B }"; Pre='@{N=$null}'; Expect='Same'}
    @{Id='mand-int-null';        Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][int]`$N) $B }"; Pre='@{N=$null}'; Expect='Same'}
    @{Id='mand-int-null-allow';  Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][AllowNull()][Nullable[int]]`$N) $B }"; Pre='@{N=$null}'; Expect='Same'}
    @{Id='mand-str-empty';       Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][string]`$S) $B }"; Pre='@{S=""}'; Expect='Same'}
    @{Id='mand-arr-empty';       Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][string[]]`$S) $B }"; Pre='@{S=@()}'; Expect='Same'}
    @{Id='mand-arr-empty-allow'; Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][AllowEmptyCollection()][string[]]`$S) $B }"; Pre='@{S=@()}'; Expect='Same'}
    @{Id='mand-arr-nullelem';    Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][string[]]`$S) $B }"; Pre='@{S=@("a",$null)}'; Expect='Same'}
    @{Id='remaining-args';       Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory,ValueFromRemainingArguments)][string[]]`$Rest) $B }"; Pre='@{}'; Expect='Prompt'}
    @{Id='sets-conflict';        Def="function Fn { [CmdletBinding(DefaultParameterSetName='A')] param([Parameter(Mandatory,ParameterSetName='A')]`$X,[Parameter(Mandatory,ParameterSetName='B')]`$Y) $B }"; Pre='@{X=1;Y=2}'; Expect='Same'}
    @{Id='sets-ambig-default';   Def="function Fn { [CmdletBinding(DefaultParameterSetName='A')] param([Parameter(Mandatory,ParameterSetName='A')]`$X,[Parameter(Mandatory,ParameterSetName='B')]`$Y,[Parameter(ParameterSetName='A')][Parameter(ParameterSetName='B')]`$Z) $B }"; Pre='@{Z=1}'; Expect='Prompt'}
    @{Id='sets-ambig-nodefault'; Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory,ParameterSetName='A')]`$X,[Parameter(Mandatory,ParameterSetName='B')]`$Y,[Parameter(ParameterSetName='A')][Parameter(ParameterSetName='B')]`$Z) $B }"; Pre='@{Z=1}'; Expect='Same'}
    @{Id='sets-optional-only';   Def="function Fn { [CmdletBinding(DefaultParameterSetName='A')] param([Parameter(ParameterSetName='A')]`$X,[Parameter(ParameterSetName='B')]`$Y) $B }"; Pre='@{}'; Expect='Same'}
    @{Id='sets-unique-by-mand';  Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory,ParameterSetName='A')]`$X,[Parameter(ParameterSetName='B')]`$Y) $B }"; Pre='@{}'; Expect='Same'}
    @{Id='enum-bad';             Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][System.DayOfWeek]`$D) $B }"; Pre='@{D="Funday"}'; Expect='Same'}
    @{Id='enum-flags';           Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][System.IO.FileAttributes]`$A) $B }"; Pre='@{A="ReadOnly,Hidden"}'; Expect='Same'}
    @{Id='hashtable-from-str';   Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][hashtable]`$H) $B }"; Pre='@{H="x"}'; Expect='Same'}
    @{Id='scriptblock-from-str'; Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][scriptblock]`$SB) $B }"; Pre='@{SB="1"}'; Expect='Same'}
    @{Id='type-from-str';        Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][type]`$T) $B }"; Pre='@{T="System.String"}'; Expect='Same'}
    @{Id='securestring-from-str';Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][securestring]`$P) $B }"; Pre='@{P="plain"}'; Expect='Same'}
    @{Id='string-from-array';    Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][string]`$S) $B }"; Pre='@{S=@("a","b")}'; Expect='Same'}
    @{Id='common-bad-value';     Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][string]`$S) $B }"; Pre='@{S="a"; ErrorAction="Bogus"}'; Expect='Same'}
    @{Id='alias-dup';            Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][Alias('CN')][string]`$Server) $B }"; Pre='@{Server="a"; CN="b"}'; Expect='Same'}
    @{Id='transform-attr';       Def="class UpperAttribute : System.Management.Automation.ArgumentTransformationAttribute { [object] Transform([System.Management.Automation.EngineIntrinsics]`$e,[object]`$v) { return ([string]`$v).ToUpper() } }; function Fn { [CmdletBinding()] param([Parameter(Mandatory)][Upper()][ValidateSet('ABC')][string]`$S) $B }"; Pre='@{S="abc"}'; Expect='Same'}
    @{Id='pipeline-mand';        Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory,ValueFromPipeline)][string]`$V) process { $B } }"; Pre='@{}'; Expect='Prompt'}
    @{Id='notnullorwhitespace';  Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][ValidateNotNullOrWhiteSpace()][string]`$S) $B }"; Pre='@{S="  "}'; Expect='Same'; MinMajor=7}
    @{Id='validatedrive';        Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][ValidateDrive('C')][string]`$P) $B }"; Pre='@{P="Z:\x"}'; Expect='Same'}
    @{Id='sets-satisfied-vs-default'; Def="function Fn { [CmdletBinding(DefaultParameterSetName='A')] param([Parameter(Mandatory,ParameterSetName='A')]`$X,[Parameter(ParameterSetName='B')]`$Y) $B }"; Pre='@{}'; Expect='Prompt'}
    @{Id='null-elem-obj';        Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][object[]]`$X) $B }"; Pre='@{X=@(1,$null)}'; Expect='Same'}
    @{Id='int-from-1elem-array'; Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][int]`$X) $B }"; Pre='@{X=@(5)}'; Expect='Same'}
    @{Id='switch-from-1';        Def="function Fn { [CmdletBinding()] param([switch]`$X) $B }"; Pre='@{X=1}'; Expect='Same'}
    @{Id='pstypename-bad';       Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][PSTypeName('My.T')][psobject]`$X) $B }"; Pre='@{X=[pscustomobject]@{a=1}}'; Expect='Same'}
    @{Id='pstypename-ok';        Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][PSTypeName('My.T')][psobject]`$X) $B }"; Pre='@{X=[pscustomobject]@{PSTypeName="My.T";a=1}}'; Expect='Same'}
    @{Id='mand-int-empty-str';   Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][int]`$X) $B }"; Pre='@{X=""}'; Expect='Same'}
    @{Id='mand-str-null';        Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][string]`$X) $B }"; Pre='@{X=$null}'; Expect='Same'}
    @{Id='mand-obj-null';        Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][object]`$X) $B }"; Pre='@{X=$null}'; Expect='Same'}
    @{Id='allownull-strarr-null';Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][AllowNull()][string[]]`$X) $B }"; Pre='@{X=@("a",$null)}'; Expect='Same'}
    @{Id='alias-prefix';         Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][Alias('ComputerName')][string]`$Server) $B }"; Pre='@{Comp="x"}'; Expect='Same'}
    @{Id='common-prefix';        Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][string]`$S) $B }"; Pre='@{S="a"; Verb=$true}'; Expect='Same'}
    @{Id='script-simple-unknown';Def="Set-Item function:Fn ([scriptblock]::Create('param([string]`$A) `"A=`$A args=`$args`"'))"; Pre='@{A="x"; Nope=1}'; Expect='PassThrough'}
    @{Id='enum-int';             Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][System.DayOfWeek]`$D) $B }"; Pre='@{D=2}'; Expect='Same'}
    @{Id='double-culture';       Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][double]`$D) $B }"; Pre='@{D="1.5"}'; Expect='Same'}
    @{Id='validaterange-enum';   Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][ValidateRange('Positive')][int]`$N) $B }"; Pre='@{N=0}'; Expect='Same'; MinMajor=7}
    @{Id='sets-nodefault-two-satisfied'; Def="function Fn { [CmdletBinding()] param([Parameter(ParameterSetName='A')]`$X,[Parameter(ParameterSetName='B')]`$Y) $B }"; Pre='@{}'; Expect='Same'}
    @{Id='sets-default-not-candidate'; Def="function Fn { [CmdletBinding(DefaultParameterSetName='A')] param([Parameter(Mandatory,ParameterSetName='A')]`$X,[Parameter(Mandatory,ParameterSetName='B')]`$Y,[Parameter(ParameterSetName='B')][Parameter(ParameterSetName='C')]`$Z,[Parameter(Mandatory,ParameterSetName='C')]`$W) $B }"; Pre='@{Z=1}'; Expect='Same'}
    @{Id='sets-default-not-cand-one-sat'; Def="function Fn { [CmdletBinding(DefaultParameterSetName='A')] param([Parameter(Mandatory,ParameterSetName='A')]`$X,[Parameter(ParameterSetName='B')]`$Y,[Parameter(ParameterSetName='B')][Parameter(ParameterSetName='C')]`$Z,[Parameter(Mandatory,ParameterSetName='C')]`$W) $B }"; Pre='@{Z=1}'; Expect='Same'}
    @{Id='int-from-obj-array';   Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][int]`$X) $B }"; Pre='@{X=@(1,2)}'; Expect='Same'}
    @{Id='arraylist-from-array'; Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][System.Collections.ArrayList]`$X) $B }"; Pre='@{X=@(1,2)}'; Expect='Same'}
    @{Id='strarr-from-scalar';   Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][string[]]`$X) $B }"; Pre='@{X="a"}'; Expect='Same'}
    @{Id='intarr-from-strarr';   Def="function Fn { [CmdletBinding()] param([Parameter(Mandatory)][int[]]`$X) $B }"; Pre='@{X=@("1","x")}'; Expect='Same'}
    )

    # Dynamic parameters: Fn adds parameter <Name> of type <Type> when <Cond> holds
    # for the values bound to its static parameters.
    function New-DynDef {
        param([string]$Static, [string]$Cond, [string]$Name, [string]$Type = 'string', [string]$Mandatory = '$false', [string]$Binding = '')
        $dyn = 'DynamicParam { $d = [System.Management.Automation.RuntimeDefinedParameterDictionary]::new(); ' +
        'if (COND) { $a = [System.Collections.ObjectModel.Collection[Attribute]]::new(); ' +
        '$p = [System.Management.Automation.ParameterAttribute]::new(); $p.Mandatory = MAND; $a.Add($p); ' +
        '$d.Add("NAME", [System.Management.Automation.RuntimeDefinedParameter]::new("NAME", [TYPE], $a)) }; $d }'
        $dyn = $dyn.Replace('COND', $Cond).Replace('NAME', $Name).Replace('TYPE', $Type).Replace('MAND', $Mandatory)
        "function Fn { [CmdletBinding($Binding)] param($Static) $dyn end { `$PSBoundParameters } }"
    }
    $tgt = '[Parameter(Mandatory)][string]$Target'
    $isDb = '$PSBoundParameters["Target"] -eq "Db"'
    $script:Cases += @(
    @{Id='dyn-supplied';          Def=(New-DynDef $tgt $isDb 'DbName' -Mandatory '$true'); Pre='@{Target="Db"; DbName="x"}'; Expect='Same'}
    @{Id='dyn-missing-mandatory'; Def=(New-DynDef $tgt $isDb 'DbName' -Mandatory '$true'); Pre='@{Target="Db"}'; Expect='Prompt'}
    @{Id='dyn-not-added';         Def=(New-DynDef $tgt $isDb 'DbName' -Mandatory '$true'); Pre='@{Target="Web"; DbName="x"}'; Expect='Same'}
    @{Id='dyn-not-added-ok';      Def=(New-DynDef $tgt $isDb 'DbName' -Mandatory '$true'); Pre='@{Target="Web"}'; Expect='Same'}
    @{Id='dyn-prefix-key';        Def=(New-DynDef $tgt $isDb 'DbName' -Mandatory '$true'); Pre='@{Tar="Db"; DbN="x"}'; Expect='Same'}
    @{Id='dyn-int-converted';     Def=(New-DynDef $tgt $isDb 'Port' -Type 'int'); Pre='@{Target="Db"; Port="80"}'; Expect='Same'}
    @{Id='dyn-int-bad';           Def=(New-DynDef $tgt $isDb 'Port' -Type 'int'); Pre='@{Target="Db"; Port="abc"}'; Expect='Same'}
    @{Id='dyn-dash-value';        Def=(New-DynDef $tgt '$PSBoundParameters["Target"] -eq "-Db"' 'DbName'); Pre='@{Target="-Db"; DbName="x"}'; Expect='Same'}
    @{Id='dyn-static-bad';        Def=(New-DynDef ($tgt + ',[int]$N') $isDb 'DbName'); Pre='@{Target="Db"; N="abc"; DbName="x"}'; Expect='Same'}
    @{Id='dyn-static-empty';      Def=(New-DynDef $tgt $isDb 'DbName'); Pre='@{Target=""; DbName="x"}'; Expect='Same'}
    @{Id='dyn-from-switch';       Def=(New-DynDef '[switch]$Fast' '$Fast' 'Turbo' -Type 'int'); Pre='@{Fast=$true; Turbo=2}'; Expect='Same'}
    @{Id='dyn-from-switch-yaml';  Def=(New-DynDef '[switch]$Fast' '$Fast' 'Turbo' -Type 'int'); Pre='@{Fast="true"; Turbo=2}'; Expect='YamlBool'}
    @{Id='dyn-switch-yaml';       Def=(New-DynDef $tgt $isDb 'Quick' -Type 'switch'); Pre='@{Target="Db"; Quick="true"}'; Expect='YamlBool'}
    @{Id='dyn-no-positional';     Def=(New-DynDef $tgt $isDb 'DbName' -Binding 'PositionalBinding=$false'); Pre='@{Target="Db"; DbName="x"}'; Expect='Same'}
    @{Id='dyn-unknown-key';       Def=(New-DynDef $tgt $isDb 'DbName'); Pre='@{Target="Db"; Nope=1}'; Expect='Same'}
    @{Id='dyn-dup-key';           Def=(New-DynDef $tgt $isDb 'DbName'); Pre='@{Target="Db"; DbName="x"; DbN="y"}'; Expect='Same'}
    )
}

BeforeAll {
    . (Join-Path $PSScriptRoot "..\..\Source\Private\Get-RequiredParams.ps1")

    # Formats bound values the same way on both sides: name=value:type, sorted.
    $script:FormatDef = @'
function Format-Bound($h) {
    ($h.GetEnumerator() | Sort-Object Key | ForEach-Object {
        $v = $_.Value
        if ($v -is [System.Management.Automation.SwitchParameter]) { $v = $v.IsPresent }
        $t = if ($null -eq $v) { 'null' } else { $v.GetType().Name }
        $shown = if ($v -is [array]) { '[' + ($v -join ',') + ']' } else { "$v" }
        "$($_.Key)=${shown}:$t"
    }) -join ' '
}
'@
    . ([scriptblock]::Create($script:FormatDef))

    function Invoke-NativeBinding {
        param([hashtable]$Case)
        $ps = [powershell]::Create()
        try {
            $script = $script:FormatDef + "`n" + $Case.Def + "`n`$p = " + $Case.Pre +
            "`n`$o = Fn @p`nif (`$o -is [System.Collections.IDictionary]) { 'OK ' + (Format-Bound `$o) } else { 'OK ' + [string]`$o }"
            $null = $ps.AddScript($script)
            $out = $ps.Invoke()
            if ($ps.Streams.Error.Count -gt 0) {
                $e = $ps.Streams.Error[0]
                return [PSCustomObject]@{ Ok = $false; Id = $e.FullyQualifiedErrorId.Split(',')[0]; Text = $e.Exception.Message }
            }
            return [PSCustomObject]@{ Ok = $true; Id = ''; Text = ([string]($out -join ' ')).Trim() }
        }
        catch {
            $ex = $_.Exception
            while ($ex -is [System.Management.Automation.MethodInvocationException] -and $null -ne $ex.InnerException) { $ex = $ex.InnerException }
            $id = if ($null -ne $ex.ErrorRecord) { $ex.ErrorRecord.FullyQualifiedErrorId.Split(',')[0] } else { $ex.GetType().Name }
            return [PSCustomObject]@{ Ok = $false; Id = $id; Text = $ex.Message }
        }
        finally {
            $ps.Dispose()
        }
    }
}

Describe 'Get-RequiredParams matches the PowerShell binder' {
    BeforeEach {
        Mock Write-Host {}
        Mock Test-RequiredParamConsole { $false }
        # A prompt means "this parameter was missing" -- stop and report which one.
        Mock Invoke-UIPrompt { throw "PROMPT:$($Descriptions[0].Name -replace '\[\d+\]$', '')" }
        Mock Invoke-CredentialPrompt { throw 'PROMPT:credential' }
    }

    It '<Id>' -ForEach $script:Cases {
        if ($MinMajor -and $PSVersionTable.PSVersion.Major -lt $MinMajor) {
            Set-ItResult -Skipped -Because "needs PowerShell $MinMajor"
            return
        }

        $case = @{ Def = $Def; Pre = $Pre }
        $native = Invoke-NativeBinding -Case $case

        Remove-Item -Path Function:\Fn -ErrorAction SilentlyContinue
        . ([scriptblock]::Create($Def))
        $pre = & ([scriptblock]::Create($Pre))
        $ours = try {
            $r = Get-RequiredParams -Name 'Fn' -PreSupplied $pre
            [PSCustomObject]@{ Ok = $true; Text = ('OK ' + (Format-Bound $r)).Trim() }
        }
        catch {
            [PSCustomObject]@{ Ok = $false; Text = $_.Exception.Message }
        }

        switch ($Expect) {
            'Same' {
                if ($native.Ok) {
                    $ours.Text | Should -BeExactly $native.Text
                }
                else {
                    $ours.Ok | Should -BeFalse -Because "the binder failed with: $($native.Text)"
                    $ours.Text | Should -BeExactly $native.Text
                }
            }
            'Prompt' {
                $native.Id | Should -Be 'MissingMandatoryParameter'
                $missingName = ($native.Text -replace '^.*parameters: ', '').TrimEnd('.')
                $ours.Text | Should -BeExactly "PROMPT:$missingName"
            }
            'PassThrough' {
                $native.Ok | Should -BeTrue
                $native.Text | Should -Match 'args=-Nope: 1'
                $ours.Text | Should -Match 'Nope=1:Int32'
            }
            'YamlBool' {
                # Script parameters fail as a transformation; dynamic ones in the binder.
                $native.Id | Should -BeIn @('ParameterArgumentTransformationError', 'CannotConvertArgument')
                $ours.Ok | Should -BeTrue
            }
        }
    }
}

# Get-RequiredParams and helpers.
#
# Goal: collect every parameter a command needs BEFORE it runs, so the command can
# later run without a console (for example in a thread job). Every value is checked
# the way PowerShell's own parameter binder would check it, in the same order and
# with the same error text, so a bad value fails here -- in the foreground, where
# the user can see it -- instead of inside a background job.
#
# Binder order mirrored for each value:
#   1. ArgumentTransformation attributes (e.g. [Credential()], custom transforms)
#   2. Type conversion (bool/switch rules, no array-to-scalar, PSTypeName)
#   3. Mandatory null / empty-string / empty-array checks
#   4. Validate* attributes
#
# Dynamic parameters are read for the supplied values first, as the binder does
# (see Get-RequiredParamDynamicCommand). Like the binder, a value typed at a prompt
# does not add dynamic parameters afterwards.
#
# Deliberate differences from the binder (all documented in the tests):
#   - [bool] and [switch] also accept the strings true/false/$true/$false/1/0,
#     because menu YAML delivers booleans as strings.
#   - Empty input at a prompt re-prompts instead of failing the command.
#   - Mandatory [switch], [scriptblock], dictionary, and secret-array parameters
#     cannot be typed at a prompt, so a missing one throws before any prompt.
#   - Ctrl+C or Esc at a prompt throws System.OperationCanceledException (cancel
#     this action) instead of stopping the whole script. See Read-RequiredParamLine.
#   - A cancelled credential window throws the same, instead of binding $null.

# -- Cancelling a prompt -------------------------------------------------------------
# PowerShell's own prompts treat Ctrl+C as "stop everything": the whole script (and so
# the whole menu) ends, and no catch block can stop that. When a real console is
# available, prompts here read keys themselves with Ctrl+C turned into ordinary input,
# so Ctrl+C or Esc cancels just this collection: Get-RequiredParams throws a
# System.OperationCanceledException, which the menu catches to return to the menu.

function Test-RequiredParamConsole {
    # True when keys can be read from a real console. False for redirected input and
    # hosts without a console (ISE, hostless runspaces), which keep the host prompts.
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    try {
        if ([Console]::IsInputRedirected) { return $false }
        $null = [Console]::KeyAvailable
        return $true
    }
    catch {
        return $false
    }
}

function Read-RequiredParamKey {
    # Thin wrapper around [Console]::ReadKey so tests can feed keys.
    [CmdletBinding()]
    param()
    return [Console]::ReadKey($true)
}

function Write-RequiredParamErase {
    # Erases the last echoed character, including when it wrapped onto the line above.
    [CmdletBinding()]
    param()
    try {
        if ([Console]::CursorLeft -gt 0) {
            [Console]::Write("`b `b")
        }
        elseif ([Console]::CursorTop -gt 0) {
            $left = [Console]::BufferWidth - 1
            $top = [Console]::CursorTop - 1
            [Console]::SetCursorPosition($left, $top)
            [Console]::Write(' ')
            [Console]::SetCursorPosition($left, $top)
        }
    }
    catch {}
}

function New-RequiredParamCancel {
    # The exception every cancelled prompt throws.
    param([string]$Label)
    return [System.OperationCanceledException]::new("Cancelled at the prompt for '$Label'.")
}

function Read-RequiredParamLine {
    <#
    .SYNOPSIS
        Reads one line from the console. Ctrl+C or Esc cancels.
    .DESCRIPTION
        Echoes typed characters (or * with -AsSecureString), supports Backspace, and
        returns on Enter. With -AsSecureString the characters go straight into a
        SecureString and are never held as a plain string.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Prompt,

        [Parameter()]
        [switch]$AsSecureString
    )

    $chars = [System.Collections.Generic.List[char]]::new()
    $secure = if ($AsSecureString) { [System.Security.SecureString]::new() } else { $null }
    $count = 0

    $oldTreat = $null
    try { $oldTreat = [Console]::TreatControlCAsInput; [Console]::TreatControlCAsInput = $true } catch {}
    try {
        Write-Host "${Prompt}: " -NoNewline
        while ($true) {
            $key = Read-RequiredParamKey
            $isCtrlC = ($key.Key -eq [ConsoleKey]::C -and ($key.Modifiers -band [ConsoleModifiers]::Control)) -or [int]$key.KeyChar -eq 3
            if ($isCtrlC -or $key.Key -eq [ConsoleKey]::Escape) {
                Write-Host ''
                throw (New-RequiredParamCancel -Label $Prompt)
            }
            if ($key.Key -eq [ConsoleKey]::Enter) {
                Write-Host ''
                break
            }
            if ($key.Key -eq [ConsoleKey]::Backspace) {
                if ($count -gt 0) {
                    $count--
                    if ($AsSecureString) { $secure.RemoveAt($count) } else { $chars.RemoveAt($count) }
                    Write-RequiredParamErase
                }
                continue
            }
            # Arrows, Tab, function keys and other control keys are ignored.
            if ([int]$key.KeyChar -lt 32) { continue }

            if ($AsSecureString) {
                $secure.AppendChar($key.KeyChar)
                Write-Host '*' -NoNewline
            }
            else {
                $chars.Add($key.KeyChar)
                Write-Host $key.KeyChar -NoNewline
            }
            $count++
        }
    }
    finally {
        if ($null -ne $oldTreat) { try { [Console]::TreatControlCAsInput = $oldTreat } catch {} }
    }

    if ($AsSecureString) {
        $secure.MakeReadOnly()
        return $secure
    }
    return [string]::new($chars.ToArray())
}

function Invoke-UIPrompt {
    # Same contract as $Host.UI.Prompt (returns a dictionary keyed by field name).
    # Uses the cancellable console reader when it can; tests mock this function.
    [CmdletBinding()]
    param(
        [string]$Caption,
        [string]$Message,
        [System.Collections.ObjectModel.Collection[System.Management.Automation.Host.FieldDescription]]$Descriptions
    )
    if (-not (Test-RequiredParamConsole)) {
        return $Host.UI.Prompt($Caption, $Message, $Descriptions)
    }
    $result = [System.Collections.Generic.Dictionary[string, psobject]]::new()
    foreach ($field in $Descriptions) {
        $result[$field.Name] = [psobject](Read-RequiredParamLine -Prompt $field.Name)
    }
    return $result
}

function Read-RequiredParamSecret {
    # A masked prompt returning a SecureString. Cancellable on a console.
    [CmdletBinding()]
    param([string]$Prompt)
    if (Test-RequiredParamConsole) {
        return (Read-RequiredParamLine -Prompt $Prompt -AsSecureString)
    }
    return (Read-Host -Prompt $Prompt -AsSecureString)
}

function Invoke-CredentialPrompt {
    # Same contract as $Host.UI.PromptForCredential. A cancelled prompt throws
    # OperationCanceledException instead of returning $null.
    # On PowerShell 7 a console prompt is used (cancellable with Ctrl+C or Esc).
    # Windows PowerShell 5.1 keeps its own credential window, whose Cancel button
    # cancels the same way.
    [CmdletBinding()]
    param(
        [string]$Caption,
        [string]$Message,
        [string]$UserName,
        [string]$TargetName
    )
    if ($PSVersionTable.PSVersion.Major -ge 6 -and (Test-RequiredParamConsole)) {
        if (-not [string]::IsNullOrEmpty($Caption)) { Write-Host $Caption }
        if (-not [string]::IsNullOrEmpty($Message)) { Write-Host $Message }
        while ([string]::IsNullOrEmpty($UserName)) {
            $UserName = Read-RequiredParamLine -Prompt 'User'
        }
        $password = Read-RequiredParamLine -Prompt "Password for user $UserName" -AsSecureString
        return [System.Management.Automation.PSCredential]::new($UserName, $password)
    }
    $cred = $Host.UI.PromptForCredential($Caption, $Message, $UserName, $TargetName)
    if ($null -eq $cred) {
        throw (New-RequiredParamCancel -Label $(if ($Caption) { $Caption } else { 'credential' }))
    }
    return $cred
}

function Test-RequiredParamPromptable {
    <#
    .SYNOPSIS
        Returns $false for parameter types a user cannot type at a prompt.
    .DESCRIPTION
        Switches, script blocks and dictionaries have no sensible text form, and
        arrays of SecureString or PSCredential would need one masked prompt per
        element. These must come from the menu YAML or the caller instead.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [type]$Type
    )

    if ($Type -eq [System.Management.Automation.SwitchParameter]) { return $false }
    if ($Type -eq [scriptblock]) { return $false }
    if ([System.Collections.IDictionary].IsAssignableFrom($Type)) { return $false }
    if ($Type.IsArray) {
        $elementType = $Type.GetElementType()
        if ($elementType -eq [System.Security.SecureString]) { return $false }
        if ($elementType -eq [System.Management.Automation.PSCredential]) { return $false }
        return (Test-RequiredParamPromptable -Type $elementType)
    }
    return $true
}

function Get-BinderMessage {
    <#
    .SYNOPSIS
        Returns one of PowerShell's own parameter-binder messages, filled in.
    .DESCRIPTION
        Reads the template from System.Management.Automation's resources, so the text
        matches the running PowerShell version and UI language exactly (PS 7 and 5.1
        word some messages differently). Falls back to the English PS 7 text when the
        resources cannot be read. In the templates {1} is the parameter name and {6}
        is the detail text.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('AmbiguousParameterSet', 'ParameterAlreadyBound', 'NamedParameterNotFound', 'AmbiguousParameter',
            'ParameterArgumentTransformationError', 'ParameterArgumentValidationError',
            'ParameterArgumentValidationErrorNullNotAllowed', 'ParameterArgumentValidationErrorEmptyStringNotAllowed',
            'ParameterArgumentValidationErrorEmptyArrayNotAllowed', 'MismatchedPSTypeName', 'CannotConvertArgumentNoMessage')]
        [string]$Key,

        [Parameter()]
        [string]$Name = '',

        [Parameter()]
        [string]$Detail = ''
    )

    $fallback = @{
        AmbiguousParameterSet                                 = 'Parameter set cannot be resolved using the specified named parameters. One or more parameters issued cannot be used together or an insufficient number of parameters were provided.'
        ParameterAlreadyBound                                 = 'Cannot bind parameter because parameter ''{1}'' is specified more than once. To provide multiple values to parameters that can accept multiple values, use the array syntax. For example, "-parameter value1,value2,value3".'
        NamedParameterNotFound                                = 'A parameter cannot be found that matches parameter name ''{1}''.'
        AmbiguousParameter                                    = 'Parameter cannot be processed because the parameter name ''{1}'' is ambiguous. Possible matches include:{6}.'
        ParameterArgumentTransformationError                  = 'Cannot process argument transformation on parameter ''{1}''. {6}'
        ParameterArgumentValidationError                      = 'Cannot validate argument on parameter ''{1}''. {6}'
        ParameterArgumentValidationErrorNullNotAllowed        = 'Cannot bind argument to parameter ''{1}'' because it is null.'
        ParameterArgumentValidationErrorEmptyStringNotAllowed = 'Cannot bind argument to parameter ''{1}'' because it is an empty string.'
        ParameterArgumentValidationErrorEmptyArrayNotAllowed  = 'Cannot bind argument to parameter ''{1}'' because it is an empty array.'
        MismatchedPSTypeName                                  = 'Cannot bind argument to parameter ''{1}'', because PSTypeNames of the argument do not match the PSTypeName required by the parameter: {6}.'
        CannotConvertArgumentNoMessage                        = 'Cannot bind parameter ''{1}''. {6}'
    }

    if ($null -eq $script:RequiredParams_BinderStrings) {
        $script:RequiredParams_BinderStrings = $false
        # PS 7 embeds the resources under a longer name than Windows PowerShell 5.1.
        foreach ($baseName in 'System.Management.Automation.resources.ParameterBinderStrings', 'ParameterBinderStrings') {
            try {
                $rm = [System.Resources.ResourceManager]::new($baseName, [psobject].Assembly)
                $null = $rm.GetString('AmbiguousParameterSet')
                $script:RequiredParams_BinderStrings = $rm
                break
            }
            catch {
                Write-Verbose "Binder strings not found under '$baseName'."
            }
        }
    }

    $template = $null
    if ($script:RequiredParams_BinderStrings) {
        $template = $script:RequiredParams_BinderStrings.GetString($Key)
    }
    if ([string]::IsNullOrEmpty($template)) { $template = $fallback[$Key] }

    # The binder fills slots 0-7; only {1} and {6} appear in the messages used here.
    return [string]::Format($template, '', $Name, '', '', '', '', $Detail, '')
}

function Resolve-RequiredParamName {
    <#
    .SYNOPSIS
        Maps a supplied key to a parameter name the way the binder does.
    .DESCRIPTION
        Exact name, then exact alias, then a unique prefix of a name or alias.
        Returns $null when nothing matches. Throws the binder's message when a
        prefix matches more than one parameter.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.CommandInfo]$Command,

        [Parameter(Mandatory)]
        [string]$Key
    )

    if ($Command.Parameters.ContainsKey($Key)) {
        return $Command.Parameters[$Key].Name
    }
    foreach ($meta in $Command.Parameters.Values) {
        if ($meta.Aliases -contains $Key) { return $meta.Name }
    }

    $matched = [System.Collections.Generic.List[string]]::new()
    foreach ($meta in $Command.Parameters.Values) {
        $hit = $meta.Name.StartsWith($Key, [System.StringComparison]::OrdinalIgnoreCase)
        if (-not $hit) {
            foreach ($alias in $meta.Aliases) {
                if ($alias.StartsWith($Key, [System.StringComparison]::OrdinalIgnoreCase)) { $hit = $true; break }
            }
        }
        if ($hit -and -not $matched.Contains($meta.Name)) { $matched.Add($meta.Name) }
    }

    if ($matched.Count -eq 1) { return $matched[0] }
    if ($matched.Count -gt 1) {
        throw (Get-BinderMessage -Key AmbiguousParameter -Name $Key -Detail (($matched | ForEach-Object { " -$_" }) -join ''))
    }
    return $null
}

function Select-RequiredParamSet {
    <#
    .SYNOPSIS
        Picks the parameter set the binder would use for the supplied names.
    .DESCRIPTION
        Candidates are the sets that contain every supplied (non-common) parameter.
        With several candidates: the default set wins if it is a candidate; otherwise
        the only one whose mandatory parameters are all supplied wins; otherwise the
        binder's "cannot be resolved" error is thrown.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.CommandInfo]$Command,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [string[]]$SuppliedNames,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [string[]]$CommonParams
    )

    $sets = @($Command.ParameterSets)
    $namedSets = @($sets | Where-Object { $_.Name -ne '__AllParameterSets' })
    if ($namedSets.Count -eq 0) { return $sets[0] }

    $ambiguous = Get-BinderMessage -Key AmbiguousParameterSet
    $supplied = @($SuppliedNames | Where-Object { $_ -notin $CommonParams })

    $candidates = @($namedSets | Where-Object {
            $setNames = @($_.Parameters | ForEach-Object { $_.Name })
            $missing = @($supplied | Where-Object { $_ -notin $setNames })
            $missing.Count -eq 0
        })

    if ($candidates.Count -eq 0) { throw $ambiguous }
    if ($candidates.Count -eq 1) { return $candidates[0] }

    # The default set wins whenever it is still a candidate, even if another set
    # already has all its mandatory parameters (verified against the real binder).
    $default = $candidates | Where-Object { $_.IsDefault } | Select-Object -First 1
    if ($null -ne $default) { return $default }

    $satisfied = @($candidates | Where-Object {
            $unbound = @($_.Parameters | Where-Object { $_.IsMandatory -and $_.Name -notin $supplied })
            $unbound.Count -eq 0
        })
    if ($satisfied.Count -eq 1) { return $satisfied[0] }

    throw $ambiguous
}

function ConvertTo-RequiredParamValue {
    <#
    .SYNOPSIS
        Transforms and converts a value for a parameter as the binder would.
    .DESCRIPTION
        Runs the parameter's ArgumentTransformation attributes, then converts to the
        parameter type. Throws the binder's message on failure. Switches come back
        as [bool], which splats onto a [switch] parameter correctly.
    .PARAMETER Type
        Overrides the parameter type -- used to convert one array element at a time.
        Transformations are skipped when it is given, since they apply to the whole value.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.ParameterMetadata]$Metadata,

        [Parameter(Mandatory)]
        [AllowNull()]
        [AllowEmptyString()]
        $Value,

        [Parameter()]
        [type]$Type,

        [Parameter(Mandatory)]
        [System.Management.Automation.EngineIntrinsics]$Context
    )

    $paramName = $Metadata.Name
    $isElement = $PSBoundParameters.ContainsKey('Type')
    if (-not $isElement) { $Type = $Metadata.ParameterType }

    # Typed script parameters convert through an ArgumentTypeConverterAttribute, so a
    # failure reads "Cannot process argument transformation...". Parameters without
    # it (cmdlet, common and dynamic parameters) are converted by the binder itself,
    # which says "Cannot bind parameter..." instead.
    $hasTypeConverter = [bool]($Metadata.Attributes | Where-Object {
            $_.GetType().FullName -eq 'System.Management.Automation.ArgumentTypeConverterAttribute'
        })
    $errorKey = if ($hasTypeConverter) { 'ParameterArgumentTransformationError' } else { 'CannotConvertArgumentNoMessage' }

    # -- 1. Transformations --------------------------------------------------------
    if (-not $isElement) {
        foreach ($attr in $Metadata.Attributes) {
            if ($attr -isnot [System.Management.Automation.ArgumentTransformationAttribute]) { continue }
            # PowerShell adds an internal ArgumentTypeConverterAttribute to every typed
            # parameter. It is the type conversion itself, done below with the binder's
            # stricter rules, so it is skipped here.
            if ($attr.GetType().FullName -eq 'System.Management.Automation.ArgumentTypeConverterAttribute') { continue }
            try {
                $Value = $attr.Transform($Context, $Value)
            }
            catch {
                $inner = $_.Exception
                while ($inner -is [System.Management.Automation.MethodInvocationException] -and $null -ne $inner.InnerException) { $inner = $inner.InnerException }
                throw (Get-BinderMessage -Key $errorKey -Name $paramName -Detail "$($inner.Message)")
            }
        }
    }

    # -- 2. Conversion -------------------------------------------------------------
    $isSwitch = ($Type -eq [System.Management.Automation.SwitchParameter])
    if ($isSwitch -or $Type -eq [bool]) {
        if ($Value -is [bool]) { return $Value }
        if ($Value -is [System.Management.Automation.SwitchParameter]) { return $Value.IsPresent }

        if ($Value -is [string]) {
            # Menu YAML extension: the binder itself rejects every string here.
            $cleaned = $Value.Trim().TrimStart('$')
            $parsedBool = $false
            $parsedInt = 0
            if ([bool]::TryParse($cleaned, [ref]$parsedBool)) { return $parsedBool }
            if ([int]::TryParse($cleaned, [ref]$parsedInt) -and ($parsedInt -eq 0 -or $parsedInt -eq 1)) { return [bool]$parsedInt }
            throw (Get-BinderMessage -Key $errorKey -Name $paramName -Detail "Cannot convert value ""System.String"" to type ""$($Type.FullName)"". Boolean parameters accept only Boolean values and numbers, such as `$True, `$False, 1 or 0.")
        }

        $isNumber = $null -ne $Value -and ($Value -is [byte] -or $Value -is [sbyte] -or $Value -is [int16] -or $Value -is [uint16] -or
            $Value -is [int] -or $Value -is [uint32] -or $Value -is [long] -or $Value -is [uint64] -or
            $Value -is [single] -or $Value -is [double] -or $Value -is [decimal])
        if (-not $isSwitch -and $isNumber) { return ($Value -ne 0) }
        if (-not $isSwitch -and $null -eq $Value) { return $false }

        $shown = if ($null -eq $Value) { '' } else { [string]$Value }
        $typeName = if ($null -eq $Value) { 'null' } else { $Value.GetType().FullName }
        throw (Get-BinderMessage -Key $errorKey -Name $paramName -Detail "Cannot convert the ""$shown"" value of type ""$typeName"" to type ""$($Type.FullName)"".")
    }

    $converted = $Value
    if ($null -eq $Value) {
        # $null becomes the default for value types ([int] -> 0) and '' for [string].
        if ($Type.IsValueType -or $Type -eq [string]) {
            $converted = [System.Management.Automation.LanguagePrimitives]::ConvertTo($null, $Type)
        }
    }
    elseif (-not $Type.IsInstanceOfType($Value)) {
        # The binder never unwraps a collection into a scalar parameter.
        $valueIsCollection = ($Value -is [System.Collections.IList])
        $typeTakesCollection = ($Type.IsArray -or $Type -eq [object] -or $Type -eq [psobject] -or
            ($Type -ne [string] -and [System.Collections.IEnumerable].IsAssignableFrom($Type)))
        if ($valueIsCollection -and -not $typeTakesCollection) {
            if ($Type -eq [string]) {
                throw (Get-BinderMessage -Key $errorKey -Name $paramName -Detail "Cannot convert value to type System.String.")
            }
            throw (Get-BinderMessage -Key $errorKey -Name $paramName -Detail "Cannot convert the ""$($Value.GetType().FullName)"" value of type ""$($Value.GetType().FullName)"" to type ""$($Type.FullName)"".")
        }

        try {
            $converted = [System.Management.Automation.LanguagePrimitives]::ConvertTo($Value, $Type)
        }
        catch {
            $inner = $_.Exception.InnerException
            $msg = if ($null -ne $inner) { $inner.Message } else { $_.Exception.Message }
            # The binder converts arrays for cmdlet, common and dynamic parameters one
            # element at a time, and reports the first element that fails.
            if (-not $hasTypeConverter -and $Type.IsArray) {
                $elementType = $Type.GetElementType()
                $items = if ($valueIsCollection) { $Value } else { @(, $Value) }
                foreach ($item in $items) {
                    try {
                        $null = [System.Management.Automation.LanguagePrimitives]::ConvertTo($item, $elementType)
                    }
                    catch {
                        $elementInner = $_.Exception.InnerException
                        $msg = if ($null -ne $elementInner) { $elementInner.Message } else { $_.Exception.Message }
                        break
                    }
                }
            }
            throw (Get-BinderMessage -Key $errorKey -Name $paramName -Detail "$msg")
        }
    }

    # PSTypeName('X') requires the object to carry that type name.
    if (-not $isElement -and $null -ne $converted) {
        foreach ($attr in $Metadata.Attributes) {
            if ($attr -isnot [System.Management.Automation.PSTypeNameAttribute]) { continue }
            $names = ([psobject]$converted).PSObject.TypeNames
            if ($names -notcontains $attr.PSTypeName) {
                throw (Get-BinderMessage -Key MismatchedPSTypeName -Name $paramName -Detail $attr.PSTypeName)
            }
        }
    }

    # Unary comma keeps a collection (array, ArrayList, ...) from being unrolled on return.
    if ($converted -is [System.Collections.IEnumerable] -and $converted -isnot [string]) { return , $converted }
    return $converted
}

function Assert-RequiredParamValue {
    <#
    .SYNOPSIS
        Runs the binder's mandatory checks and validation attributes on a converted value.
    .DESCRIPTION
        Mandatory parameters reject null (unless [AllowNull]), empty strings (unless
        [AllowEmptyString]) and empty collections (unless [AllowEmptyCollection]);
        collection elements are checked the same way. Then every Validate* attribute
        runs through its protected Validate() method -- the method PowerShell calls
        during binding -- via reflection. Throws the binder's message on failure.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.ParameterMetadata]$Metadata,

        [Parameter(Mandatory)]
        [AllowNull()]
        [AllowEmptyString()]
        $Value,

        [Parameter(Mandatory)]
        [bool]$IsMandatory,

        [Parameter(Mandatory)]
        [System.Management.Automation.EngineIntrinsics]$Context
    )

    $paramName = $Metadata.Name

    if ($IsMandatory) {
        $allowNull = $null -ne ($Metadata.Attributes | Where-Object { $_ -is [System.Management.Automation.AllowNullAttribute] } | Select-Object -First 1)
        $allowEmptyString = $null -ne ($Metadata.Attributes | Where-Object { $_ -is [System.Management.Automation.AllowEmptyStringAttribute] } | Select-Object -First 1)
        $allowEmptyCollection = $null -ne ($Metadata.Attributes | Where-Object { $_ -is [System.Management.Automation.AllowEmptyCollectionAttribute] } | Select-Object -First 1)

        # Built as a list on purpose: assigning ", $null" from an if-statement unrolls to
        # $null, and foreach over $null runs zero times, which would skip the null check.
        $items = [System.Collections.Generic.List[object]]::new()
        if ($Value -is [System.Collections.IList] -and $Value -isnot [string]) {
            if ($Value.Count -eq 0 -and -not $allowEmptyCollection) {
                throw (Get-BinderMessage -Key ParameterArgumentValidationErrorEmptyArrayNotAllowed -Name $paramName)
            }
            foreach ($element in $Value) { $items.Add($element) }
        }
        else {
            $items.Add($Value)
        }

        foreach ($item in $items) {
            if ($item -is [string]) {
                if ($item.Length -eq 0 -and -not $allowEmptyString) {
                    throw (Get-BinderMessage -Key ParameterArgumentValidationErrorEmptyStringNotAllowed -Name $paramName)
                }
            }
            elseif ($null -eq $item -and -not $allowNull) {
                throw (Get-BinderMessage -Key ParameterArgumentValidationErrorNullNotAllowed -Name $paramName)
            }
        }
    }

    $validators = $Metadata.Attributes | Where-Object {
        $_ -is [System.Management.Automation.ValidateArgumentsAttribute]
    }

    foreach ($validator in $validators) {
        $validateMethod = $validator.GetType().GetMethod(
            'Validate',
            [System.Reflection.BindingFlags]'NonPublic, Instance',
            $null,
            [type[]]@([object], [System.Management.Automation.EngineIntrinsics]),
            $null
        )
        if ($null -eq $validateMethod) { continue }

        try {
            # [void] stops the $null that MethodInfo.Invoke() returns for void
            # methods from leaking into the caller's output.
            [void]$validateMethod.Invoke($validator, @($Value, $Context))
        }
        catch {
            # Reflection wraps the real ValidationMetadataException -- unwrap it.
            $inner = $_.Exception.InnerException
            $msg = if ($null -ne $inner) { $inner.Message } else { $_.Exception.Message }
            throw (Get-BinderMessage -Key ParameterArgumentValidationError -Name $paramName -Detail $msg)
        }
    }
}

function Test-RequiredParamDynamic {
    <#
    .SYNOPSIS
        True when a command can add parameters at bind time (dynamic parameters).
    .DESCRIPTION
        Cmdlets that implement IDynamicParameters (for example Get-ChildItem, whose
        provider adds -File or -CodeSigningCert), and functions or scripts with a
        DynamicParam block.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.CommandInfo]$Command
    )
    if ($Command -is [System.Management.Automation.CmdletInfo]) {
        return ($null -ne $Command.ImplementingType -and
            [System.Management.Automation.IDynamicParameters].IsAssignableFrom($Command.ImplementingType))
    }
    $ast = $null
    try { $ast = $Command.ScriptBlock.Ast } catch {}
    if ($ast -is [System.Management.Automation.Language.FunctionDefinitionAst]) {
        return ($null -ne $ast.Body.DynamicParamBlock)
    }
    if ($ast -is [System.Management.Automation.Language.ScriptBlockAst]) {
        return ($null -ne $ast.DynamicParamBlock)
    }
    return $false
}

function Get-RequiredParamDynamicCommand {
    <#
    .SYNOPSIS
        Re-reads a command's parameters the way the binder sees them for these values.
    .DESCRIPTION
        PowerShell asks a command for its dynamic parameters once, after binding the
        supplied values to its static parameters. Get-Command -ArgumentList runs that
        same step, so the returned CommandInfo lists exactly the parameters the real
        call would have (for example DbName only when Target is 'Db').

        Only keys that name static parameters are passed, as in the binder: dynamic
        parameters never see other dynamic values. Keys that cannot be resolved, and
        user names for credential parameters (which would open a prompt here), are
        left out; the main pass reports or handles them. Values are passed in the
        '-Name:' form so a value starting with '-' is not read as a parameter name.

        Errors from binding (a bad value, for example) are rethrown: they are the
        binder's own messages, the same ones the real call would show.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.CommandInfo]$Command,

        [Parameter(Mandatory)]
        [hashtable]$PreSupplied
    )

    $argList = [System.Collections.Generic.List[object]]::new()
    foreach ($k in $PreSupplied.Keys) {
        $canonical = $null
        try { $canonical = Resolve-RequiredParamName -Command $Command -Key ([string]$k) } catch {}
        if ($null -eq $canonical) { continue }

        $meta = $Command.Parameters[$canonical]
        $value = $PreSupplied[$k]
        if ($value -is [string] -and
            ($meta.Attributes | Where-Object { $_ -is [System.Management.Automation.CredentialAttribute] })) {
            continue
        }
        # YAML sends booleans as strings; convert them as the main pass will.
        $isBoolish = ($meta.ParameterType -eq [System.Management.Automation.SwitchParameter] -or $meta.ParameterType -eq [bool])
        if ($isBoolish -and $value -is [string]) {
            try { $value = ConvertTo-RequiredParamValue -Metadata $meta -Value $value -Context $ExecutionContext } catch { continue }
        }
        $argList.Add("-${canonical}:")
        $argList.Add($value)
    }
    if ($argList.Count -eq 0) { return $Command }

    $lookup = if ($Command -is [System.Management.Automation.ExternalScriptInfo]) {
        $Command.Path
    }
    elseif (-not [string]::IsNullOrEmpty($Command.ModuleName)) {
        "$($Command.ModuleName)\$($Command.Name)"
    }
    else {
        $Command.Name
    }

    try {
        $dynamic = Get-Command -Name $lookup -ArgumentList $argList.ToArray() -ErrorAction Stop
    }
    catch {
        $inner = $_.Exception
        while ($inner -is [System.Management.Automation.MethodInvocationException] -and $null -ne $inner.InnerException) { $inner = $inner.InnerException }
        throw $inner.Message
    }
    if ($dynamic -is [System.Management.Automation.AliasInfo]) { $dynamic = $dynamic.ResolvedCommand }
    if ($null -eq $dynamic -or $null -eq $dynamic.Parameters) { return $Command }
    return $dynamic
}

function Get-RequiredParamOrder {
    <#
    .SYNOPSIS
        Returns a hashtable of parameter name -> declaration index from the AST.
    .DESCRIPTION
        Functions and scripts expose their param block through the AST so prompts
        can follow declaration order. Cmdlets have no AST; the result is then empty
        and callers fall back to positional order.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.CommandInfo]$Command
    )

    $order = @{}
    $scriptBlockProp = $Command.PSObject.Properties['ScriptBlock']
    if ($null -eq $scriptBlockProp -or $null -eq $scriptBlockProp.Value) { return $order }

    $ast = $scriptBlockProp.Value.Ast
    $astParams = $null
    if ($ast -is [System.Management.Automation.Language.FunctionDefinitionAst]) {
        # function f($a) {} stores params on the function; function f { param($a) } on the body.
        if ($null -ne $ast.Parameters -and $ast.Parameters.Count -gt 0) {
            $astParams = $ast.Parameters
        }
        elseif ($null -ne $ast.Body.ParamBlock) {
            $astParams = $ast.Body.ParamBlock.Parameters
        }
    }
    elseif ($ast -is [System.Management.Automation.Language.ScriptBlockAst]) {
        # .ps1 scripts: the param block sits directly on the script's AST.
        if ($null -ne $ast.ParamBlock) {
            $astParams = $ast.ParamBlock.Parameters
        }
    }

    if ($null -ne $astParams) {
        $i = 0
        foreach ($p in $astParams) {
            $order[$p.Name.VariablePath.UserPath] = $i
            $i++
        }
    }
    return $order
}

function Get-RequiredParams {
    <#
    .SYNOPSIS
        Collects every mandatory parameter of a command up front and returns a splat.
    .DESCRIPTION
        Intended for running a command without a console (for example in a thread
        job), where the native mandatory-parameter prompt cannot appear.

        Values already known are passed in -PreSupplied. They are matched, converted
        and validated exactly as PowerShell's binder would, and any failure throws
        the binder's own message before anything is prompted. The parameter set is
        resolved with the binder's rules. Only the remaining mandatory parameters
        of that set are then prompted for, each typed value getting the same checks.

        Works for functions, cmdlets, and .ps1 scripts. Script paths must be absolute:
        resolve and root-jail them before calling (see Invoke-MenuAction).
    .PARAMETER Name
        Function or cmdlet name, or the absolute path of a .ps1 script.
    .PARAMETER PreSupplied
        Parameter values already known, from the menu YAML or the caller.
    .OUTPUTS
        Hashtable suitable for splatting onto the command.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param (
        [Parameter(Mandatory, Position = 0)]
        [string]$Name,

        [Parameter()]
        [hashtable]$PreSupplied = @{}
    )

    if ($null -eq $PreSupplied) { $PreSupplied = @{} }

    # A relative script path would resolve against the current folder, not the menu
    # root, which bypasses the root-jail. Require the caller to resolve it first.
    $looksLikeScript = ($Name -match '\.ps1$' -or $Name -match '[/\\]')
    if ($looksLikeScript -and -not [System.IO.Path]::IsPathRooted($Name)) {
        throw "Script path '$Name' must be absolute. Resolve it against the menu root (and root-jail it) before calling Get-RequiredParams."
    }

    $cmd = Get-Command -Name $Name -ErrorAction Stop
    if ($cmd -is [System.Management.Automation.AliasInfo]) {
        $cmd = $cmd.ResolvedCommand
    }
    if ($null -eq $cmd -or $null -eq $cmd.Parameters) {
        throw "'$Name' is not a PowerShell function, cmdlet, or script, so its parameters cannot be collected."
    }

    # Dynamic parameters depend on the supplied values (Get-ChildItem -Path Cert:\ adds
    # -CodeSigningCert; a DynamicParam block can add a mandatory parameter). Look the
    # command up again with those values so the lists below match the real call.
    if ($PreSupplied.Count -gt 0 -and (Test-RequiredParamDynamic -Command $cmd)) {
        $cmd = Get-RequiredParamDynamicCommand -Command $cmd -PreSupplied $PreSupplied
    }

    $commonParams = [System.Management.Automation.Cmdlet]::CommonParameters +
    [System.Management.Automation.Cmdlet]::OptionalCommonParameters

    # Advanced commands (cmdlets, [CmdletBinding()] or [Parameter()] users) reject
    # unknown names. Simple functions and scripts pass them through to $args.
    $isAdvanced = $cmd.Parameters.ContainsKey('Verbose')

    # -- Match supplied keys to parameters --------------------------------------------
    $bound = [ordered]@{}
    $passThrough = @{}
    foreach ($k in $PreSupplied.Keys) {
        $canonical = Resolve-RequiredParamName -Command $cmd -Key ([string]$k)
        if ($null -eq $canonical) {
            if ($isAdvanced) {
                throw (Get-BinderMessage -Key NamedParameterNotFound -Name $k)
            }
            $passThrough[$k] = $PreSupplied[$k]
            continue
        }
        if ($bound.Contains($canonical)) {
            # The binder names the key as it was written the second time.
            throw (Get-BinderMessage -Key ParameterAlreadyBound -Name $k)
        }
        $bound[$canonical] = $PreSupplied[$k]
    }

    # -- Convert and validate supplied values (binder order) --------------------------
    # Values are converted before the set is chosen, like the binder. The mandatory
    # empty checks need the set, so they run in a second pass.
    $converted = @{}
    foreach ($k in @($bound.Keys)) {
        # PowerShell gives every [pscredential] parameter a [Credential()] attribute,
        # which turns a user name into a credential by prompting through the host --
        # a prompt that cannot be cancelled. Prompt here instead (same result, but
        # cancellable); the transform then passes the credential through unchanged.
        $kMeta = $cmd.Parameters[$k]
        $kValue = $bound[$k]
        if ($kValue -is [string] -and
            ($kMeta.Attributes | Where-Object { $_ -is [System.Management.Automation.CredentialAttribute] })) {
            try {
                $bound[$k] = Invoke-CredentialPrompt -Caption 'PowerShell credential request' -Message 'Enter your credentials.' -UserName $kValue -TargetName ''
            }
            catch [System.OperationCanceledException] {
                throw
            }
            catch {
                $inner = $_.Exception
                while ($inner -is [System.Management.Automation.MethodInvocationException] -and $null -ne $inner.InnerException) { $inner = $inner.InnerException }
                throw (Get-BinderMessage -Key ParameterArgumentTransformationError -Name $k -Detail "$($inner.Message)")
            }
        }
        $converted[$k] = ConvertTo-RequiredParamValue -Metadata $cmd.Parameters[$k] -Value $bound[$k] -Context $ExecutionContext
    }

    $setInfo = Select-RequiredParamSet -Command $cmd -SuppliedNames @($converted.Keys) -CommonParams $commonParams

    $mandatoryInSet = @{}
    foreach ($p in $setInfo.Parameters) {
        if ($p.IsMandatory) { $mandatoryInSet[$p.Name] = $true }
    }

    foreach ($k in @($bound.Keys)) {
        Assert-RequiredParamValue -Metadata $cmd.Parameters[$k] -Value $converted[$k] -IsMandatory ([bool]$mandatoryInSet[$k]) -Context $ExecutionContext
    }

    # -- Work out which mandatory params still need input ------------------------------
    $astOrder = Get-RequiredParamOrder -Command $cmd
    $missing = [System.Collections.Generic.List[object]]::new()
    $setIndex = 0
    foreach ($p in $setInfo.Parameters) {
        $setIndex++
        if (-not $p.IsMandatory) { continue }
        if ($p.Name -in $commonParams) { continue }
        if ($converted.ContainsKey($p.Name)) { continue }

        # Declaration order when the AST knows the param; otherwise (cmdlets, dynamic
        # params) after all declared params, by position, then by metadata order.
        $sortKey = if ($astOrder.ContainsKey($p.Name)) {
            [double]$astOrder[$p.Name]
        }
        elseif ($p.Position -ge 0) {
            100000 + [double]$p.Position
        }
        else {
            200000 + [double]$setIndex
        }
        $missing.Add([PSCustomObject]@{ Name = $p.Name; SortKey = $sortKey; HelpMessage = $p.HelpMessage })
    }
    $missing = @($missing | Sort-Object -Property SortKey)

    # Fail fast for types nobody can type at a prompt, before asking for anything.
    foreach ($m in $missing) {
        $type = $cmd.Parameters[$m.Name].ParameterType
        if (-not (Test-RequiredParamPromptable -Type $type)) {
            $hint = if ($type -eq [System.Management.Automation.SwitchParameter]) {
                "Set it to true or false under 'params' in the menu YAML."
            }
            else {
                "Supply it under 'params' in the menu YAML or from the caller."
            }
            throw "Parameter '$($m.Name)' of '$Name' is mandatory and of type [$($type.Name)], which cannot be entered at a prompt. $hint"
        }
    }

    $splat = @{}

    if ($missing.Count -gt 0) {
        # Show the help hint caption if any missing param has a HelpMessage,
        # mirroring the native mandatory prompt.
        $anyHasHelp = $missing | Where-Object { -not [string]::IsNullOrEmpty($_.HelpMessage) } | Select-Object -First 1
        if ($null -ne $anyHasHelp) {
            Write-Host '(Type !? for Help.)'
        }
    }

    foreach ($m in $missing) {
        $paramName = $m.Name
        $meta = $cmd.Parameters[$paramName]
        $paramType = $meta.ParameterType
        $helpMessage = if ($null -ne $m.HelpMessage) { $m.HelpMessage } else { '' }

        while ($true) {
            $value = $null
            # Only conversion and validation errors are caught below. A failing prompt
            # (for example a non-interactive host) must propagate, never loop.
            $valueError = $null

            if ($paramType -eq [System.Security.SecureString]) {
                # Read-Host -AsSecureString so input is never echoed or held as plain text.
                $promptLabel = if (-not [string]::IsNullOrEmpty($helpMessage)) { "$paramName ($helpMessage)" } else { $paramName }
                $secureValue = Read-RequiredParamSecret -Prompt $promptLabel
                if ($null -eq $secureValue -or $secureValue.Length -eq 0) {
                    Write-Host "Cannot bind argument to parameter '$paramName' because it is null or empty." -ForegroundColor Red
                    continue
                }
                $value = $secureValue
            }
            elseif ($paramType -eq [System.Management.Automation.PSCredential]) {
                # The password is masked. Cancelling throws OperationCanceledException.
                $credCaption = if (-not [string]::IsNullOrEmpty($helpMessage)) { $helpMessage } else { "Enter credentials for $paramName." }
                $value = Invoke-CredentialPrompt -Caption $credCaption -Message '' -UserName '' -TargetName ''
            }
            elseif ($paramType.IsArray) {
                # Prompt for each element by index: paramName[0], paramName[1], ...
                # Empty at index 0 = mandatory failure, re-prompt.
                # Empty at index 1+ = done collecting.
                $elementType = $paramType.GetElementType()
                $convertedList = [System.Collections.Generic.List[object]]::new()
                $elementIndex = 0

                while ($true) {
                    $indexedName = "$paramName[$elementIndex]"
                    $indexField = [System.Collections.ObjectModel.Collection[System.Management.Automation.Host.FieldDescription]]::new()
                    $indexField.Add([System.Management.Automation.Host.FieldDescription]::new($indexedName))

                    $indexResult = Invoke-UIPrompt -Caption '' -Message '' -Descriptions $indexField
                    $rawPart = [string]$indexResult[$indexedName]

                    if ($rawPart -eq '!?') {
                        $displayHelp = if (-not [string]::IsNullOrEmpty($helpMessage)) { $helpMessage } else { "No help is available for $paramName." }
                        Write-Host $displayHelp
                        continue
                    }

                    if ([string]::IsNullOrEmpty($rawPart)) {
                        if ($convertedList.Count -eq 0) {
                            Write-Host "Cannot bind argument to parameter '$paramName' because it is null or empty." -ForegroundColor Red
                            continue
                        }
                        break
                    }

                    try {
                        $convertedList.Add((ConvertTo-RequiredParamValue -Metadata $meta -Value $rawPart -Type $elementType -Context $ExecutionContext))
                    }
                    catch {
                        # A bad element restarts the whole array, like the original prompt.
                        $valueError = $_.Exception.Message
                        break
                    }
                    $elementIndex++
                }

                if ($null -ne $valueError) {
                    Write-Host $valueError -ForegroundColor Red
                    continue
                }

                # Build a properly typed array (e.g. [string[]], [int[]]) not [object[]].
                $typedArray = [System.Array]::CreateInstance($elementType, $convertedList.Count)
                for ($i = 0; $i -lt $convertedList.Count; $i++) {
                    $typedArray.SetValue($convertedList[$i], $i)
                }
                $value = $typedArray
            }
            else {
                # Do NOT call SetParameterType on the field -- the host would silently
                # coerce empty input to the type's default (false, 0, etc.), bypassing
                # the mandatory and validation checks. Always collect a raw string.
                $singleField = [System.Collections.ObjectModel.Collection[System.Management.Automation.Host.FieldDescription]]::new()
                $singleField.Add([System.Management.Automation.Host.FieldDescription]::new($paramName))

                $result = Invoke-UIPrompt -Caption '' -Message '' -Descriptions $singleField
                $rawValue = $result[$paramName]

                if ([string]$rawValue -eq '!?') {
                    $displayHelp = if (-not [string]::IsNullOrEmpty($helpMessage)) { $helpMessage } else { "No help is available for $paramName." }
                    Write-Host $displayHelp
                    continue
                }

                # Empty input: [AllowNull] binds $null, [AllowEmptyString] binds ''.
                # Anything else re-prompts instead of failing like the native binder.
                if ([string]::IsNullOrEmpty([string]$rawValue)) {
                    $hasAllowNull = $meta.Attributes | Where-Object {
                        $_ -is [System.Management.Automation.AllowNullAttribute]
                    } | Select-Object -First 1
                    $hasAllowEmptyStr = $meta.Attributes | Where-Object {
                        $_ -is [System.Management.Automation.AllowEmptyStringAttribute]
                    } | Select-Object -First 1

                    if ($null -ne $hasAllowNull) {
                        $value = $null
                    }
                    elseif ($null -ne $hasAllowEmptyStr) {
                        $value = ''
                    }
                    else {
                        Write-Host "Cannot bind argument to parameter '$paramName' because it is null or empty." -ForegroundColor Red
                        continue
                    }
                }
                else {
                    try {
                        $value = ConvertTo-RequiredParamValue -Metadata $meta -Value ([string]$rawValue) -Context $ExecutionContext
                    }
                    catch {
                        $valueError = $_.Exception.Message
                    }
                }
            }

            if ($null -eq $valueError) {
                try {
                    Assert-RequiredParamValue -Metadata $meta -Value $value -IsMandatory $true -Context $ExecutionContext
                }
                catch {
                    $valueError = $_.Exception.Message
                }
            }
            if ($null -ne $valueError) {
                Write-Host $valueError -ForegroundColor Red
                continue
            }

            $splat[$paramName] = $value
            break
        }
    }

    foreach ($k in $converted.Keys) {
        $splat[$k] = $converted[$k]
    }
    foreach ($k in $passThrough.Keys) {
        $splat[$k] = $passThrough[$k]
    }

    return $splat
}

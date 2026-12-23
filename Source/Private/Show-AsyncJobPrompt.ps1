# Answering questions a background job asks while it runs.
#
# Each job started from the menu has a PSYamlTUI.JobHost (lib/PSYamlTUI.JobHost.cs).
# When code in the job calls Read-Host, Get-Credential, pause, asks "Are you
# sure?", or a command in it is missing a mandatory parameter, the job thread
# waits and the question appears in JobHost.JobUI.Pending. The menu shows it
# (on the "Started" screen, from the jobs screen, or while waiting to quit),
# reads the answer on the console, and hands it back with JobUI.Answer(); the
# job then carries on in the background. A job may ask any number of times, for
# example again after a value it did not accept.

function Read-AsyncAnswerLine {
    # One line of input for a job's question. On a console Esc or Ctrl+C throw
    # OperationCanceledException ("answer later"); tests mock this function.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Prompt,

        [switch]$AsSecureString
    )
    if (Test-RequiredParamConsole) {
        return (Read-RequiredParamLine -Prompt $Prompt -AsSecureString:$AsSecureString)
    }
    if ($AsSecureString) { return (Read-Host -Prompt $Prompt -AsSecureString) }
    return (Read-Host -Prompt $Prompt)
}

function Get-AsyncPromptLabel {
    # A label without its hotkey marker: '&Yes' -> 'Yes'. '&&' stays a literal '&'.
    param([string]$Label)
    if ($null -eq $Label) { return '' }
    return ($Label -replace '&(?!&)', '' -replace '&&', '&')
}

function Get-AsyncChoiceHotkey {
    # The key for a choice: the letter after '&', or else the first letter.
    param([string]$Label)
    $m = [regex]::Match([string]$Label, '(?<!&)&([^&])')
    if ($m.Success) { return $m.Groups[1].Value.ToUpperInvariant() }
    $plain = Get-AsyncPromptLabel -Label $Label
    if ($plain.Length -gt 0) { return $plain.Substring(0, 1).ToUpperInvariant() }
    return ''
}

function ConvertTo-AsyncOutputLine {
    <#
    .SYNOPSIS
        A job's records as display lines with colors, grouped as the output view shows them.
    .DESCRIPTION
        A job keeps each stream separately, so the order between streams is lost.
        Lines come grouped: messages (Write-Host), then output, then warnings and
        other notes, then errors. Each line is an object with Text and Color
        (Color empty for the default). Blank separator lines are included between
        groups only when -Separators is given.
    #>
    [CmdletBinding()]
    param(
        [object[]]$Records,

        [switch]$Separators
    )

    $messages = @($Records | Where-Object { $_ -is [System.Management.Automation.InformationRecord] })
    $notes = @($Records | Where-Object {
            $_ -is [System.Management.Automation.WarningRecord] -or
            $_ -is [System.Management.Automation.VerboseRecord] -or
            $_ -is [System.Management.Automation.DebugRecord]
        })
    $errors = @($Records | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
    $outputs = @($Records | Where-Object {
            $null -ne $_ -and
            $_ -isnot [System.Management.Automation.InformationRecord] -and
            $_ -isnot [System.Management.Automation.WarningRecord] -and
            $_ -isnot [System.Management.Automation.VerboseRecord] -and
            $_ -isnot [System.Management.Automation.DebugRecord] -and
            $_ -isnot [System.Management.Automation.ErrorRecord]
        })

    $line = { param($Text, $Color) [PSCustomObject]@{ Text = [string]$Text; Color = $Color } }
    foreach ($m in $messages) { & $line ([string]$m.MessageData) '' }
    if ($outputs.Count -gt 0) {
        if ($Separators -and $messages.Count -gt 0) { & $line '' '' }
        foreach ($o in (($outputs | Out-String).TrimEnd() -split "`r?`n")) { & $line $o '' }
    }
    if ($Separators -and $notes.Count -gt 0) { & $line '' '' }
    foreach ($n in $notes) {
        if ($n -is [System.Management.Automation.WarningRecord]) { & $line "WARNING: $($n.Message)" 'Yellow' }
        elseif ($n -is [System.Management.Automation.VerboseRecord]) { & $line "VERBOSE: $($n.Message)" 'DarkGray' }
        else { & $line "DEBUG: $($n.Message)" 'DarkGray' }
    }
    if ($Separators -and $errors.Count -gt 0) { & $line '' '' }
    foreach ($e in $errors) { & $line "Error: $e" 'Red' }
}

function ConvertTo-AsyncPromptValue {
    # Converts typed text to the type a field asks for, as the console host does.
    # Throws with a short message when it cannot.
    param(
        [string]$Text,
        [string]$TypeName
    )
    $type = $null
    if (-not [string]::IsNullOrEmpty($TypeName)) { $type = $TypeName -as [type] }
    if ($null -eq $type -or $type -eq [string] -or $type -eq [object]) { return $Text }
    try {
        return [System.Management.Automation.LanguagePrimitives]::ConvertTo($Text, $type, [System.Globalization.CultureInfo]::InvariantCulture)
    }
    catch {
        throw "Cannot convert '$Text' to $($type.Name)."
    }
}

function Read-AsyncFieldValue {
    <#
    .SYNOPSIS
        Asks for one field of a job's Prompt (Read-Host, pause, a mandatory parameter).
    .DESCRIPTION
        Follows the console host: '!?' shows the field's help message, a typed
        value is converted to the field's type (asked again when it cannot be),
        an array is asked one element at a time until an empty line, and secure
        strings and credentials are read masked.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$Field
    )

    $label = Get-AsyncPromptLabel -Label $Field.Label
    if ([string]::IsNullOrEmpty($label)) { $label = Get-AsyncPromptLabel -Label $Field.Name }

    if ($Field.IsCredential -and -not $Field.IsArray) {
        return (Invoke-CredentialPrompt -Caption '' -Message $label -UserName '' -TargetName '')
    }
    if ($Field.IsSecure -and -not $Field.IsArray) {
        return (Read-AsyncAnswerLine -Prompt $label -AsSecureString)
    }

    $hasHelp = -not [string]::IsNullOrEmpty($Field.HelpMessage)
    if ($Field.IsArray) {
        $elementType = $Field.TypeName.Substring(0, $Field.TypeName.Length - 2)
        $values = [System.Collections.Generic.List[object]]::new()
        while ($true) {
            $text = Read-AsyncAnswerLine -Prompt "$label[$($values.Count)]"
            if ($hasHelp -and $text -eq '!?') { Write-Host $Field.HelpMessage; continue }
            if ([string]::IsNullOrEmpty($text)) { break }
            try {
                $values.Add((ConvertTo-AsyncPromptValue -Text $text -TypeName $elementType))
            }
            catch {
                Write-AsyncLine -Text "  $($_.Exception.Message)" -Color 'Red'
            }
        }
        return , $values.ToArray()
    }

    while ($true) {
        $text = Read-AsyncAnswerLine -Prompt $label
        if ($hasHelp -and $text -eq '!?') { Write-Host $Field.HelpMessage; continue }
        try {
            return (ConvertTo-AsyncPromptValue -Text $text -TypeName $Field.TypeName)
        }
        catch {
            Write-AsyncLine -Text "  $($_.Exception.Message)" -Color 'Red'
        }
    }
}

function Read-AsyncChoice {
    <#
    .SYNOPSIS
        Asks a job's PromptForChoice question ("Are you sure?" and the like).
    .DESCRIPTION
        Shows the choices as the console host does: [Y] Yes  [N] No  [?] Help
        (default is "Y"). An empty answer takes the default, '?' lists each
        choice's help, and the key or the whole label picks a choice. Suspend is
        not offered: a background job cannot open a nested prompt. Returns the
        index of the choice.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)]
        [object]$Request
    )

    $offered = [System.Collections.Generic.List[object]]::new()
    for ($i = 0; $i -lt $Request.Choices.Count; $i++) {
        $plain = Get-AsyncPromptLabel -Label $Request.Choices[$i].Label
        if ($plain -eq 'Suspend') { continue }
        $offered.Add([PSCustomObject]@{
                Index  = $i
                Key    = Get-AsyncChoiceHotkey -Label $Request.Choices[$i].Label
                Label  = $plain
                Help   = $Request.Choices[$i].HelpMessage
            })
    }
    $default = $offered | Where-Object { $_.Index -eq $Request.DefaultChoice } | Select-Object -First 1
    $hint = (($offered | ForEach-Object { "[$($_.Key)] $($_.Label)" }) -join '  ') + '  [?] Help'
    if ($null -ne $default) { $hint += " (default is `"$($default.Key)`")" }

    while ($true) {
        Write-Host $hint
        $text = ([string](Read-AsyncAnswerLine -Prompt 'Choice')).Trim()
        if ($text -eq '') {
            if ($null -ne $default) { return [int]$default.Index }
            continue
        }
        if ($text -eq '?') {
            foreach ($o in $offered) {
                $help = if ([string]::IsNullOrEmpty($o.Help)) { $o.Label } else { $o.Help }
                Write-Host "$($o.Key) - $help"
            }
            continue
        }
        $pick = $offered | Where-Object { $_.Key -eq $text -or $_.Label -eq $text } | Select-Object -First 1
        if ($null -ne $pick) { return [int]$pick.Index }
    }
}

function Read-AsyncPromptAnswer {
    <#
    .SYNOPSIS
        Asks the user one question a job is waiting on and returns the answer for JobUI.Answer().
    .DESCRIPTION
        Throws OperationCanceledException when the user presses Esc (or Ctrl+C,
        or cancels a credential window): the question stays pending.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$Request
    )

    switch ($Request.Kind) {
        'Line' { return [string](Read-AsyncAnswerLine -Prompt 'Answer') }
        'SecureLine' { return (Read-AsyncAnswerLine -Prompt 'Answer' -AsSecureString) }
        'Credential' {
            return (Invoke-CredentialPrompt -Caption '' -Message '' -UserName $Request.UserName -TargetName $Request.TargetName)
        }
        'Choice' { return (Read-AsyncChoice -Request $Request) }
        'Fields' {
            if ($null -ne ($Request.Fields | Where-Object { -not [string]::IsNullOrEmpty($_.HelpMessage) } | Select-Object -First 1)) {
                Write-Host '(Type !? for Help.)'
            }
            $answers = @{}
            foreach ($field in $Request.Fields) {
                $answers[$field.Name] = Read-AsyncFieldValue -Field $field
            }
            return $answers
        }
    }
    throw "Unknown kind of question from the job: '$($Request.Kind)'."
}

function Invoke-AsyncJobQuestion {
    <#
    .SYNOPSIS
        Asks the user the questions a job is waiting on, until it stops asking.
    .DESCRIPTION
        Shows the job's recent output (so a message such as "server not found, try
        again" is right above the repeated question), then the question. After an
        answer the job carries on; if it asks again within FollowUpMs the next
        question follows on the same screen. Esc leaves the question waiting.
    .OUTPUTS
        'Answered' when at least one answer was given and nothing is waiting,
        'Later' when the user pressed Esc, 'None' when the job was not waiting.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [int]$Id,

        [Parameter(Mandatory)]
        [hashtable]$Theme,

        [Parameter(Mandatory)]
        [hashtable]$Chars,

        [PSCustomObject]$TermProfile,

        [int]$FollowUpMs = 1500,

        [int]$OutputLines = 8
    )

    $entry = (Get-AsyncJobRegistry).ToArray() | Where-Object { $_.Job.Id -eq $Id } | Select-Object -First 1
    if ($null -eq $entry -or $null -eq $entry.JobHost) { return 'None' }
    $ui = $entry.JobHost.JobUI
    $answered = $false

    while ($true) {
        $request = $ui.Pending
        if ($null -eq $request -and $answered) {
            # A job that did not accept the answer usually asks again at once.
            $until = [datetime]::Now.AddMilliseconds($FollowUpMs)
            while ($null -eq $request -and [datetime]::Now -lt $until -and [string]$entry.Job.State -in @('NotStarted', 'Running')) {
                Start-Sleep -Milliseconds 25
                $request = $ui.Pending
            }
        }
        if ($null -eq $request) { break }

        Clear-ConsoleSafe -TermProfile $TermProfile -Full
        Write-BorderedText -Title "Job #$Id is waiting for input" -Text $entry.Label `
            -TextColor $Theme.Title -BorderColor $Theme.Border -Chars $Chars
        $recent = @(ConvertTo-AsyncOutputLine -Records @(Receive-AsyncMenuJob -Id $Id))
        if ($recent.Count -gt 0) {
            Write-Host ''
            if ($recent.Count -gt $OutputLines) {
                Write-AsyncLine -Text "  ... $($recent.Count - $OutputLines) earlier line(s); see the job's output on the jobs screen" -Color $Theme.ItemDescription
                $recent = $recent[($recent.Count - $OutputLines)..($recent.Count - 1)]
            }
            foreach ($r in $recent) { Write-AsyncLine -Text "  $($r.Text)" -Color $r.Color }
        }
        Write-Host ''
        Write-AsyncLine -Text '  The job is paused until you answer. [Esc] Answer later from the jobs screen.' -Color $Theme.ItemDescription
        Write-Host ''
        if (-not [string]::IsNullOrEmpty($request.Caption)) { Write-AsyncLine -Text $request.Caption -Color $Theme.Title }
        if (-not [string]::IsNullOrEmpty($request.Message)) { Write-Host $request.Message }

        $value = $null
        try { [Console]::CursorVisible = $true } catch {}
        try {
            $value = Read-AsyncPromptAnswer -Request $request
        }
        catch [System.OperationCanceledException] {
            return 'Later'
        }
        finally {
            try { [Console]::CursorVisible = $false } catch {}
        }
        # False when the job was stopped meanwhile: then there is nothing to answer.
        if ($ui.Answer($request, $value)) { $answered = $true }
    }
    if ($answered) { return 'Answered' }
    return 'None'
}

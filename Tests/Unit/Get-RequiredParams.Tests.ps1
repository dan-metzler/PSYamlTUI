BeforeAll {
    . (Join-Path $PSScriptRoot "..\..\Source\Private\Get-RequiredParams.ps1")

    # Single-set, no HelpMessages -- used for basic flow and type tests.
    function Invoke-SimpleTest {
        [CmdletBinding()]
        param(
            [Parameter(Mandatory)]
            [string]$Target,
            [Parameter(Mandatory)]
            [int]$Count,
            [Parameter()]
            [string]$Optional = 'default'
        )
        process {}
    }

    # Multi-set function -- used for parameter-set resolution tests.
    function Get-TestUser {
        [CmdletBinding(DefaultParameterSetName = 'ByName')]
        param(
            [Parameter(Mandatory, ParameterSetName = 'ByName', HelpMessage = 'Enter the first name.')]
            [string]$FirstName,
            [Parameter(Mandatory, ParameterSetName = 'ByName')]
            [string]$LastName,
            [Parameter(Mandatory, ParameterSetName = 'ById')]
            [int]$UserId,
            [Parameter(Mandatory, ParameterSetName = 'ByName')]
            [Parameter(Mandatory, ParameterSetName = 'ById')]
            [ValidateSet('admin', 'user')]
            [string]$Role
        )
        process {}
    }

    # Array param function -- used for indexed collection tests.
    function Invoke-ArrayTest {
        [CmdletBinding()]
        param(
            [Parameter(Mandatory)]
            [string[]]$Names
        )
        process {}
    }

    # Bool param function.
    function Invoke-BoolTest {
        [CmdletBinding()]
        param(
            [Parameter(Mandatory)]
            [bool]$Enabled
        )
        process {}
    }

    # Help message function -- Server has HelpMessage, Port does not.
    function Invoke-HelpTest {
        [CmdletBinding()]
        param(
            [Parameter(Mandatory, HelpMessage = 'Enter the server name.')]
            [string]$Server,
            [Parameter(Mandatory)]
            [string]$Port
        )
        process {}
    }

    # SecureString param function.
    function Invoke-SecureTest {
        [CmdletBinding()]
        param(
            [Parameter(Mandatory)]
            [System.Security.SecureString]$Secret
        )
        process {}
    }

    # PSCredential param function.
    function Invoke-CredentialTest {
        [CmdletBinding()]
        param(
            [Parameter(Mandatory, HelpMessage = 'Enter your API credentials.')]
            [System.Management.Automation.PSCredential]$Credential
        )
        process {}
    }

    # AllowEmptyString param function.
    function Invoke-AllowEmptyStringTest {
        [CmdletBinding()]
        param(
            [Parameter(Mandatory)]
            [AllowEmptyString()]
            [string]$Tag
        )
        process {}
    }

    # AllowNull param function.
    function Invoke-AllowNullTest {
        [CmdletBinding()]
        param(
            [Parameter(Mandatory)]
            [AllowNull()]
            [string]$Comment
        )
        process {}
    }
}

Describe 'Get-RequiredParams' {
    BeforeEach {
        Mock Write-Host {}
        Mock Write-Warning {}
        # Never read real keys in tests, even when run from a console.
        Mock Test-RequiredParamConsole { $false }
    }

    Context 'Error handling' {
        It 'throws a terminating error when the function name does not exist' {
            { Get-RequiredParams -Name 'Invoke-DoesNotExistXYZ99' } | Should -Throw
        }
    }

    Context 'Pre-supplied covers all mandatory params' {
        It 'returns the pre-supplied values without calling Invoke-UIPrompt' {
            Mock Invoke-UIPrompt {}
            $result = Get-RequiredParams -Name 'Invoke-SimpleTest' -PreSupplied @{ Target = 'srv01'; Count = 3 }
            $result['Target'] | Should -Be 'srv01'
            $result['Count']  | Should -Be 3
            Should -Invoke Invoke-UIPrompt -Times 0
        }

        It 'does not include optional params in the returned splat' {
            $result = Get-RequiredParams -Name 'Invoke-SimpleTest' -PreSupplied @{ Target = 'srv01'; Count = 3 }
            $result.ContainsKey('Optional') | Should -BeFalse
        }

        It 'returns pre-supplied values for a fully covered multi-set function' {
            Mock Invoke-UIPrompt {}
            $pre = @{ FirstName = 'John'; LastName = 'Doe'; Role = 'admin' }
            $result = Get-RequiredParams -Name 'Get-TestUser' -PreSupplied $pre
            $result['FirstName'] | Should -Be 'John'
            $result['Role']      | Should -Be 'admin'
            Should -Invoke Invoke-UIPrompt -Times 0
        }
    }

    Context 'Pre-supplied validation' {
        It 'throws the binder error for an unknown key on an advanced function, before prompting' {
            Mock Invoke-UIPrompt {}
            { Get-RequiredParams -Name 'Invoke-SimpleTest' -PreSupplied @{ Target = 'srv'; UnknownKey = 'x' } } |
            Should -Throw -ExpectedMessage "A parameter cannot be found that matches parameter name 'UnknownKey'."
            Should -Invoke Invoke-UIPrompt -Times 0
        }

        It 'passes an unknown key through for a simple function, which receives it in $args' {
            function Invoke-SimpleNoBinding { param([string]$Target) }
            $result = Get-RequiredParams -Name 'Invoke-SimpleNoBinding' -PreSupplied @{ Target = 'srv'; Extra = 'x' }
            $result['Extra'] | Should -Be 'x'
        }

        It 'matches a unique prefix of a parameter name, like the binder' {
            $result = Get-RequiredParams -Name 'Invoke-SimpleTest' -PreSupplied @{ Targ = 'srv'; Cou = 1 }
            $result['Target'] | Should -Be 'srv'
            $result['Count']  | Should -Be 1
        }

        It 'does not throw when PreSupplied is null' {
            Mock Invoke-UIPrompt {
                $n = $Descriptions[0].Name
                return @{ $n = if ($n -eq 'Target') { 'srv' } else { '1' } }
            }
            { Get-RequiredParams -Name 'Invoke-SimpleTest' -PreSupplied $null } | Should -Not -Throw
        }
    }

    Context 'Interactive prompting' {
        It 'prompts only for mandatory params missing from PreSupplied' {
            Mock Invoke-UIPrompt { return @{ Count = '7' } }
            $result = Get-RequiredParams -Name 'Invoke-SimpleTest' -PreSupplied @{ Target = 'srv' }
            $result['Target'] | Should -Be 'srv'
            $result['Count']  | Should -Be 7
            Should -Invoke Invoke-UIPrompt -Times 1
        }

        It 'prompts for all mandatory params when PreSupplied is empty' {
            Mock Invoke-UIPrompt {
                $n = $Descriptions[0].Name
                return @{ $n = if ($n -eq 'Target') { 'myserver' } else { '3' } }
            }
            $result = Get-RequiredParams -Name 'Invoke-SimpleTest'
            $result['Target'] | Should -Be 'myserver'
            $result['Count']  | Should -Be 3
            Should -Invoke Invoke-UIPrompt -Times 2
        }

        It 're-prompts when empty input is given for a mandatory param' {
            $script:rePromptIdx = 0
            Mock Invoke-UIPrompt {
                $script:rePromptIdx++
                $n = $Descriptions[0].Name
                if ($script:rePromptIdx -eq 1) { return @{ $n = '' } }
                return @{ $n = if ($n -eq 'Target') { 'srv' } else { '2' } }
            }
            $result = Get-RequiredParams -Name 'Invoke-SimpleTest'
            $result['Target'] | Should -Be 'srv'
            # Call 1: Target='' (re-prompt), Call 2: Target='srv', Call 3: Count='2'
            Should -Invoke Invoke-UIPrompt -Times 3
        }

        It 're-prompts when type conversion fails' {
            $script:convIdx = 0
            Mock Invoke-UIPrompt {
                $script:convIdx++
                $n = $Descriptions[0].Name
                if ($n -eq 'Count' -and $script:convIdx -eq 1) { return @{ Count = 'not-a-number' } }
                return @{ $n = if ($n -eq 'Target') { 'srv' } else { '5' } }
            }
            $result = Get-RequiredParams -Name 'Invoke-SimpleTest'
            $result['Count'] | Should -Be 5
        }

        It 'returns prompted int values as Int32 not as string' {
            Mock Invoke-UIPrompt {
                $n = $Descriptions[0].Name
                return @{ $n = if ($n -eq 'Target') { 'srv' } else { '42' } }
            }
            $result = Get-RequiredParams -Name 'Invoke-SimpleTest'
            $result['Count'].GetType().Name | Should -Be 'Int32'
        }
    }

    Context 'Parameter set resolution' {
        It 'auto-resolves ByName set when a ByName-exclusive param is pre-supplied' {
            Mock Invoke-UIPrompt {
                $n = $Descriptions[0].Name
                return @{ $n = if ($n -eq 'LastName') { 'Doe' } else { 'admin' } }
            }
            $result = Get-RequiredParams -Name 'Get-TestUser' -PreSupplied @{ FirstName = 'John' }
            $result.ContainsKey('UserId') | Should -BeFalse
            $result['FirstName']           | Should -Be 'John'
        }

        It 'auto-resolves ById set when a ById-exclusive param is pre-supplied' {
            Mock Invoke-UIPrompt { return @{ Role = 'admin' } }
            $result = Get-RequiredParams -Name 'Get-TestUser' -PreSupplied @{ UserId = 42 }
            $result.ContainsKey('FirstName') | Should -BeFalse
            $result.ContainsKey('LastName')  | Should -BeFalse
            $result['UserId']                | Should -Be 42
        }

        It 'does not ask which set to use -- the binder never does' {
            Mock Read-Host { return '1' }
            Mock Invoke-UIPrompt {
                $n = $Descriptions[0].Name
                $map = @{ FirstName = 'Jane'; LastName = 'Doe' }
                return @{ $n = if ($map.ContainsKey($n)) { $map[$n] } else { 'admin' } }
            }
            # Only the shared param Role pre-supplied -- both sets remain candidates
            Get-RequiredParams -Name 'Get-TestUser' -PreSupplied @{ Role = 'user' }
            Should -Invoke Read-Host -Times 0
        }

        It 'uses the default set when the supplied params fit more than one set' {
            Mock Invoke-UIPrompt {
                $n = $Descriptions[0].Name
                $map = @{ FirstName = 'Jane'; LastName = 'Doe' }
                return @{ $n = if ($map.ContainsKey($n)) { $map[$n] } else { 'user' } }
            }
            # Default is ByName -- ById-exclusive UserId should not appear in result
            $result = Get-RequiredParams -Name 'Get-TestUser' -PreSupplied @{ Role = 'user' }
            $result.ContainsKey('UserId') | Should -BeFalse
            $result['FirstName'] | Should -Be 'Jane'
        }

        It 'throws the binder error when supplied params belong to different sets' {
            { Get-RequiredParams -Name 'Get-TestUser' -PreSupplied @{ FirstName = 'a'; UserId = 1 } } |
            Should -Throw -ExpectedMessage 'Parameter set cannot be resolved*'
        }
    }

    Context 'Array params' {
        It 'collects indexed entries until blank input and returns a typed string array' {
            $script:arrIdx = 0
            Mock Invoke-UIPrompt {
                $script:arrIdx++
                $n = $Descriptions[0].Name
                $vals = @('Alice', 'Bob', '')
                return @{ $n = $vals[$script:arrIdx - 1] }
            }
            $result = Get-RequiredParams -Name 'Invoke-ArrayTest'
            $result['Names'].Count          | Should -Be 2
            $result['Names'][0]             | Should -Be 'Alice'
            $result['Names'][1]             | Should -Be 'Bob'
            $result['Names'].GetType().Name | Should -Be 'String[]'
        }

        It 're-prompts index 0 when the very first entry is empty' {
            $script:arrEmptyIdx = 0
            Mock Invoke-UIPrompt {
                $script:arrEmptyIdx++
                $n = $Descriptions[0].Name
                $vals = @('', 'Alice', '')
                return @{ $n = $vals[$script:arrEmptyIdx - 1] }
            }
            $result = Get-RequiredParams -Name 'Invoke-ArrayTest'
            $result['Names'].Count | Should -Be 1
            $result['Names'][0]    | Should -Be 'Alice'
            # Names[0]='' (re-prompt), Names[0]='Alice', Names[1]='' (stop)
            Should -Invoke Invoke-UIPrompt -Times 3
        }

        It 'stops collecting and proceeds when blank is entered after at least one value' {
            $script:arrStopIdx = 0
            Mock Invoke-UIPrompt {
                $script:arrStopIdx++
                $n = $Descriptions[0].Name
                $vals = @('OnlyOne', '')
                return @{ $n = $vals[$script:arrStopIdx - 1] }
            }
            $result = Get-RequiredParams -Name 'Invoke-ArrayTest'
            $result['Names'].Count | Should -Be 1
            Should -Invoke Invoke-UIPrompt -Times 2
        }
    }

    Context 'Bool params' {
        It "accepts 'true' as boolean true" {
            Mock Invoke-UIPrompt { return @{ Enabled = 'true' } }
            $result = Get-RequiredParams -Name 'Invoke-BoolTest'
            $result['Enabled'] | Should -BeTrue
        }

        It "accepts 'false' as boolean false" {
            Mock Invoke-UIPrompt { return @{ Enabled = 'false' } }
            $result = Get-RequiredParams -Name 'Invoke-BoolTest'
            $result['Enabled'] | Should -BeFalse
        }

        It "accepts '1' as boolean true" {
            Mock Invoke-UIPrompt { return @{ Enabled = '1' } }
            $result = Get-RequiredParams -Name 'Invoke-BoolTest'
            $result['Enabled'] | Should -BeTrue
        }

        It "accepts '0' as boolean false" {
            Mock Invoke-UIPrompt { return @{ Enabled = '0' } }
            $result = Get-RequiredParams -Name 'Invoke-BoolTest'
            $result['Enabled'] | Should -BeFalse
        }

        It 're-prompts when an invalid bool value is entered' {
            $script:boolIdx = 0
            Mock Invoke-UIPrompt {
                $script:boolIdx++
                return @{ Enabled = if ($script:boolIdx -eq 1) { 'yes' } else { 'true' } }
            }
            $result = Get-RequiredParams -Name 'Invoke-BoolTest'
            $result['Enabled'] | Should -BeTrue
            Should -Invoke Invoke-UIPrompt -Times 2
        }
    }

    Context 'ValidateSet params' {
        It 're-prompts when a value outside the valid set is entered' {
            $script:vsIdx = 0
            Mock Invoke-UIPrompt {
                $script:vsIdx++
                $n = $Descriptions[0].Name
                if ($n -eq 'Role' -and $script:vsIdx -eq 1) { return @{ Role = 'superadmin' } }
                return @{ $n = if ($n -eq 'Role') { 'admin' } else { 'Doe' } }
            }
            # Auto-resolve ByName via FirstName; only LastName and Role need prompting
            $result = Get-RequiredParams -Name 'Get-TestUser' -PreSupplied @{ FirstName = 'John' }
            $result['Role'] | Should -Be 'admin'
        }
    }

    Context 'Help display (!?)' {
        It 'displays the HelpMessage when the user enters !? on a param that has one' {
            $script:helpIdx = 0
            Mock Invoke-UIPrompt {
                $script:helpIdx++
                $n = $Descriptions[0].Name
                # Call 1: Server=!?, Call 2: Server=real value, Call 3: Port=real value
                $vals = @('!?', 'myhost', '8080')
                return @{ $n = $vals[$script:helpIdx - 1] }
            }
            Get-RequiredParams -Name 'Invoke-HelpTest'
            Should -Invoke Write-Host -Times 1 -ParameterFilter { $Object -eq 'Enter the server name.' }
        }

        It 'displays a default no-help message when the user enters !? on a param without a HelpMessage' {
            $script:noHelpIdx = 0
            Mock Invoke-UIPrompt {
                $script:noHelpIdx++
                $n = $Descriptions[0].Name
                # Call 1: Server=real value, Call 2: Port=!?, Call 3: Port=real value
                $vals = @('myhost', '!?', '8080')
                return @{ $n = $vals[$script:noHelpIdx - 1] }
            }
            Get-RequiredParams -Name 'Invoke-HelpTest'
            Should -Invoke Write-Host -Times 1 -ParameterFilter { $Object -like '*No help is available for Port*' }
        }

        It 'prints the (Type !? for Help.) caption when any mandatory param has a HelpMessage' {
            Mock Invoke-UIPrompt {
                $n = $Descriptions[0].Name
                return @{ $n = if ($n -eq 'Server') { 'host' } else { '80' } }
            }
            Get-RequiredParams -Name 'Invoke-HelpTest'
            Should -Invoke Write-Host -Times 1 -ParameterFilter { $Object -eq '(Type !? for Help.)' }
        }

        It 'does not print the (Type !? for Help.) caption when no mandatory param has a HelpMessage' {
            Mock Invoke-UIPrompt {
                $n = $Descriptions[0].Name
                return @{ $n = if ($n -eq 'Target') { 'srv' } else { '3' } }
            }
            Get-RequiredParams -Name 'Invoke-SimpleTest'
            Should -Invoke Write-Host -Times 0 -ParameterFilter { $Object -eq '(Type !? for Help.)' }
        }
    }

    Context 'SecureString params' {
        It 'calls Read-Host -AsSecureString instead of Invoke-UIPrompt' {
            $fakeSecure = ConvertTo-SecureString -String 'p@ssw0rd' -AsPlainText -Force
            Mock Read-Host { return $fakeSecure }
            Mock Invoke-UIPrompt {}
            Get-RequiredParams -Name 'Invoke-SecureTest'
            Should -Invoke Read-Host -Times 1
            Should -Invoke Invoke-UIPrompt -Times 0
        }

        It 'returns a SecureString value in the splat' {
            $fakeSecure = ConvertTo-SecureString -String 'p@ssw0rd' -AsPlainText -Force
            Mock Read-Host { return $fakeSecure }
            $result = Get-RequiredParams -Name 'Invoke-SecureTest'
            $result['Secret'] | Should -BeOfType [System.Security.SecureString]
        }

        It 're-prompts when the SecureString is empty and then accepts a valid entry' {
            $emptySecure = New-Object System.Security.SecureString
            $validSecure = ConvertTo-SecureString -String 's3cret' -AsPlainText -Force
            $script:callCount = 0
            Mock Read-Host {
                $script:callCount++
                if ($script:callCount -eq 1) { return $emptySecure } else { return $validSecure }
            }
            Get-RequiredParams -Name 'Invoke-SecureTest'
            Should -Invoke Read-Host -Times 2
        }

        It 'shows the mandatory error message when SecureString is empty' {
            $emptySecure = New-Object System.Security.SecureString
            $validSecure = ConvertTo-SecureString -String 's3cret' -AsPlainText -Force
            $script:callCount = 0
            Mock Read-Host {
                $script:callCount++
                if ($script:callCount -eq 1) { return $emptySecure } else { return $validSecure }
            }
            Get-RequiredParams -Name 'Invoke-SecureTest'
            Should -Invoke Write-Host -Times 1 -ParameterFilter { $Object -like "*cannot bind*Secret*" }
        }

        It 'accepts a pre-supplied SecureString without prompting' {
            $fakeSecure = ConvertTo-SecureString -String 'pre' -AsPlainText -Force
            Mock Read-Host {}
            $result = Get-RequiredParams -Name 'Invoke-SecureTest' -PreSupplied @{ Secret = $fakeSecure }
            $result['Secret'] | Should -Be $fakeSecure
            Should -Invoke Read-Host -Times 0
        }
    }

    Context 'PSCredential params' {
        It 'calls Invoke-CredentialPrompt instead of Invoke-UIPrompt' {
            $fakeCred = [System.Management.Automation.PSCredential]::new(
                'user', (ConvertTo-SecureString -String 'pass' -AsPlainText -Force))
            Mock Invoke-CredentialPrompt { return $fakeCred }
            Mock Invoke-UIPrompt {}
            $result = Get-RequiredParams -Name 'Invoke-CredentialTest'
            $result['Credential'] | Should -BeOfType [System.Management.Automation.PSCredential]
            Should -Invoke Invoke-CredentialPrompt -Times 1
            Should -Invoke Invoke-UIPrompt -Times 0
        }

        It 'uses the HelpMessage as the Invoke-CredentialPrompt caption' {
            $fakeCred = [System.Management.Automation.PSCredential]::new(
                'user', (ConvertTo-SecureString -String 'pass' -AsPlainText -Force))
            $script:captionUsed = $null
            Mock Invoke-CredentialPrompt {
                $script:captionUsed = $Caption
                return $fakeCred
            }
            Get-RequiredParams -Name 'Invoke-CredentialTest'
            $script:captionUsed | Should -Be 'Enter your API credentials.'
        }

        It 'lets a cancelled credential prompt end the collection' {
            Mock Invoke-CredentialPrompt { throw [System.OperationCanceledException]::new('cancelled') }
            { Get-RequiredParams -Name 'Invoke-CredentialTest' } |
            Should -Throw -ExceptionType ([System.OperationCanceledException])
            Should -Invoke Invoke-CredentialPrompt -Times 1
        }

        It 'accepts a pre-supplied PSCredential without prompting' {
            $fakeCred = [System.Management.Automation.PSCredential]::new(
                'preuser', (ConvertTo-SecureString -String 'prepass' -AsPlainText -Force))
            Mock Invoke-CredentialPrompt {}
            Mock Invoke-UIPrompt {}
            $result = Get-RequiredParams -Name 'Invoke-CredentialTest' -PreSupplied @{ Credential = $fakeCred }
            $result['Credential'] | Should -Be $fakeCred
            Should -Invoke Invoke-CredentialPrompt -Times 0
            Should -Invoke Invoke-UIPrompt -Times 0
        }
    }

    Context 'AllowEmptyString and AllowNull params' {
        It 'accepts empty input for an [AllowEmptyString] param without showing a mandatory error' {
            Mock Invoke-UIPrompt { return @{ Tag = '' } }
            Get-RequiredParams -Name 'Invoke-AllowEmptyStringTest'
            Should -Invoke Write-Host -Times 0 -ParameterFilter { $Object -like "*cannot bind*Tag*" }
        }

        It 'returns an empty string in the splat for an [AllowEmptyString] param' {
            Mock Invoke-UIPrompt { return @{ Tag = '' } }
            $result = Get-RequiredParams -Name 'Invoke-AllowEmptyStringTest'
            $result['Tag'] | Should -Be ''
        }

        It 'calls Invoke-UIPrompt exactly once for an [AllowEmptyString] param when empty is entered' {
            Mock Invoke-UIPrompt { return @{ Tag = '' } }
            Get-RequiredParams -Name 'Invoke-AllowEmptyStringTest'
            Should -Invoke Invoke-UIPrompt -Times 1
        }

        It 'still returns a non-empty value normally for an [AllowEmptyString] param' {
            Mock Invoke-UIPrompt { return @{ Tag = 'v1.0' } }
            $result = Get-RequiredParams -Name 'Invoke-AllowEmptyStringTest'
            $result['Tag'] | Should -Be 'v1.0'
        }

        It 'accepts empty input for an [AllowNull] param without showing a mandatory error' {
            Mock Invoke-UIPrompt { return @{ Comment = '' } }
            Get-RequiredParams -Name 'Invoke-AllowNullTest'
            Should -Invoke Write-Host -Times 0 -ParameterFilter { $Object -like "*cannot bind*Comment*" }
        }

        It 'returns null in the splat for an [AllowNull] param when empty is entered' {
            Mock Invoke-UIPrompt { return @{ Comment = '' } }
            $result = Get-RequiredParams -Name 'Invoke-AllowNullTest'
            $result['Comment'] | Should -BeNullOrEmpty
        }

        It 'still re-prompts on empty for a plain mandatory string with neither attribute' {
            $script:callCount = 0
            Mock Invoke-UIPrompt {
                $script:callCount++
                $n = $Descriptions[0].Name
                if ($script:callCount -eq 1) { return @{ $n = '' } } else { return @{ $n = 'srv' } }
            }
            Get-RequiredParams -Name 'Invoke-SimpleTest' -PreSupplied @{ Count = 1 }
            Should -Invoke Write-Host -Times 1 -ParameterFilter { $Object -like "*cannot bind*Target*" }
        }
    }

    Context 'Script files (.ps1)' {
        BeforeAll {
            # Server is declared after Region on purpose, to check declaration order.
            $script:ScriptPath = Join-Path -Path $TestDrive -ChildPath 'Invoke-ScriptTest.ps1'
            Set-Content -Path $script:ScriptPath -Encoding UTF8 -Value @'
param(
    [Parameter(Mandatory)]
    [string]$Region,
    [Parameter(Mandatory)]
    [int]$Server,
    [string]$Optional
)
'@
        }

        It 'prompts for the mandatory params of a script given by absolute path' {
            Mock Invoke-UIPrompt {
                $n = $Descriptions[0].Name
                if ($n -eq 'Region') { return @{ Region = 'west' } } else { return @{ Server = '4' } }
            }
            $result = Get-RequiredParams -Name $script:ScriptPath
            $result['Region'] | Should -Be 'west'
            $result['Server'] | Should -Be 4
            $result.ContainsKey('Optional') | Should -BeFalse
        }

        It 'prompts in declaration order' {
            $script:promptOrder = [System.Collections.Generic.List[string]]::new()
            Mock Invoke-UIPrompt {
                $n = $Descriptions[0].Name
                $script:promptOrder.Add($n)
                if ($n -eq 'Region') { return @{ Region = 'west' } } else { return @{ Server = '4' } }
            }
            $null = Get-RequiredParams -Name $script:ScriptPath
            ($script:promptOrder -join ',') | Should -Be 'Region,Server'
        }

        It 'throws for a relative script path, which would escape the menu root-jail' {
            { Get-RequiredParams -Name './Invoke-ScriptTest.ps1' } |
            Should -Throw -ExpectedMessage '*must be absolute*'
        }
    }

    Context 'Cmdlets' {
        It 'returns pre-supplied values for a cmdlet without prompting' {
            Mock Invoke-UIPrompt {}
            $result = Get-RequiredParams -Name 'Get-Item' -PreSupplied @{ Path = 'C:\' }
            @($result['Path'])[0] | Should -Be 'C:\'
            Should -Invoke Invoke-UIPrompt -Times 0
        }

        It 'prompts for a missing mandatory cmdlet param instead of returning nothing' {
            Mock Invoke-UIPrompt {
                $n = $Descriptions[0].Name
                if ($n -eq 'Path[0]') { return @{ 'Path[0]' = 'C:\' } } else { return @{ $n = '' } }
            }
            # LiteralPath + Path are separate sets; the default set (Path) is used.
            $result = Get-RequiredParams -Name 'Get-Item'
            $result['Path'] | Should -Be @('C:\')
        }
    }

    Context 'Dynamic params' {
        BeforeAll {
            function Invoke-DynamicTest {
                [CmdletBinding()]
                param([Parameter(Mandatory)][string]$Name)
                DynamicParam {
                    $dict = [System.Management.Automation.RuntimeDefinedParameterDictionary]::new()
                    $attrs = [System.Collections.ObjectModel.Collection[System.Attribute]]::new()
                    $pa = [System.Management.Automation.ParameterAttribute]::new()
                    $pa.Mandatory = $true
                    $attrs.Add($pa)
                    $dict.Add('Level', [System.Management.Automation.RuntimeDefinedParameter]::new('Level', [int], $attrs))
                    $dict
                }
                process {}
            }
        }

        It 'prompts for a mandatory dynamic param after the declared ones' {
            $script:promptOrder = [System.Collections.Generic.List[string]]::new()
            Mock Invoke-UIPrompt {
                $n = $Descriptions[0].Name
                $script:promptOrder.Add($n)
                if ($n -eq 'Name') { return @{ Name = 'x' } } else { return @{ Level = '3' } }
            }
            $result = Get-RequiredParams -Name 'Invoke-DynamicTest'
            $result['Level'] | Should -Be 3
            ($script:promptOrder -join ',') | Should -Be 'Name,Level'
        }
    }

    Context 'Types that cannot be prompted' {
        BeforeAll {
            function Invoke-SwitchTest {
                [CmdletBinding()]
                param([Parameter(Mandatory)][switch]$Force, [Parameter(Mandatory)][string]$Target)
                process {}
            }
            function Invoke-HashTest {
                [CmdletBinding()]
                param([Parameter(Mandatory)][hashtable]$Data)
                process {}
            }
        }

        It 'throws before any prompt for a missing mandatory switch' {
            Mock Invoke-UIPrompt {}
            { Get-RequiredParams -Name 'Invoke-SwitchTest' } |
            Should -Throw -ExpectedMessage "*'Force'*true or false*"
            Should -Invoke Invoke-UIPrompt -Times 0
        }

        It 'throws for a missing mandatory hashtable' {
            { Get-RequiredParams -Name 'Invoke-HashTest' } |
            Should -Throw -ExpectedMessage "*'Data'*cannot be entered at a prompt*"
        }

        It 'accepts a mandatory switch supplied as the YAML string true' {
            Mock Invoke-UIPrompt {}
            $result = Get-RequiredParams -Name 'Invoke-SwitchTest' -PreSupplied @{ Force = 'true'; Target = 'x' }
            $result['Force'] | Should -BeOfType [bool]
            $result['Force'] | Should -BeTrue
        }

        It 'accepts a hashtable supplied by the caller' {
            $result = Get-RequiredParams -Name 'Invoke-HashTest' -PreSupplied @{ Data = @{ a = 1 } }
            $result['Data']['a'] | Should -Be 1
        }
    }

    Context 'Pre-supplied names and aliases' {
        BeforeAll {
            function Invoke-AliasTest {
                [CmdletBinding()]
                param([Parameter(Mandatory)][Alias('ComputerName')][string]$Server)
                process {}
            }
        }

        It 'matches a pre-supplied key given by alias and returns it under the real name' {
            Mock Invoke-UIPrompt {}
            $result = Get-RequiredParams -Name 'Invoke-AliasTest' -PreSupplied @{ ComputerName = 'srv' }
            $result['Server'] | Should -Be 'srv'
            $result.Keys | Should -Not -Contain 'ComputerName'
            Should -Invoke Invoke-UIPrompt -Times 0
        }

        It 'matches a pre-supplied key case-insensitively and returns the real casing' {
            $result = Get-RequiredParams -Name 'Invoke-AliasTest' -PreSupplied @{ server = 'srv' }
            $result.Keys | Should -Contain 'Server'
            [string]($result.Keys | Select-Object -First 1) | Should -BeExactly 'Server'
        }

        It 'throws when the same param is given by name and by alias' {
            { Get-RequiredParams -Name 'Invoke-AliasTest' -PreSupplied @{ Server = 'a'; ComputerName = 'b' } } |
            Should -Throw -ExpectedMessage '*more than once*'
        }
    }

    Context 'Pre-supplied conversion and validation' {
        It 'converts a pre-supplied string to the param type' {
            $result = Get-RequiredParams -Name 'Invoke-SimpleTest' -PreSupplied @{ Target = 'srv'; Count = '5' }
            $result['Count'] | Should -BeOfType [int]
            $result['Count'] | Should -Be 5
        }

        It 'converts the YAML strings true and false for a bool param' {
            (Get-RequiredParams -Name 'Invoke-BoolTest' -PreSupplied @{ Enabled = 'false' })['Enabled'] | Should -BeExactly $false
            (Get-RequiredParams -Name 'Invoke-BoolTest' -PreSupplied @{ Enabled = 'true' })['Enabled'] | Should -BeExactly $true
        }

        It 'throws instead of prompting when a pre-supplied value cannot be converted' {
            Mock Invoke-UIPrompt {}
            { Get-RequiredParams -Name 'Invoke-SimpleTest' -PreSupplied @{ Target = 'srv'; Count = 'abc' } } |
            Should -Throw -ExpectedMessage "*transformation on parameter 'Count'*"
            Should -Invoke Invoke-UIPrompt -Times 0
        }

        It 'throws when a pre-supplied value fails a validator' {
            { Get-RequiredParams -Name 'Get-TestUser' -PreSupplied @{ UserId = 1; Role = 'root' } } |
            Should -Throw -ExpectedMessage "*validate argument on parameter 'Role'*"
        }

        It 'throws the binder error for an empty pre-supplied mandatory string' {
            { Get-RequiredParams -Name 'Invoke-SimpleTest' -PreSupplied @{ Target = ''; Count = 1 } } |
            Should -Throw -ExpectedMessage "Cannot bind argument to parameter 'Target' because it is an empty string."
        }

        It 'allows an empty pre-supplied string for an [AllowEmptyString] param' {
            $result = Get-RequiredParams -Name 'Invoke-AllowEmptyStringTest' -PreSupplied @{ Tag = '' }
            $result['Tag'] | Should -BeExactly ''
        }

        It 'wraps a single pre-supplied value into a typed array for an array param' {
            $result = Get-RequiredParams -Name 'Invoke-ArrayTest' -PreSupplied @{ Names = 'Alice' }
            $result['Names'].GetType().Name | Should -Be 'String[]'
            $result['Names'].Count | Should -Be 1
        }
    }
}

Describe 'Cancelling prompts (Ctrl+C / Esc)' {
    BeforeAll {
        function New-TestKey {
            param([char]$Char, [ConsoleKey]$Key = [ConsoleKey]::A, [switch]$Control)
            [System.ConsoleKeyInfo]::new($Char, $Key, $false, $false, [bool]$Control)
        }
        function Set-TestKeys {
            # Queue keys for Read-RequiredParamKey. Text is typed char by char; the
            # tokens <Enter>, <Esc>, <Back>, <CtrlC>, <Left> are special keys.
            param([string[]]$Keys)
            $script:KeyQueue = [System.Collections.Queue]::new()
            foreach ($k in $Keys) {
                switch ($k) {
                    '<Enter>' { $script:KeyQueue.Enqueue((New-TestKey -Char "`r" -Key Enter)) }
                    '<Esc>' { $script:KeyQueue.Enqueue((New-TestKey -Char ([char]27) -Key Escape)) }
                    '<Back>' { $script:KeyQueue.Enqueue((New-TestKey -Char "`b" -Key Backspace)) }
                    '<CtrlC>' { $script:KeyQueue.Enqueue((New-TestKey -Char ([char]3) -Key C -Control)) }
                    '<Left>' { $script:KeyQueue.Enqueue((New-TestKey -Char ([char]0) -Key LeftArrow)) }
                    default { foreach ($c in $k.ToCharArray()) { $script:KeyQueue.Enqueue((New-TestKey -Char $c)) } }
                }
            }
        }
    }

    BeforeEach {
        Mock Write-Host {}
        Mock Write-RequiredParamErase {}
        Mock Test-RequiredParamConsole { $true }
        Mock Read-RequiredParamKey {
            if ($script:KeyQueue.Count -eq 0) { throw 'test ran out of keys' }
            $script:KeyQueue.Dequeue()
        }
    }

    Context 'Read-RequiredParamLine' {
        It 'returns the typed text on Enter' {
            Set-TestKeys 'web01', '<Enter>'
            Read-RequiredParamLine -Prompt 'Name' | Should -BeExactly 'web01'
        }

        It 'returns an empty string for Enter alone' {
            Set-TestKeys '<Enter>'
            Read-RequiredParamLine -Prompt 'Name' | Should -BeExactly ''
        }

        It 'handles Backspace, including on an empty line' {
            Set-TestKeys '<Back>', 'abx', '<Back>', 'c', '<Enter>'
            Read-RequiredParamLine -Prompt 'Name' | Should -BeExactly 'abc'
            Should -Invoke Write-RequiredParamErase -Times 1
        }

        It 'ignores arrow keys' {
            Set-TestKeys 'a', '<Left>', 'b', '<Enter>'
            Read-RequiredParamLine -Prompt 'Name' | Should -BeExactly 'ab'
        }

        It 'keeps a typed c (without Ctrl) as text' {
            Set-TestKeys 'cc', '<Enter>'
            Read-RequiredParamLine -Prompt 'Name' | Should -BeExactly 'cc'
        }

        It 'throws OperationCanceledException on Ctrl+C' {
            Set-TestKeys 'ab', '<CtrlC>'
            { Read-RequiredParamLine -Prompt 'Name' } |
            Should -Throw -ExceptionType ([System.OperationCanceledException]) -ExpectedMessage "*'Name'*"
        }

        It 'throws OperationCanceledException on Esc' {
            Set-TestKeys '<Esc>'
            { Read-RequiredParamLine -Prompt 'Name' } | Should -Throw -ExceptionType ([System.OperationCanceledException])
        }

        It 'returns a read-only SecureString and echoes only *' {
            Set-TestKeys 'pa', '<Back>', 'ss', '<Enter>'
            $s = Read-RequiredParamLine -Prompt 'Secret' -AsSecureString
            $s | Should -BeOfType [System.Security.SecureString]
            $s.IsReadOnly() | Should -BeTrue
            [System.Net.NetworkCredential]::new('', $s).Password | Should -BeExactly 'pss'
            Should -Invoke Write-Host -Times 0 -ParameterFilter { $Object -in 'p', 'a', 's' }
        }

        It 'puts TreatControlCAsInput back afterwards' {
            $before = try { [Console]::TreatControlCAsInput } catch { $null }
            Set-TestKeys '<CtrlC>'
            { Read-RequiredParamLine -Prompt 'Name' } | Should -Throw
            $after = try { [Console]::TreatControlCAsInput } catch { $null }
            $after | Should -Be $before
        }
    }

    Context 'Get-RequiredParams with the console reader' {
        It 'collects values typed at the console' {
            Set-TestKeys 'srv1', '<Enter>', '5', '<Enter>'
            $r = Get-RequiredParams -Name 'Invoke-SimpleTest'
            $r['Target'] | Should -BeExactly 'srv1'
            $r['Count'] | Should -Be 5
        }

        It 'cancels on Ctrl+C at the second prompt' {
            Set-TestKeys 'srv1', '<Enter>', '<CtrlC>'
            { Get-RequiredParams -Name 'Invoke-SimpleTest' } | Should -Throw -ExceptionType ([System.OperationCanceledException])
        }

        It 'cancels after a bad value was re-prompted' {
            Set-TestKeys 'srv1', '<Enter>', 'abc', '<Enter>', '<Esc>'
            { Get-RequiredParams -Name 'Invoke-SimpleTest' } | Should -Throw -ExceptionType ([System.OperationCanceledException])
        }

        It 'cancels in the middle of an array' {
            Set-TestKeys 'Alice', '<Enter>', '<CtrlC>'
            { Get-RequiredParams -Name 'Invoke-ArrayTest' } | Should -Throw -ExceptionType ([System.OperationCanceledException])
        }

        It 'cancels at a SecureString prompt' {
            Set-TestKeys 'pa', '<CtrlC>'
            { Get-RequiredParams -Name 'Invoke-SecureTest' } | Should -Throw -ExceptionType ([System.OperationCanceledException])
        }

        It 'can be caught by a menu loop, which then carries on' {
            Set-TestKeys '<CtrlC>', 'srv1', '<Enter>', '5', '<Enter>'
            $outcomes = foreach ($round in 1..2) {
                try { $null = Get-RequiredParams -Name 'Invoke-SimpleTest'; 'ran' }
                catch [System.OperationCanceledException] { 'cancelled' }
            }
            $outcomes | Should -Be @('cancelled', 'ran')
        }
    }

    Context 'Credentials' {
        It 'asks user then password on PowerShell 7' -Skip:($PSVersionTable.PSVersion.Major -lt 6) {
            Set-TestKeys 'alice', '<Enter>', 'pw', '<Enter>'
            $r = Get-RequiredParams -Name 'Invoke-CredentialTest'
            $r['Credential'].UserName | Should -BeExactly 'alice'
            $r['Credential'].GetNetworkCredential().Password | Should -BeExactly 'pw'
        }

        It 'cancels at the password on PowerShell 7' -Skip:($PSVersionTable.PSVersion.Major -lt 6) {
            Set-TestKeys 'alice', '<Enter>', '<Esc>'
            { Get-RequiredParams -Name 'Invoke-CredentialTest' } | Should -Throw -ExceptionType ([System.OperationCanceledException])
        }

        It 'prompts for the password itself when [Credential()] gets a user name' {
            function Invoke-CredAttrTest {
                [CmdletBinding()]
                param([Parameter(Mandatory)][System.Management.Automation.Credential()][pscredential]$Cred)
            }
            $script:userAsked = $null
            Mock Invoke-CredentialPrompt {
                $script:userAsked = $UserName
                [pscredential]::new($UserName, (ConvertTo-SecureString 'pw' -AsPlainText -Force))
            }
            $r = Get-RequiredParams -Name 'Invoke-CredAttrTest' -PreSupplied @{ Cred = 'alice' }
            $script:userAsked | Should -BeExactly 'alice'
            $r['Cred'].UserName | Should -BeExactly 'alice'
        }

        It 'lets a cancelled [Credential()] password prompt end the collection' {
            function Invoke-CredAttrTest2 {
                [CmdletBinding()]
                param([Parameter(Mandatory)][System.Management.Automation.Credential()][pscredential]$Cred)
            }
            Mock Invoke-CredentialPrompt { throw [System.OperationCanceledException]::new('cancelled') }
            { Get-RequiredParams -Name 'Invoke-CredAttrTest2' -PreSupplied @{ Cred = 'alice' } } |
            Should -Throw -ExceptionType ([System.OperationCanceledException])
        }

        It 'also asks for the password when a plain [pscredential] gets a user name (PowerShell adds [Credential()] itself)' {
            Mock Invoke-CredentialPrompt { [pscredential]::new($UserName, (ConvertTo-SecureString 'pw' -AsPlainText -Force)) }
            $r = Get-RequiredParams -Name 'Invoke-CredentialTest' -PreSupplied @{ Credential = 'alice' }
            $r['Credential'].UserName | Should -BeExactly 'alice'
        }

        It 'reports a failing credential prompt with the binder wording' {
            Mock Invoke-CredentialPrompt { throw 'no console' }
            { Get-RequiredParams -Name 'Invoke-CredentialTest' -PreSupplied @{ Credential = 'alice' } } |
            Should -Throw -ExpectedMessage "Cannot process argument transformation on parameter 'Credential'. no console"
        }
    }
}

Describe 'Dynamic parameters' {
    BeforeAll {
        $script:HasCert = Test-Path -Path 'Cert:\'

        function Deploy-DynTest {
            [CmdletBinding()]
            param([Parameter(Mandatory)][string]$Target)
            DynamicParam {
                $d = [System.Management.Automation.RuntimeDefinedParameterDictionary]::new()
                if ($PSBoundParameters['Target'] -eq 'Db') {
                    $a = [System.Collections.ObjectModel.Collection[Attribute]]::new()
                    $p = [System.Management.Automation.ParameterAttribute]::new()
                    $p.Mandatory = $true
                    $a.Add($p)
                    $d.Add('DbName', [System.Management.Automation.RuntimeDefinedParameter]::new('DbName', [string], $a))
                }
                $d
            }
            end { "Target=$Target DbName=$($PSBoundParameters['DbName'])" }
        }

        $script:DynScript = Join-Path $TestDrive 'Deploy-Dyn.ps1'
        Set-Content -Path $script:DynScript -Encoding UTF8 -Value @'
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Target)
DynamicParam {
    $d = [System.Management.Automation.RuntimeDefinedParameterDictionary]::new()
    if ($PSBoundParameters['Target'] -eq 'Db') {
        $a = [System.Collections.ObjectModel.Collection[Attribute]]::new()
        $p = [System.Management.Automation.ParameterAttribute]::new()
        $p.Mandatory = $true
        $a.Add($p)
        $d.Add('DbName', [System.Management.Automation.RuntimeDefinedParameter]::new('DbName', [string], $a))
    }
    $d
}
end { "Target=$Target DbName=$($PSBoundParameters['DbName'])" }
'@
    }

    BeforeEach {
        Mock Write-Host {}
        Mock Test-RequiredParamConsole { $false }
    }

    Context 'Detection' {
        It 'sees dynamic parameters on <Name>' -ForEach @(
            @{ Name = 'Get-ChildItem'; Expected = $true }
            @{ Name = 'Deploy-DynTest'; Expected = $true }
            @{ Name = 'Invoke-SimpleTest'; Expected = $false }
            @{ Name = 'Get-Process'; Expected = $false }
        ) {
            Test-RequiredParamDynamic -Command (Get-Command $Name) | Should -Be $Expected
        }

        It 'sees dynamic parameters in a script file' {
            Test-RequiredParamDynamic -Command (Get-Command $script:DynScript) | Should -BeTrue
        }
    }

    Context 'Provider parameters (Get-ChildItem)' {
        It 'accepts -CodeSigningCert when the path is Cert:\' -Skip:(-not (Test-Path 'Cert:\')) {
            $splat = Get-RequiredParams -Name 'Get-ChildItem' -PreSupplied @{ Path = 'Cert:\'; CodeSigningCert = 'true' }
            $splat['CodeSigningCert'] | Should -BeTrue
            { $null = Get-ChildItem @splat } | Should -Not -Throw
        }

        It 'rejects -File when the path is Cert:\, like PowerShell' -Skip:(-not (Test-Path 'Cert:\')) {
            $native = try { $null = Get-ChildItem -Path 'Cert:\' -File; 'ok' } catch { $_.Exception.Message }
            $native | Should -Not -Be 'ok'
            { Get-RequiredParams -Name 'Get-ChildItem' -PreSupplied @{ Path = 'Cert:\'; File = 'true' } } |
            Should -Throw -ExpectedMessage $native
        }

        It 'accepts -File for a disk path even when the current location is Cert:\' -Skip:(-not (Test-Path 'Cert:\')) {
            Push-Location -Path 'Cert:\'
            try {
                $splat = Get-RequiredParams -Name 'Get-ChildItem' -PreSupplied @{ Path = $TestDrive; File = 'true' }
            }
            finally {
                Pop-Location
            }
            $splat['File'] | Should -BeTrue
        }
    }

    Context 'DynamicParam blocks' {
        It 'accepts a dynamic value that the supplied values switch on' {
            $splat = Get-RequiredParams -Name 'Deploy-DynTest' -PreSupplied @{ Target = 'Db'; DbName = 'sales' }
            Deploy-DynTest @splat | Should -BeExactly 'Target=Db DbName=sales'
        }

        It 'prompts for a mandatory dynamic parameter the supplied values add' {
            Mock Invoke-UIPrompt { @{ DbName = 'sales' } }
            $splat = Get-RequiredParams -Name 'Deploy-DynTest' -PreSupplied @{ Target = 'Db' }
            $splat['DbName'] | Should -BeExactly 'sales'
            Should -Invoke Invoke-UIPrompt -Times 1
        }

        It 'rejects the dynamic parameter when the supplied values do not add it' {
            { Get-RequiredParams -Name 'Deploy-DynTest' -PreSupplied @{ Target = 'Web'; DbName = 'sales' } } |
            Should -Throw -ExpectedMessage "A parameter cannot be found that matches parameter name 'DbName'."
        }

        It 'does not add dynamic parameters from a prompted value, like PowerShell' {
            # PowerShell reads dynamic parameters once, from the values given up front.
            # Typing Target=Db at the prompt does not then ask for DbName.
            Mock Invoke-UIPrompt { @{ Target = 'Db' } }
            $splat = Get-RequiredParams -Name 'Deploy-DynTest'
            $splat.Keys | Should -Be @('Target')
            Should -Invoke Invoke-UIPrompt -Times 1
        }

        It 'works for a script file' {
            Mock Invoke-UIPrompt { @{ DbName = 'sales' } }
            $splat = Get-RequiredParams -Name $script:DynScript -PreSupplied @{ Target = 'Db' }
            & $script:DynScript @splat | Should -BeExactly 'Target=Db DbName=sales'
        }
    }

    Context 'Conversion errors on parameters converted by the binder' {
        It 'matches the cmdlet error for Get-Process -Id <Shown>' -ForEach @(
            @{ Shown = 'abc'; Value = 'abc' }
            @{ Shown = '1,abc'; Value = @(1, 'abc') }
            @{ Shown = 'x,y'; Value = @('x', 'y') }
            @{ Shown = 'an object'; Value = [pscustomobject]@{ a = 1 } }
        ) {
            $native = try { $null = Get-Process -Id $Value -ErrorAction Stop; 'ok' } catch { $_.Exception.Message }
            $native | Should -Not -Be 'ok'
            $ours = try { $null = Get-RequiredParams -Name 'Get-Process' -PreSupplied @{ Id = $Value }; 'ok' } catch { $_.Exception.Message }
            $ours | Should -BeExactly $native
        }

        It 'matches the error for a dynamic [int[]] parameter given <Shown>' -ForEach @(
            @{ Shown = 'abc'; Value = 'abc' }
            @{ Shown = '1,abc'; Value = @(1, 'abc') }
        ) {
            function Invoke-DynArrayTest {
                [CmdletBinding()]
                param([string]$Mode)
                DynamicParam {
                    $d = [System.Management.Automation.RuntimeDefinedParameterDictionary]::new()
                    $a = [System.Collections.ObjectModel.Collection[Attribute]]::new()
                    $a.Add([System.Management.Automation.ParameterAttribute]::new())
                    $d.Add('Ports', [System.Management.Automation.RuntimeDefinedParameter]::new('Ports', [int[]], $a))
                    $d
                }
                end {}
            }
            $native = try { Invoke-DynArrayTest -Mode 'x' -Ports $Value; 'ok' } catch { $_.Exception.Message }
            $native | Should -Not -Be 'ok'
            $ours = try { $null = Get-RequiredParams -Name 'Invoke-DynArrayTest' -PreSupplied @{ Mode = 'x'; Ports = $Value }; 'ok' } catch { $_.Exception.Message }
            $ours | Should -BeExactly $native
        }
    }
}

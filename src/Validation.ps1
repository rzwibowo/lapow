class ValidationException : System.Exception {
    [int] $StatusCode = 422
    [hashtable] $Errors

    ValidationException([hashtable] $errors) : base('The given data was invalid.') {
        $this.Errors = if ($null -eq $errors) { @{} } else { $errors }
    }

    [object] ToResponse() {
        return (New-JsonResponse -Data ([ordered]@{
            message = $this.Message
            errors  = $this.Errors
        }) -StatusCode $this.StatusCode)
    }
}

function Get-RequestInputMap {
    <#
    .SYNOPSIS
        Extracts a unified key/value input hashtable from a LaravelRequest or hashtable.
    .EXAMPLE
        Get-RequestInputMap -Request $request
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)]
        [object] $Request
    )

    if ($Request -is [System.Collections.IDictionary]) {
        $copy = @{}
        foreach ($key in $Request.Keys) {
            $copy[[string]$key] = $Request[$key]
        }
        return $copy
    }

    $merged = @{}
    if ($null -ne $Request.Query) {
        foreach ($key in $Request.Query.Keys) {
            $merged[[string]$key] = $Request.Query[$key]
        }
    }
    if ($Request.Body -is [System.Collections.IDictionary]) {
        foreach ($key in $Request.Body.Keys) {
            $merged[[string]$key] = $Request.Body[$key]
        }
    }
    if ($null -ne $Request.Json) {
        foreach ($key in $Request.Json.Keys) {
            $merged[[string]$key] = $Request.Json[$key]
        }
    }

    return $merged
}

function Assert-RequestValid {
    <#
    .SYNOPSIS
        Validates request input against Laravel-style rules and throws a 422 ValidationException on failure.
    .EXAMPLE
        Validate-Request -Request $Request -Rules @{ title = 'required|string|min:3'; email = 'required|email' }
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    [Alias('Validate-Request')]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [object] $Request,

        [Parameter(Mandatory = $true, Position = 1)]
        [hashtable] $Rules
    )

    $inputMap = Get-RequestInputMap -Request $Request
    $errors = [ordered]@{}
    $validated = [ordered]@{}

    foreach ($field in $Rules.Keys) {
        $ruleSpec = $Rules[$field]
        $ruleList = if ($ruleSpec -is [string]) {
            $ruleSpec -split '\|' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
        }
        else {
            @($ruleSpec)
        }

        $hasKey = $inputMap.ContainsKey($field)
        $value = if ($hasKey) { $inputMap[$field] } else { $null }
        $isEmpty = (-not $hasKey) -or ($null -eq $value) -or (($value -is [string]) -and [string]::IsNullOrWhiteSpace($value))
        $fieldErrors = [System.Collections.Generic.List[string]]::new()
        $isIntegerRule = $ruleList -contains 'integer'

        foreach ($rawRule in $ruleList) {
            $ruleName = [string]$rawRule
            $ruleArg = $null
            if ($ruleName -match '^([^:]+):(.*)$') {
                $ruleName = $Matches[1].Trim().ToLowerInvariant()
                $ruleArg = $Matches[2].Trim()
            }
            else {
                $ruleName = $ruleName.Trim().ToLowerInvariant()
            }

            if ($ruleName -eq 'required') {
                if ($isEmpty) {
                    $fieldErrors.Add("The $field field is required.")
                }
                continue
            }

            if ($isEmpty) {
                continue
            }

            switch ($ruleName) {
                'string' {
                    if (-not ($value -is [string])) {
                        $fieldErrors.Add("The $field field must be a string.")
                    }
                }
                'integer' {
                    $parsedInt = 0
                    $validInt = ($value -is [int]) -or ($value -is [long]) -or (
                        ($value -is [string]) -and [int]::TryParse($value, [ref]$parsedInt)
                    )
                    if (-not $validInt) {
                        $fieldErrors.Add("The $field field must be an integer.")
                    }
                }
                'email' {
                    $emailPattern = '^[^@\s]+@[^@\s]+\.[^@\s]+$'
                    if (-not ($value -is [string]) -or -not ($value -match $emailPattern)) {
                        $fieldErrors.Add("The $field field must be a valid email address.")
                    }
                }
                'min' {
                    $minVal = [int]$ruleArg
                    if ($isIntegerRule) {
                        $parsedMin = 0
                        if ([int]::TryParse([string]$value, [ref]$parsedMin) -and $parsedMin -lt $minVal) {
                            $fieldErrors.Add("The $field field must be at least $minVal.")
                        }
                    }
                    elseif ($value -is [string]) {
                        if ($value.Length -lt $minVal) {
                            $fieldErrors.Add("The $field field must be at least $minVal characters.")
                        }
                    }
                    elseif ($value -is [int] -or $value -is [long] -or $value -is [double]) {
                        if ($value -lt $minVal) {
                            $fieldErrors.Add("The $field field must be at least $minVal.")
                        }
                    }
                }
                'max' {
                    $maxVal = [int]$ruleArg
                    if ($isIntegerRule) {
                        $parsedMax = 0
                        if ([int]::TryParse([string]$value, [ref]$parsedMax) -and $parsedMax -gt $maxVal) {
                            $fieldErrors.Add("The $field field must not be greater than $maxVal.")
                        }
                    }
                    elseif ($value -is [string]) {
                        if ($value.Length -gt $maxVal) {
                            $fieldErrors.Add("The $field field must not be greater than $maxVal characters.")
                        }
                    }
                    elseif ($value -is [int] -or $value -is [long] -or $value -is [double]) {
                        if ($value -gt $maxVal) {
                            $fieldErrors.Add("The $field field must not be greater than $maxVal.")
                        }
                    }
                }
                default {
                    throw "Unsupported validation rule '$ruleName'."
                }
            }
        }

        if ($fieldErrors.Count -gt 0) {
            $errors[$field] = @($fieldErrors)
        }
        elseif ($hasKey) {
            if ($isIntegerRule -and -not $isEmpty) {
                $validated[$field] = [int]$value
            }
            else {
                $validated[$field] = $value
            }
        }
    }

    if ($errors.Count -gt 0) {
        throw [ValidationException]::new($errors)
    }

    return $validated
}

function Set-ViewPath {
    <#
    .SYNOPSIS
        Sets the base directory used by Invoke-View to resolve .blade.ps1 templates.
    .EXAMPLE
        Set-ViewPath -Path './example-app/views'
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string] $Path
    )

    if ($PSCmdlet.ShouldProcess($Path, 'Set view base path')) {
        [LaravelState]::ViewPath = $Path
    }
}

function Get-ViewPath {
    <#
    .SYNOPSIS
        Gets the current base directory for Blade-lite views.
    .EXAMPLE
        Get-ViewPath
    #>
    [CmdletBinding()]
    param()

    return [LaravelState]::ViewPath
}

function Resolve-ViewPath {
    <#
    .SYNOPSIS
        Resolves a dot- or slash-delimited view name to a .blade.ps1 file path.
    .EXAMPLE
        Resolve-ViewPath -View 'posts.index'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string] $View
    )

    $relative = $View.Replace('.', [System.IO.Path]::DirectorySeparatorChar).Replace('/', [System.IO.Path]::DirectorySeparatorChar)
    if (-not $relative.EndsWith('.blade.ps1', [System.StringComparison]::OrdinalIgnoreCase)) {
        $relative = "$relative.blade.ps1"
    }

    $basePath = Get-ViewPath
    if ([string]::IsNullOrWhiteSpace($basePath)) {
        return $relative
    }

    return (Join-Path -Path $basePath -ChildPath $relative)
}

function Resolve-TemplateValue {
    <#
    .SYNOPSIS
        Resolves a variable path or literal against a Blade-lite data hashtable.
    .EXAMPLE
        Resolve-TemplateValue -Expression '$post.title' -Data @{ post = @{ title = 'Hi' } }
    #>
    [CmdletBinding()]
    [OutputType([object], [string], [bool], [int], [double])]
    param(
        [Parameter(Mandatory = $true)]
        [string] $Expression,

        [Parameter(Mandatory = $false)]
        [hashtable] $Data = @{}
    )

    $expr = $Expression.Trim()
    if ($expr -match "^'(.*)'$" -or $expr -match '^"(.*)"$') {
        return $Matches[1]
    }
    if ($expr -eq '$true') { return $true }
    if ($expr -eq '$false') { return $false }
    if ($expr -eq '$null') { return $null }
    if ($expr -match '^-?\d+$') { return [int]$expr }
    if ($expr -match '^-?\d+\.\d+$') { return [double]$expr }

    $clean = $expr.TrimStart('$')
    $parts = $clean -split '\.'
    $rootKey = $parts[0]
    if ($null -eq $Data -or -not $Data.ContainsKey($rootKey)) {
        return $null
    }

    $current = $Data[$rootKey]
    for ($i = 1; $i -lt $parts.Count; $i++) {
        if ($null -eq $current) { return $null }
        $segment = $parts[$i]
        if ($segment -eq 'Count') {
            if ($current -is [string]) { $current = $current.Length }
            elseif ($current -is [System.Collections.ICollection]) { $current = $current.Count }
            else { $current = @($current).Count }
            continue
        }
        if ($current -is [System.Collections.IDictionary]) {
            if ($current.Contains($segment)) { $current = $current[$segment] } else { return $null }
            continue
        }
        $prop = $current.PSObject.Properties[$segment]
        if ($null -ne $prop) {
            $current = $prop.Value
        }
        else {
            $getMethod = $current.PSObject.Methods['Get']
            $current = if ($null -ne $getMethod) { $current.Get($segment) } else { $null }
        }
    }

    return $current
}

function Test-BladeCondition {
    <#
    .SYNOPSIS
        Safely evaluates a Blade-lite @if condition expression without Invoke-Expression.
    .EXAMPLE
        Test-BladeCondition -Condition '$posts.Count -gt 0' -Data @{ posts = @(1) }
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)]
        [string] $Condition,

        [Parameter(Mandatory = $false)]
        [hashtable] $Data = @{}
    )

    $trimmed = $Condition.Trim()
    if ($trimmed -match '^(.+?)\s+(-eq|-ne|-gt|-lt|-ge|-le)\s+(.+)$') {
        $left = Resolve-TemplateValue -Expression $Matches[1] -Data $Data
        $op = $Matches[2]
        $right = Resolve-TemplateValue -Expression $Matches[3] -Data $Data
        switch ($op) {
            '-eq' { return ($left -eq $right) }
            '-ne' { return ($left -ne $right) }
            '-gt' { return ($left -gt $right) }
            '-lt' { return ($left -lt $right) }
            '-ge' { return ($left -ge $right) }
            '-le' { return ($left -le $right) }
        }
    }

    if ($trimmed.StartsWith('!')) {
        $inner = Resolve-TemplateValue -Expression $trimmed.Substring(1) -Data $Data
        return (-not [bool]$inner)
    }

    $val = Resolve-TemplateValue -Expression $trimmed -Data $Data
    if ($val -is [System.Collections.ICollection]) {
        return ($val.Count -gt 0)
    }
    return [bool]$val
}

function Find-BalancedDirectiveEnd {
    <#
    .SYNOPSIS
        Finds the matching closing directive index for nested @if or @foreach blocks.
    .EXAMPLE
        Find-BalancedDirectiveEnd -Template $html -StartIndex 10 -OpenPattern '@if\s*\(' -CloseTag '@endif' -ElseTag '@else'
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)]
        [string] $Template,

        [Parameter(Mandatory = $true)]
        [int] $StartIndex,

        [Parameter(Mandatory = $true)]
        [string] $OpenPattern,

        [Parameter(Mandatory = $true)]
        [string] $CloseTag,

        [Parameter(Mandatory = $false)]
        [string] $ElseTag = ''
    )

    $pattern = if ([string]::IsNullOrEmpty($ElseTag)) {
        "(?:$OpenPattern|$([regex]::Escape($CloseTag)))"
    }
    else {
        "(?:$OpenPattern|$([regex]::Escape($ElseTag))|$([regex]::Escape($CloseTag)))"
    }

    $depth = 1
    $elseIndex = -1
    $elseLength = 0
    $regexMatches = [regex]::Matches($Template.Substring($StartIndex), $pattern)

    foreach ($m in $regexMatches) {
        $absIndex = $StartIndex + $m.Index
        if ($m.Value -eq $CloseTag) {
            $depth--
            if ($depth -eq 0) {
                return @{
                    EndIndex   = $absIndex
                    EndLength  = $m.Length
                    ElseIndex  = $elseIndex
                    ElseLength = $elseLength
                }
            }
        }
        elseif (-not [string]::IsNullOrEmpty($ElseTag) -and $m.Value -eq $ElseTag -and $depth -eq 1 -and $elseIndex -lt 0) {
            $elseIndex = $absIndex
            $elseLength = $m.Length
        }
        elseif ($m.Value -match "^$OpenPattern") {
            $depth++
        }
    }

    throw "Unclosed Blade-lite directive; expected '$CloseTag'."
}

function Expand-BladeTemplate {
    <#
    .SYNOPSIS
        Renders a Blade-lite template string supporting @foreach, @if/@else, {{ $var }}, and {!! $var !!}.
    .EXAMPLE
        Expand-BladeTemplate -Template '<h1>{{ $title }}</h1>' -Data @{ title = 'Posts' }
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string] $Template,

        [Parameter(Mandatory = $false)]
        [hashtable] $Data = @{}
    )

    $output = $Template

    while ($true) {
        $foreachMatch = [regex]::Match($output, '@foreach\s*\(\s*([^\)]+)\s*\)')
        if (-not $foreachMatch.Success) { break }

        $header = $foreachMatch.Groups[1].Value.Trim()
        $bodyStart = $foreachMatch.Index + $foreachMatch.Length
        $bounds = Find-BalancedDirectiveEnd -Template $output -StartIndex $bodyStart -OpenPattern '@foreach\s*\(' -CloseTag '@endforeach'
        $inner = $output.Substring($bodyStart, $bounds.EndIndex - $bodyStart)

        if ($header -match '^\$([a-zA-Z_][a-zA-Z0-9_]*)\s+in\s+(.+)$') {
            $itemVar = $Matches[1]
            $collectionExpr = $Matches[2]
        }
        elseif ($header -match '^(.+?)\s+as\s+\$([a-zA-Z_][a-zA-Z0-9_]*)$') {
            $collectionExpr = $Matches[1]
            $itemVar = $Matches[2]
        }
        else {
            throw "Invalid @foreach syntax: '$header'"
        }

        $items = Resolve-TemplateValue -Expression $collectionExpr -Data $Data
        $sb = [System.Text.StringBuilder]::new()
        if ($null -ne $items) {
            foreach ($item in @($items)) {
                $scoped = if ($null -eq $Data) { @{} } else { $Data.Clone() }
                $scoped[$itemVar] = $item
                [void]$sb.Append((Expand-BladeTemplate -Template $inner -Data $scoped))
            }
        }

        $afterEnd = $bounds.EndIndex + $bounds.EndLength
        $output = $output.Substring(0, $foreachMatch.Index) + $sb.ToString() + $output.Substring($afterEnd)
    }

    while ($true) {
        $ifMatch = [regex]::Match($output, '@if\s*\(\s*([^\)]+)\s*\)')
        if (-not $ifMatch.Success) { break }

        $conditionExpr = $ifMatch.Groups[1].Value.Trim()
        $bodyStart = $ifMatch.Index + $ifMatch.Length
        $bounds = Find-BalancedDirectiveEnd -Template $output -StartIndex $bodyStart -OpenPattern '@if\s*\(' -CloseTag '@endif' -ElseTag '@else'

        if ($bounds.ElseIndex -ge 0) {
            $trueBlock = $output.Substring($bodyStart, $bounds.ElseIndex - $bodyStart)
            $elseStart = $bounds.ElseIndex + $bounds.ElseLength
            $falseBlock = $output.Substring($elseStart, $bounds.EndIndex - $elseStart)
        }
        else {
            $trueBlock = $output.Substring($bodyStart, $bounds.EndIndex - $bodyStart)
            $falseBlock = ''
        }

        $chosen = if (Test-BladeCondition -Condition $conditionExpr -Data $Data) { $trueBlock } else { $falseBlock }
        $renderedBranch = Expand-BladeTemplate -Template $chosen -Data $Data
        $afterEnd = $bounds.EndIndex + $bounds.EndLength
        $output = $output.Substring(0, $ifMatch.Index) + $renderedBranch + $output.Substring($afterEnd)
    }

    $output = [regex]::Replace($output, '\{\!\!\s*(.+?)\s*\!\!\}', {
        param($m)
        $val = Resolve-TemplateValue -Expression $m.Groups[1].Value -Data $Data
        if ($null -eq $val) { return '' }
        return [string]$val
    })

    $output = [regex]::Replace($output, '\{\{\s*(.+?)\s*\}\}', {
        param($m)
        $val = Resolve-TemplateValue -Expression $m.Groups[1].Value -Data $Data
        if ($null -eq $val) { return '' }
        return [System.Net.WebUtility]::HtmlEncode([string]$val)
    })

    return $output
}

function Invoke-View {
    <#
    .SYNOPSIS
        Loads a .blade.ps1 view file and renders it with the provided data hashtable.
    .EXAMPLE
        Invoke-View -View 'posts.index' -Data @{ title = 'Posts'; posts = @() }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [string] $View,

        [Parameter(Mandatory = $false, Position = 1)]
        [hashtable] $Data = @{}
    )

    $viewFile = Resolve-ViewPath -View $View
    if (-not (Test-Path -Path $viewFile)) {
        throw "View not found: $viewFile"
    }

    $content = Get-Content -Path $viewFile -Raw
    return (Expand-BladeTemplate -Template $content -Data $Data)
}

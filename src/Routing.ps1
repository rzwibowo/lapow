class RouteRegistry {
    static [System.Collections.Generic.List[hashtable]] $Routes = [System.Collections.Generic.List[hashtable]]::new()
    static [hashtable] $Middlewares = @{}
    static [System.Collections.Generic.List[object]] $GlobalMiddleware = [System.Collections.Generic.List[object]]::new()
    static [System.Collections.Generic.Stack[hashtable]] $GroupStack = [System.Collections.Generic.Stack[hashtable]]::new()
}

function Set-ApiToken {
    <#
    .SYNOPSIS
        Sets the expected Bearer / X-Api-Token secret used by the built-in auth middleware.
    .EXAMPLE
        Set-ApiToken -Token 'my-secret-token'
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string] $Token
    )

    if ($PSCmdlet.ShouldProcess('API Token', 'Update')) {
        [LaravelState]::ApiToken = $Token
    }
}

function Register-BuiltinMiddleware {
    <#
    .SYNOPSIS
        Registers the built-in token-auth middleware ('auth') in the route registry.
    .EXAMPLE
        Register-BuiltinMiddleware
    #>
    [CmdletBinding()]
    param()

    Register-Middleware -Name 'auth' -Handler {
        param($Request, $Next)

        $expected = if (-not [string]::IsNullOrWhiteSpace($env:LARAVEL_API_TOKEN)) {
            $env:LARAVEL_API_TOKEN
        }
        else {
            [LaravelState]::ApiToken
        }

        $authHeader = $Request.Header('Authorization')
        $apiTokenHeader = $Request.Header('X-Api-Token')
        $supplied = ''

        if (-not [string]::IsNullOrWhiteSpace($authHeader) -and $authHeader -match '^Bearer\s+(.+)$') {
            $supplied = $Matches[1].Trim()
        }
        elseif (-not [string]::IsNullOrWhiteSpace($apiTokenHeader)) {
            $supplied = $apiTokenHeader.Trim()
        }

        if ([string]::IsNullOrWhiteSpace($supplied) -or $supplied -ne $expected) {
            return (New-JsonResponse -Data ([ordered]@{ message = 'Unauthenticated.' }) -StatusCode 401)
        }

        return (& $Next $Request)
    }
}

function Register-Middleware {
    <#
    .SYNOPSIS
        Registers a named middleware scriptblock accepting ($Request, $Next).
    .EXAMPLE
        Register-Middleware -Name 'custom' -Handler { param($Request, $Next) & $Next $Request }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string] $Name,

        [Parameter(Mandatory = $true)]
        [scriptblock] $Handler
    )

    [RouteRegistry]::Middlewares[$Name] = @{
        Handler           = $Handler
        CreatorRunspaceId = [System.Management.Automation.Runspaces.Runspace]::DefaultRunspace.InstanceId
    }
}

function Add-GlobalMiddleware {
    <#
    .SYNOPSIS
        Appends a named middleware or scriptblock to the global middleware pipeline.
    .EXAMPLE
        Add-GlobalMiddleware -Middleware 'auth'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [object] $Middleware
    )

    if ($Middleware -is [scriptblock]) {
        [RouteRegistry]::GlobalMiddleware.Add(@{
            Handler           = $Middleware
            CreatorRunspaceId = [System.Management.Automation.Runspaces.Runspace]::DefaultRunspace.InstanceId
        })
    }
    else {
        [RouteRegistry]::GlobalMiddleware.Add([string]$Middleware)
    }
}

function Join-RoutePath {
    <#
    .SYNOPSIS
        Normalizes and joins a group prefix and route path into a clean leading-slash URI.
    .EXAMPLE
        Join-RoutePath -Prefix '/api/v1' -Path '/posts'
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $false)]
        [string] $Prefix = '',

        [Parameter(Mandatory = $true)]
        [string] $Path
    )

    $combined = if ([string]::IsNullOrWhiteSpace($Prefix)) {
        $Path
    }
    else {
        $p1 = $Prefix.TrimEnd('/')
        $p2 = $Path.TrimStart('/')
        if ([string]::IsNullOrWhiteSpace($p2)) { $p1 } else { "$p1/$p2" }
    }

    $normalized = '/' + $combined.Trim('/')
    if ($normalized -eq '/') {
        return '/'
    }
    return $normalized
}

function Add-RouteDefinition {
    <#
    .SYNOPSIS
        Registers an HTTP route definition with group prefix and middleware inheritance.
    .EXAMPLE
        Add-RouteDefinition -Method 'GET' -Path '/posts' -Action { Response-Json @() }
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)]
        [string] $Method,

        [Parameter(Mandatory = $true)]
        [string] $Path,

        [Parameter(Mandatory = $true)]
        [object] $Action,

        [Parameter(Mandatory = $false)]
        [string] $Name = '',

        [Parameter(Mandatory = $false)]
        [string[]] $Middleware = @()
    )

    $groupPrefix = ''
    $groupMiddleware = [System.Collections.Generic.List[string]]::new()

    if ([RouteRegistry]::GroupStack.Count -gt 0) {
        $frames = [RouteRegistry]::GroupStack.ToArray()
        [array]::Reverse($frames)
        foreach ($frame in $frames) {
            if (-not [string]::IsNullOrWhiteSpace($frame.Prefix)) {
                $groupPrefix = Join-RoutePath -Prefix $groupPrefix -Path $frame.Prefix
            }
            foreach ($mw in @($frame.Middleware)) {
                if (-not [string]::IsNullOrWhiteSpace($mw)) {
                    $groupMiddleware.Add($mw)
                }
            }
        }
    }

    foreach ($mw in @($Middleware)) {
        if (-not [string]::IsNullOrWhiteSpace($mw)) {
            $groupMiddleware.Add($mw)
        }
    }

    $fullPath = Join-RoutePath -Prefix $groupPrefix -Path $Path
    $paramNames = [System.Collections.Generic.List[string]]::new()
    $regexText = '^' + [regex]::Replace([regex]::Escape($fullPath), '\\\{([a-zA-Z_][a-zA-Z0-9_]*)\}', {
        param($m)
        $paramNames.Add($m.Groups[1].Value)
        return "(?<$($m.Groups[1].Value)>[^/]+)"
    }) + '$'

    $routeEntry = @{
        Method            = $Method.ToUpperInvariant()
        Path              = $fullPath
        Name              = $Name
        Middleware        = @($groupMiddleware.ToArray())
        Action            = $Action
        CreatorRunspaceId = [System.Management.Automation.Runspaces.Runspace]::DefaultRunspace.InstanceId
        Regex             = [regex]::new($regexText, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        ParamNames        = @($paramNames.ToArray())
    }

    [RouteRegistry]::Routes.Add($routeEntry)
    return $routeEntry
}

function Add-GetRoute {
    <#
    .SYNOPSIS
        Registers a GET route.
    .EXAMPLE
        Route-Get '/posts' { param($Request) Response-Json @() } -Name 'posts.index'
    #>
    [CmdletBinding()]
    [Alias('Route-Get')]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [string] $Path,

        [Parameter(Mandatory = $true, Position = 1)]
        [object] $Action,

        [Parameter(Mandatory = $false)]
        [string] $Name = '',

        [Parameter(Mandatory = $false)]
        [string[]] $Middleware = @()
    )

    $null = Add-RouteDefinition -Method 'GET' -Path $Path -Action $Action -Name $Name -Middleware $Middleware
}

function Add-PostRoute {
    <#
    .SYNOPSIS
        Registers a POST route.
    .EXAMPLE
        Route-Post '/posts' { param($Request) Response-Json @{ created = $true } -StatusCode 201 } -Name 'posts.store'
    #>
    [CmdletBinding()]
    [Alias('Route-Post')]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [string] $Path,

        [Parameter(Mandatory = $true, Position = 1)]
        [object] $Action,

        [Parameter(Mandatory = $false)]
        [string] $Name = '',

        [Parameter(Mandatory = $false)]
        [string[]] $Middleware = @()
    )

    $null = Add-RouteDefinition -Method 'POST' -Path $Path -Action $Action -Name $Name -Middleware $Middleware
}

function Add-PutRoute {
    <#
    .SYNOPSIS
        Registers a PUT route.
    .EXAMPLE
        Route-Put '/posts/{id}' { param($Request) Response-Json @{ id = $Request.Params.id } } -Name 'posts.update'
    #>
    [CmdletBinding()]
    [Alias('Route-Put')]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [string] $Path,

        [Parameter(Mandatory = $true, Position = 1)]
        [object] $Action,

        [Parameter(Mandatory = $false)]
        [string] $Name = '',

        [Parameter(Mandatory = $false)]
        [string[]] $Middleware = @()
    )

    $null = Add-RouteDefinition -Method 'PUT' -Path $Path -Action $Action -Name $Name -Middleware $Middleware
}

function Add-DeleteRoute {
    <#
    .SYNOPSIS
        Registers a DELETE route.
    .EXAMPLE
        Route-Delete '/posts/{id}' { param($Request) Response-Json @{ deleted = $true } } -Name 'posts.destroy'
    #>
    [CmdletBinding()]
    [Alias('Route-Delete')]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [string] $Path,

        [Parameter(Mandatory = $true, Position = 1)]
        [object] $Action,

        [Parameter(Mandatory = $false)]
        [string] $Name = '',

        [Parameter(Mandatory = $false)]
        [string[]] $Middleware = @()
    )

    $null = Add-RouteDefinition -Method 'DELETE' -Path $Path -Action $Action -Name $Name -Middleware $Middleware
}

function Add-RouteGroup {
    <#
    .SYNOPSIS
        Groups child routes under a shared URI prefix and/or middleware list.
    .EXAMPLE
        Route-Group -Prefix '/api/admin' -Middleware @('auth') { Route-Get '/status' { Response-Json @{ ok = $true } } }
    #>
    [CmdletBinding()]
    [Alias('Route-Group')]
    param(
        [Parameter(Mandatory = $false)]
        [string] $Prefix = '',

        [Parameter(Mandatory = $false)]
        [string[]] $Middleware = @(),

        [Parameter(Mandatory = $true, Position = 0)]
        [scriptblock] $Routes
    )

    [RouteRegistry]::GroupStack.Push(@{
        Prefix     = $Prefix
        Middleware = @($Middleware)
    })
    try {
        & $Routes
    }
    finally {
        $null = [RouteRegistry]::GroupStack.Pop()
    }
}

function Get-LaravelRoute {
    <#
    .SYNOPSIS
        Returns all registered routes in registration order.
    .EXAMPLE
        Get-LaravelRoute
    #>
    [CmdletBinding()]
    param()

    return [RouteRegistry]::Routes.ToArray()
}

function Get-RouteUrl {
    <#
    .SYNOPSIS
        Generates the URI for a named route by substituting route parameter placeholders.
    .EXAMPLE
        Get-RouteUrl -Name 'posts.show' -Params @{ id = 42 }
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [string] $Name,

        [Parameter(Mandatory = $false)]
        [hashtable] $Params = @{}
    )

    $route = [RouteRegistry]::Routes | Where-Object { $_.Name -eq $Name } | Select-Object -First 1
    if ($null -eq $route) {
        throw "Named route '$Name' is not defined."
    }

    $url = [string]$route.Path
    if ($null -ne $Params) {
        foreach ($key in $Params.Keys) {
            $url = $url.Replace("{$key}", [string]$Params[$key])
        }
    }

    if ($url -match '\{[a-zA-Z_][a-zA-Z0-9_]*\}') {
        throw "Missing required route parameters for route '$Name': $url"
    }

    return $url
}

function Clear-LaravelRoute {
    <#
    .SYNOPSIS
        Clears registered routes, global middleware, and custom middleware while preserving built-in auth middleware.
    .EXAMPLE
        Clear-LaravelRoute
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    if (-not $PSCmdlet.ShouldProcess('RouteRegistry', 'Clear routes and middleware')) {
        return
    }

    [RouteRegistry]::Routes.Clear()
    [RouteRegistry]::GlobalMiddleware.Clear()
    [RouteRegistry]::Middlewares.Clear()
    [RouteRegistry]::GroupStack.Clear()
    Register-BuiltinMiddleware
}

function Invoke-RunspaceAwareScriptBlock {
    <#
    .SYNOPSIS
        Invokes a scriptblock directly in its creator runspace or rebinds it in worker runspaces.
    .EXAMPLE
        Invoke-RunspaceAwareScriptBlock -ScriptBlock { param($r) $r } -CreatorRunspaceId $id -Arguments @($req)
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [scriptblock] $ScriptBlock,

        [Parameter(Mandatory = $true)]
        [guid] $CreatorRunspaceId,

        [Parameter(Mandatory = $false)]
        [object[]] $Arguments = @()
    )

    $currentId = [System.Management.Automation.Runspaces.Runspace]::DefaultRunspace.InstanceId
    $target = if ($currentId -eq $CreatorRunspaceId) {
        $ScriptBlock
    }
    else {
        [scriptblock]::Create($ScriptBlock.ToString())
    }

    return (& $target @Arguments)
}

function Invoke-RouteAction {
    <#
    .SYNOPSIS
        Executes a route action scriptblock or 'Controller@Method' target and normalizes its response.
    .EXAMPLE
        Invoke-RouteAction -Action { param($Request) Response-Json @{ ok = $true } } -CreatorRunspaceId $id -Request $req
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [object] $Action,

        [Parameter(Mandatory = $true)]
        [guid] $CreatorRunspaceId,

        [Parameter(Mandatory = $true)]
        [LaravelRequest] $Request
    )

    $rawResult = $null
    if ($Action -is [scriptblock]) {
        $rawResult = Invoke-RunspaceAwareScriptBlock -ScriptBlock $Action -CreatorRunspaceId $CreatorRunspaceId -Arguments @($Request)
    }
    elseif ($Action -is [string]) {
        if ($Action -match '^([A-Za-z0-9_]+)@([A-Za-z0-9_]+)$') {
            $controllerBase = $Matches[1] -replace 'Controller$', ''
            $methodName = $Matches[2]
            $candidate = "Invoke-$controllerBase$methodName"
            if (Get-Command -Name $candidate -ErrorAction SilentlyContinue) {
                $rawResult = & $candidate -Request $Request
            }
            elseif (Get-Command -Name $methodName -ErrorAction SilentlyContinue) {
                $rawResult = & $methodName -Request $Request
            }
            else {
                throw "Controller action '$Action' ($candidate) was not found."
            }
        }
        elseif (Get-Command -Name $Action -ErrorAction SilentlyContinue) {
            $rawResult = & $Action -Request $Request
        }
        else {
            throw "Route action '$Action' was not found."
        }
    }
    else {
        throw 'Route action must be a scriptblock or controller action string.'
    }

    if ($rawResult -is [LaravelResponse]) {
        return $rawResult
    }
    if ($rawResult -is [string]) {
        return (New-TextResponse -Text $rawResult)
    }
    return (New-JsonResponse -Data $rawResult)
}

function Invoke-RouteRequest {
    <#
    .SYNOPSIS
        Dispatches a LaravelRequest through matched route, global/per-route middleware, and exception handling.
    .EXAMPLE
        Invoke-RouteRequest -Request (New-LaravelRequest -Method 'GET' -Path '/posts')
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [LaravelRequest] $Request,

        [Parameter(Mandatory = $false)]
        [string] $MatchedPathTemplate = ''
    )

    $normalizedPath = Join-RoutePath -Path $Request.Path
    $method = $Request.Method.ToUpperInvariant()

    $matchedRoute = $null
    $pathMatchedDifferentMethod = $false

    foreach ($route in [RouteRegistry]::Routes) {
        if (-not [string]::IsNullOrWhiteSpace($MatchedPathTemplate) -and $route.Path -ne $MatchedPathTemplate) {
            continue
        }

        $match = $route.Regex.Match($normalizedPath)
        if ($match.Success) {
            if ($route.Method -eq $method) {
                $matchedRoute = $route
                foreach ($paramName in $route.ParamNames) {
                    $Request.Params[$paramName] = $match.Groups[$paramName].Value
                }
                break
            }
            $pathMatchedDifferentMethod = $true
        }
    }

    if ($null -eq $matchedRoute) {
        if ($pathMatchedDifferentMethod) {
            return (New-JsonResponse -Data ([ordered]@{ message = 'Method Not Allowed.' }) -StatusCode 405)
        }
        return (New-JsonResponse -Data ([ordered]@{ message = 'Not Found.' }) -StatusCode 404)
    }

    $pipelineEntries = [System.Collections.Generic.List[hashtable]]::new()
    foreach ($gm in [RouteRegistry]::GlobalMiddleware) {
        if ($gm -is [string]) {
            if (-not [RouteRegistry]::Middlewares.ContainsKey($gm)) {
                throw "Middleware '$gm' is not registered."
            }
            $pipelineEntries.Add([RouteRegistry]::Middlewares[$gm])
        }
        elseif ($gm -is [hashtable] -and $gm.ContainsKey('Handler')) {
            $pipelineEntries.Add($gm)
        }
    }
    foreach ($rm in @($matchedRoute.Middleware)) {
        if (-not [RouteRegistry]::Middlewares.ContainsKey($rm)) {
            throw "Middleware '$rm' is not registered."
        }
        $pipelineEntries.Add([RouteRegistry]::Middlewares[$rm])
    }

    $next = {
        param($req)
        return (Invoke-RouteAction -Action $matchedRoute.Action -CreatorRunspaceId $matchedRoute.CreatorRunspaceId -Request $req)
    }.GetNewClosure()

    for ($i = $pipelineEntries.Count - 1; $i -ge 0; $i--) {
        $entry = $pipelineEntries[$i]
        $downstream = $next
        $next = {
            param($req)
            return (Invoke-RunspaceAwareScriptBlock -ScriptBlock $entry.Handler -CreatorRunspaceId $entry.CreatorRunspaceId -Arguments @($req, $downstream))
        }.GetNewClosure()
    }

    try {
        $result = & $next $Request
        if ($result -is [LaravelResponse]) {
            return $result
        }
        return (New-JsonResponse -Data $result)
    }
    catch [ValidationException] {
        return $_.Exception.ToResponse()
    }
}

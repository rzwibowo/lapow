using namespace System.Collections.Concurrent
using namespace System.Net

class LaravelState {
    static [string] $DatabasePath = ''
    static [string] $MigrationStatePath = ''
    static [string] $ViewPath = ''
    static [string] $ApiToken = 'secret-token'
    static [object] $DbLock = [object]::new()
    static [string] $QueueDriver = 'sync'
    static [ConcurrentQueue[object]] $Queue = [ConcurrentQueue[object]]::new()
    static [ConcurrentQueue[object]] $QueueHistory = [ConcurrentQueue[object]]::new()
    static [object] $WorkerPowerShell = $null
    static [object] $WorkerRunspace = $null
    static [object] $WorkerAsyncResult = $null
    static [bool] $WorkerStopRequested = $false
}

class LaravelRequest {
    [string] $Method
    [string] $Path
    [hashtable] $Query
    [object] $Body
    [hashtable] $Json
    [hashtable] $Headers
    [hashtable] $Params

    LaravelRequest() {
        $this.Method = 'GET'
        $this.Path = '/'
        $this.Query = @{}
        $this.Body = @{}
        $this.Json = @{}
        $this.Headers = @{}
        $this.Params = @{}
    }

    LaravelRequest(
        [string] $method,
        [string] $path,
        [hashtable] $query,
        [object] $body,
        [hashtable] $json,
        [hashtable] $headers,
        [hashtable] $params
    ) {
        $this.Method = $method.ToUpperInvariant()
        $this.Path = if ([string]::IsNullOrWhiteSpace($path)) { '/' } else { $path }
        $this.Query = if ($null -eq $query) { @{} } else { $query }
        $this.Body = if ($null -eq $body) { @{} } else { $body }
        $this.Json = if ($null -eq $json) { @{} } else { $json }
        $this.Headers = if ($null -eq $headers) { @{} } else { $headers }
        $this.Params = if ($null -eq $params) { @{} } else { $params }
    }

    [object] Input([string] $key) {
        if ($null -ne $this.Json -and $this.Json.ContainsKey($key)) {
            return $this.Json[$key]
        }
        if ($this.Body -is [System.Collections.IDictionary] -and $this.Body.Contains($key)) {
            return $this.Body[$key]
        }
        if ($null -ne $this.Query -and $this.Query.ContainsKey($key)) {
            return $this.Query[$key]
        }
        return $null
    }

    [string] Header([string] $name) {
        if ($null -eq $this.Headers) {
            return ''
        }
        foreach ($key in $this.Headers.Keys) {
            if ($key.ToString().Equals($name, [System.StringComparison]::OrdinalIgnoreCase)) {
                $val = $this.Headers[$key]
                if ($val -is [System.Collections.IEnumerable] -and -not ($val -is [string])) {
                    return (@($val) -join ', ')
                }
                return [string]$val
            }
        }
        return ''
    }
}

class LaravelResponse {
    [int] $StatusCode
    [hashtable] $Headers
    [object] $Body
    [string] $ContentType
    [string] $RedirectUrl
    [bool] $IsJson

    LaravelResponse() {
        $this.StatusCode = 200
        $this.Headers = @{}
        $this.Body = $null
        $this.ContentType = 'application/json; charset=utf-8'
        $this.RedirectUrl = ''
        $this.IsJson = $false
    }
}

function ConvertTo-PlainValue {
    <#
    .SYNOPSIS
        Converts PSCustomObjects, dictionaries, and Model instances into plain PowerShell hashtables and arrays.
    .EXAMPLE
        ConvertTo-PlainValue -Value $psObject
    #>
    [CmdletBinding()]
    [OutputType([object], [System.Collections.Specialized.OrderedDictionary], [object[]])]
    param(
        [Parameter(Mandatory = $false)]
        [AllowNull()]
        [object] $Value
    )

    if ($null -eq $Value) {
        return $null
    }

    if ($Value -is [string] -or $Value -is [ValueType]) {
        return $Value
    }

    $toHashtableMethod = $Value.PSObject.Methods['ToHashtable']
    if ($null -ne $toHashtableMethod) {
        return $Value.ToHashtable()
    }

    if ($Value -is [System.Collections.IDictionary]) {
        $result = [ordered]@{}
        foreach ($key in $Value.Keys) {
            $result[[string]$key] = ConvertTo-PlainValue -Value $Value[$key]
        }
        return $result
    }

    if ($Value -is [System.Collections.IEnumerable]) {
        $list = [System.Collections.Generic.List[object]]::new()
        foreach ($item in $Value) {
            $list.Add((ConvertTo-PlainValue -Value $item))
        }
        return ,$list.ToArray()
    }

    if ($Value -is [PSCustomObject]) {
        $result = [ordered]@{}
        foreach ($prop in $Value.PSObject.Properties) {
            $result[$prop.Name] = ConvertTo-PlainValue -Value $prop.Value
        }
        return $result
    }

    return $Value
}

function ConvertTo-LaravelJson {
    <#
    .SYNOPSIS
        Serializes data, including Model instances and empty/single-item collections, to JSON.
    .EXAMPLE
        ConvertTo-LaravelJson -Data @{ ok = $true }
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $false)]
        [AllowNull()]
        [object] $Data
    )

    if ($null -eq $Data) {
        return 'null'
    }

    $plain = ConvertTo-PlainValue -Value $Data
    $isArray = ($Data -is [System.Collections.IEnumerable]) -and -not ($Data -is [string]) -and -not ($Data -is [System.Collections.IDictionary])

    if ($isArray) {
        $items = @($plain)
        if ($items.Count -eq 0) {
            return '[]'
        }
        return (ConvertTo-Json -InputObject $items -Depth 10 -AsArray)
    }

    return (ConvertTo-Json -InputObject $plain -Depth 10)
}

function New-LaravelRequest {
    <#
    .SYNOPSIS
        Builds a LaravelRequest from explicit HTTP values or a Pode WebEvent object.
    .EXAMPLE
        New-LaravelRequest -Method 'GET' -Path '/posts'
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([LaravelRequest])]
    param(
        [Parameter(Mandatory = $false)]
        [string] $Method = 'GET',

        [Parameter(Mandatory = $false)]
        [string] $Path = '/',

        [Parameter(Mandatory = $false)]
        [hashtable] $Query = @{},

        [Parameter(Mandatory = $false)]
        [AllowNull()]
        [object] $Body = @{},

        [Parameter(Mandatory = $false)]
        [hashtable] $Json = @{},

        [Parameter(Mandatory = $false)]
        [hashtable] $Headers = @{},

        [Parameter(Mandatory = $false)]
        [hashtable] $Params = @{},

        [Parameter(Mandatory = $false)]
        [object] $WebEvent
    )

    if (-not $PSCmdlet.ShouldProcess("$Method $Path", 'Create LaravelRequest')) {
        return $null
    }

    if ($null -ne $WebEvent) {
        $reqMethod = if ($null -ne $WebEvent.Method) { [string]$WebEvent.Method } else { 'GET' }
        $reqPath = if ($null -ne $WebEvent.Path) { [string]$WebEvent.Path } else { '/' }

        $reqQuery = @{}
        if ($null -ne $WebEvent.Query) {
            foreach ($k in $WebEvent.Query.Keys) {
                $reqQuery[[string]$k] = $WebEvent.Query[$k]
            }
        }

        $reqParams = @{}
        if ($null -ne $WebEvent.Parameters) {
            foreach ($k in $WebEvent.Parameters.Keys) {
                $reqParams[[string]$k] = $WebEvent.Parameters[$k]
            }
        }

        $reqHeaders = @{}
        if ($null -ne $WebEvent.Request -and $null -ne $WebEvent.Request.Headers) {
            foreach ($k in $WebEvent.Request.Headers.Keys) {
                $reqHeaders[[string]$k] = $WebEvent.Request.Headers[$k]
            }
        }

        $rawData = $WebEvent.Data
        $reqBody = @{}
        $reqJson = @{}

        if ($rawData -is [string] -and -not [string]::IsNullOrWhiteSpace($rawData)) {
            $trimmed = $rawData.Trim()
            if ($trimmed.StartsWith('{') -or $trimmed.StartsWith('[')) {
                try {
                    $parsed = ConvertFrom-Json -InputObject $trimmed -AsHashtable -Depth 10
                    if ($parsed -is [hashtable]) {
                        $reqJson = $parsed
                        $reqBody = $parsed
                    }
                }
                catch {
                    $reqBody = $rawData
                }
            }
            else {
                $reqBody = $rawData
            }
        }
        elseif ($null -ne $rawData) {
            $converted = ConvertTo-PlainValue -Value $rawData
            if ($converted -is [System.Collections.IDictionary]) {
                $ht = @{}
                foreach ($k in $converted.Keys) {
                    $ht[[string]$k] = $converted[$k]
                }
                $reqBody = $ht
                $reqJson = $ht
            }
            else {
                $reqBody = $converted
            }
        }

        return [LaravelRequest]::new($reqMethod, $reqPath, $reqQuery, $reqBody, $reqJson, $reqHeaders, $reqParams)
    }

    $normalizedJson = if ($null -eq $Json) { @{} } else { $Json }
    if ($normalizedJson.Count -eq 0 -and $Body -is [string] -and -not [string]::IsNullOrWhiteSpace($Body)) {
        $trimmedBody = $Body.Trim()
        if ($trimmedBody.StartsWith('{')) {
            try {
                $parsedBody = ConvertFrom-Json -InputObject $trimmedBody -AsHashtable -Depth 10
                if ($parsedBody -is [hashtable]) {
                    $normalizedJson = $parsedBody
                }
            }
            catch {
                $normalizedJson = @{}
            }
        }
    }
    elseif ($normalizedJson.Count -eq 0 -and $Body -is [System.Collections.IDictionary]) {
        $htBody = @{}
        foreach ($k in $Body.Keys) {
            $htBody[[string]$k] = $Body[$k]
        }
        $normalizedJson = $htBody
    }

    return [LaravelRequest]::new($Method, $Path, $Query, $Body, $normalizedJson, $Headers, $Params)
}

function New-JsonResponse {
    <#
    .SYNOPSIS
        Creates a JSON LaravelResponse with status code and optional headers.
    .EXAMPLE
        Response-Json @{ message = 'ok' } -StatusCode 200
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    [Alias('Response-Json')]
    param(
        [Parameter(Mandatory = $false, Position = 0)]
        [AllowNull()]
        [object] $Data,

        [Parameter(Mandatory = $false, Position = 1)]
        [int] $StatusCode = 200,

        [Parameter(Mandatory = $false)]
        [hashtable] $Headers = @{}
    )

    if (-not $PSCmdlet.ShouldProcess("HTTP $StatusCode JSON response", 'Create')) {
        return $null
    }

    $response = [LaravelResponse]::new()
    $response.StatusCode = $StatusCode
    $response.Headers = if ($null -eq $Headers) { @{} } else { $Headers }
    $response.Body = $Data
    $response.ContentType = 'application/json; charset=utf-8'
    $response.IsJson = $true
    return $response
}

function New-ViewResponse {
    <#
    .SYNOPSIS
        Renders a Blade-lite view template and returns an HTML LaravelResponse.
    .EXAMPLE
        Response-View 'posts.index' -Data @{ title = 'Posts'; posts = @() }
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    [Alias('Response-View')]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [string] $View,

        [Parameter(Mandatory = $false, Position = 1)]
        [hashtable] $Data = @{},

        [Parameter(Mandatory = $false)]
        [int] $StatusCode = 200,

        [Parameter(Mandatory = $false)]
        [hashtable] $Headers = @{}
    )

    if (-not $PSCmdlet.ShouldProcess("View '$View'", 'Render')) {
        return $null
    }

    $html = Invoke-View -View $View -Data $Data
    $response = [LaravelResponse]::new()
    $response.StatusCode = $StatusCode
    $response.Headers = if ($null -eq $Headers) { @{} } else { $Headers }
    $response.Body = $html
    $response.ContentType = 'text/html; charset=utf-8'
    $response.IsJson = $false
    return $response
}

function New-RedirectResponse {
    <#
    .SYNOPSIS
        Creates an HTTP redirect LaravelResponse to the target URL.
    .EXAMPLE
        Response-Redirect '/posts'
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    [Alias('Response-Redirect')]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [string] $Url,

        [Parameter(Mandatory = $false)]
        [int] $StatusCode = 302,

        [Parameter(Mandatory = $false)]
        [hashtable] $Headers = @{}
    )

    if (-not $PSCmdlet.ShouldProcess("Redirect to '$Url'", 'Create')) {
        return $null
    }

    $mergedHeaders = if ($null -eq $Headers) { @{} } else { $Headers.Clone() }
    $mergedHeaders['Location'] = $Url

    $response = [LaravelResponse]::new()
    $response.StatusCode = $StatusCode
    $response.Headers = $mergedHeaders
    $response.Body = ''
    $response.ContentType = 'text/plain; charset=utf-8'
    $response.RedirectUrl = $Url
    $response.IsJson = $false
    return $response
}

function New-TextResponse {
    <#
    .SYNOPSIS
        Creates a plain-text or custom content-type LaravelResponse.
    .EXAMPLE
        Response-Text 'pong'
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    [Alias('Response-Text')]
    param(
        [Parameter(Mandatory = $false, Position = 0)]
        [AllowEmptyString()]
        [string] $Text = '',

        [Parameter(Mandatory = $false)]
        [int] $StatusCode = 200,

        [Parameter(Mandatory = $false)]
        [string] $ContentType = 'text/plain; charset=utf-8',

        [Parameter(Mandatory = $false)]
        [hashtable] $Headers = @{}
    )

    if (-not $PSCmdlet.ShouldProcess("HTTP $StatusCode text response", 'Create')) {
        return $null
    }

    $response = [LaravelResponse]::new()
    $response.StatusCode = $StatusCode
    $response.Headers = if ($null -eq $Headers) { @{} } else { $Headers }
    $response.Body = $Text
    $response.ContentType = $ContentType
    $response.IsJson = $false
    return $response
}

function ConvertTo-PodeRoutePath {
    <#
    .SYNOPSIS
        Converts Laravel route parameter syntax {id} to Pode :id parameter syntax.
    .EXAMPLE
        ConvertTo-PodeRoutePath -Path '/posts/{id}'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string] $Path
    )

    return ([regex]::Replace($Path, '\{([a-zA-Z_][a-zA-Z0-9_]*)\}', ':$1'))
}

function Write-PodeLaravelResponse {
    <#
    .SYNOPSIS
        Writes a LaravelResponse instance out through Pode response cmdlets.
    .EXAMPLE
        Write-PodeLaravelResponse -Response $response
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [LaravelResponse] $Response
    )

    foreach ($headerName in $Response.Headers.Keys) {
        Set-PodeHeader -Name ([string]$headerName) -Value ([string]$Response.Headers[$headerName])
    }

    if (-not [string]::IsNullOrWhiteSpace($Response.RedirectUrl)) {
        Set-PodeHeader -Name 'Location' -Value $Response.RedirectUrl
        Set-PodeResponseStatus -Code $Response.StatusCode
        return
    }

    if ($Response.StatusCode -eq 204) {
        Set-PodeResponseStatus -Code 204
        return
    }

    if ($Response.IsJson) {
        $jsonText = ConvertTo-LaravelJson -Data $Response.Body
        Write-PodeTextResponse -Value $jsonText -ContentType 'application/json; charset=utf-8' -StatusCode $Response.StatusCode
        return
    }

    if ($Response.ContentType -like 'text/html*') {
        Write-PodeHtmlResponse -Value ([string]$Response.Body) -StatusCode $Response.StatusCode
        return
    }

    Write-PodeTextResponse -Value ([string]$Response.Body) -ContentType $Response.ContentType -StatusCode $Response.StatusCode
}

function Start-LaravelServer {
    <#
    .SYNOPSIS
        Starts the Pode HTTP server hosting the configured Laravel PowerShell application.
    .EXAMPLE
        Start-LaravelServer -AppPath './example-app' -Port 8080
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string] $AppPath,

        [Parameter(Mandatory = $false)]
        [int] $Port = 8080,

        [Parameter(Mandatory = $false)]
        [string] $Address = '127.0.0.1'
    )

    if (-not $PSCmdlet.ShouldProcess("$Address`:$Port", 'Start Laravel PowerShell server')) {
        return
    }

    Import-Module Pode -ErrorAction Stop

    $resolvedAppPath = (Resolve-Path -Path $AppPath).Path
    $moduleRoot = Split-Path -Path $PSScriptRoot -Parent
    $manifestPath = Join-Path -Path $PSScriptRoot -ChildPath 'LaravelPowerShell.psd1'
    if (-not (Test-Path -Path $manifestPath)) {
        $manifestPath = Join-Path -Path $moduleRoot -ChildPath 'src' | Join-Path -ChildPath 'LaravelPowerShell.psd1'
    }

    Initialize-LaravelApp -AppPath $resolvedAppPath
    $registeredRoutes = @(Get-LaravelRoute)

    [System.AppDomain]::CurrentDomain.SetData('LaravelPowerShell.ServerConfig', @{
        Address      = $Address
        Port         = $Port
        AppPath      = $resolvedAppPath
        ManifestPath = $manifestPath
        Routes       = $registeredRoutes
    })

    Start-PodeServer -Threads 2 -DisableConsoleInput -ScriptBlock {
        $cfg = [System.AppDomain]::CurrentDomain.GetData('LaravelPowerShell.ServerConfig')
        Add-PodeEndpoint -Address $cfg.Address -Port $cfg.Port -Protocol Http

        foreach ($route in $cfg.Routes) {
            $podePath = ConvertTo-PodeRoutePath -Path $route.Path
            $podeMethod = $route.Method.ToLowerInvariant()

            Add-PodeRoute -Method $podeMethod -Path $podePath -ArgumentList @($route.Method, $route.Path, $cfg.AppPath, $cfg.ManifestPath) -ScriptBlock {
                param($RouteMethod, $RoutePath, $LaravelAppPath, $LaravelManifestPath)

                if (-not $script:LaravelWorkerInitialized) {
                    Import-Module -Name $LaravelManifestPath -DisableNameChecking -ErrorAction Stop
                    Initialize-LaravelApp -AppPath $LaravelAppPath
                    $script:LaravelWorkerInitialized = $true
                }

                try {
                    $req = New-LaravelRequest -WebEvent $WebEvent
                    $req.Method = $RouteMethod
                    $req.Path = $WebEvent.Path
                    $resp = Invoke-RouteRequest -Request $req -MatchedPathTemplate $RoutePath
                    Write-PodeLaravelResponse -Response $resp
                }
                catch [ValidationException] {
                    $errResp = $_.Exception.ToResponse()
                    Write-PodeLaravelResponse -Response $errResp
                }
                catch {
                    $errPayload = New-JsonResponse -Data ([ordered]@{
                        message = $_.Exception.Message
                    }) -StatusCode 500
                    Write-PodeLaravelResponse -Response $errPayload
                }
            }
        }
    }
}

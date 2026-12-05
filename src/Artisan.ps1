function Register-ModelTypeAccelerator {
    <#
    .SYNOPSIS
        Registers all loaded Model subclasses in PowerShell TypeAccelerators for cross-runspace visibility.
    .EXAMPLE
        Register-ModelTypeAccelerator
    #>
    [CmdletBinding()]
    param()

    $accelerators = [psobject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
    $existing = $accelerators::Get

    foreach ($asm in [System.AppDomain]::CurrentDomain.GetAssemblies()) {
        try {
            $types = $asm.GetTypes()
        }
        catch [System.Reflection.ReflectionTypeLoadException] {
            $types = $_.Exception.Types | Where-Object { $null -ne $_ }
        }
        foreach ($type in $types) {
            if ($type.IsClass -and -not $type.IsAbstract -and $type.IsSubclassOf([Model])) {
                if ($existing.ContainsKey($type.Name)) {
                    $null = $accelerators::Remove($type.Name)
                }
                $accelerators::Add($type.Name, $type)
            }
        }
    }
}

function Initialize-LaravelApp {
    <#
    .SYNOPSIS
        Loads an application's database path, views, models, controllers, and routes.
    .EXAMPLE
        Initialize-LaravelApp -AppPath './example-app'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string] $AppPath
    )

    $resolved = (Resolve-Path -Path $AppPath).Path
    Clear-LaravelRoute

    Set-DatabasePath -Path (Join-Path -Path $resolved -ChildPath 'database.json')
    Set-MigrationStatePath -Path (Join-Path -Path $resolved -ChildPath 'migrations.json')
    Set-ViewPath -Path (Join-Path -Path $resolved -ChildPath 'views')

    $modelsDir = Join-Path -Path $resolved -ChildPath 'Models'
    if (Test-Path -Path $modelsDir) {
        foreach ($file in (Get-ChildItem -Path $modelsDir -Filter '*.ps1' | Sort-Object Name)) {
            . $file.FullName
        }
        Register-ModelTypeAccelerator
    }

    $controllersDir = Join-Path -Path $resolved -ChildPath 'Controllers'
    if (Test-Path -Path $controllersDir) {
        foreach ($file in (Get-ChildItem -Path $controllersDir -Filter '*.ps1' | Sort-Object Name)) {
            . $file.FullName
            $tokens = $null
            $parseErrors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$parseErrors)
            $fnAsts = $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false)
            foreach ($fnAst in $fnAsts) {
                $fnItem = Get-Item -Path "Function:\$($fnAst.Name)" -ErrorAction SilentlyContinue
                if ($null -ne $fnItem) {
                    Set-Item -Path "Function:\script:$($fnAst.Name)" -Value $fnItem.ScriptBlock
                }
            }
        }
    }

    $routesFile = Join-Path -Path $resolved -ChildPath 'routes.ps1'
    if (Test-Path -Path $routesFile) {
        . $routesFile
    }
}

function Format-RouteTable {
    <#
    .SYNOPSIS
        Formats registered Laravel PowerShell routes as a displayable table of objects.
    .EXAMPLE
        Format-RouteTable
    #>
    [CmdletBinding()]
    param()

    $routes = @(Get-LaravelRoute)
    $rows = foreach ($route in $routes) {
        $actionLabel = if ($route.Action -is [string]) {
            $route.Action
        }
        else {
            'Closure'
        }
        $mwLabel = if ($null -ne $route.Middleware -and $route.Middleware.Count -gt 0) {
            $route.Middleware -join ', '
        }
        else {
            '-'
        }
        [PSCustomObject]@{
            Method     = $route.Method
            URI        = $route.Path
            Name       = if ([string]::IsNullOrWhiteSpace($route.Name)) { '-' } else { $route.Name }
            Middleware = $mwLabel
            Action     = $actionLabel
        }
    }

    return ($rows | Format-Table -AutoSize | Out-String)
}

function New-ControllerScaffold {
    <#
    .SYNOPSIS
        Generates a new controller stub file in the application's Controllers directory.
    .EXAMPLE
        New-ControllerScaffold -Name 'CommentController' -AppPath './example-app'
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string] $Name,

        [Parameter(Mandatory = $true)]
        [string] $AppPath
    )

    $controllerName = if ($Name.EndsWith('Controller')) { $Name } else { "${Name}Controller" }
    $prefix = $controllerName -replace 'Controller$', ''
    $controllersDir = Join-Path -Path $AppPath -ChildPath 'Controllers'
    $targetPath = Join-Path -Path $controllersDir -ChildPath "$controllerName.ps1"

    if (-not $PSCmdlet.ShouldProcess($targetPath, 'Create controller scaffold')) {
        return $null
    }

    if (-not (Test-Path -Path $controllersDir)) {
        New-Item -Path $controllersDir -ItemType Directory -Force | Out-Null
    }
    if (Test-Path -Path $targetPath) {
        throw "Controller already exists: $targetPath"
    }

    $content = @"
function Invoke-${prefix}Index {
    param([LaravelRequest] `$Request)
    return (Response-Json @())
}

function Invoke-${prefix}Show {
    param([LaravelRequest] `$Request)
    return (Response-Json @{ id = `$Request.Params.id })
}

function Invoke-${prefix}Store {
    param([LaravelRequest] `$Request)
    return (Response-Json @{ created = `$true } -StatusCode 201)
}

function Invoke-${prefix}Update {
    param([LaravelRequest] `$Request)
    return (Response-Json @{ updated = `$true; id = `$Request.Params.id })
}

function Invoke-${prefix}Destroy {
    param([LaravelRequest] `$Request)
    return (Response-Json @{ deleted = `$true; id = `$Request.Params.id })
}
"@

    Set-Content -Path $targetPath -Value $content -Encoding utf8
    return $targetPath
}

function New-ModelScaffold {
    <#
    .SYNOPSIS
        Generates a new Eloquent-lite Model subclass in the application's Models directory.
    .EXAMPLE
        New-ModelScaffold -Name 'Comment' -AppPath './example-app'
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string] $Name,

        [Parameter(Mandatory = $true)]
        [string] $AppPath
    )

    $className = $Name.Substring(0, 1).ToUpperInvariant() + $Name.Substring(1)
    $tableName = $className.ToLowerInvariant()
    if (-not $tableName.EndsWith('s')) {
        $tableName = "${tableName}s"
    }

    $modelsDir = Join-Path -Path $AppPath -ChildPath 'Models'
    $targetPath = Join-Path -Path $modelsDir -ChildPath "$className.ps1"

    if (-not $PSCmdlet.ShouldProcess($targetPath, 'Create model scaffold')) {
        return $null
    }

    if (-not (Test-Path -Path $modelsDir)) {
        New-Item -Path $modelsDir -ItemType Directory -Force | Out-Null
    }
    if (Test-Path -Path $targetPath) {
        throw "Model already exists: $targetPath"
    }

    $content = @"
class $className : Model {
    static [string] `$Table = '$tableName'
    static [string[]] `$Fillable = @()

    $className() : base() {}
    $className([hashtable] `$attributes) : base(`$attributes) {}

    static [object[]] All() {
        return [Model]::AllFor([$className])
    }

    static [object] Find([int] `$id) {
        return [Model]::FindFor([$className], `$id)
    }

    static [object] Create([hashtable] `$attributes) {
        return [Model]::CreateFor([$className], `$attributes)
    }

    static [object[]] Where([string] `$column, [object] `$value) {
        return [Model]::WhereFor([$className], `$column, '=', `$value)
    }

    static [object[]] Where([string] `$column, [string] `$operator, [object] `$value) {
        return [Model]::WhereFor([$className], `$column, `$operator, `$value)
    }
}
"@

    Set-Content -Path $targetPath -Value $content -Encoding utf8
    return $targetPath
}

function Invoke-Artisan {
    <#
    .SYNOPSIS
        Executes Laravel PowerShell Artisan CLI commands (serve, route:list, migrate, migrate:rollback, make:model, make:controller).
    .EXAMPLE
        Invoke-Artisan -Command 'route:list' -AppPath './example-app'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false, Position = 0)]
        [string] $Command = 'list',

        [Parameter(Mandatory = $false)]
        [string[]] $Arguments = @(),

        [Parameter(Mandatory = $false)]
        [string] $AppPath = '',

        [Parameter(Mandatory = $false)]
        [int] $Port = 8080
    )

    $resolvedApp = if ([string]::IsNullOrWhiteSpace($AppPath)) {
        $repoRoot = Split-Path -Path $PSScriptRoot -Parent
        Join-Path -Path $repoRoot -ChildPath 'example-app'
    }
    else {
        $AppPath
    }

    switch ($Command.ToLowerInvariant()) {
        'serve' {
            Write-Output "Laravel PowerShell development server starting on http://localhost:$Port (Pode engine)..."
            Start-LaravelServer -AppPath $resolvedApp -Port $Port -Address '127.0.0.1'
        }
        'route:list' {
            Initialize-LaravelApp -AppPath $resolvedApp
            $table = Format-RouteTable
            Write-Output $table
        }
        'migrate' {
            Set-DatabasePath -Path (Join-Path -Path $resolvedApp -ChildPath 'database.json')
            Set-MigrationStatePath -Path (Join-Path -Path $resolvedApp -ChildPath 'migrations.json')
            $migrationsDir = Join-Path -Path $resolvedApp -ChildPath 'migrations'
            $ran = @(Invoke-Migration -MigrationsPath $migrationsDir)
            if ($ran.Count -eq 0) {
                Write-Output 'Nothing to migrate.'
            }
            else {
                foreach ($name in $ran) {
                    Write-Output "Migrated: $name"
                }
            }
        }
        'migrate:rollback' {
            Set-DatabasePath -Path (Join-Path -Path $resolvedApp -ChildPath 'database.json')
            Set-MigrationStatePath -Path (Join-Path -Path $resolvedApp -ChildPath 'migrations.json')
            $migrationsDir = Join-Path -Path $resolvedApp -ChildPath 'migrations'
            $rolledBack = @(Undo-Migration -MigrationsPath $migrationsDir)
            if ($rolledBack.Count -eq 0) {
                Write-Output 'Nothing to rollback.'
            }
            else {
                foreach ($name in $rolledBack) {
                    Write-Output "Rolled back: $name"
                }
            }
        }
        'make:controller' {
            $name = if ($Arguments.Count -gt 0) { $Arguments[0] } else { throw 'Usage: artisan.ps1 make:controller <Name>' }
            $created = New-ControllerScaffold -Name $name -AppPath $resolvedApp
            Write-Output "Controller created successfully: $created"
        }
        'make:model' {
            $name = if ($Arguments.Count -gt 0) { $Arguments[0] } else { throw 'Usage: artisan.ps1 make:model <Name>' }
            $created = New-ModelScaffold -Name $name -AppPath $resolvedApp
            Write-Output "Model created successfully: $created"
        }
        default {
            $helpLines = @(
                'Laravel PowerShell Artisan (Phase 1 MVP)',
                '',
                'Usage:',
                '  ./artisan.ps1 <command> [arguments]',
                '',
                'Available commands:',
                '  serve              Start the Pode-backed HTTP development server (default port 8080)',
                '  route:list         List all registered routes',
                '  migrate            Run all pending database migrations',
                '  migrate:rollback   Rollback the last database migration batch',
                '  make:controller    Create a new controller file',
                '  make:model         Create a new Eloquent-lite model class',
                '  list               Display this command list'
            )
            Write-Output ($helpLines -join [Environment]::NewLine)
        }
    }
}

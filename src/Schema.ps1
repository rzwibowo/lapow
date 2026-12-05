$script:SchemaColumns = $null

function Set-MigrationStatePath {
    <#
    .SYNOPSIS
        Sets the file path used to persist applied migration batches.
    .EXAMPLE
        Set-MigrationStatePath -Path './example-app/migrations.json'
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string] $Path
    )

    if ($PSCmdlet.ShouldProcess($Path, 'Set migration state path')) {
        [LaravelState]::MigrationStatePath = $Path
    }
}

function Get-MigrationStatePath {
    <#
    .SYNOPSIS
        Gets the active file path used to persist migration batches.
    .EXAMPLE
        Get-MigrationStatePath
    #>
    [CmdletBinding()]
    param()

    if ([string]::IsNullOrWhiteSpace([LaravelState]::MigrationStatePath)) {
        $dbDir = Split-Path -Path (Get-DatabasePath) -Parent
        if ([string]::IsNullOrWhiteSpace($dbDir)) {
            $dbDir = (Get-Location).Path
        }
        return (Join-Path -Path $dbDir -ChildPath 'migrations.json')
    }
    return [LaravelState]::MigrationStatePath
}

function Read-MigrationState {
    <#
    .SYNOPSIS
        Reads the migration batch state from migrations.json.
    .EXAMPLE
        Read-MigrationState
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    $path = Get-MigrationStatePath
    if (-not (Test-Path -Path $path)) {
        return @{
            batch   = 0
            applied = @()
        }
    }

    $raw = Get-Content -Path $path -Raw
    if ([string]::IsNullOrWhiteSpace($raw)) {
        return @{
            batch   = 0
            applied = @()
        }
    }

    $parsed = ConvertFrom-Json -InputObject $raw -AsHashtable -Depth 8
    if ($null -eq $parsed -or -not ($parsed -is [hashtable])) {
        return @{
            batch   = 0
            applied = @()
        }
    }

    if (-not $parsed.ContainsKey('batch') -or $null -eq $parsed['batch']) {
        $parsed['batch'] = 0
    }
    if (-not $parsed.ContainsKey('applied') -or $null -eq $parsed['applied']) {
        $parsed['applied'] = @()
    }
    return $parsed
}

function Write-MigrationState {
    <#
    .SYNOPSIS
        Writes the migration batch state to migrations.json.
    .EXAMPLE
        Write-MigrationState -State @{ batch = 1; applied = @() }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable] $State
    )

    $path = Get-MigrationStatePath
    $parent = Split-Path -Path $path -Parent
    if (-not [string]::IsNullOrWhiteSpace($parent) -and -not (Test-Path -Path $parent)) {
        New-Item -Path $parent -ItemType Directory -Force | Out-Null
    }

    $json = ConvertTo-Json -InputObject $State -Depth 8
    Set-Content -Path $path -Value $json -Encoding utf8
}

function Add-Column {
    <#
    .SYNOPSIS
        Adds a column definition inside a New-Table schema block.
    .EXAMPLE
        Add-Column -Name 'title' -Type 'string'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [string] $Name,

        [Parameter(Mandatory = $false, Position = 1)]
        [string] $Type = 'string',

        [Parameter(Mandatory = $false)]
        [switch] $Nullable
    )

    if ($null -eq $script:SchemaColumns) {
        throw 'Add-Column must be called inside a New-Table definition block.'
    }

    $script:SchemaColumns.Add([ordered]@{
        name     = $Name
        type     = $Type
        nullable = [bool]$Nullable
    })
}

function Add-TimestampColumn {
    <#
    .SYNOPSIS
        Adds created_at and updated_at timestamp columns inside a New-Table block.
    .EXAMPLE
        Add-Timestamps
    #>
    [CmdletBinding()]
    [Alias('Add-Timestamps')]
    param()

    Add-Column -Name 'created_at' -Type 'datetime' -Nullable
    Add-Column -Name 'updated_at' -Type 'datetime' -Nullable
}

function New-Table {
    <#
    .SYNOPSIS
        Creates a table definition in the JSON database store using the Schema DSL.
    .EXAMPLE
        New-Table 'posts' { Add-Column 'id' 'increments'; Add-Column 'title' 'string'; Add-Timestamps }
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [string] $Name,

        [Parameter(Mandatory = $false, Position = 1)]
        [scriptblock] $Definition
    )

    if (-not $PSCmdlet.ShouldProcess($Name, 'Create table in JSON database')) {
        return
    }

    $script:SchemaColumns = [System.Collections.Generic.List[object]]::new()
    try {
        if ($null -ne $Definition) {
            & $Definition
        }
        $columns = @($script:SchemaColumns.ToArray())
    }
    finally {
        $script:SchemaColumns = $null
    }

    [System.Threading.Monitor]::Enter([LaravelState]::DbLock)
    try {
        $db = Read-JsonDatabase
        $db['tables'][$Name] = [ordered]@{
            columns        = $columns
            auto_increment = 1
            rows           = @()
        }
        Write-JsonDatabase -Database $db
    }
    finally {
        [System.Threading.Monitor]::Exit([LaravelState]::DbLock)
    }
}

function Remove-Table {
    <#
    .SYNOPSIS
        Drops a table from the JSON database store.
    .EXAMPLE
        Remove-Table -Name 'posts'
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [string] $Name
    )

    if (-not $PSCmdlet.ShouldProcess($Name, 'Remove table from JSON database')) {
        return
    }

    [System.Threading.Monitor]::Enter([LaravelState]::DbLock)
    try {
        $db = Read-JsonDatabase
        if ($db['tables'].ContainsKey($Name)) {
            $db['tables'].Remove($Name)
            Write-JsonDatabase -Database $db
        }
    }
    finally {
        [System.Threading.Monitor]::Exit([LaravelState]::DbLock)
    }
}

function Test-TableExist {
    <#
    .SYNOPSIS
        Returns $true if the specified table exists in the JSON database store.
    .EXAMPLE
        Test-TableExist -Name 'posts'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [string] $Name
    )

    $db = Read-JsonDatabase
    return $db['tables'].ContainsKey($Name)
}

function Invoke-Migration {
    <#
    .SYNOPSIS
        Runs all pending migration files in the migrations directory and records the batch.
    .EXAMPLE
        Invoke-Migration -MigrationsPath './example-app/migrations'
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $true)]
        [string] $MigrationsPath
    )

    if (-not (Test-Path -Path $MigrationsPath)) {
        return [string[]]@()
    }

    $state = Read-MigrationState
    $appliedNames = @($state['applied'] | ForEach-Object { [string]$_['name'] })
    $files = Get-ChildItem -Path $MigrationsPath -Filter '*.ps1' | Sort-Object Name

    $pending = @($files | Where-Object { $_.BaseName -notin $appliedNames })
    if ($pending.Count -eq 0) {
        return [string[]]@()
    }

    $nextBatch = ([int]$state['batch']) + 1
    $appliedList = [System.Collections.Generic.List[object]]::new()
    foreach ($item in @($state['applied'])) {
        $appliedList.Add($item)
    }

    $ran = [System.Collections.Generic.List[string]]::new()
    foreach ($file in $pending) {
        $migration = & $file.FullName
        if ($null -eq $migration -or -not ($migration -is [System.Collections.IDictionary]) -or -not $migration.Contains('Up')) {
            throw "Migration '$($file.Name)' must return a hashtable containing an 'Up' scriptblock."
        }
        & $migration['Up']
        $appliedList.Add([ordered]@{
            name       = $file.BaseName
            batch      = $nextBatch
            applied_at = [DateTimeOffset]::UtcNow.ToString('o')
        })
        $ran.Add($file.BaseName)
    }

    $state['batch'] = $nextBatch
    $state['applied'] = @($appliedList.ToArray())
    Write-MigrationState -State $state

    return ([string[]]$ran.ToArray())
}

function Undo-Migration {
    <#
    .SYNOPSIS
        Rolls back the most recent migration batch in reverse order.
    .EXAMPLE
        Undo-Migration -MigrationsPath './example-app/migrations'
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $true)]
        [string] $MigrationsPath
    )

    $state = Read-MigrationState
    $applied = @($state['applied'])
    if ($applied.Count -eq 0) {
        return [string[]]@()
    }

    $targetBatch = ($applied | ForEach-Object { [int]$_['batch'] } | Measure-Object -Maximum).Maximum
    $toRollback = @($applied | Where-Object { [int]$_['batch'] -eq $targetBatch })
    [array]::Reverse($toRollback)

    $rolledBack = [System.Collections.Generic.List[string]]::new()
    foreach ($entry in $toRollback) {
        $name = [string]$entry['name']
        $filePath = Join-Path -Path $MigrationsPath -ChildPath "$name.ps1"
        if (Test-Path -Path $filePath) {
            $migration = & $filePath
            if ($null -ne $migration -and $migration.Contains('Down') -and $null -ne $migration['Down']) {
                & $migration['Down']
            }
        }
        $rolledBack.Add($name)
    }

    $remaining = @($applied | Where-Object { [int]$_['batch'] -ne $targetBatch })
    $newBatch = if ($remaining.Count -gt 0) {
        ($remaining | ForEach-Object { [int]$_['batch'] } | Measure-Object -Maximum).Maximum
    }
    else {
        0
    }

    Write-MigrationState -State @{
        batch   = $newBatch
        applied = $remaining
    }

    return ([string[]]$rolledBack.ToArray())
}

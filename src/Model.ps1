function Set-DatabasePath {
    <#
    .SYNOPSIS
        Sets the JSON database file path used by Model and Schema operations.
    .EXAMPLE
        Set-DatabasePath -Path './example-app/database.json'
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string] $Path
    )

    if ($PSCmdlet.ShouldProcess($Path, 'Set JSON database path')) {
        [LaravelState]::DatabasePath = $Path
    }
}

function Get-DatabasePath {
    <#
    .SYNOPSIS
        Gets the active JSON database file path.
    .EXAMPLE
        Get-DatabasePath
    #>
    [CmdletBinding()]
    param()

    if ([string]::IsNullOrWhiteSpace([LaravelState]::DatabasePath)) {
        return (Join-Path -Path (Get-Location).Path -ChildPath 'database.json')
    }
    return [LaravelState]::DatabasePath
}

function Read-JsonDatabase {
    <#
    .SYNOPSIS
        Reads and parses the JSON database file safely under the shared database lock.
    .EXAMPLE
        Read-JsonDatabase
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    $path = Get-DatabasePath
    $dbLock = ('LaravelState' -as [type])::DbLock
    [System.Threading.Monitor]::Enter($dbLock)
    try {
        if (-not (Test-Path -Path $path)) {
            return @{ tables = @{} }
        }
        $raw = Get-Content -Path $path -Raw
        if ([string]::IsNullOrWhiteSpace($raw)) {
            return @{ tables = @{} }
        }
        $data = ConvertFrom-Json -InputObject $raw -AsHashtable -Depth 12
        if ($null -eq $data -or -not ($data -is [hashtable])) {
            return @{ tables = @{} }
        }
        if (-not $data.ContainsKey('tables') -or $null -eq $data['tables']) {
            $data['tables'] = @{}
        }
        return $data
    }
    finally {
        [System.Threading.Monitor]::Exit($dbLock)
    }
}

function Write-JsonDatabase {
    <#
    .SYNOPSIS
        Serializes and writes the database state to the JSON file under the shared database lock.
    .EXAMPLE
        Write-JsonDatabase -Database @{ tables = @{} }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable] $Database
    )

    $path = Get-DatabasePath
    $parent = Split-Path -Path $path -Parent
    if (-not [string]::IsNullOrWhiteSpace($parent) -and -not (Test-Path -Path $parent)) {
        New-Item -Path $parent -ItemType Directory -Force | Out-Null
    }

    $dbLock = ('LaravelState' -as [type])::DbLock
    [System.Threading.Monitor]::Enter($dbLock)
    try {
        $json = ConvertTo-Json -InputObject $Database -Depth 12
        Set-Content -Path $path -Value $json -Encoding utf8
    }
    finally {
        [System.Threading.Monitor]::Exit($dbLock)
    }
}

class Model {
    static [string] $Table = ''
    static [string[]] $Fillable = @()

    [int] $Id = 0
    [hashtable] $Attributes = @{}
    [string] $CreatedAt = ''
    [string] $UpdatedAt = ''

    Model() {
        $this.Attributes = @{}
    }

    Model([hashtable] $attributes) {
        $this.Attributes = @{}
        if ($null -ne $attributes) {
            foreach ($key in $attributes.Keys) {
                $this.Set([string]$key, $attributes[$key])
            }
        }
    }

    [object] Get([string] $key) {
        if ($key -eq 'id') { return $this.Id }
        if ($key -eq 'created_at') { return $this.CreatedAt }
        if ($key -eq 'updated_at') { return $this.UpdatedAt }
        if ($this.Attributes.ContainsKey($key)) {
            return $this.Attributes[$key]
        }
        return $null
    }

    [void] Set([string] $key, [object] $value) {
        if ($key -eq 'id') {
            $this.Id = [int]$value
            return
        }
        if ($key -eq 'created_at') {
            $this.CreatedAt = [string]$value
            return
        }
        if ($key -eq 'updated_at') {
            $this.UpdatedAt = [string]$value
            return
        }
        $this.Attributes[$key] = $value

        foreach ($prop in $this.PSObject.Properties) {
            if ($prop.IsSettable -and $prop.Name.Equals($key, [System.StringComparison]::OrdinalIgnoreCase)) {
                if ($prop.Name -notin @('Id', 'Attributes', 'CreatedAt', 'UpdatedAt')) {
                    $prop.Value = $value
                }
            }
        }
    }

    hidden [void] SyncPropertiesToAttributes() {
        foreach ($prop in $this.PSObject.Properties) {
            if (-not $prop.IsSettable) { continue }
            if ($prop.Name -in @('Id', 'Attributes', 'CreatedAt', 'UpdatedAt')) { continue }
            $attrKey = $prop.Name.ToLowerInvariant()
            foreach ($existingKey in @($this.Attributes.Keys)) {
                if ($existingKey.Equals($prop.Name, [System.StringComparison]::OrdinalIgnoreCase)) {
                    $attrKey = $existingKey
                    break
                }
            }
            if ($null -ne $prop.Value -and ($prop.Value -ne '' -or $this.Attributes.ContainsKey($attrKey))) {
                $this.Attributes[$attrKey] = $prop.Value
            }
        }
    }

    [System.Collections.Specialized.OrderedDictionary] ToHashtable() {
        $this.SyncPropertiesToAttributes()
        $out = [ordered]@{
            id = $this.Id
        }
        foreach ($key in ($this.Attributes.Keys | Sort-Object)) {
            $out[$key] = $this.Attributes[$key]
        }
        $out['created_at'] = $this.CreatedAt
        $out['updated_at'] = $this.UpdatedAt
        return $out
    }

    static [string] ResolveTableName([type] $modelType) {
        $tableProp = $modelType.GetProperty('Table', [System.Reflection.BindingFlags]'Public,Static,FlattenHierarchy')
        if ($null -ne $tableProp) {
            $val = [string]$tableProp.GetValue($null)
            if (-not [string]::IsNullOrWhiteSpace($val)) {
                return $val
            }
        }
        $name = $modelType.Name.ToLowerInvariant()
        if ($name.EndsWith('s')) { return $name }
        return "${name}s"
    }

    static [string[]] ResolveFillable([type] $modelType) {
        $prop = $modelType.GetProperty('Fillable', [System.Reflection.BindingFlags]'Public,Static,FlattenHierarchy')
        if ($null -ne $prop) {
            $val = $prop.GetValue($null)
            if ($null -ne $val) {
                return [string[]]$val
            }
        }
        return @()
    }

    static [object] Hydrate([type] $modelType, [hashtable] $row) {
        $instance = [Activator]::CreateInstance($modelType)
        if ($row.ContainsKey('id') -and $null -ne $row['id']) {
            $instance.Id = [int]$row['id']
        }
        if ($row.ContainsKey('created_at') -and $null -ne $row['created_at']) {
            $instance.CreatedAt = [string]$row['created_at']
        }
        if ($row.ContainsKey('updated_at') -and $null -ne $row['updated_at']) {
            $instance.UpdatedAt = [string]$row['updated_at']
        }
        foreach ($key in $row.Keys) {
            if ($key -in @('id', 'created_at', 'updated_at')) { continue }
            $instance.Set([string]$key, $row[$key])
        }
        return $instance
    }

    [Model] Save() {
        $modelType = $this.GetType()
        $tableName = [Model]::ResolveTableName($modelType)
        $this.SyncPropertiesToAttributes()

        $dbLock = ('LaravelState' -as [type])::DbLock
        [System.Threading.Monitor]::Enter($dbLock)
        try {
            $db = Read-JsonDatabase
            if (-not $db['tables'].ContainsKey($tableName)) {
                throw "Table '$tableName' does not exist. Run migrations first."
            }

            $tableData = $db['tables'][$tableName]
            $rows = [System.Collections.Generic.List[object]]::new()
            if ($null -ne $tableData['rows']) {
                foreach ($existing in @($tableData['rows'])) {
                    $rows.Add($existing)
                }
            }

            $now = [DateTimeOffset]::UtcNow.ToString('o')
            if ($this.Id -le 0) {
                $nextId = if ($tableData.ContainsKey('auto_increment') -and $null -ne $tableData['auto_increment']) {
                    [int]$tableData['auto_increment']
                }
                else {
                    1
                }
                $this.Id = $nextId
                $this.CreatedAt = if ([string]::IsNullOrWhiteSpace($this.CreatedAt)) { $now } else { $this.CreatedAt }
                $this.UpdatedAt = $now
                $tableData['auto_increment'] = $nextId + 1
                $rows.Add($this.ToHashtable())
            }
            else {
                $this.UpdatedAt = $now
                if ([string]::IsNullOrWhiteSpace($this.CreatedAt)) {
                    $this.CreatedAt = $now
                }
                $updated = $false
                for ($i = 0; $i -lt $rows.Count; $i++) {
                    if ([int]$rows[$i]['id'] -eq $this.Id) {
                        $rows[$i] = $this.ToHashtable()
                        $updated = $true
                        break
                    }
                }
                if (-not $updated) {
                    $rows.Add($this.ToHashtable())
                }
            }

            $tableData['rows'] = @($rows.ToArray())
            Write-JsonDatabase -Database $db
            return $this
        }
        finally {
            [System.Threading.Monitor]::Exit($dbLock)
        }
    }

    [bool] Delete() {
        if ($this.Id -le 0) {
            return $false
        }

        $modelType = $this.GetType()
        $tableName = [Model]::ResolveTableName($modelType)

        $dbLock = ('LaravelState' -as [type])::DbLock
        [System.Threading.Monitor]::Enter($dbLock)
        try {
            $db = Read-JsonDatabase
            if (-not $db['tables'].ContainsKey($tableName)) {
                return $false
            }

            $tableData = $db['tables'][$tableName]
            $remaining = [System.Collections.Generic.List[object]]::new()
            $deleted = $false
            foreach ($row in @($tableData['rows'])) {
                if ([int]$row['id'] -eq $this.Id) {
                    $deleted = $true
                    continue
                }
                $remaining.Add($row)
            }

            if ($deleted) {
                $tableData['rows'] = @($remaining.ToArray())
                Write-JsonDatabase -Database $db
            }
            return $deleted
        }
        finally {
            [System.Threading.Monitor]::Exit($dbLock)
        }
    }

    static [object[]] AllFor([type] $modelType) {
        $tableName = [Model]::ResolveTableName($modelType)
        $db = Read-JsonDatabase
        if (-not $db['tables'].ContainsKey($tableName)) {
            throw "Table '$tableName' does not exist. Run migrations first."
        }
        $rows = @($db['tables'][$tableName]['rows'])
        $results = [System.Collections.Generic.List[object]]::new()
        foreach ($row in $rows) {
            $results.Add(([Model]::Hydrate($modelType, $row)))
        }
        return $results.ToArray()
    }

    static [object] FindFor([type] $modelType, [int] $id) {
        $tableName = [Model]::ResolveTableName($modelType)
        $db = Read-JsonDatabase
        if (-not $db['tables'].ContainsKey($tableName)) {
            throw "Table '$tableName' does not exist. Run migrations first."
        }
        foreach ($row in @($db['tables'][$tableName]['rows'])) {
            if ([int]$row['id'] -eq $id) {
                return [Model]::Hydrate($modelType, $row)
            }
        }
        return $null
    }

    static [object] CreateFor([type] $modelType, [hashtable] $attributes) {
        $fillableFields = [Model]::ResolveFillable($modelType)
        $instance = [Activator]::CreateInstance($modelType)
        if ($null -ne $attributes) {
            foreach ($key in $attributes.Keys) {
                $k = [string]$key
                if ($fillableFields.Count -eq 0 -or ($fillableFields -contains $k)) {
                    $instance.Set($k, $attributes[$key])
                }
            }
        }
        return $instance.Save()
    }

    static [object[]] WhereFor([type] $modelType, [string] $column, [string] $operator, [object] $value) {
        $all = [Model]::AllFor($modelType)
        $matchedRows = [System.Collections.Generic.List[object]]::new()
        $op = $operator.ToLowerInvariant()

        foreach ($item in $all) {
            $fieldVal = $item.Get($column)
            $isMatch = switch ($op) {
                '=' { $fieldVal -eq $value }
                '==' { $fieldVal -eq $value }
                '!=' { $fieldVal -ne $value }
                '<>' { $fieldVal -ne $value }
                '>' { $fieldVal -gt $value }
                '>=' { $fieldVal -ge $value }
                '<' { $fieldVal -lt $value }
                '<=' { $fieldVal -le $value }
                'like' {
                    $pattern = [string]$value
                    $regexPattern = '^' + [regex]::Escape($pattern).Replace('%', '.*') + '$'
                    ([string]$fieldVal) -match $regexPattern
                }
                default { throw "Unsupported Where operator '$operator'." }
            }
            if ($isMatch) {
                $matchedRows.Add($item)
            }
        }
        return $matchedRows.ToArray()
    }

    static [object[]] All() {
        return [Model]::AllFor([Model])
    }

    static [object] Find([int] $id) {
        return [Model]::FindFor([Model], $id)
    }

    static [object] Create([hashtable] $attributes) {
        return [Model]::CreateFor([Model], $attributes)
    }

    static [object[]] Where([string] $column, [object] $value) {
        return [Model]::WhereFor([Model], $column, '=', $value)
    }

    static [object[]] Where([string] $column, [string] $operator, [object] $value) {
        return [Model]::WhereFor([Model], $column, $operator, $value)
    }
}

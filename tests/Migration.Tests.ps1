BeforeAll {
    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    $manifest = Join-Path -Path $repoRoot -ChildPath 'src' | Join-Path -ChildPath 'LaravelPowerShell.psd1'
    Import-Module -Name $manifest -Force
}

Describe 'Schema DSL and Migrations' {
    BeforeEach {
        $workDir = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
        $migrationsDir = Join-Path -Path $workDir -ChildPath 'migrations'
        New-Item -Path $migrationsDir -ItemType Directory -Force | Out-Null

        $script:DbFile = Join-Path -Path $workDir -ChildPath 'database.json'
        $script:StateFile = Join-Path -Path $workDir -ChildPath 'migrations.json'
        $script:MigrationsPath = $migrationsDir

        Set-DatabasePath -Path $script:DbFile
        Set-MigrationStatePath -Path $script:StateFile

        $migrationContent = @'
@{
    Up = {
        New-Table 'posts' {
            Add-Column -Name 'id' -Type 'increments'
            Add-Column -Name 'title' -Type 'string'
            Add-Column -Name 'body' -Type 'text'
            Add-Timestamps
        }
    }
    Down = {
        Remove-Table -Name 'posts'
    }
}
'@
        Set-Content -Path (Join-Path -Path $migrationsDir -ChildPath '2026_01_01_000001_create_posts_table.ps1') -Value $migrationContent -Encoding utf8
    }

    It 'runs pending migrations, tracks batch state, avoids re-running, and rolls back cleanly' {
        Test-TableExist -Name 'posts' | Should -Be $false

        $ran = @(Invoke-Migration -MigrationsPath $script:MigrationsPath)
        $ran.Count | Should -Be 1
        $ran[0] | Should -Be '2026_01_01_000001_create_posts_table'
        Test-TableExist -Name 'posts' | Should -Be $true

        $db = Read-JsonDatabase
        $columnNames = @($db['tables']['posts']['columns'] | ForEach-Object { $_['name'] })
        $columnNames | Should -Contain 'id'
        $columnNames | Should -Contain 'title'
        $columnNames | Should -Contain 'body'
        $columnNames | Should -Contain 'created_at'
        $columnNames | Should -Contain 'updated_at'

        $secondRun = @(Invoke-Migration -MigrationsPath $script:MigrationsPath)
        $secondRun.Count | Should -Be 0

        $stateJson = Get-Content -Path $script:StateFile -Raw | ConvertFrom-Json -AsHashtable
        $stateJson['batch'] | Should -Be 1
        @($stateJson['applied']).Count | Should -Be 1

        $rolledBack = @(Undo-Migration -MigrationsPath $script:MigrationsPath)
        $rolledBack.Count | Should -Be 1
        $rolledBack[0] | Should -Be '2026_01_01_000001_create_posts_table'
        Test-TableExist -Name 'posts' | Should -Be $false

        $stateAfterRollback = Get-Content -Path $script:StateFile -Raw | ConvertFrom-Json -AsHashtable
        $stateAfterRollback['batch'] | Should -Be 0
        @($stateAfterRollback['applied']).Count | Should -Be 0
    }
}

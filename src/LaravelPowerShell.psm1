$script:ModuleFiles = @(
    'Http.ps1'
    'View.ps1'
    'Validation.ps1'
    'Model.ps1'
    'Schema.ps1'
    'Queue.ps1'
    'Routing.ps1'
    'Artisan.ps1'
)

foreach ($fileName in $script:ModuleFiles) {
    $filePath = Join-Path -Path $PSScriptRoot -ChildPath $fileName
    . $filePath
}

$accelerators = [psobject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
$exportTypes = @(
    [LaravelState]
    [LaravelRequest]
    [LaravelResponse]
    [ValidationException]
    [Model]
    [ShouldQueue]
    [RouteRegistry]
)

$existingAccelerators = $accelerators::Get
foreach ($type in $exportTypes) {
    if ($existingAccelerators.ContainsKey($type.Name)) {
        $null = $accelerators::Remove($type.Name)
    }
    $accelerators::Add($type.Name, $type)
}

$sharedDbLock = [System.AppDomain]::CurrentDomain.GetData('LaravelPowerShell.DbLock')
if ($null -eq $sharedDbLock) {
    $sharedDbLock = [object]::new()
    [System.AppDomain]::CurrentDomain.SetData('LaravelPowerShell.DbLock', $sharedDbLock)
}
[LaravelState]::DbLock = $sharedDbLock

Register-BuiltinMiddleware

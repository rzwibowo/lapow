#!/usr/bin/env pwsh
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string] $Command = 'list',

    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]] $RemainingArgs = @()
)

$ErrorActionPreference = 'Stop'

$appPath = Join-Path -Path $PSScriptRoot -ChildPath 'example-app'
$port = 8080
$commandArgs = [System.Collections.Generic.List[string]]::new()

for ($i = 0; $i -lt $RemainingArgs.Count; $i++) {
    $token = $RemainingArgs[$i]
    if ($token -in @('--port', '-Port') -and ($i + 1) -lt $RemainingArgs.Count) {
        $port = [int]$RemainingArgs[$i + 1]
        $i++
        continue
    }
    if ($token -in @('--app-path', '-AppPath') -and ($i + 1) -lt $RemainingArgs.Count) {
        $appPath = $RemainingArgs[$i + 1]
        $i++
        continue
    }
    $commandArgs.Add($token)
}

$manifest = Join-Path -Path $PSScriptRoot -ChildPath 'src' | Join-Path -ChildPath 'LaravelPowerShell.psd1'
Import-Module -Name $manifest -Force

Invoke-Artisan -Command $Command -Arguments $commandArgs.ToArray() -AppPath $appPath -Port $port

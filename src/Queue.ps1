class ShouldQueue {
    [string] $Name = 'ShouldQueue'
    [hashtable] $Payload = @{}

    ShouldQueue() {}

    ShouldQueue([hashtable] $payload) {
        $this.Payload = if ($null -eq $payload) { @{} } else { $payload }
    }

    [object] Handle() {
        return [ordered]@{
            job     = $this.GetType().Name
            status  = 'handled'
            payload = $this.Payload
        }
    }
}

function Set-QueueDriver {
    <#
    .SYNOPSIS
        Sets the queue driver ('sync' or 'runspace').
    .EXAMPLE
        Set-QueueDriver -Driver 'sync'
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('sync', 'runspace')]
        [string] $Driver
    )

    if ($PSCmdlet.ShouldProcess($Driver, 'Set queue driver')) {
        [LaravelState]::QueueDriver = $Driver
    }
}

function Get-QueueDriver {
    <#
    .SYNOPSIS
        Gets the currently active queue driver name.
    .EXAMPLE
        Get-QueueDriver
    #>
    [CmdletBinding()]
    param()

    return [LaravelState]::QueueDriver
}

function Invoke-QueueJobItem {
    <#
    .SYNOPSIS
        Executes a queued job object or hashtable and records its completion status.
    .EXAMPLE
        Invoke-QueueJobItem -Job @{ Name = 'WelcomeMail'; Handler = { param($p) 'sent' }; Payload = @{} }
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory = $true)]
        [object] $Job
    )

    $jobName = 'AnonymousJob'
    $result = $null

    if ($Job -is [ShouldQueue]) {
        $jobName = $Job.GetType().Name
        $result = $Job.Handle()
    }
    elseif ($Job -is [System.Collections.IDictionary]) {
        if ($Job.Contains('Name') -and -not [string]::IsNullOrWhiteSpace([string]$Job['Name'])) {
            $jobName = [string]$Job['Name']
        }
        $payload = if ($Job.Contains('Payload')) { $Job['Payload'] } else { @{} }
        if ($Job.Contains('Handler') -and $null -ne $Job['Handler']) {
            $handler = $Job['Handler']
            if ($handler -is [scriptblock]) {
                $result = & $handler $payload
            }
            elseif ($handler -is [string]) {
                $result = & $handler $payload
            }
        }
    }
    elseif ($Job -is [scriptblock]) {
        $jobName = 'ScriptBlockJob'
        $result = & $Job
    }

    $record = [ordered]@{
        job          = $jobName
        status       = 'processed'
        driver       = [LaravelState]::QueueDriver
        result       = $result
        processed_at = [DateTimeOffset]::UtcNow.ToString('o')
    }
    [LaravelState]::QueueHistory.Enqueue($record)
    return $record
}

function Start-QueueWorker {
    <#
    .SYNOPSIS
        Starts the background PowerShell runspace worker that drains queued ShouldQueue jobs.
    .EXAMPLE
        Start-QueueWorker
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    if (-not $PSCmdlet.ShouldProcess('Background Queue Worker', 'Start')) {
        return
    }

    if ($null -ne [LaravelState]::WorkerPowerShell) {
        return
    }

    [LaravelState]::WorkerStopRequested = $false
    $runspace = [runspacefactory]::CreateRunspace()
    $runspace.Open()

    $ps = [powershell]::Create()
    $ps.Runspace = $runspace
    [void]$ps.AddScript({
        param($StateType)

        while (-not $StateType::WorkerStopRequested) {
            $envelope = $null
            if ($StateType::Queue.TryDequeue([ref]$envelope)) {
                try {
                    $res = $null
                    $jobName = $envelope.Name
                    if ($envelope.Kind -eq 'ShouldQueue') {
                        $res = $envelope.Job.Handle()
                    }
                    elseif ($envelope.Kind -eq 'ScriptBlockText') {
                        $fn = [scriptblock]::Create($envelope.HandlerText)
                        $res = & $fn $envelope.Payload
                    }
                    $StateType::QueueHistory.Enqueue([ordered]@{
                        job          = $jobName
                        status       = 'processed'
                        driver       = 'runspace'
                        result       = $res
                        processed_at = [DateTimeOffset]::UtcNow.ToString('o')
                    })
                }
                catch {
                    $StateType::QueueHistory.Enqueue([ordered]@{
                        job          = $envelope.Name
                        status       = 'failed'
                        driver       = 'runspace'
                        error        = $_.Exception.Message
                        processed_at = [DateTimeOffset]::UtcNow.ToString('o')
                    })
                }
            }
            else {
                Start-Sleep -Milliseconds 30
            }
        }
    }).AddArgument([LaravelState])

    [LaravelState]::WorkerRunspace = $runspace
    [LaravelState]::WorkerPowerShell = $ps
    [LaravelState]::WorkerAsyncResult = $ps.BeginInvoke()
}

function Stop-QueueWorker {
    <#
    .SYNOPSIS
        Stops and disposes the background PowerShell queue worker runspace.
    .EXAMPLE
        Stop-QueueWorker
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    if (-not $PSCmdlet.ShouldProcess('Background Queue Worker', 'Stop')) {
        return
    }

    [LaravelState]::WorkerStopRequested = $true
    if ($null -ne [LaravelState]::WorkerPowerShell) {
        try {
            if ($null -ne [LaravelState]::WorkerAsyncResult) {
                $null = [LaravelState]::WorkerAsyncResult.AsyncWaitHandle.WaitOne(2000)
                if ([LaravelState]::WorkerAsyncResult.IsCompleted) {
                    [void][LaravelState]::WorkerPowerShell.EndInvoke([LaravelState]::WorkerAsyncResult)
                }
            }
        }
        catch {
            [void]$_
        }
        finally {
            [LaravelState]::WorkerPowerShell.Dispose()
            [LaravelState]::WorkerPowerShell = $null
            [LaravelState]::WorkerAsyncResult = $null
        }
    }

    if ($null -ne [LaravelState]::WorkerRunspace) {
        try {
            [LaravelState]::WorkerRunspace.Close()
            [LaravelState]::WorkerRunspace.Dispose()
        }
        finally {
            [LaravelState]::WorkerRunspace = $null
        }
    }
}

function Send-Job {
    <#
    .SYNOPSIS
        Dispatches a ShouldQueue job synchronously (default) or to the background runspace worker.
    .EXAMPLE
        Dispatch-Job -Job @{ ShouldQueue = $true; Name = 'SendWelcome'; Handler = { param($p) "Sent $($p.id)" }; Payload = @{ id = 1 } }
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    [Alias('Dispatch-Job')]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [object] $Job
    )

    $isShouldQueue = ($Job -is [ShouldQueue]) -or (
        $Job -is [System.Collections.IDictionary] -and $Job.Contains('ShouldQueue') -and [bool]$Job['ShouldQueue']
    )

    if ([LaravelState]::QueueDriver -eq 'runspace' -and $isShouldQueue) {
        if ($null -eq [LaravelState]::WorkerPowerShell) {
            Start-QueueWorker
        }

        if ($Job -is [ShouldQueue]) {
            [LaravelState]::Queue.Enqueue([ordered]@{
                Kind = 'ShouldQueue'
                Name = $Job.GetType().Name
                Job  = $Job
            })
            return [ordered]@{
                job    = $Job.GetType().Name
                status = 'queued'
                driver = 'runspace'
            }
        }

        $jobName = if ($Job.Contains('Name')) { [string]$Job['Name'] } else { 'QueuedJob' }
        $handlerText = if ($Job.Contains('Handler') -and $null -ne $Job['Handler']) {
            $Job['Handler'].ToString()
        }
        else {
            'param($p) $p'
        }
        $payload = if ($Job.Contains('Payload')) { $Job['Payload'] } else { @{} }

        [LaravelState]::Queue.Enqueue([ordered]@{
            Kind        = 'ScriptBlockText'
            Name        = $jobName
            HandlerText = $handlerText
            Payload     = $payload
        })
        return [ordered]@{
            job    = $jobName
            status = 'queued'
            driver = 'runspace'
        }
    }

    return (Invoke-QueueJobItem -Job $Job)
}

function Get-QueueStatus {
    <#
    .SYNOPSIS
        Returns current queue driver, pending count, processed count, and job history.
    .EXAMPLE
        Get-QueueStatus
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param()

    $history = $null
    $history = @([LaravelState]::QueueHistory.ToArray())
    return [ordered]@{
        driver        = [LaravelState]::QueueDriver
        worker_active = ($null -ne [LaravelState]::WorkerPowerShell)
        pending       = [LaravelState]::Queue.Count
        processed     = $history.Count
        history       = $history
    }
}

function Clear-QueueHistory {
    <#
    .SYNOPSIS
        Clears pending queue items and recorded job history (primarily for tests).
    .EXAMPLE
        Clear-QueueHistory
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    if (-not $PSCmdlet.ShouldProcess('Queue state and history', 'Clear')) {
        return
    }

    $discard = $null
    while ([LaravelState]::Queue.TryDequeue([ref]$discard)) {}
    while ([LaravelState]::QueueHistory.TryDequeue([ref]$discard)) {}
}

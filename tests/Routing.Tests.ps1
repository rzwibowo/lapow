BeforeAll {
    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    $manifest = Join-Path -Path $repoRoot -ChildPath 'src' | Join-Path -ChildPath 'LaravelPowerShell.psd1'
    Import-Module -Name $manifest -Force
}

Describe 'Routing, Middleware, Views, and Queue' {
    BeforeEach {
        Clear-LaravelRoute
        Clear-QueueHistory
        Set-QueueDriver -Driver 'sync'
        Set-ApiToken -Token 'secret-token'
    }

    AfterAll {
        Stop-QueueWorker
        Clear-QueueHistory
        Set-QueueDriver -Driver 'sync'
    }

    It 'dispatches GET, POST, PUT, DELETE routes with route parameters' {
        Route-Get '/posts' { param($Request) Response-Json @{ route = 'index' } } -Name 'posts.index'
        Route-Get '/posts/{id}' { param($Request) Response-Json @{ id = $Request.Params.id } } -Name 'posts.show'
        Route-Post '/posts' { param($Request) Response-Json @{ title = $Request.Json.title } -StatusCode 201 } -Name 'posts.store'
        Route-Put '/posts/{id}' { param($Request) Response-Json @{ updated = $Request.Params.id; title = $Request.Json.title } } -Name 'posts.update'
        Route-Delete '/posts/{id}' { param($Request) Response-Json @{ deleted = $Request.Params.id } } -Name 'posts.destroy'

        $getResp = Invoke-RouteRequest -Request (New-LaravelRequest -Method 'GET' -Path '/posts')
        $getResp.StatusCode | Should -Be 200
        $getResp.Body.route | Should -Be 'index'

        $showResp = Invoke-RouteRequest -Request (New-LaravelRequest -Method 'GET' -Path '/posts/42')
        $showResp.StatusCode | Should -Be 200
        $showResp.Body.id | Should -Be '42'

        $postResp = Invoke-RouteRequest -Request (New-LaravelRequest -Method 'POST' -Path '/posts' -Json @{ title = 'Hello' })
        $postResp.StatusCode | Should -Be 201
        $postResp.Body.title | Should -Be 'Hello'

        $putResp = Invoke-RouteRequest -Request (New-LaravelRequest -Method 'PUT' -Path '/posts/42' -Json @{ title = 'Updated' })
        $putResp.StatusCode | Should -Be 200
        $putResp.Body.updated | Should -Be '42'
        $putResp.Body.title | Should -Be 'Updated'

        $delResp = Invoke-RouteRequest -Request (New-LaravelRequest -Method 'DELETE' -Path '/posts/42')
        $delResp.StatusCode | Should -Be 200
        $delResp.Body.deleted | Should -Be '42'
    }

    It 'resolves named routes with parameters and returns 404 or 405 for unmatched routes' {
        Route-Get '/posts/{id}/comments/{commentId}' {
            param($Request)
            Response-Json $Request.Params
        } -Name 'posts.comments.show'

        $url = Get-RouteUrl -Name 'posts.comments.show' -Params @{ id = 7; commentId = 99 }
        $url | Should -Be '/posts/7/comments/99'

        $notFound = Invoke-RouteRequest -Request (New-LaravelRequest -Method 'GET' -Path '/missing')
        $notFound.StatusCode | Should -Be 404

        $wrongMethod = Invoke-RouteRequest -Request (New-LaravelRequest -Method 'POST' -Path '/posts/7/comments/99')
        $wrongMethod.StatusCode | Should -Be 405
    }

    It 'executes global middleware, nested route groups, and built-in token auth middleware' {
        Register-Middleware -Name 'trace' -Handler {
            param($Request, $Next)
            $response = & $Next $Request
            $response.Headers['X-Traced'] = 'true'
            return $response
        }
        Add-GlobalMiddleware -Middleware 'trace'

        Route-Group -Prefix '/api' {
            Route-Group -Prefix '/admin' -Middleware @('auth') {
                Route-Get '/status' {
                    param($Request)
                    Response-Json @{ ok = $true }
                } -Name 'api.admin.status'
            }
        }

        $unauth = Invoke-RouteRequest -Request (New-LaravelRequest -Method 'GET' -Path '/api/admin/status')
        $unauth.StatusCode | Should -Be 401
        $unauth.Headers['X-Traced'] | Should -Be 'true'

        $badToken = Invoke-RouteRequest -Request (New-LaravelRequest -Method 'GET' -Path '/api/admin/status' -Headers @{ Authorization = 'Bearer wrong' })
        $badToken.StatusCode | Should -Be 401

        $okResp = Invoke-RouteRequest -Request (New-LaravelRequest -Method 'GET' -Path '/api/admin/status' -Headers @{ Authorization = 'Bearer secret-token' })
        $okResp.StatusCode | Should -Be 200
        $okResp.Body.ok | Should -Be $true
        $okResp.Headers['X-Traced'] | Should -Be 'true'
    }

    It 'renders Blade-lite views with HTML escaping, @if/@else, and @foreach and supports redirects' {
        $viewsDir = Join-Path -Path $TestDrive -ChildPath 'views'
        $postsDir = Join-Path -Path $viewsDir -ChildPath 'posts'
        New-Item -Path $postsDir -ItemType Directory -Force | Out-Null

        $template = @'
<h1>{{ $title }}</h1>
@if ($posts.Count -gt 0)
<ul>@foreach ($post in $posts)<li>{{ $post.title }}</li>@endforeach</ul>
@else
<p>Empty</p>
@endif
'@
        Set-Content -Path (Join-Path -Path $postsDir -ChildPath 'index.blade.ps1') -Value $template -Encoding utf8
        Set-ViewPath -Path $viewsDir

        Route-Get '/web/posts' {
            param($Request)
            Response-View 'posts.index' -Data @{
                title = '<script>xss</script>'
                posts = @(
                    @{ title = 'First Post' }
                    @{ title = 'Second Post' }
                )
            }
        }
        Route-Get '/go-home' {
            param($Request)
            Response-Redirect '/web/posts'
        }

        $viewResp = Invoke-RouteRequest -Request (New-LaravelRequest -Method 'GET' -Path '/web/posts')
        $viewResp.StatusCode | Should -Be 200
        $viewResp.ContentType | Should -Be 'text/html; charset=utf-8'
        $viewResp.Body | Should -Match '&lt;script&gt;xss&lt;/script&gt;'
        $viewResp.Body | Should -Match '<li>First Post</li>'
        $viewResp.Body | Should -Match '<li>Second Post</li>'

        $redirectResp = Invoke-RouteRequest -Request (New-LaravelRequest -Method 'GET' -Path '/go-home')
        $redirectResp.StatusCode | Should -Be 302
        $redirectResp.RedirectUrl | Should -Be '/web/posts'
        $redirectResp.Headers['Location'] | Should -Be '/web/posts'
    }

    It 'dispatches ShouldQueue jobs synchronously by default and asynchronously via background runspace driver' {
        $syncResult = Dispatch-Job -Job @{
            ShouldQueue = $true
            Name        = 'SyncJob'
            Payload     = @{ id = 10 }
            Handler     = { param($p) "sync-$($p.id)" }
        }
        $syncResult.status | Should -Be 'processed'
        $syncResult.driver | Should -Be 'sync'
        $syncResult.result | Should -Be 'sync-10'

        Set-QueueDriver -Driver 'runspace'
        $queued = Dispatch-Job -Job @{
            ShouldQueue = $true
            Name        = 'AsyncJob'
            Payload     = @{ id = 20 }
            Handler     = { param($p) "async-$($p.id)" }
        }
        $queued.status | Should -Be 'queued'
        $queued.driver | Should -Be 'runspace'

        $deadline = [DateTime]::UtcNow.AddSeconds(5)
        while ([DateTime]::UtcNow -lt $deadline) {
            $status = Get-QueueStatus
            $asyncRecord = $status.history | Where-Object { $_.job -eq 'AsyncJob' } | Select-Object -First 1
            if ($null -ne $asyncRecord) { break }
            Start-Sleep -Milliseconds 50
        }

        $finalStatus = Get-QueueStatus
        $asyncEntry = $finalStatus.history | Where-Object { $_.job -eq 'AsyncJob' } | Select-Object -First 1
        $asyncEntry | Should -Not -BeNullOrEmpty
        $asyncEntry.status | Should -Be 'processed'
        $asyncEntry.result | Should -Be 'async-20'

        Stop-QueueWorker
    }
}

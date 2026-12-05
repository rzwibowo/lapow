BeforeAll {
    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    $manifest = Join-Path -Path $repoRoot -ChildPath 'src' | Join-Path -ChildPath 'LaravelPowerShell.psd1'
    Import-Module -Name $manifest -Force
}

Describe 'Request Validation' {
    BeforeEach {
        Clear-LaravelRoute
    }

    It 'passes valid data for required, string, integer, email, min, and max rules' {
        $request = New-LaravelRequest -Method 'POST' -Path '/users' -Json @{
            name  = 'Ada Lovelace'
            email = 'ada@example.com'
            age   = 36
        }

        $validated = Validate-Request -Request $request -Rules @{
            name  = 'required|string|min:3|max:50'
            email = 'required|email'
            age   = 'required|integer|min:18|max:120'
        }

        $validated['name'] | Should -Be 'Ada Lovelace'
        $validated['email'] | Should -Be 'ada@example.com'
        $validated['age'] | Should -Be 36
    }

    It 'throws ValidationException with a 422 Laravel-style error bag on invalid fields' {
        $request = New-LaravelRequest -Method 'POST' -Path '/users' -Json @{
            name  = 'Al'
            email = 'not-an-email'
            age   = 'twelve'
        }

        $thrown = $null
        try {
            $null = Validate-Request -Request $request -Rules @{
                title = 'required|string'
                name  = 'required|string|min:3|max:10'
                email = 'required|email'
                age   = 'required|integer|min:18'
            }
        }
        catch [ValidationException] {
            $thrown = $_.Exception
        }

        $thrown | Should -Not -BeNullOrEmpty
        $thrown.StatusCode | Should -Be 422
        $thrown.Errors.ContainsKey('title') | Should -Be $true
        $thrown.Errors.ContainsKey('name') | Should -Be $true
        $thrown.Errors.ContainsKey('email') | Should -Be $true
        $thrown.Errors.ContainsKey('age') | Should -Be $true

        $resp = $thrown.ToResponse()
        $resp.StatusCode | Should -Be 422
        $resp.Body.message | Should -Be 'The given data was invalid.'
        $resp.Body.errors['email'][0] | Should -Match 'valid email'
    }

    It 'enforces max length and integer bounds and returns 422 over HTTP route dispatch' {
        Route-Post '/posts' {
            param($Request)
            $data = Validate-Request -Request $Request -Rules @{
                title = 'required|string|min:3|max:10'
                score = 'required|integer|min:1|max:5'
            }
            Response-Json $data -StatusCode 201
        }

        $badReq = New-LaravelRequest -Method 'POST' -Path '/posts' -Json @{
            title = 'This title is way too long'
            score = 99
        }
        $resp = Invoke-RouteRequest -Request $badReq

        $resp.StatusCode | Should -Be 422
        $resp.IsJson | Should -Be $true
        $resp.Body.message | Should -Be 'The given data was invalid.'
        $resp.Body.errors.ContainsKey('title') | Should -Be $true
        $resp.Body.errors.ContainsKey('score') | Should -Be $true
    }
}

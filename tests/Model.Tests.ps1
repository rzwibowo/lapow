BeforeAll {
    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    $manifest = Join-Path -Path $repoRoot -ChildPath 'src' | Join-Path -ChildPath 'LaravelPowerShell.psd1'
    Import-Module -Name $manifest -Force

    $postModelPath = Join-Path -Path $repoRoot -ChildPath 'example-app' | Join-Path -ChildPath 'Models' | Join-Path -ChildPath 'Post.ps1'
    . $postModelPath
}

Describe 'Eloquent-lite Model over JSON store' {
    BeforeEach {
        $dbPath = Join-Path -Path $TestDrive -ChildPath ("db_{0}.json" -f ([guid]::NewGuid().ToString('N')))
        Set-DatabasePath -Path $dbPath
        New-Table -Name 'posts' -Definition {
            Add-Column -Name 'id' -Type 'increments'
            Add-Column -Name 'title' -Type 'string'
            Add-Column -Name 'body' -Type 'text'
            Add-Timestamps
        }
    }

    It 'creates, lists, finds, filters with Where, updates with Save, and deletes models' {
        ([Post]::All()).Count | Should -Be 0

        $first = [Post]::Create(@{
            title = 'First Post'
            body  = 'Hello PowerShell'
        })
        $second = [Post]::Create(@{
            title = 'Second Post'
            body  = 'Every request deserves a new runspace'
        })

        $first.Id | Should -Be 1
        $second.Id | Should -Be 2

        $all = [Post]::All()
        $all.Count | Should -Be 2

        $found = [Post]::Find(2)
        $found | Should -Not -BeNullOrEmpty
        $found.Title | Should -Be 'Second Post'

        $byExact = [Post]::Where('title', 'First Post')
        $byExact.Count | Should -Be 1
        $byExact[0].Id | Should -Be 1

        $byLike = [Post]::Where('body', 'like', '%runspace%')
        $byLike.Count | Should -Be 1
        $byLike[0].Id | Should -Be 2

        $found.Title = 'Second Post Edited'
        $null = $found.Save()

        $reloaded = [Post]::Find(2)
        $reloaded.Title | Should -Be 'Second Post Edited'

        $deleted = $reloaded.Delete()
        $deleted | Should -Be $true
        ([Post]::Find(2)) | Should -BeNullOrEmpty
        ([Post]::All()).Count | Should -Be 1
    }
}

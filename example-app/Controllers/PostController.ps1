function Invoke-PostIndex {
    param([LaravelRequest] $Request)

    $posts = [Post]::All()
    return (Response-Json -Data $posts -StatusCode 200)
}

function Invoke-PostShow {
    param([LaravelRequest] $Request)

    $postId = 0
    if (-not [int]::TryParse([string]$Request.Params.id, [ref]$postId)) {
        return (Response-Json -Data ([ordered]@{ message = 'Post not found.' }) -StatusCode 404)
    }

    $post = [Post]::Find($postId)
    if ($null -eq $post) {
        return (Response-Json -Data ([ordered]@{ message = 'Post not found.' }) -StatusCode 404)
    }

    return (Response-Json -Data $post -StatusCode 200)
}

function Invoke-PostStore {
    param([LaravelRequest] $Request)

    $validated = Validate-Request -Request $Request -Rules @{
        title = 'required|string|min:3|max:120'
        body  = 'required|string|min:5'
    }

    $post = [Post]::Create($validated)

    $null = Dispatch-Job -Job @{
        ShouldQueue = $true
        Name        = 'PostPublishedNotification'
        Payload     = @{ id = $post.Id; title = $post.Title }
        Handler     = {
            param($payload)
            return "Logged post #$($payload.id): $($payload.title)"
        }
    }

    return (Response-Json -Data $post -StatusCode 201)
}

function Invoke-PostUpdate {
    param([LaravelRequest] $Request)

    $postId = 0
    if (-not [int]::TryParse([string]$Request.Params.id, [ref]$postId)) {
        return (Response-Json -Data ([ordered]@{ message = 'Post not found.' }) -StatusCode 404)
    }

    $post = [Post]::Find($postId)
    if ($null -eq $post) {
        return (Response-Json -Data ([ordered]@{ message = 'Post not found.' }) -StatusCode 404)
    }

    $validated = Validate-Request -Request $Request -Rules @{
        title = 'required|string|min:3|max:120'
        body  = 'required|string|min:5'
    }

    $post.Title = [string]$validated['title']
    $post.Body = [string]$validated['body']
    $saved = $post.Save()

    return (Response-Json -Data $saved -StatusCode 200)
}

function Invoke-PostDestroy {
    param([LaravelRequest] $Request)

    $postId = 0
    if (-not [int]::TryParse([string]$Request.Params.id, [ref]$postId)) {
        return (Response-Json -Data ([ordered]@{ message = 'Post not found.' }) -StatusCode 404)
    }

    $post = [Post]::Find($postId)
    if ($null -eq $post) {
        return (Response-Json -Data ([ordered]@{ message = 'Post not found.' }) -StatusCode 404)
    }

    $null = $post.Delete()
    return (Response-Json -Data ([ordered]@{
        deleted = $true
        id      = $postId
    }) -StatusCode 200)
}

function Invoke-PostWebIndex {
    param([LaravelRequest] $Request)

    $posts = @([Post]::All() | ForEach-Object { $_.ToHashtable() })
    return (Response-View -View 'posts.index' -Data @{
        title = 'Laravel PowerShell Posts'
        posts = $posts
    })
}

function Invoke-PostWebShow {
    param([LaravelRequest] $Request)

    $postId = 0
    if (-not [int]::TryParse([string]$Request.Params.id, [ref]$postId)) {
        return (Response-Text -Text 'Post not found.' -StatusCode 404)
    }

    $post = [Post]::Find($postId)
    if ($null -eq $post) {
        return (Response-Text -Text 'Post not found.' -StatusCode 404)
    }

    return (Response-View -View 'posts.show' -Data @{
        post = $post.ToHashtable()
    })
}

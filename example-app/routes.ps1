Route-Get '/posts' {
    param($Request)
    Invoke-PostIndex -Request $Request
} -Name 'posts.index'

Route-Get '/posts/{id}' {
    param($Request)
    Invoke-PostShow -Request $Request
} -Name 'posts.show'

Route-Post '/posts' {
    param($Request)
    Invoke-PostStore -Request $Request
} -Name 'posts.store'

Route-Put '/posts/{id}' {
    param($Request)
    Invoke-PostUpdate -Request $Request
} -Name 'posts.update'

Route-Delete '/posts/{id}' {
    param($Request)
    Invoke-PostDestroy -Request $Request
} -Name 'posts.destroy'

Route-Get '/web/posts' {
    param($Request)
    Invoke-PostWebIndex -Request $Request
} -Name 'posts.web.index'

Route-Get '/web/posts/{id}' {
    param($Request)
    Invoke-PostWebShow -Request $Request
} -Name 'posts.web.show'

Route-Group -Prefix '/api/admin' -Middleware @('auth') {
    Route-Get '/status' {
        param($Request)
        Response-Json @{
            status = 'ok'
            engine = 'Pode'
            shell  = 'PowerShell 7'
        }
    } -Name 'admin.status'
}

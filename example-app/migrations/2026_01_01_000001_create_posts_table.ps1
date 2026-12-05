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

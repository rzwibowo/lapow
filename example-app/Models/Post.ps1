class Post : Model {
    static [string] $Table = 'posts'
    static [string[]] $Fillable = @('title', 'body')

    [string] $Title = ''
    [string] $Body = ''

    Post() : base() {}
    Post([hashtable] $attributes) : base($attributes) {}

    static [object[]] All() {
        return [Model]::AllFor([Post])
    }

    static [object] Find([int] $id) {
        return [Model]::FindFor([Post], $id)
    }

    static [object] Create([hashtable] $attributes) {
        return [Model]::CreateFor([Post], $attributes)
    }

    static [object[]] Where([string] $column, [object] $value) {
        return [Model]::WhereFor([Post], $column, '=', $value)
    }

    static [object[]] Where([string] $column, [string] $operator, [object] $value) {
        return [Model]::WhereFor([Post], $column, $operator, $value)
    }
}

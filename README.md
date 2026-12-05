# Laravel PowerShell (`laravel-powershell`)

Laravel's developer experience. PowerShell's soul. **Every request deserves a new runspace.**

## Wait, why does this exist?

Laravel officially went to Rust and Go. The community answered with COBOL (twice), Brainfuck, HolyC, Assembly, and a TI-83 calculator. Naturally, the next logical step in our collective mission to **Laravel everything** was PowerShell 7: Bash's enterprise cousin.

The [pihedy/laravel-for-laravel-ports](https://github.com/pihedy/laravel-for-laravel-ports) roadmap already joked about *"Laravel Bash: every request deserves a new shell."* We took that personally and gave the enterprise admin's shell its own routing DSL, Eloquent-lite JSON ORM, Blade-lite regex engine, schema migrations, queue runspaces, and `./artisan.ps1`. Because if an Active Directory cleanup script doesn't have `Route-Get`, `Validate-Request`, and `Response-View`, is it even web scale?

> **Honest disclaimer:** This is a deadpan joke and cross-platform experiment built on PowerShell 7.4+ and [Pode](https://pode.io/). It is **not for production**. Windows PowerShell 5.1 is not supported.

---

## Quickstart

Prerequisites: **PowerShell 7.4+** (Windows or Linux) and **Pode**.

```powershell
Install-Module Pode
git clone https://github.com/example/laravel-powershell.git
cd laravel-powershell
./artisan.ps1 serve
```

In another terminal:

```bash
curl localhost:8080/posts
```

Or with PowerShell `Invoke-RestMethod`:

```powershell
# List posts
Invoke-RestMethod http://localhost:8080/posts

# Create a post
$created = Invoke-RestMethod -Method Post -Uri http://localhost:8080/posts `
    -ContentType 'application/json' `
    -Body (@{ title = 'We should Laravel everything'; body = 'Starting with PowerShell 7.' } | ConvertTo-Json)

# Validation error (422)
Invoke-RestMethod -Method Post -Uri http://localhost:8080/posts `
    -ContentType 'application/json' `
    -Body (@{ title = 'no' } | ConvertTo-Json)

# Update a post
Invoke-RestMethod -Method Put -Uri "http://localhost:8080/posts/$($created.id)" `
    -ContentType 'application/json' `
    -Body (@{ title = 'Updated in PowerShell'; body = 'Still running on Pode.' } | ConvertTo-Json)

# Delete a post
Invoke-RestMethod -Method Delete -Uri "http://localhost:8080/posts/$($created.id)"

# Protected admin route (401 without token, 200 with Bearer token)
Invoke-RestMethod http://localhost:8080/api/admin/status -Headers @{ Authorization = 'Bearer secret-token' }
```

HTML Blade-lite views are served at `/web/posts` and `/web/posts/{id}`.

---

## What Is Included in Phase 1 (MVP)

- **Routing DSL** (`src/Routing.ps1`): `Route-Get`, `Route-Post`, `Route-Put`, `Route-Delete`, route parameters (`/posts/{id}`), named routes (`Get-RouteUrl`), and nested `Route-Group` with prefix and middleware. (Implemented over approved-verb functions `Add-GetRoute`, `Add-PostRoute`, etc. so `PSScriptAnalyzer` stays at zero warnings.)
- **Middleware Pipeline** (`src/Routing.ps1`): Global and per-route onion middleware, including built-in token auth (`auth`) checking `Authorization: Bearer <token>` or `X-Api-Token`.
- **Pode Transport & HTTP Wrappers** (`src/Http.ps1`): `[LaravelRequest]` (`Query`, `Body`, `Json`, `Headers`, `Params`) and `[LaravelResponse]` (`Response-Json`, `Response-View`, `Response-Redirect`, `Response-Text`) riding on Pode instead of building a socket server from scratch.
- **Validation** (`src/Validation.ps1`): `Validate-Request` supporting `required`, `string`, `integer`, `email`, `min`, and `max`, returning HTTP `422` with a Laravel-style `{ message, errors }` bag.
- **Eloquent-lite JSON Store** (`src/Model.ps1`): `[Model]` base class backed by `database.json` with `All()`, `Find($id)`, `Create(@{})`, `Where()`, `Save()`, and `Delete()`.
- **Migrations** (`src/Schema.ps1`): `New-Table`, `Remove-Table`, `Add-Column`, `Add-Timestamps`, `artisan.ps1 migrate`, and `artisan.ps1 migrate:rollback` tracked in `migrations.json`.
- **Blade-lite Views** (`src/View.ps1`): Tiny regex/parser engine for `.blade.ps1` files supporting `{{ $var }}` (HTML-escaped), `{!! $var !!}`, `@if` / `@else` / `@endif`, and `@foreach` / `@endforeach` with zero `Invoke-Expression`.
- **Queue-lite** (`src/Queue.ps1`): `[ShouldQueue]` marker + `Dispatch-Job`, defaulting to `sync` so the example app works immediately, with an optional background `runspace` worker driver.
- **Artisan CLI** (`artisan.ps1`): `serve`, `route:list`, `migrate`, `migrate:rollback`, `make:controller`, `make:model`.

---

## Artisan CLI

```powershell
./artisan.ps1 list
./artisan.ps1 serve
./artisan.ps1 route:list
./artisan.ps1 migrate
./artisan.ps1 migrate:rollback
./artisan.ps1 make:model Comment
./artisan.ps1 make:controller CommentController
```

---

## Running Tests & Static Analysis

```powershell
Invoke-Pester -Path ./tests -Output Detailed
Invoke-ScriptAnalyzer -Path ./src -Recurse
```

---

## Phase 2 Roadmap (Not Built Yet)

Because even a parody framework needs discipline, the following are intentionally saved for Phase 2:

- SQLite driver via `PSSQLite`
- Real Eloquent relations (`HasMany` / `BelongsTo`)
- Auth scaffolding
- `tinker` REPL
- Task scheduler
- Broadcasting
- `artisan.ps1 test` wrapper

---

## FAQ

**Is this actually a real HTTP server written from scratch in PowerShell?**
No. [Pode](https://pode.io/) does the real HTTP lifting underneath, the same way other ports wrap Ktor or Hyper.

**Why not support Windows PowerShell 5.1?**
Because it is 2026 and cross-platform PowerShell 7.4+ exists.

**Should we really Laravel everything?**
Legally I have to tell you no. Morally, if someone writes Laravel for DNS TXT records next, I will still star the repo.

**Which implementation should I use in production?**
PHP.

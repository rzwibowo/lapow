<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <title>{{ $title }}</title>
</head>
<body>
  <h1>{{ $title }}</h1>
  @if ($posts.Count -gt 0)
  <ul>
    @foreach ($post in $posts)
    <li>
      <a href="/web/posts/{{ $post.id }}">{{ $post.title }}</a>
      <p>{{ $post.body }}</p>
    </li>
    @endforeach
  </ul>
  @else
  <p>No posts yet. Run a POST /posts request from PowerShell!</p>
  @endif
</body>
</html>

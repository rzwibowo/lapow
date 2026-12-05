<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <title>{{ $post.title }}</title>
</head>
<body>
  <article>
    <h1>{{ $post.title }}</h1>
    <p>{{ $post.body }}</p>
    <small>Post ID: {{ $post.id }}</small>
  </article>
  <p><a href="/web/posts">Back to all posts</a></p>
</body>
</html>

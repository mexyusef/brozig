# Contributing

## Scope

`brozig` is a multi-backend browser runtime library written in Zig. Contributions should keep the public API backend-agnostic and avoid backend-specific behavior leaking into shared layers.

## Development

Recommended checks before opening a pull request:

```powershell
zig build test
zig build example
zig build article-extract -- webview2 https://www.nytimes.com 10
```

If you change backend behavior, also run the relevant backend example or smoke path.

## Guidelines

- Keep edits ASCII unless the file already requires Unicode.
- Prefer small, testable changes.
- Add tests for parser, extractor, or backend behavior changes.
- Preserve the shared `brozig` API shape when improving individual backends.
- Do not commit generated outputs, caches, or `node_modules`.

## Pull Requests

Include:

- a short problem statement
- the behavior change
- verification commands you ran
- platform and backend used for testing

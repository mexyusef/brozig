# brozig

`brozig` is a Zig browser runtime with multiple backends and a local `serve` mode for CDP-style automation.

Repository: `https://github.com/mexyusef/brozig`

## License

MIT, copyright 2026 Yusef Ulum.

## Current Status

What is implemented and verified:

- shared Zig browser/runtime API shaped around `Runtime -> Browser -> Session -> Page -> Runner`
- Windows-native page execution through `webview2`
- `serve` and CDP flows through brozig-owned transport/server code
- real lifecycle event propagation across backends
- broader imported parity coverage from `browser/src/browser/tests`
- same-origin `fetch` and `XMLHttpRequest` parity for `http/https + html` pages through backend-owned in-memory response registries
- verified multi-backend contract tests for Bun, Playwright, and WebView2 on this host

## Backends

- `auto`: resolves to the best available backend for the host
- `webview2`: preferred native Windows backend for direct page work and Windows-first production usage
- `bun`: verified backend for direct page work, fallback/runtime tooling, and CDP-style flows
- `playwright`: verified backend target with browser-backed and fallback-jsdom paths in the repo
- `v8_netsurf`: declared parity track, still incomplete on this platform

For `serve`, `auto` resolves through CDP-capable backends. On Windows, `webview2` is now part of the real serve path instead of being limited to direct-page mode.

## Build

```powershell
cd brozig
zig build
```

That produces:

- `zig-out\bin\brozig.exe`

## Test

```powershell
zig build test
```

The current verified baseline includes:

- `zig build`
- `zig build test`

## CLI

Use the installed binary directly:

```powershell
.\zig-out\bin\brozig.exe help
.\zig-out\bin\brozig.exe profiles
.\zig-out\bin\brozig.exe example bun
.\zig-out\bin\brozig.exe smoke bun
.\zig-out\bin\brozig.exe fetch https://example.com
.\zig-out\bin\brozig.exe fetch --raw https://example.com
.\zig-out\bin\brozig.exe fetch --raw --out example.html https://example.com
.\zig-out\bin\brozig.exe serve auto 127.0.0.1 9222
.\zig-out\bin\brozig.exe serve webview2 127.0.0.1 9222
```

## Flows

These are the typical current `brozig` flows:

1. Start a local browser server:

```powershell
.\zig-out\bin\brozig.exe serve auto 127.0.0.1 9222
```

2. Connect over raw CDP:

```powershell
node examples/clients/raw_cdp.mjs http://127.0.0.1:9222
```

3. Connect through Playwright:

```powershell
node examples/clients/playwright_connect.mjs http://127.0.0.1:9222
```

4. Run a Headless-style "first test" flow:

```powershell
node examples/headless_style/first_test_raw_cdp.mjs http://127.0.0.1:9222
```

Those flows cover:

- discovery through `/json/version` and `/json/list`
- websocket CDP connection
- page navigation
- DOM/runtime extraction

## Notes On Client Compatibility

Client scripts in the repo:

- `examples/clients/raw_cdp.mjs`
- `examples/clients/playwright_connect.mjs`
- `examples/clients/puppeteer_connect.mjs`

The raw CDP and Playwright connection flows are part of the current parity target. Puppeteer remains a compatibility target in the repo, but should still be treated as lower-confidence than the raw CDP and Playwright paths unless you verify it on your target machine.

Backend boundary notes:

- `bun` is a pragmatic shared fallback/runtime backend. It is useful for fast contract coverage, but it is not evidence of full browser-backed iframe lifecycle or universal abort/timeout parity.
- `webview2` is the primary Windows-native backend for direct-page work and Windows `serve`; the known remaining divergence called out in tests/docs is the extra bootstrap entry in `history.length`.

## Library Surface

Public modules include:

- `brozig.Runtime`
- `brozig.Browser`
- `brozig.Page`
- `brozig.Session`
- `brozig.Runner`
- `brozig.HttpClient`
- `brozig.Automation`
- `brozig.CdpAdapter`
- `brozig.CdpServer`
- `brozig.ServeApp`

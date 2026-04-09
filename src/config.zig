pub const BackendKind = enum {
    auto,
    bun,
    webview2,
    playwright,
    v8_netsurf,
};

pub const RuntimeConfig = struct {
    app_name: []const u8 = "brozig",
    user_agent: []const u8 = "brozig/0.1",
    backend: BackendKind = .auto,
    obey_robots: bool = false,
    proxy_url: ?[]const u8 = null,
};

pub const BrowserConfig = struct {
    name: []const u8 = "default",
};

pub const PageConfig = struct {
    initial_url: []const u8 = "about:blank",
};

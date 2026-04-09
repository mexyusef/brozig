const std = @import("std");

const backend = @import("../backend/backend.zig");
const Config = @import("../config.zig");
const Runtime = @import("../runtime/runtime.zig").Runtime;
const Browser = @import("../browser/browser.zig").Browser;
const Page = @import("../page/page.zig").Page;
const CdpServer = @import("../cdp/server.zig").Server;

pub const ServeConfig = struct {
    backend: Config.BackendKind = .auto,
    browser_name: []const u8 = "brozig",
    initial_url: []const u8 = "about:blank",
    initial_html: ?[]const u8 = null,
    host: []const u8 = "127.0.0.1",
    port: u16 = 9222,
    obey_robots: bool = false,
    proxy_url: ?[]const u8 = null,
};

pub const App = struct {
    allocator: std.mem.Allocator,
    runtime: *Runtime,
    browser: *Browser,
    page: *Page,
    server: CdpServer,
    config: ServeConfig,

    pub fn init(allocator: std.mem.Allocator, config: ServeConfig) !App {
        const resolved_backend = try resolveServeBackend(config.backend);
        const runtime = try allocator.create(Runtime);
        errdefer allocator.destroy(runtime);
        runtime.* = try Runtime.init(allocator, .{
            .backend = resolved_backend,
            .obey_robots = config.obey_robots,
            .proxy_url = config.proxy_url,
        });
        errdefer runtime.deinit();

        const browser = try runtime.newBrowser(.{ .name = config.browser_name });
        errdefer browser.deinit();

        const page = try browser.newPage(.{ .initial_url = config.initial_url });

        if (config.initial_html) |html| {
            try page.navigate(config.initial_url, .{ .html = html });
            try page.waitUntil(.load, 1000);
        }

        return .{
            .allocator = allocator,
            .runtime = runtime,
            .browser = browser,
            .page = page,
            .server = CdpServer.init(allocator, page),
            .config = config,
        };
    }

    pub fn deinit(self: *App) void {
        self.server.deinit();
        self.browser.deinit();
        self.runtime.deinit();
        self.allocator.destroy(self.runtime);
    }

    pub fn start(self: *App) ![]const u8 {
        const address = try std.net.Address.parseIp(self.config.host, self.config.port);
        return self.server.start(address);
    }

    pub fn serve(self: *App) !void {
        const address = try std.net.Address.parseIp(self.config.host, self.config.port);
        try self.server.serve(address);
    }
};

pub fn resolveServeBackend(requested: Config.BackendKind) !Config.BackendKind {
    if (requested != .auto) {
        if (!backend.supportsKind(requested, .cdp_transport)) return error.BackendDoesNotSupportCdp;
        return requested;
    }

    if (@import("builtin").os.tag == .windows and backend.supportsKind(.webview2, .cdp_transport)) return .webview2;
    if (backend.supportsKind(.bun, .cdp_transport)) return .bun;
    if (backend.supportsKind(.playwright, .cdp_transport)) return .playwright;
    if (backend.supportsKind(.webview2, .cdp_transport)) return .webview2;
    return error.NoCdpCapableBackendAvailable;
}

test "serve auto resolves to a cdp capable backend" {
    const resolved = try resolveServeBackend(.auto);
    try std.testing.expect(resolved == .bun or resolved == .playwright or resolved == .webview2);
    try std.testing.expect(backend.supportsKind(resolved, .cdp_transport));
}

test "serve rejects non cdp backend" {
    try std.testing.expectError(error.BackendDoesNotSupportCdp, resolveServeBackend(.v8_netsurf));
}

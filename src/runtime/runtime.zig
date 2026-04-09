const std = @import("std");

const Browser = @import("../browser/browser.zig").Browser;
const BackendDiagnostics = @import("../backend/diagnostics.zig");
const Config = @import("../config.zig");
const EventBus = @import("../internal/event_bus.zig").EventBus;
const Notification = @import("../notification.zig").Notification;

pub const Runtime = struct {
    allocator: std.mem.Allocator,
    config: Config.RuntimeConfig,
    event_bus: EventBus,
    notification: Notification,
    browser_count: usize = 0,

    pub fn init(allocator: std.mem.Allocator, config: Config.RuntimeConfig) !Runtime {
        var resolved_config = config;
        if (resolved_config.backend == .auto) {
            resolved_config.backend = try chooseDefaultBackend(allocator);
        }
        var runtime = Runtime{
            .allocator = allocator,
            .config = resolved_config,
            .event_bus = EventBus.init(allocator),
            .notification = Notification.init(allocator),
        };
        runtime.event_bus.emit(.{ .runtime_started = {} });
        runtime.notification.emit(.{ .kind = .runtime, .id = 0 }, .{ .runtime_started = {} });
        return runtime;
    }

    pub fn deinit(self: *Runtime) void {
        self.notification.deinit();
        self.event_bus.deinit();
    }

    pub fn newBrowser(self: *Runtime, config: Config.BrowserConfig) !*Browser {
        self.browser_count += 1;
        self.event_bus.emit(.{ .browser_created = .{ .name = config.name } });
        const browser = try self.allocator.create(Browser);
        errdefer self.allocator.destroy(browser);
        browser.* = Browser.init(self, config);
        self.notification.emit(.{ .kind = .browser, .id = browser.id }, .{ .browser_created = .{ .name = config.name } });
        return browser;
    }

    fn chooseDefaultBackend(allocator: std.mem.Allocator) !Config.BackendKind {
        const diagnostics = try BackendDiagnostics.gatherHostDiagnostics(allocator);
        defer BackendDiagnostics.freeHostDiagnostics(allocator, diagnostics);

        if (diagnostics.webview2_recommended) {
            return .webview2;
        }
        if (diagnostics.playwright_recommended) {
            return .playwright;
        }
        return .bun;
    }
};

test "runtime creates browser" {
    var runtime = try Runtime.init(std.testing.allocator, .{});
    defer runtime.deinit();

    const browser = try runtime.newBrowser(.{ .name = "test" });
    defer browser.deinit();

    try std.testing.expectEqualStrings("test", browser.config.name);
}

test "runtime exposes backend selection" {
    var runtime = try Runtime.init(std.testing.allocator, .{ .backend = .bun });
    defer runtime.deinit();

    try std.testing.expect(runtime.config.backend == .bun);
}

test "runtime auto resolves to a concrete backend" {
    var runtime = try Runtime.init(std.testing.allocator, .{ .backend = .auto });
    defer runtime.deinit();

    try std.testing.expect(runtime.config.backend != .auto);
}

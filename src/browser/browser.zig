const std = @import("std");

const Config = @import("../config.zig");
const Runtime = @import("../runtime/runtime.zig").Runtime;
const Page = @import("../page/page.zig").Page;
const Session = @import("session.zig").Session;

pub const Browser = struct {
    runtime: *Runtime,
    config: Config.BrowserConfig,
    id: usize = 0,
    pages: std.ArrayListUnmanaged(Page) = .{},
    sessions: std.ArrayListUnmanaged(Session) = .{},
    default_session_index: ?usize = null,

    pub fn init(runtime: *Runtime, config: Config.BrowserConfig) Browser {
        return .{
            .runtime = runtime,
            .config = config,
            .id = runtime.browser_count,
        };
    }

    pub fn deinit(self: *Browser) void {
        for (self.sessions.items) |*session| {
            session.deinit();
        }
        self.sessions.deinit(self.runtime.allocator);
        for (self.pages.items) |*page| {
            page.deinit();
        }
        self.pages.deinit(self.runtime.allocator);
        self.runtime.allocator.destroy(self);
    }

    pub fn newSession(self: *Browser) !*Session {
        const session_id = self.sessions.items.len;
        try self.sessions.append(self.runtime.allocator, Session.init(self, session_id));
        const session = &self.sessions.items[self.sessions.items.len - 1];
        if (self.default_session_index == null) {
            self.default_session_index = self.sessions.items.len - 1;
        }
        self.runtime.notification.emit(.{ .kind = .session, .id = session_id }, .{
            .session_created = .{ .id = session_id },
        });
        return session;
    }

    pub fn newPage(self: *Browser, config: Config.PageConfig) !*Page {
        const session = try self.defaultSession();
        return session.newPage(config);
    }

    pub fn defaultSession(self: *Browser) !*Session {
        if (self.default_session_index == null) {
            _ = try self.newSession();
        }
        return &self.sessions.items[self.default_session_index.?];
    }

    pub fn newPageIndex(self: *Browser, config: Config.PageConfig) !usize {
        try self.pages.append(self.runtime.allocator, try Page.init(self, config));
        const page_index = self.pages.items.len - 1;
        const page = &self.pages.items[page_index];
        page.id = page_index;
        self.runtime.event_bus.emit(.{ .page_created = .{ .url = page.url } });
        self.runtime.notification.emit(.{ .kind = .browser, .id = self.id }, .{ .page_created = .{ .url = page.url } });
        self.runtime.notification.emit(.{ .kind = .page, .id = page_index }, .{ .page_created = .{ .url = page.url } });
        return page_index;
    }
};

test "browser exposes session and page hierarchy" {
    var runtime = try @import("../runtime/runtime.zig").Runtime.init(std.testing.allocator, .{ .backend = .bun });
    defer runtime.deinit();

    const browser = try runtime.newBrowser(.{});
    defer browser.deinit();

    const session = try browser.newSession();
    const page = try session.newPage(.{});
    try page.navigate("about:session", .{
        .html = "<!DOCTYPE html><html><head><title>session</title></head><body><main id=\"app\">ok</main></body></html>",
    });

    try std.testing.expect(session.activePage() != null);
    try std.testing.expectEqualStrings("ok", session.activePage().?.querySelector("#app").?.text_content);
}

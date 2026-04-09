const std = @import("std");

const Browser = @import("../browser/browser.zig").Browser;
const Config = @import("../config.zig");
const DomDocument = @import("../dom/document.zig").DomDocument;
const DomElement = @import("../dom/document.zig").DomElement;
const Scheduler = @import("../internal/scheduler.zig").Scheduler;
const Engine = @import("../js/engine.zig").Engine;
const JsValue = @import("../js/engine.zig").JsValue;
const HttpClient = @import("../net/http.zig").HttpClient;
const Response = @import("../net/http.zig").Response;
const Storage = @import("../storage/storage.zig").Storage;
const brozig_url = @import("../url.zig");
const Rect = @import("../automation/automation.zig").Rect;
const bun_bridge = @import("../js/bun_bridge.zig");
const ScriptManager = @import("script_manager.zig").ScriptManager;

pub const WaitUntil = enum {
    dom_content_loaded,
    load,
    idle,
};

pub const Page = struct {
    const LoadState = enum {
        parsing,
        load,
        complete,
    };

    pub const NavigationReport = struct {
        requested_url: []const u8,
        final_url: []const u8,
        title: []const u8,
        ready_state: []const u8,
        status: u16,
        content_type: ?[]const u8,
        history_length: usize,
        history_index: usize,

        pub fn deinit(self: *NavigationReport, allocator: std.mem.Allocator) void {
            allocator.free(self.requested_url);
            allocator.free(self.final_url);
            allocator.free(self.title);
            allocator.free(self.ready_state);
            if (self.content_type) |value| allocator.free(value);
        }
    };

    pub const DocumentSlot = struct {
        value: ?DomDocument = null,

        pub fn asMut(self: *DocumentSlot) ?*DomDocument {
            return if (self.value) |*value| value else null;
        }

        pub fn asConst(self: *const DocumentSlot) ?*const DomDocument {
            return if (self.value) |*value| value else null;
        }
    };

    browser: *Browser,
    allocator: std.mem.Allocator,
    id: usize = 0,
    url: []const u8,
    scheduler: Scheduler,
    engine: Engine,
    loader: HttpClient,
    document: DocumentSlot = .{},
    script_manager: ScriptManager,
    history: std.ArrayListUnmanaged([]const u8) = .{},
    history_index: usize = 0,
    last_navigation_status: u16 = 0,
    last_navigation_content_type: ?[]const u8 = null,
    last_lifecycle_error: ?[]const u8 = null,
    local_storage: Storage,
    session_storage: Storage,
    loaded: bool = false,
    load_state: LoadState = .parsing,
    ready_state: []const u8 = "",
    pending_work_items: usize = 0,

    pub fn init(browser: *Browser, config: Config.PageConfig) !Page {
        const allocator = browser.runtime.allocator;
        var page = Page{
            .browser = browser,
            .allocator = allocator,
            .url = try allocator.dupe(u8, config.initial_url),
            .scheduler = Scheduler.init(allocator),
            .engine = try Engine.init(allocator, browser.runtime.config.backend),
            .loader = HttpClient.init(
                allocator,
                browser.runtime.config.user_agent,
                browser.runtime.config.obey_robots,
                browser.runtime.config.proxy_url,
            ),
            .script_manager = ScriptManager.init(allocator),
            .local_storage = Storage.init(allocator),
            .session_storage = Storage.init(allocator),
        };
        errdefer page.deinit();
        try page.scheduler.add("page.pulse", 1, &page, runPageTasks);
        const initial_html = "<!DOCTYPE html><html><head><title></title></head><body></body></html>";
        var state = try page.engine.initPage(config.initial_url, initial_html);
        defer state.deinit(page.allocator);
        try page.applyState(&state);
        return page;
    }

    pub fn deinit(self: *Page) void {
        if (self.document.asMut()) |doc| {
            doc.deinit();
            self.document.value = null;
        }
        for (self.history.items) |entry| self.allocator.free(entry);
        self.history.deinit(self.allocator);
        self.local_storage.deinit();
        self.session_storage.deinit();
        self.script_manager.deinit();
        self.loader.deinit();
        self.engine.deinit();
        self.scheduler.deinit();
        if (self.last_navigation_content_type) |value| self.allocator.free(value);
        if (self.last_lifecycle_error) |value| self.allocator.free(value);
        if (self.ready_state.len != 0) self.allocator.free(self.ready_state);
        self.allocator.free(self.url);
        self.browser.runtime.event_bus.emit(.{ .page_closed = {} });
        self.browser.runtime.notification.emit(.{ .kind = .page, .id = self.id }, .{ .page_closed = {} });
    }

    pub fn setContent(self: *Page, html: []const u8) !void {
        self.clearLifecycleError();
        self.load_state = .parsing;
        self.loaded = false;
        var state = try self.engine.setContent(self.url, html);
        defer state.deinit(self.allocator);
        try self.applyState(&state);
        if (self.engine.autoExecutesScripts()) {
            self.documentIsLoaded();
            self.documentIsComplete();
            try self.syncFromEngine();
        } else {
            try self.script_manager.process(self, html);
            try self.syncFromEngine();
        }
        self.loaded = true;
        self.browser.runtime.event_bus.emit(.{ .page_loaded = .{ .url = self.url } });
        self.browser.runtime.notification.emit(.{ .kind = .page, .id = self.id }, .{ .page_loaded = .{ .url = self.url } });
    }

    pub fn navigate(self: *Page, url: []const u8, opts: struct { html: ?[]const u8 = null }) !void {
        self.clearLifecycleError();
        if (self.last_navigation_content_type) |value| {
            self.allocator.free(value);
            self.last_navigation_content_type = null;
        }

        const html = if (opts.html) |value| blk: {
            self.last_navigation_status = 200;
            self.last_navigation_content_type = try self.allocator.dupe(u8, "text/html");
            self.allocator.free(self.url);
            self.url = try self.allocator.dupe(u8, url);
            break :blk try self.allocator.dupe(u8, value);
        } else if (std.mem.startsWith(u8, url, "data:text/html,") or
            std.mem.startsWith(u8, url, "http://") or
            std.mem.startsWith(u8, url, "https://") or
            std.mem.startsWith(u8, url, "file://")) blk: {
            var response = self.loader.fetch(url) catch |err| {
                try self.setLifecycleError(@errorName(err));
                return error.NavigationFailed;
            };
            defer response.deinit();
            self.last_navigation_status = response.status;
            if (response.contentType()) |content_type| {
                self.last_navigation_content_type = try self.allocator.dupe(u8, content_type);
            }
            self.allocator.free(self.url);
            self.url = try self.allocator.dupe(u8, response.final_url);
            break :blk try self.allocator.dupe(u8, response.body);
        } else blk: {
            self.last_navigation_status = 200;
            self.last_navigation_content_type = try self.allocator.dupe(u8, "text/html");
            self.allocator.free(self.url);
            self.url = try self.allocator.dupe(u8, url);
            break :blk try self.allocator.dupe(u8, "<!DOCTYPE html><html><head><title></title></head><body></body></html>");
        };
        defer self.allocator.free(html);
        try self.setContent(html);
        self.browser.runtime.event_bus.emit(.{ .page_navigated = .{ .url = self.url } });
        self.browser.runtime.notification.emit(.{ .kind = .page, .id = self.id }, .{ .page_navigated = .{ .url = self.url } });
    }

    pub fn navigateForReport(
        self: *Page,
        url: []const u8,
        opts: struct { html: ?[]const u8 = null },
        until: WaitUntil,
        timeout_ms: u32,
    ) !NavigationReport {
        try self.navigate(url, .{ .html = opts.html });
        try self.waitUntil(until, timeout_ms);
        return self.snapshotNavigationReport(url);
    }

    pub fn waitUntil(self: *Page, until: WaitUntil, timeout_ms: u32) !void {
        const poll_ms: u64 = if (timeout_ms <= 25) 1 else 25;
        var stable_complete_checks: u32 = 0;
        var elapsed_ms: u64 = 0;
        var saw_dom_content_loaded = false;
        var saw_load_completed = false;
        var saw_idle = false;
        const empty_events = [_]bun_bridge.LifecycleEvent{};

        while (true) {
            if (elapsed_ms > @as(u64, timeout_ms)) break;

            try self.scheduler.runDue(@intCast(elapsed_ms));
            var owns_events = true;
            const events = self.engine.drainLifecycleEvents() catch |err| switch (err) {
                error.UnsupportedBackendOnThisPlatform => blk: {
                    owns_events = false;
                    break :blk empty_events[0..];
                },
                else => {
                    try self.setLifecycleError(@errorName(err));
                    return err;
                },
            };
            defer {
                if (owns_events) {
                    for (events) |*event| event.deinit(self.allocator);
                    self.allocator.free(events);
                }
            }
            for (events) |event| {
                switch (event.kind) {
                    .navigation_started => {
                        self.clearLifecycleError();
                    },
                    .dom_content_loaded => saw_dom_content_loaded = true,
                    .load_completed => saw_load_completed = true,
                    .idle => saw_idle = true,
                    .navigation_failed, .selector_wait_failed, .backend_disconnected => {
                        if (event.message) |message| try self.setLifecycleError(message) else try self.setLifecycleError(@tagName(event.kind));
                        return self.lifecycleErrorAsError();
                    },
                }
            }
            self.syncFromEngine() catch |err| {
                try self.setLifecycleError(@errorName(err));
                return err;
            };
            if (self.last_lifecycle_error) |_| {
                return self.lifecycleErrorAsError();
            }
            const ready_state = self.ready_state;

            switch (until) {
                .dom_content_loaded => if (saw_dom_content_loaded or self.load_state != .parsing) return,
                .load => if (saw_load_completed or self.loaded or self.load_state == .complete) return,
                .idle => {
                    if (saw_idle and self.pending_work_items == 0 and !self.scheduler.hasPendingOneshot()) return;
                    if (self.loaded and self.pending_work_items == 0 and !self.scheduler.hasPendingOneshot()) return;
                    const stable_non_loading = !std.mem.eql(u8, ready_state, "loading");
                    if ((self.load_state == .complete or stable_non_loading) and self.pending_work_items == 0 and !self.scheduler.hasPendingOneshot()) {
                        stable_complete_checks += 1;
                        if (stable_complete_checks >= 2) return;
                    } else {
                        stable_complete_checks = 0;
                    }
                },
            }

            std.Thread.sleep(poll_ms * std.time.ns_per_ms);
            elapsed_ms += poll_ms;
        }
        try self.setLifecycleError("Timeout waiting for page readiness");
        return error.PageNotReady;
    }

    pub fn lastLifecycleError(self: *const Page) ?[]const u8 {
        return self.last_lifecycle_error;
    }

    pub fn eval(self: *Page, expr: []const u8) !JsValue {
        self.browser.runtime.event_bus.emit(.{ .page_evaluated = .{ .expr = expr } });
        self.browser.runtime.notification.emit(.{ .kind = .page, .id = self.id }, .{ .page_evaluated = .{ .expr = expr } });
        return self.engine.eval(expr);
    }

    pub fn evalString(self: *Page, expr: []const u8) ![]const u8 {
        var value = try self.eval(expr);
        defer value.deinit(self.allocator);
        return value.toOwnedString(self.allocator);
    }

    pub fn dumpHtml(self: *Page) ![]const u8 {
        const html = try self.engine.dumpHtml();
        var state = try self.engine.snapshot();
        defer state.deinit(self.allocator);
        try self.applyState(&state);
        return html;
    }

    pub fn querySelector(self: *Page, selector: []const u8) ?DomElement {
        const document = self.document.asConst() orelse return null;
        return document.querySelector(selector);
    }

    pub fn querySelectorAll(self: *Page, selector: []const u8) ![]DomElement {
        const document = self.document.asConst() orelse return error.NoDocument;
        return document.querySelectorAll(selector, self.allocator);
    }

    pub fn getElementById(self: *Page, id: []const u8) ?DomElement {
        const document = self.document.asConst() orelse return null;
        return document.getElementById(id);
    }

    pub fn closest(self: *Page, from_selector: []const u8, selector: []const u8) ?DomElement {
        const document = self.document.asConst() orelse return null;
        return document.closest(from_selector, selector);
    }

    pub fn fetch(self: *Page, url: []const u8) !Response {
        const resolved = try brozig_url.resolve(self.allocator, self.url, url);
        defer self.allocator.free(resolved);
        return self.loader.fetch(resolved);
    }

    pub fn fetchTextResolved(self: *Page, url: []const u8) ![]const u8 {
        const resolved = try brozig_url.resolve(self.allocator, self.url, url);
        defer self.allocator.free(resolved);
        return self.loader.fetchText(resolved);
    }

    pub fn getRect(self: *Page, selector: []const u8) !Rect {
        const rect = try self.engine.getRect(selector);
        return .{
            .x = rect.x,
            .y = rect.y,
            .width = rect.width,
            .height = rect.height,
        };
    }

    pub fn click(self: *Page, selector: []const u8) !void {
        var state = self.engine.click(selector) catch |err| {
            try self.setLifecycleError(@errorName(err));
            return err;
        };
        defer state.deinit(self.allocator);
        try self.applyState(&state);
    }

    pub fn focus(self: *Page, selector: []const u8) !void {
        var state = try self.engine.focus(selector);
        defer state.deinit(self.allocator);
        try self.applyState(&state);
    }

    pub fn typeText(self: *Page, selector: []const u8, text: []const u8) !void {
        var state = try self.engine.typeText(selector, text);
        defer state.deinit(self.allocator);
        try self.applyState(&state);
    }

    pub fn insertText(self: *Page, text: []const u8) !void {
        var state = try self.engine.insertText(text);
        defer state.deinit(self.allocator);
        try self.applyState(&state);
    }

    pub fn activeElement(self: *Page) ?DomElement {
        const active = self.engine.activeElement() catch return null;
        if (active) |element| {
            defer freeBridgeElement(self.allocator, &element);
            if (element.id) |id| {
                return self.getElementById(id);
            }
            return self.querySelector(element.tag_name);
        }
        return null;
    }

    pub fn waitForSelector(self: *Page, selector: []const u8, timeout_ms: u32) !void {
        var state = self.engine.waitForSelector(selector, timeout_ms) catch |err| {
            try self.setLifecycleError(@errorName(err));
            return err;
        };
        defer state.deinit(self.allocator);
        try self.applyState(&state);
    }

    pub fn setTimeoutScript(self: *Page, script: []const u8, delay_ms: u32) !void {
        const payload = try self.allocator.create(TimerPayload);
        payload.* = .{
            .page = self,
            .script = try self.allocator.dupe(u8, script),
        };
        try self.scheduler.addOneshot("page.timeout", delay_ms, payload, runTimerScript);
    }

    pub fn documentIsLoaded(self: *Page) void {
        if (self.load_state == .parsing) {
            self.load_state = .load;
        }
    }

    pub fn documentIsComplete(self: *Page) void {
        self.load_state = .complete;
        self.loaded = true;
    }

    pub fn syncFromEngine(self: *Page) !void {
        var state = try self.engine.snapshot();
        defer state.deinit(self.allocator);
        try self.applyState(&state);
    }

    pub fn snapshotNavigationReport(self: *Page, requested_url: []const u8) !NavigationReport {
        const title = try self.evalString("document.title");
        errdefer self.allocator.free(title);
        const ready_state = try self.allocator.dupe(u8, self.ready_state);
        errdefer self.allocator.free(ready_state);

        return .{
            .requested_url = try self.allocator.dupe(u8, requested_url),
            .final_url = try self.allocator.dupe(u8, self.url),
            .title = title,
            .ready_state = ready_state,
            .status = self.last_navigation_status,
            .content_type = if (self.last_navigation_content_type) |value| try self.allocator.dupe(u8, value) else null,
            .history_length = self.history.items.len,
            .history_index = self.history_index,
        };
    }

    pub fn back(self: *Page) !void {
        var state = self.engine.back() catch |err| {
            try self.setLifecycleError(@errorName(err));
            return err;
        };
        defer state.deinit(self.allocator);
        try self.applyState(&state);
    }

    pub fn forward(self: *Page) !void {
        var state = self.engine.forward() catch |err| {
            try self.setLifecycleError(@errorName(err));
            return err;
        };
        defer state.deinit(self.allocator);
        try self.applyState(&state);
    }

    pub fn reload(self: *Page) !void {
        var state = self.engine.reload() catch |err| {
            try self.setLifecycleError(@errorName(err));
            return err;
        };
        defer state.deinit(self.allocator);
        try self.applyState(&state);
    }

    pub fn startCdpServer(self: *Page, host: []const u8, port: u16) ![]const u8 {
        var info = try self.engine.startCdpServer(host, port);
        defer info.deinit(self.allocator);
        return self.allocator.dupe(u8, info.ws_url);
    }

    pub fn applyState(self: *Page, state: *const bun_bridge.State) !void {
        if (self.document.asMut()) |doc| {
            doc.deinit();
            self.document.value = null;
        }
        self.document.value = try DomDocument.parse(self.allocator, state.html);

        self.allocator.free(self.url);
        self.url = try self.allocator.dupe(u8, state.url);
        if (self.ready_state.len != 0) self.allocator.free(self.ready_state);
        self.ready_state = try self.allocator.dupe(u8, state.ready_state);
        if (state.last_error) |value| {
            try self.setLifecycleError(value);
        } else {
            self.clearLifecycleError();
        }
        self.pending_work_items = state.pending_work_items;
        self.updateLoadStateFromReadyState();

        try self.syncHistoryFromState(state);

        self.local_storage.clear();
        for (state.local_storage) |entry| {
            try self.local_storage.setItem(entry.key, entry.value);
        }
        self.session_storage.clear();
        for (state.session_storage) |entry| {
            try self.session_storage.setItem(entry.key, entry.value);
        }

        self.loaded = self.load_state == .complete;
    }

    fn updateLoadStateFromReadyState(self: *Page) void {
        if (std.mem.eql(u8, self.ready_state, "complete")) {
            self.documentIsComplete();
            return;
        }
        if (std.mem.eql(u8, self.ready_state, "interactive")) {
            self.documentIsLoaded();
            self.loaded = false;
            return;
        }
        self.load_state = .parsing;
        self.loaded = false;
    }

    fn syncHistoryFromState(self: *Page, state: *const bun_bridge.State) !void {
        for (self.history.items) |entry| self.allocator.free(entry);
        self.history.clearRetainingCapacity();

        if (state.history_urls.len != 0) {
            for (state.history_urls) |entry| {
                try self.history.append(self.allocator, try self.allocator.dupe(u8, entry));
            }
        } else if (state.history_length != 0) {
            var i: usize = 0;
            while (i < state.history_length) : (i += 1) {
                try self.history.append(self.allocator, try self.allocator.dupe(u8, state.url));
            }
        } else {
            try self.history.append(self.allocator, try self.allocator.dupe(u8, state.url));
        }

        if (self.history.items.len == 0) {
            self.history_index = 0;
        } else {
            self.history_index = @min(state.history_index, self.history.items.len - 1);
        }
    }

    fn runPageTasks(_: *anyopaque) !?u32 {
        return 1;
    }

    fn clearLifecycleError(self: *Page) void {
        if (self.last_lifecycle_error) |value| {
            self.allocator.free(value);
            self.last_lifecycle_error = null;
        }
    }

    fn setLifecycleError(self: *Page, message: []const u8) !void {
        self.clearLifecycleError();
        self.last_lifecycle_error = try self.allocator.dupe(u8, message);
    }

    fn lifecycleErrorAsError(self: *Page) anyerror {
        const message = self.last_lifecycle_error orelse return error.PageNotReady;
        if (std.mem.eql(u8, message, "Timeout") or std.mem.indexOf(u8, message, "timeout") != null) return error.Timeout;
        if (std.mem.eql(u8, message, "SelectorNotFound")) return error.SelectorNotFound;
        if (std.mem.eql(u8, message, "selector_wait_failed")) return error.Timeout;
        if (std.mem.eql(u8, message, "NavigationFailed") or std.mem.startsWith(u8, message, "NavigationFailed:")) return error.NavigationFailed;
        if (std.mem.eql(u8, message, "navigation_failed")) return error.NavigationFailed;
        if (std.mem.eql(u8, message, "backend_disconnected")) return error.BackendBridgeUnavailable;
        if (std.mem.eql(u8, message, "BackendBridgeUnavailable")) return error.BackendBridgeUnavailable;
        if (std.mem.eql(u8, message, "BackendProtocolError")) return error.BackendProtocolError;
        return error.PageNotReady;
    }

    fn freeBridgeElement(allocator: std.mem.Allocator, element: *const bun_bridge.Element) void {
        allocator.free(element.tag_name);
        if (element.id) |id| allocator.free(id);
        if (element.class_name) |class_name| allocator.free(class_name);
        allocator.free(element.text_content);
        allocator.free(element.inner_html);
        for (element.attributes) |attr| {
            allocator.free(attr.name);
            allocator.free(attr.value);
        }
        allocator.free(element.attributes);
    }

    const TimerPayload = struct {
        page: *Page,
        script: []const u8,
    };

    fn runTimerScript(ctx: *anyopaque) !?u32 {
        const payload: *TimerPayload = @ptrCast(@alignCast(ctx));
        defer {
            payload.page.allocator.free(payload.script);
            payload.page.allocator.destroy(payload);
        }

        var state = try payload.page.engine.exec(payload.script);
        defer state.deinit(payload.page.allocator);
        try payload.page.applyState(&state);
        payload.page.documentIsComplete();
        return null;
    }
};

test "page can navigate, query, and eval" {
    var runtime = try @import("../runtime/runtime.zig").Runtime.init(std.testing.allocator, .{ .backend = .bun });
    defer runtime.deinit();

    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();

    const page = try browser.newPage(.{});
    try page.navigate("about:test", .{
        .html = "<!DOCTYPE html><html><head><title>brozig</title></head><body><main id=\"app\">Hello</main></body></html>",
    });
    try page.waitUntil(.load, 10);

    const title = try page.evalString("document.title");
    defer std.testing.allocator.free(title);
    try std.testing.expectEqualStrings("brozig", title);

    const app = page.querySelector("#app").?;
    try std.testing.expectEqualStrings("Hello", app.text_content);

    const href = try page.evalString("location.href");
    defer std.testing.allocator.free(href);
    try std.testing.expectEqualStrings("about:test", href);

    const html = try page.dumpHtml();
    defer std.testing.allocator.free(html);
    try std.testing.expect(std.mem.indexOf(u8, html, "<main id=\"app\">Hello</main>") != null);
}

test "page processes inline and external scripts with storage and timers" {
    const cwd = std.fs.cwd();
    const script_path = "brozig-test-script.js";
    defer cwd.deleteFile(script_path) catch {};
    try cwd.writeFile(.{
        .sub_path = script_path,
        .data = "document.querySelector(\"#app\").textContent = \"external\"; localStorage.setItem(\"k\", \"v\")",
    });

    const abs = try cwd.realpathAlloc(std.testing.allocator, script_path);
    defer std.testing.allocator.free(abs);

    const normalized = try std.mem.replaceOwned(u8, std.testing.allocator, abs, "\\", "/");
    defer std.testing.allocator.free(normalized);

    const html = try std.fmt.allocPrint(
        std.testing.allocator,
        "<!DOCTYPE html><html><head><title>before</title><script>document.title = \"after\"</script><script src=\"file:///{s}\" defer></script><script async>sessionStorage.setItem(\"s\", \"1\")</script></head><body><main id=\"app\">init</main></body></html>",
        .{normalized},
    );
    defer std.testing.allocator.free(html);

    var runtime = try @import("../runtime/runtime.zig").Runtime.init(std.testing.allocator, .{ .backend = .bun });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});
    try page.navigate("about:scripted", .{ .html = html });
    try page.waitUntil(.idle, 10);

    const title = try page.evalString("document.title");
    defer std.testing.allocator.free(title);
    try std.testing.expectEqualStrings("after", title);
    try std.testing.expectEqualStrings("v", page.local_storage.getItem("k").?);
    try std.testing.expectEqualStrings("1", page.session_storage.getItem("s").?);
    try std.testing.expectEqualStrings("external", page.querySelector("#app").?.text_content);
}

test "page history back forward reload" {
    var runtime = try @import("../runtime/runtime.zig").Runtime.init(std.testing.allocator, .{ .backend = .bun });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});

    try page.navigate("data:text/html,%3Chtml%3E%3Chead%3E%3Ctitle%3Eone%3C/title%3E%3C/head%3E%3Cbody%3E1%3C/body%3E%3C/html%3E", .{});
    try page.navigate("data:text/html,%3Chtml%3E%3Chead%3E%3Ctitle%3Etwo%3C/title%3E%3C/head%3E%3Cbody%3E2%3C/body%3E%3C/html%3E", .{});
    const title = try page.evalString("document.title");
    defer std.testing.allocator.free(title);
    try std.testing.expectEqualStrings("two", title);

    try page.back();
    const title_back = try page.evalString("document.title");
    defer std.testing.allocator.free(title_back);
    try std.testing.expectEqualStrings("one", title_back);

    try page.forward();
    const title_forward = try page.evalString("document.title");
    defer std.testing.allocator.free(title_forward);
    try std.testing.expectEqualStrings("two", title_forward);
    try std.testing.expectEqual(@as(usize, 3), page.history.items.len);
    try std.testing.expectEqual(@as(usize, 2), page.history_index);
    try std.testing.expectEqualStrings("about:blank", page.history.items[0]);
    try std.testing.expectEqualStrings("data:text/html,%3Chtml%3E%3Chead%3E%3Ctitle%3Eone%3C/title%3E%3C/head%3E%3Cbody%3E1%3C/body%3E%3C/html%3E", page.history.items[1]);
    try std.testing.expectEqualStrings("data:text/html,%3Chtml%3E%3Chead%3E%3Ctitle%3Etwo%3C/title%3E%3C/head%3E%3Cbody%3E2%3C/body%3E%3C/html%3E", page.history.items[2]);
}

test "page automation click type and rect" {
    var runtime = try @import("../runtime/runtime.zig").Runtime.init(std.testing.allocator, .{ .backend = .bun });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});

    try page.navigate("about:auto", .{
        .html = "<!DOCTYPE html><html><head><title>auto</title></head><body><a id=\"go\" href=\"data:text/html,%3Chtml%3E%3Chead%3E%3Ctitle%3Enext%3C/title%3E%3C/head%3E%3Cbody%3Eok%3C/body%3E%3C/html%3E\">Go</a><input id=\"name\" value=\"\"><button id=\"btn\">Click</button></body></html>",
    });

    const rect = try page.getRect("#btn");
    try std.testing.expectEqual(@as(i32, 100), rect.width);

    try page.typeText("#name", "usef");
    try page.focus("#name");
    try page.insertText("-typed");
    const typed_html = try page.dumpHtml();
    defer std.testing.allocator.free(typed_html);
    try std.testing.expect(std.mem.indexOf(u8, typed_html, "value=\"usef-typed\"") != null);

    try page.click("#btn");
    try std.testing.expectEqualStrings("true", page.querySelector("#btn").?.getAttribute("data-brozig-clicked").?);
}

test "page exposes closest matching" {
    var runtime = try @import("../runtime/runtime.zig").Runtime.init(std.testing.allocator, .{ .backend = .bun });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});

    try page.navigate("about:closest", .{
        .html = "<!DOCTYPE html><html><body><div id=\"outer\" class=\"container\"><div id=\"inner\" class=\"box\"><p id=\"paragraph\" class=\"text\">Content</p></div></div></body></html>",
    });

    const closest = page.closest("#paragraph", ".container").?;
    try std.testing.expectEqualStrings("outer", closest.id.?);
}

test "page fails explicitly on unsupported v8_netsurf backend" {
    var runtime = try @import("../runtime/runtime.zig").Runtime.init(std.testing.allocator, .{ .backend = .v8_netsurf });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();

    try std.testing.expectError(error.UnsupportedBackendOnThisPlatform, browser.newPage(.{}));
}

test "page records lifecycle error for failed navigation" {
    var runtime = try @import("../runtime/runtime.zig").Runtime.init(std.testing.allocator, .{ .backend = .bun });
    defer runtime.deinit();
    const browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});

    try std.testing.expectError(error.NavigationFailed, page.navigate("http://127.0.0.1:1/does-not-exist", .{}));
    try std.testing.expect(page.lastLifecycleError() != null);
}

test "page records lifecycle error for selector timeout" {
    var runtime = try @import("../runtime/runtime.zig").Runtime.init(std.testing.allocator, .{ .backend = .bun });
    defer runtime.deinit();
    const browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});

    try page.navigate("about:timeout", .{ .html = "<!DOCTYPE html><html><body><div id=\"existing\"></div></body></html>" });
    try std.testing.expectError(error.Timeout, page.waitForSelector("#missing", 25));
    try std.testing.expect(page.lastLifecycleError() != null);
}

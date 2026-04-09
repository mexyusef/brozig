const std = @import("std");
const Backend = @import("../backend/backend.zig").Backend;
const bun_bridge = @import("bun_bridge.zig");

pub const JsValueTag = enum {
    string,
    number,
    boolean,
    null,
};

pub const JsValue = union(JsValueTag) {
    string: []const u8,
    number: f64,
    boolean: bool,
    null: void,

    pub fn toOwnedString(self: JsValue, allocator: std.mem.Allocator) ![]const u8 {
        return switch (self) {
            .string => |value| allocator.dupe(u8, value),
            .number => |value| std.fmt.allocPrint(allocator, "{d}", .{value}),
            .boolean => |value| allocator.dupe(u8, if (value) "true" else "false"),
            .null => allocator.dupe(u8, "null"),
        };
    }

    pub fn deinit(self: *JsValue, allocator: std.mem.Allocator) void {
        switch (self.*) {
            .string => |value| allocator.free(value),
            else => {},
        }
    }
};

pub const Engine = struct {
    allocator: std.mem.Allocator,
    backend: Backend,

    pub fn init(allocator: std.mem.Allocator, kind: @import("../config.zig").BackendKind) !Engine {
        return .{
            .allocator = allocator,
            .backend = try Backend.init(allocator, kind),
        };
    }

    pub fn deinit(self: *Engine) void {
        self.backend.deinit();
    }

    pub fn initPage(self: *Engine, url: []const u8, html: []const u8) !bun_bridge.State {
        return self.backend.initPage(url, html);
    }

    pub fn setContent(self: *Engine, url: []const u8, html: []const u8) !bun_bridge.State {
        return self.backend.setContent(url, html);
    }

    pub fn snapshot(self: *Engine) !bun_bridge.State {
        return self.backend.snapshot();
    }

    pub fn eval(self: *Engine, expr: []const u8) !JsValue {
        return switch (try self.backend.eval(expr)) {
            .string => |value| .{ .string = value },
            .number => |value| .{ .number = value },
            .boolean => |value| .{ .boolean = value },
            .null => .{ .null = {} },
        };
    }

    pub fn exec(self: *Engine, script: []const u8) !bun_bridge.State {
        return self.backend.exec(script);
    }

    pub fn dumpHtml(self: *Engine) ![]const u8 {
        return self.backend.dumpHtml();
    }

    pub fn querySelector(self: *Engine, selector: []const u8) !?bun_bridge.Element {
        return self.backend.querySelector(selector);
    }

    pub fn querySelectorAll(self: *Engine, selector: []const u8) ![]bun_bridge.Element {
        return self.backend.querySelectorAll(selector);
    }

    pub fn activeElement(self: *Engine) !?bun_bridge.Element {
        return self.backend.activeElement();
    }

    pub fn click(self: *Engine, selector: []const u8) !bun_bridge.State {
        return self.backend.click(selector);
    }

    pub fn focus(self: *Engine, selector: []const u8) !bun_bridge.State {
        return self.backend.focus(selector);
    }

    pub fn typeText(self: *Engine, selector: []const u8, text: []const u8) !bun_bridge.State {
        return self.backend.typeText(selector, text);
    }

    pub fn insertText(self: *Engine, text: []const u8) !bun_bridge.State {
        return self.backend.insertText(text);
    }

    pub fn waitForSelector(self: *Engine, selector: []const u8, timeout_ms: u32) !bun_bridge.State {
        return self.backend.waitForSelector(selector, timeout_ms);
    }

    pub fn drainLifecycleEvents(self: *Engine) ![]bun_bridge.LifecycleEvent {
        return self.backend.drainLifecycleEvents();
    }

    pub fn getRect(self: *Engine, selector: []const u8) !bun_bridge.Rect {
        return self.backend.getRect(selector);
    }

    pub fn back(self: *Engine) !bun_bridge.State {
        return self.backend.back();
    }

    pub fn forward(self: *Engine) !bun_bridge.State {
        return self.backend.forward();
    }

    pub fn reload(self: *Engine) !bun_bridge.State {
        return self.backend.reload();
    }

    pub fn startCdpServer(self: *Engine, host: []const u8, port: u16) !bun_bridge.CdpInfo {
        return self.backend.startCdpServer(host, port);
    }

    pub fn autoExecutesScripts(self: *const Engine) bool {
        return self.backend.autoExecutesScripts();
    }
};

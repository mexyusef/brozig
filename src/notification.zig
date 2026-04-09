const std = @import("std");

pub const ScopeKind = enum {
    runtime,
    browser,
    session,
    page,
};

pub const Scope = struct {
    kind: ScopeKind,
    id: usize = 0,
};

pub const EventType = enum {
    runtime_started,
    browser_created,
    session_created,
    page_created,
    page_navigated,
    page_loaded,
    page_evaluated,
    page_closed,
};

pub const Event = union(EventType) {
    runtime_started: void,
    browser_created: struct { name: []const u8 },
    session_created: struct { id: usize },
    page_created: struct { url: []const u8 },
    page_navigated: struct { url: []const u8 },
    page_loaded: struct { url: []const u8 },
    page_evaluated: struct { expr: []const u8 },
    page_closed: void,
};

pub const Message = struct {
    scope: Scope,
    event: Event,
};

pub const ListenerFn = *const fn (ctx: *anyopaque, message: Message) void;

pub const Listener = struct {
    scope: Scope,
    ctx: *anyopaque,
    callback: ListenerFn,
};

pub const Notification = struct {
    allocator: std.mem.Allocator,
    listeners: std.ArrayListUnmanaged(Listener) = .{},

    pub fn init(allocator: std.mem.Allocator) Notification {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Notification) void {
        self.listeners.deinit(self.allocator);
    }

    pub fn subscribe(self: *Notification, scope: Scope, ctx: *anyopaque, callback: ListenerFn) !void {
        try self.listeners.append(self.allocator, .{
            .scope = scope,
            .ctx = ctx,
            .callback = callback,
        });
    }

    pub fn emit(self: *Notification, scope: Scope, event: Event) void {
        const message = Message{ .scope = scope, .event = event };
        for (self.listeners.items) |listener| {
            if (listener.scope.kind == scope.kind and listener.scope.id == scope.id) {
                listener.callback(listener.ctx, message);
            }
        }
    }
};

test "notification scopes listeners" {
    const T = struct {
        count: usize = 0,

        fn onMessage(ctx: *anyopaque, _: Message) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.count += 1;
        }
    };

    var gpa = std.heap.DebugAllocator(.{}){};
    const allocator = gpa.allocator();
    defer _ = gpa.deinit();

    var notification = Notification.init(allocator);
    defer notification.deinit();

    var state = T{};
    try notification.subscribe(.{ .kind = .browser, .id = 2 }, &state, T.onMessage);
    notification.emit(.{ .kind = .browser, .id = 1 }, .{ .browser_created = .{ .name = "a" } });
    notification.emit(.{ .kind = .browser, .id = 2 }, .{ .browser_created = .{ .name = "b" } });

    try std.testing.expectEqual(@as(usize, 1), state.count);
}

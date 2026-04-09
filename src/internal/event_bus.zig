const std = @import("std");

pub const EventType = enum {
    runtime_started,
    browser_created,
    page_created,
    page_navigated,
    page_loaded,
    page_evaluated,
    page_closed,
};

pub const Event = union(EventType) {
    runtime_started: void,
    browser_created: struct { name: []const u8 },
    page_created: struct { url: []const u8 },
    page_navigated: struct { url: []const u8 },
    page_loaded: struct { url: []const u8 },
    page_evaluated: struct { expr: []const u8 },
    page_closed: void,
};

pub const EventFn = *const fn (ctx: *anyopaque, event: Event) void;

pub const Listener = struct {
    ctx: *anyopaque,
    callback: EventFn,
};

pub const EventBus = struct {
    allocator: std.mem.Allocator,
    listeners: std.ArrayListUnmanaged(Listener) = .{},

    pub fn init(allocator: std.mem.Allocator) EventBus {
        return .{
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *EventBus) void {
        self.listeners.deinit(self.allocator);
    }

    pub fn subscribe(self: *EventBus, ctx: *anyopaque, callback: EventFn) !void {
        try self.listeners.append(self.allocator, .{
            .ctx = ctx,
            .callback = callback,
        });
    }

    pub fn emit(self: *EventBus, event: Event) void {
        for (self.listeners.items) |listener| {
            listener.callback(listener.ctx, event);
        }
    }
};

test "event bus emits to listeners" {
    const T = struct {
        count: usize = 0,

        fn onEvent(ctx: *anyopaque, _: Event) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.count += 1;
        }
    };

    var gpa = std.heap.DebugAllocator(.{}){};
    const allocator = gpa.allocator();
    defer _ = gpa.deinit();

    var bus = EventBus.init(allocator);
    defer bus.deinit();

    var state = T{};
    try bus.subscribe(&state, T.onEvent);
    bus.emit(.{ .runtime_started = {} });

    try std.testing.expectEqual(@as(usize, 1), state.count);
}

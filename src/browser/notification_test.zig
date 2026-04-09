const std = @import("std");

const Runtime = @import("../runtime/runtime.zig").Runtime;
const NotificationMessage = @import("../notification.zig").Message;

test "runtime notifications are scoped to the selected browser" {
    const T = struct {
        seen: usize = 0,

        fn onMessage(ctx: *anyopaque, _: NotificationMessage) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.seen += 1;
        }
    };

    var runtime = try Runtime.init(std.testing.allocator, .{ .backend = .bun });
    defer runtime.deinit();

    var browser_a = try runtime.newBrowser(.{ .name = "a" });
    defer browser_a.deinit();
    var browser_b = try runtime.newBrowser(.{ .name = "b" });
    defer browser_b.deinit();

    var state = T{};
    try runtime.notification.subscribe(.{ .kind = .browser, .id = browser_b.id }, &state, T.onMessage);

    _ = try browser_a.newPage(.{});
    _ = try browser_b.newPage(.{});

    try std.testing.expectEqual(@as(usize, 1), state.seen);
}

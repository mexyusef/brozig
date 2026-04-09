const std = @import("std");

const Runtime = @import("../runtime/runtime.zig").Runtime;
const Runner = @import("runner.zig").Runner;

test "runner waits for function truthiness" {
    var runtime = try Runtime.init(std.testing.allocator, .{ .backend = .bun });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});
    try page.navigate("about:runner", .{
        .html = "<!DOCTYPE html><html><head><title>runner</title></head><body><main id=\"app\">ready</main></body></html>",
    });

    var runner = Runner.init(page);
    try runner.waitForFunction("document.querySelector('#app') !== null", 500);
}

test "runner can navigate and report lifecycle state" {
    var runtime = try Runtime.init(std.testing.allocator, .{ .backend = .bun });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});
    var runner = Runner.init(page);

    var report = try runner.navigate(
        "data:text/html,%3Chtml%3E%3Chead%3E%3Ctitle%3Erunner-nav%3C/title%3E%3C/head%3E%3Cbody%3Eok%3C/body%3E%3C/html%3E",
        .load,
        500,
    );
    defer report.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("runner-nav", report.title);
    try std.testing.expectEqualStrings("complete", report.ready_state);
    try std.testing.expectEqual(@as(u16, 200), report.status);
    try std.testing.expect(report.content_type != null);
}

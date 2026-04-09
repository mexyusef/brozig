const std = @import("std");
const brozig = @import("brozig");

pub fn main() !void {
    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();

    var args = try std.process.argsWithAllocator(gpa.allocator());
    defer args.deinit();
    _ = args.next();
    const backend_arg = args.next();
    const backend = if (backend_arg) |value|
        std.meta.stringToEnum(brozig.BackendKind, value) orelse .auto
    else
        brozig.BackendKind.auto;

    var runtime = try brozig.Runtime.init(gpa.allocator(), .{ .backend = backend });
    defer runtime.deinit();

    var browser = try runtime.newBrowser(.{ .name = "example" });
    defer browser.deinit();

    const page = try browser.newPage(.{});
    try page.navigate("about:example", .{
        .html = "<!DOCTYPE html><html><head><title>brozig example</title></head><body><main id=\"app\" class=\"hero\">Hello brozig</main></body></html>",
    });
    try page.waitUntil(.load, 100);

    const title = try page.evalString("document.title");
    defer gpa.allocator().free(title);

    const html = try page.dumpHtml();
    defer gpa.allocator().free(html);

    std.debug.print("title: {s}\n", .{title});
    std.debug.print("html: {s}\n", .{html});
}

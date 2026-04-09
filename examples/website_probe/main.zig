const std = @import("std");
const brozig = @import("brozig");

pub fn main() !void {
    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    var args = try std.process.argsWithAllocator(allocator);
    defer args.deinit();
    _ = args.next();

    const backend_arg = args.next();
    const url_arg = args.next() orelse "https://example.com";

    const backend = if (backend_arg) |value|
        std.meta.stringToEnum(brozig.BackendKind, value) orelse brozig.BackendKind.auto
    else
        brozig.BackendKind.auto;

    var runtime = try brozig.Runtime.init(allocator, .{ .backend = backend });
    defer runtime.deinit();

    var browser = try runtime.newBrowser(.{ .name = "website-probe" });
    defer browser.deinit();

    const page = try browser.newPage(.{});
    try page.navigate(url_arg, .{});
    try page.waitUntil(.idle, 500);

    const title = try page.evalString("document.title");
    defer allocator.free(title);

    const html = try page.dumpHtml();
    defer allocator.free(html);

    const snippet_len = @min(html.len, 280);
    const snippet = html[0..snippet_len];

    std.debug.print(
        "{{\"requested_backend\":\"{s}\",\"resolved_backend\":\"{s}\",\"url\":\"{s}\",\"title\":\"{s}\",\"html_len\":{d},\"html_prefix\":\"{s}\"}}\n",
        .{
            @tagName(backend),
            @tagName(runtime.config.backend),
            url_arg,
            title,
            html.len,
            snippet,
        },
    );
}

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
    const limit_arg = args.next();

    const backend = if (backend_arg) |value|
        std.meta.stringToEnum(brozig.BackendKind, value) orelse brozig.BackendKind.webview2
    else
        brozig.BackendKind.webview2;

    const limit = if (limit_arg) |value|
        std.fmt.parseInt(u32, value, 10) catch 20
    else
        20;

    var runtime = try brozig.Runtime.init(allocator, .{ .backend = backend });
    defer runtime.deinit();

    var browser = try runtime.newBrowser(.{ .name = "nytimes-extract" });
    defer browser.deinit();

    var result = try brozig.ArticleExtractor.extractFromUrls(allocator, browser, &.{"https://www.nytimes.com"}, runtime.config.backend, .{
        .limit = limit,
        .site_kind = .nytimes,
    });
    defer result.deinit(allocator);

    const json = try result.renderJson(allocator);
    defer allocator.free(json);

    try std.fs.File.stdout().writeAll(json);
    try std.fs.File.stdout().writeAll("\n");
}

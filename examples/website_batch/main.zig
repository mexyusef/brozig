const std = @import("std");
const brozig = @import("brozig");

const targets = [_][]const u8{
    "https://example.com",
    "https://www.nytimes.com",
    "https://www.scmp.com",
};

pub fn main() !void {
    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    var args = try std.process.argsWithAllocator(allocator);
    defer args.deinit();
    _ = args.next();

    const backend_arg = args.next();
    const backend = if (backend_arg) |value|
        std.meta.stringToEnum(brozig.BackendKind, value) orelse brozig.BackendKind.auto
    else
        brozig.BackendKind.auto;

    var runtime = try brozig.Runtime.init(allocator, .{ .backend = backend });
    defer runtime.deinit();

    var browser = try runtime.newBrowser(.{ .name = "website-batch" });
    defer browser.deinit();

    for (targets) |url| {
        const page = try browser.newPage(.{});
        page.navigate(url, .{}) catch |err| {
            std.debug.print(
                "{{\"requested_backend\":\"{s}\",\"resolved_backend\":\"{s}\",\"url\":\"{s}\",\"ok\":false,\"error\":\"{s}\"}}\n",
                .{
                    @tagName(backend),
                    @tagName(runtime.config.backend),
                    url,
                    @errorName(err),
                },
            );
            continue;
        };
        page.waitUntil(.idle, 800) catch {};

        const title = page.evalString("document.title") catch |err| {
            std.debug.print(
                "{{\"requested_backend\":\"{s}\",\"resolved_backend\":\"{s}\",\"url\":\"{s}\",\"ok\":false,\"error\":\"{s}\"}}\n",
                .{
                    @tagName(backend),
                    @tagName(runtime.config.backend),
                    url,
                    @errorName(err),
                },
            );
            continue;
        };
        defer allocator.free(title);

        const html = page.dumpHtml() catch |err| {
            std.debug.print(
                "{{\"requested_backend\":\"{s}\",\"resolved_backend\":\"{s}\",\"url\":\"{s}\",\"ok\":false,\"error\":\"{s}\"}}\n",
                .{
                    @tagName(backend),
                    @tagName(runtime.config.backend),
                    url,
                    @errorName(err),
                },
            );
            continue;
        };
        defer allocator.free(html);

        std.debug.print(
            "{{\"requested_backend\":\"{s}\",\"resolved_backend\":\"{s}\",\"url\":\"{s}\",\"ok\":true,\"title\":\"{s}\",\"html_len\":{d}}}\n",
            .{
                @tagName(backend),
                @tagName(runtime.config.backend),
                url,
                title,
                html.len,
            },
        );
    }
}

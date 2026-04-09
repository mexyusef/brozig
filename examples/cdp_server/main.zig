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
    const backend = if (backend_arg) |value|
        std.meta.stringToEnum(brozig.BackendKind, value) orelse brozig.BackendKind.bun
    else
        brozig.BackendKind.bun;

    var runtime = try brozig.Runtime.init(allocator, .{ .backend = backend });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{ .name = "cdp" });
    defer browser.deinit();
    const page = try browser.newPage(.{});
    try page.navigate("about:cdp", .{
        .html = "<!DOCTYPE html><html><head><title>brozig cdp</title></head><body><main id=\"app\">ready</main></body></html>",
    });

    var server = brozig.CdpServer.init(allocator, page);
    const address = try std.net.Address.parseIp("127.0.0.1", 9333);
    try server.serve(address);
}

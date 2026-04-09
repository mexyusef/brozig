const std = @import("std");
const brozig = @import("brozig");

pub fn main() !void {
    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    var args = try std.process.argsWithAllocator(allocator);
    defer args.deinit();

    _ = args.next();
    const backend_arg = args.next() orelse "auto";
    const host = args.next() orelse "127.0.0.1";
    const port_arg = args.next() orelse "9222";

    const backend = std.meta.stringToEnum(brozig.BackendKind, backend_arg) orelse brozig.BackendKind.auto;
    const port = try std.fmt.parseUnsigned(u16, port_arg, 10);

    var app = try brozig.ServeApp.init(allocator, .{
        .backend = backend,
        .browser_name = "brozig-serve",
        .host = host,
        .port = port,
        .initial_html = "<!DOCTYPE html><html><head><title>brozig serve</title></head><body><main id=\"app\">ready</main></body></html>",
    });
    defer app.deinit();

    try app.serve();
}

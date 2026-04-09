const std = @import("std");
const brozig = @import("brozig");

pub fn main() !void {
    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();

    var args = try std.process.argsWithAllocator(gpa.allocator());
    defer args.deinit();

    _ = args.next();
    const backend_name = args.next() orelse "bun";
    const backend = std.meta.stringToEnum(brozig.BackendKind, backend_name) orelse {
        std.debug.print("unknown backend: {s}\n", .{backend_name});
        std.process.exit(1);
    };

    var stdout_buffer: [4096]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buffer);
    try brozig.BackendDiagnostics.writeCompletionReport(gpa.allocator(), &stdout_writer.interface, backend);
    try stdout_writer.interface.flush();
}

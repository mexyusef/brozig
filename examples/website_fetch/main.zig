const std = @import("std");
const brozig = @import("brozig");

pub fn main() !void {
    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    var args = try std.process.argsWithAllocator(allocator);
    defer args.deinit();
    _ = args.next();

    const first_url = args.next() orelse "https://example.com";

    var client = brozig.HttpClient.init(allocator, "brozig-fetch/0.1", false, null);
    defer client.deinit();

    try fetchAndPrint(&client, first_url);
    while (args.next()) |url| {
        try fetchAndPrint(&client, url);
    }
}

fn fetchAndPrint(client: *brozig.HttpClient, url: []const u8) !void {
    var response = try client.fetch(url);
    defer response.deinit();

    const title = extractTitle(response.body) orelse "";
    std.debug.print(
        "{{\"url\":\"{s}\",\"status\":{d},\"title\":\"{s}\",\"body_len\":{d}}}\n",
        .{
            url,
            response.status,
            title,
            response.body.len,
        },
    );
}

fn extractTitle(html: []const u8) ?[]const u8 {
    const open = std.mem.indexOf(u8, html, "<title") orelse return null;
    const open_end = std.mem.indexOfScalarPos(u8, html, open, '>') orelse return null;
    const close = std.mem.indexOfPos(u8, html, open_end + 1, "</title>") orelse return null;
    return std.mem.trim(u8, html[open_end + 1 .. close], &std.ascii.whitespace);
}

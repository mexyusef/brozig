const std = @import("std");

pub fn isAbsolute(url: []const u8) bool {
    return std.mem.indexOf(u8, url, "://") != null or
        std.mem.startsWith(u8, url, "data:") or
        std.mem.startsWith(u8, url, "about:");
}

pub fn resolve(allocator: std.mem.Allocator, base: []const u8, url: []const u8) ![]const u8 {
    if (isAbsolute(url)) return allocator.dupe(u8, url);

    if (std.mem.startsWith(u8, base, "file://")) {
        const base_path = base["file://".len..];
        const slash = std.mem.lastIndexOfScalar(u8, base_path, '/') orelse return std.fmt.allocPrint(allocator, "file:///{s}", .{url});
        const prefix = base[0 .. "file://".len + slash + 1];
        return std.fmt.allocPrint(allocator, "{s}{s}", .{ prefix, url });
    }

    if (std.mem.indexOf(u8, base, "://")) |scheme_idx| {
        const path_start = std.mem.indexOfPos(u8, base, scheme_idx + 3, "/") orelse return std.fmt.allocPrint(allocator, "{s}/{s}", .{ base, url });
        const last_slash = std.mem.lastIndexOfScalar(u8, base, '/') orelse path_start;
        const prefix = if (last_slash < path_start) base[0 .. path_start + 1] else base[0 .. last_slash + 1];
        return std.fmt.allocPrint(allocator, "{s}{s}", .{ prefix, url });
    }

    return allocator.dupe(u8, url);
}

test "resolve relative url" {
    const resolved = try resolve(std.testing.allocator, "https://example.com/app/index.html", "main.js");
    defer std.testing.allocator.free(resolved);
    try std.testing.expectEqualStrings("https://example.com/app/main.js", resolved);
}

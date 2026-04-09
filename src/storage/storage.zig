const std = @import("std");

pub const Storage = struct {
    allocator: std.mem.Allocator,
    entries: std.StringHashMapUnmanaged([]const u8) = .{},

    pub fn init(allocator: std.mem.Allocator) Storage {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Storage) void {
        var it = self.entries.iterator();
        while (it.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.free(entry.value_ptr.*);
        }
        self.entries.deinit(self.allocator);
    }

    pub fn getItem(self: *const Storage, key: []const u8) ?[]const u8 {
        return self.entries.get(key);
    }

    pub fn setItem(self: *Storage, key: []const u8, value: []const u8) !void {
        const gop = try self.entries.getOrPut(self.allocator, key);
        if (gop.found_existing) {
            self.allocator.free(gop.value_ptr.*);
        } else {
            gop.key_ptr.* = try self.allocator.dupe(u8, key);
        }
        gop.value_ptr.* = try self.allocator.dupe(u8, value);
    }

    pub fn removeItem(self: *Storage, key: []const u8) void {
        const removed = self.entries.fetchRemove(key) orelse return;
        self.allocator.free(removed.key);
        self.allocator.free(removed.value);
    }

    pub fn clear(self: *Storage) void {
        var it = self.entries.iterator();
        while (it.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.free(entry.value_ptr.*);
        }
        self.entries.clearRetainingCapacity();
    }
};

test "storage set get remove" {
    var storage = Storage.init(std.testing.allocator);
    defer storage.deinit();

    try storage.setItem("hello", "world");
    try std.testing.expectEqualStrings("world", storage.getItem("hello").?);
    storage.removeItem("hello");
    try std.testing.expect(storage.getItem("hello") == null);
}

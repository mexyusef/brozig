const std = @import("std");

const Page = @import("../page/page.zig").Page;
const NavigationReport = @import("../page/page.zig").Page.NavigationReport;
const WaitUntil = @import("../page/page.zig").WaitUntil;

pub const Runner = struct {
    page: *Page,
    allocator: std.mem.Allocator,

    pub fn init(page: *Page) Runner {
        return .{
            .page = page,
            .allocator = page.allocator,
        };
    }

    pub fn waitUntil(self: *Runner, until: WaitUntil, timeout_ms: u32) !void {
        return self.page.waitUntil(until, timeout_ms);
    }

    pub fn waitForLoadState(self: *Runner, until: WaitUntil, timeout_ms: u32) !void {
        return self.waitUntil(until, timeout_ms);
    }

    pub fn waitForSelector(self: *Runner, selector: []const u8, timeout_ms: u32) !void {
        return self.page.waitForSelector(selector, timeout_ms);
    }

    pub fn navigate(self: *Runner, url: []const u8, until: WaitUntil, timeout_ms: u32) !NavigationReport {
        return self.page.navigateForReport(url, .{}, until, timeout_ms);
    }

    pub fn waitForFunction(self: *Runner, expression: []const u8, timeout_ms: u32) !void {
        const started_ms = std.time.milliTimestamp();
        while (true) {
            const elapsed_ms: u64 = @intCast(@max(std.time.milliTimestamp() - started_ms, 0));
            if (elapsed_ms > @as(u64, timeout_ms)) return error.PageNotReady;

            var value = try self.page.eval(expression);
            defer value.deinit(self.allocator);
            switch (value) {
                .boolean => |v| if (v) return,
                .number => |v| if (v != 0) return,
                .string => |v| if (v.len != 0 and !std.mem.eql(u8, v, "false") and !std.mem.eql(u8, v, "0") and !std.mem.eql(u8, v, "null")) return,
                .null => {},
            }
            std.Thread.sleep(25 * std.time.ns_per_ms);
        }
    }
};

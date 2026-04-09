const std = @import("std");
const Page = @import("../page/page.zig").Page;

pub const Rect = struct {
    x: i32,
    y: i32,
    width: i32,
    height: i32,
};

pub const Automation = struct {
    page: *Page,

    pub fn init(page: *Page) Automation {
        return .{ .page = page };
    }

    pub fn rect(self: *Automation, selector: []const u8) !Rect {
        return self.page.getRect(selector);
    }

    pub fn click(self: *Automation, selector: []const u8) !void {
        return self.page.click(selector);
    }

    pub fn typeText(self: *Automation, selector: []const u8, text: []const u8) !void {
        return self.page.typeText(selector, text);
    }

    pub fn insertText(self: *Automation, text: []const u8) !void {
        return self.page.insertText(text);
    }

    pub fn focus(self: *Automation, selector: []const u8) !void {
        return self.page.focus(selector);
    }

    pub fn waitForSelector(self: *Automation, selector: []const u8, timeout_ms: u32) !void {
        return self.page.waitForSelector(selector, timeout_ms);
    }

    pub fn closest(self: *Automation, from_selector: []const u8, selector: []const u8) ?@import("../dom/document.zig").DomElement {
        return self.page.closest(from_selector, selector);
    }
};

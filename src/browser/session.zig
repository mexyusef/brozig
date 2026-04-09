const std = @import("std");

const Browser = @import("browser.zig").Browser;
const Config = @import("../config.zig");
const Page = @import("../page/page.zig").Page;

pub const Session = struct {
    browser: *Browser,
    id: usize = 0,
    page_indexes: std.ArrayListUnmanaged(usize) = .{},
    active_page_index: ?usize = null,

    pub fn init(browser: *Browser, id: usize) Session {
        return .{ .browser = browser, .id = id };
    }

    pub fn deinit(self: *Session) void {
        self.page_indexes.deinit(self.browser.runtime.allocator);
    }

    pub fn newPage(self: *Session, config: Config.PageConfig) !*Page {
        const page_index = try self.browser.newPageIndex(config);
        try self.page_indexes.append(self.browser.runtime.allocator, page_index);
        self.active_page_index = page_index;
        return &self.browser.pages.items[page_index];
    }

    pub fn activePage(self: *Session) ?*Page {
        const index = self.active_page_index orelse return null;
        return &self.browser.pages.items[index];
    }
};

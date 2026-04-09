const std = @import("std");

pub const SiteKind = @import("articles.zig").SiteKind;

pub const Adapter = struct {
    site_kind: SiteKind,
    articleish_js: []const u8,
    blocked_href_js: []const u8,
    title_transform_js: []const u8,
    extra_score_js: []const u8,
    blocked_title_pattern: []const u8,
};

const generic_adapter = Adapter{
    .site_kind = .generic,
    .articleish_js = "/\\/20\\d\\d\\/|\\/article\\/|\\/live\\/|\\/interactive\\/|\\/world\\/|\\/news\\/|\\/business\\/|\\/tech\\/|\\/technology\\/|\\/opinion\\/|\\/sport\\/|\\/sports\\/|\\/asia\\/|\\/china\\/|\\/politics\\//i.test(href)",
    .blocked_href_js = "false",
    .title_transform_js = "value",
    .extra_score_js = "0",
    .blocked_title_pattern = "^(home|news|opinion|business|sport|sports)$",
};

const nytimes_adapter = Adapter{
    .site_kind = .nytimes,
    .articleish_js = "/\\/20\\d\\d\\/|\\/interactive\\/|\\/live\\//i.test(href)",
    .blocked_href_js = "false",
    .title_transform_js = "value",
    .extra_score_js = "0",
    .blocked_title_pattern = "^(home|news|opinion|business|sport|sports)$",
};

const scmp_adapter = Adapter{
    .site_kind = .scmp,
    .articleish_js = "/\\/article\\/|\\/news\\/|\\/economy\\/|\\/business\\/|\\/tech\\/|\\/technology\\/|\\/opinion\\/|\\/sport\\/|\\/sports\\//i.test(href)",
    .blocked_href_js = "(/\\/presented\\//i.test(href) || /module=from_our_advertisers/i.test(href))",
    .title_transform_js = "value.replace(/([.?!])([A-Z])/g, '$1 $2').trim()",
    .extra_score_js = "(/module=/.test(href) ? -3 : 0)",
    .blocked_title_pattern = "^(home|news|opinion|business|sport|sports|hong kong|people & culture|outdoor|us elections)$",
};

pub fn detectSiteKind(source_url: []const u8, requested: SiteKind) SiteKind {
    if (requested != .auto) return requested;

    const uri = std.Uri.parse(source_url) catch return .generic;
    const host = uri.host orelse return .generic;
    const host_text = switch (host) {
        .raw => |value| value,
        .percent_encoded => |value| value,
    };
    if (std.mem.indexOf(u8, host_text, "nytimes.com") != null) return .nytimes;
    if (std.mem.indexOf(u8, host_text, "scmp.com") != null) return .scmp;
    return .generic;
}

pub fn getAdapter(site_kind: SiteKind) Adapter {
    return switch (site_kind) {
        .auto => generic_adapter,
        .generic => generic_adapter,
        .nytimes => nytimes_adapter,
        .scmp => scmp_adapter,
    };
}

test "adapter detection maps known hosts" {
    try std.testing.expectEqual(SiteKind.nytimes, detectSiteKind("https://www.nytimes.com", .auto));
    try std.testing.expectEqual(SiteKind.scmp, detectSiteKind("https://www.scmp.com", .auto));
    try std.testing.expectEqual(SiteKind.generic, detectSiteKind("https://example.com", .auto));
}

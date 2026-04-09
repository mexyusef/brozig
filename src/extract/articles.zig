const std = @import("std");

const Browser = @import("../browser/browser.zig").Browser;
const Page = @import("../page/page.zig").Page;
const WaitUntil = @import("../page/page.zig").WaitUntil;
const BackendKind = @import("../config.zig").BackendKind;
const adapters = @import("adapters.zig");

pub const SiteKind = enum {
    auto,
    generic,
    nytimes,
    scmp,
};

pub const OutputFormat = enum {
    json,
    csv,
};

pub const ExtractOptions = struct {
    limit: u32 = 20,
    min_score: i32 = 0,
    site_kind: SiteKind = .auto,
    wait_until: WaitUntil = .idle,
    wait_timeout_ms: u32 = 1500,
};

pub const Article = struct {
    title: []u8,
    url: []u8,
    score: i32,

    pub fn deinit(self: *Article, allocator: std.mem.Allocator) void {
        allocator.free(self.title);
        allocator.free(self.url);
    }
};

pub const SiteResult = struct {
    source: []u8,
    host: []u8,
    site_kind: SiteKind,
    items: []Article,

    pub fn deinit(self: *SiteResult, allocator: std.mem.Allocator) void {
        allocator.free(self.source);
        allocator.free(self.host);
        for (self.items) |*item| item.deinit(allocator);
        allocator.free(self.items);
    }
};

pub const MultiSiteResult = struct {
    backend: BackendKind,
    requested_urls: [][]u8,
    results: []SiteResult,

    pub fn deinit(self: *MultiSiteResult, allocator: std.mem.Allocator) void {
        for (self.requested_urls) |url| allocator.free(url);
        allocator.free(self.requested_urls);
        for (self.results) |*result| result.deinit(allocator);
        allocator.free(self.results);
    }

    pub fn render(self: *const MultiSiteResult, allocator: std.mem.Allocator, format: OutputFormat) ![]u8 {
        return switch (format) {
            .json => self.renderJson(allocator),
            .csv => self.renderCsv(allocator),
        };
    }

    pub fn renderJson(self: *const MultiSiteResult, allocator: std.mem.Allocator) ![]u8 {
        var out: std.ArrayListUnmanaged(u8) = .{};
        defer out.deinit(allocator);
        const w = out.writer(allocator);
        try w.writeAll("{\"requested_urls\":[");
        for (self.requested_urls, 0..) |url, idx| {
            if (idx != 0) try w.writeByte(',');
            try w.print("{f}", .{std.json.fmt(url, .{})});
        }
        try w.print("],\"backend\":{f},\"result_count\":{d},\"results\":[", .{
            std.json.fmt(@tagName(self.backend), .{}),
            self.results.len,
        });
        for (self.results, 0..) |result, idx| {
            if (idx != 0) try w.writeByte(',');
            try writeSiteResultJson(w, result);
        }
        try w.writeAll("]}");
        return out.toOwnedSlice(allocator);
    }

    pub fn renderCsv(self: *const MultiSiteResult, allocator: std.mem.Allocator) ![]u8 {
        var out: std.ArrayListUnmanaged(u8) = .{};
        defer out.deinit(allocator);
        const w = out.writer(allocator);
        try w.writeAll("backend,source,site_kind,title,url,score\n");
        for (self.results) |result| {
            for (result.items) |item| {
                try writeCsvField(w, @tagName(self.backend));
                try w.writeByte(',');
                try writeCsvField(w, result.source);
                try w.writeByte(',');
                try writeCsvField(w, @tagName(result.site_kind));
                try w.writeByte(',');
                try writeCsvField(w, item.title);
                try w.writeByte(',');
                try writeCsvField(w, item.url);
                try w.print(",{d}\n", .{item.score});
            }
        }
        return out.toOwnedSlice(allocator);
    }
};

pub fn extractFromPage(allocator: std.mem.Allocator, page: *Page, source_url: []const u8, options: ExtractOptions) !SiteResult {
    const script = try buildScript(allocator, source_url, options);
    defer allocator.free(script);

    const payload = try page.evalString(script);
    defer allocator.free(payload);

    return parseSiteResult(allocator, payload);
}

pub fn extractFromUrls(
    allocator: std.mem.Allocator,
    browser: *Browser,
    urls: []const []const u8,
    backend: BackendKind,
    options: ExtractOptions,
) !MultiSiteResult {
    if (urls.len == 0) return error.NoUrlsProvided;

    const page = try browser.newPage(.{});
    var requested_count: usize = 0;
    var result_count: usize = 0;

    const requested_urls = try allocator.alloc([]u8, urls.len);
    errdefer {
        for (requested_urls[0..requested_count]) |url| allocator.free(url);
        allocator.free(requested_urls);
    }

    const results = try allocator.alloc(SiteResult, urls.len);
    errdefer {
        for (results[0..result_count]) |*result| result.deinit(allocator);
        allocator.free(results);
    }

    for (urls, 0..) |url, idx| {
        requested_urls[idx] = try allocator.dupe(u8, url);
        requested_count += 1;
        try page.navigate(url, .{});
        try page.waitUntil(options.wait_until, options.wait_timeout_ms);
        results[idx] = try extractFromPage(allocator, page, url, options);
        result_count += 1;
    }

    return .{
        .backend = backend,
        .requested_urls = requested_urls,
        .results = results,
    };
}

fn buildScript(allocator: std.mem.Allocator, source_url: []const u8, options: ExtractOptions) ![]u8 {
    const detected_site_kind = adapters.detectSiteKind(source_url, options.site_kind);
    const adapter = adapters.getAdapter(detected_site_kind);

    var buf: std.ArrayListUnmanaged(u8) = .{};
    defer buf.deinit(allocator);
    const w = buf.writer(allocator);
    try w.writeAll(
        \\JSON.stringify((() => {
        \\  const source =
    );
    try w.print("{f}", .{std.json.fmt(source_url, .{})});
    try w.writeAll(
        \\;
        \\  const host = new URL(source).hostname.replace(/^www\./, '');
        \\  const siteKind =
    );
    try w.print("{f}", .{std.json.fmt(@tagName(adapter.site_kind), .{})});
    try w.writeAll(
        \\;
        \\  const normalizeHref = (rawHref) => { try { return new URL(rawHref, source).href; } catch { return ''; } };
        \\  const sameSite = (href) => { try { return new URL(href).hostname.replace(/^www\./, '') === host; } catch { return false; } };
        \\  const clean = (text) => (text || '').replace(/\s+/g, ' ').trim();
        \\  const stripReadTime = (text) => clean(text).replace(/\b\d+\s*min\s+read\b/gi, '').trim();
        \\  const normalizeDisplayTitle = (text) => {
        \\    let value = stripReadTime(text)
        \\      .replace(/\s*[|•]\s*.+$/, '')
        \\      .trim();
        \\    return (
    );
    try w.writeAll(adapter.title_transform_js);
    try w.writeAll(
        \\    );
        \\  };
        \\  const pickShortest = (values) => values.slice().sort((a, b) => a.length - b.length || a.localeCompare(b))[0] || '';
        \\  const bestTitle = (anchor) => {
        \\    const directHeadlines = Array.from(anchor.querySelectorAll('h1,h2,h3,h4,[data-testid="headline"],[class*="headline"],[class*="title"]'))
        \\      .map((node) => normalizeDisplayTitle(node.textContent))
        \\      .filter(Boolean);
        \\    if (directHeadlines.length) return pickShortest(directHeadlines);
        \\    const article = anchor.closest('article');
        \\    if (article) {
        \\      const articleHeadlines = Array.from(article.querySelectorAll('h1,h2,h3,h4,[data-testid="headline"],[class*="headline"],[class*="title"]'))
        \\        .map((node) => normalizeDisplayTitle(node.textContent))
        \\        .filter(Boolean);
        \\      if (articleHeadlines.length) return pickShortest(articleHeadlines);
        \\    }
        \\    const labelled = normalizeDisplayTitle(anchor.getAttribute('aria-label') || anchor.getAttribute('title') || '');
        \\    if (labelled) return labelled;
        \\    return normalizeDisplayTitle(anchor.textContent);
        \\  };
        \\  const articleish = (href) => (
    );
    try w.writeAll(adapter.articleish_js);
    try w.writeAll(
        \\  );
        \\  const blockedHref = (href) => (
    );
    try w.writeAll(adapter.blocked_href_js);
    try w.writeAll(
        \\  );
        \\  const normalizeTitle = (title) => clean(title).toLowerCase().replace(/[^\p{L}\p{N}\s]+/gu, '').replace(/\s+/g, ' ').trim();
        \\  const badTitle = (title) => {
        \\    if (title.length < 8 || title.length > 220) return true;
        \\    if (title.startsWith('{') || /^https?:\/\/.*/.test(title)) return true;
        \\    if (/
    );
    try w.writeAll(adapter.blocked_title_pattern);
    try w.writeAll(
        \\/i.test(title)) return true;
        \\    return false;
        \\  };
        \\  const score = (title, href, anchor) => {
        \\    let value = 0;
        \\    if (/\/20\d\d\//.test(href)) value += 6;
        \\    if (/\/article\//.test(href)) value += 6;
        \\    if (/\/live\//.test(href)) value += 5;
        \\    if (/\/interactive\//.test(href)) value += 4;
        \\    if (anchor.closest('main')) value += 3;
        \\    if (anchor.querySelector('h1,h2,h3,h4')) value += 3;
        \\    if (/^[A-Z0-9]/.test(title)) value += 1;
        \\    if (title.length > 30) value += 1;
        \\    if (title.length < 15) value -= 2;
        \\    value += (
    );
    try w.writeAll(adapter.extra_score_js);
    try w.writeAll(
        \\    );
        \\    return value;
        \\  };
        \\  const candidates = [];
        \\  for (const anchor of document.querySelectorAll('a[href]')) {
        \\    const rawHref = anchor.getAttribute('href') || anchor.href || '';
        \\    const href = normalizeHref(rawHref);
        \\    const title = bestTitle(anchor);
        \\    if (!href || !title) continue;
        \\    if (!sameSite(href)) continue;
        \\    if (!articleish(href)) continue;
        \\    if (blockedHref(href)) continue;
        \\    if (badTitle(title)) continue;
        \\    candidates.push({ title, normalizedTitle: normalizeTitle(title), url: href, score: score(title, href, anchor) });
        \\  }
        \\  candidates.sort((a, b) => b.score - a.score || a.title.localeCompare(b.title));
        \\  const items = [];
        \\  const usedUrls = new Set();
        \\  const usedTitles = new Set();
        \\  for (const item of candidates) {
        \\    if (item.score <
    );
    try w.print("{d}", .{options.min_score});
    try w.writeAll(
        \\) continue;
        \\    if (usedUrls.has(item.url)) continue;
        \\    if (usedTitles.has(item.normalizedTitle)) continue;
        \\    usedUrls.add(item.url);
        \\    usedTitles.add(item.normalizedTitle);
        \\    items.push({ title: item.title, url: item.url, score: item.score });
        \\    if (items.length >=
    );
    try w.print("{d}", .{options.limit});
    try w.writeAll(
        \\) break;
        \\  }
        \\  return { source, host, siteKind, count: items.length, items };
        \\})())
    );
    return buf.toOwnedSlice(allocator);
}

fn parseSiteResult(allocator: std.mem.Allocator, payload: []const u8) !SiteResult {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, payload, .{});
    defer parsed.deinit();
    const obj = parsed.value.object;
    const items_value = obj.get("items") orelse return error.InvalidArticlePayload;
    if (items_value != .array) return error.InvalidArticlePayload;

    var item_count: usize = 0;
    const items = try allocator.alloc(Article, items_value.array.items.len);
    errdefer {
        for (items[0..item_count]) |*item| item.deinit(allocator);
        allocator.free(items);
    }

    for (items_value.array.items, 0..) |entry, idx| {
        items[idx] = .{
            .title = try allocator.dupe(u8, entry.object.get("title").?.string),
            .url = try allocator.dupe(u8, entry.object.get("url").?.string),
            .score = @intCast(entry.object.get("score").?.integer),
        };
        item_count += 1;
    }

    return .{
        .source = try allocator.dupe(u8, obj.get("source").?.string),
        .host = try allocator.dupe(u8, obj.get("host").?.string),
        .site_kind = std.meta.stringToEnum(SiteKind, obj.get("siteKind").?.string) orelse .generic,
        .items = items,
    };
}

fn writeSiteResultJson(writer: anytype, result: SiteResult) !void {
    try writer.writeByte('{');
    try writer.print("\"source\":{f},\"host\":{f},\"siteKind\":{f},\"count\":{d},\"items\":[", .{
        std.json.fmt(result.source, .{}),
        std.json.fmt(result.host, .{}),
        std.json.fmt(@tagName(result.site_kind), .{}),
        result.items.len,
    });
    for (result.items, 0..) |item, idx| {
        if (idx != 0) try writer.writeByte(',');
        try writer.print("{{\"title\":{f},\"url\":{f},\"score\":{d}}}", .{
            std.json.fmt(item.title, .{}),
            std.json.fmt(item.url, .{}),
            item.score,
        });
    }
    try writer.writeAll("]}");
}

fn writeCsvField(writer: anytype, value: []const u8) !void {
    try writer.writeByte('"');
    for (value) |ch| {
        if (ch == '"') try writer.writeAll("\"\"") else try writer.writeByte(ch);
    }
    try writer.writeByte('"');
}

test "extractor prefers headline nodes over concatenated anchor text" {
    var runtime = try @import("../runtime/runtime.zig").Runtime.init(std.testing.allocator, .{ .backend = .bun });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});
    try page.navigate("about:test", .{
        .html =
        "<!DOCTYPE html><html><body><main><article><a href=\"https://www.scmp.com/news/world/article/123\"><h2>Bondi won’t appear before US lawmakers over Epstein files: Justice Department</h2><p>Deck text should not be part of the title.</p></a></article></main></body></html>",
    });

    var result = try extractFromPage(std.testing.allocator, page, "https://www.scmp.com", .{ .site_kind = .scmp, .limit = 5 });
    defer result.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 1), result.items.len);
    try std.testing.expectEqualStrings("Bondi won’t appear before US lawmakers over Epstein files: Justice Department", result.items[0].title);
}

test "multi site result renders unicode csv and json" {
    var requested = try std.testing.allocator.alloc([]u8, 1);
    requested[0] = try std.testing.allocator.dupe(u8, "https://www.scmp.com");
    var items = try std.testing.allocator.alloc(Article, 1);
    items[0] = .{
        .title = try std.testing.allocator.dupe(u8, "Bondi won’t appear before US lawmakers"),
        .url = try std.testing.allocator.dupe(u8, "https://www.scmp.com/news/world/article/123"),
        .score = 8,
    };
    var results = try std.testing.allocator.alloc(SiteResult, 1);
    results[0] = .{
        .source = try std.testing.allocator.dupe(u8, "https://www.scmp.com"),
        .host = try std.testing.allocator.dupe(u8, "scmp.com"),
        .site_kind = .scmp,
        .items = items,
    };
    var combined = MultiSiteResult{
        .backend = .webview2,
        .requested_urls = requested,
        .results = results,
    };
    defer combined.deinit(std.testing.allocator);

    const json = try combined.renderJson(std.testing.allocator);
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "won\xe2\x80\x99t") != null);

    const csv = try combined.renderCsv(std.testing.allocator);
    defer std.testing.allocator.free(csv);
    try std.testing.expect(std.mem.indexOf(u8, csv, "won\xe2\x80\x99t") != null);
}

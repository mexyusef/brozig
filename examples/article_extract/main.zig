const std = @import("std");
const brozig = @import("brozig");

pub fn main() !void {
    configureWindowsUtf8Console();

    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    var args = try std.process.argsWithAllocator(allocator);
    defer args.deinit();
    _ = args.next();

    const backend_arg = args.next();
    const urls_arg = args.next() orelse "https://www.nytimes.com";
    const limit_arg = args.next();
    const format_arg = args.next();
    const output_path = args.next();
    const site_mode_arg = args.next();
    const min_score_arg = args.next();

    const backend = if (backend_arg) |value|
        std.meta.stringToEnum(brozig.BackendKind, value) orelse brozig.BackendKind.webview2
    else
        brozig.BackendKind.webview2;
    const limit = if (limit_arg) |value| std.fmt.parseInt(u32, value, 10) catch 20 else 20;
    const format = if (format_arg) |value| std.meta.stringToEnum(brozig.ArticleExtractor.OutputFormat, value) orelse .json else .json;
    const site_mode = if (site_mode_arg) |value| std.meta.stringToEnum(brozig.ArticleExtractor.SiteKind, value) orelse .auto else .auto;
    const min_score = if (min_score_arg) |value| std.fmt.parseInt(i32, value, 10) catch 0 else 0;

    var urls = std.ArrayListUnmanaged([]const u8){};
    defer urls.deinit(allocator);
    var split = std.mem.splitScalar(u8, urls_arg, ',');
    while (split.next()) |part| {
        const trimmed = std.mem.trim(u8, part, &std.ascii.whitespace);
        if (trimmed.len != 0) try urls.append(allocator, trimmed);
    }
    if (urls.items.len == 0) return error.NoUrlsProvided;

    var runtime = try brozig.Runtime.init(allocator, .{ .backend = backend });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{ .name = "article-extract" });
    defer browser.deinit();

    var combined = try brozig.ArticleExtractor.extractFromUrls(allocator, browser, urls.items, runtime.config.backend, .{
        .limit = limit,
        .min_score = min_score,
        .site_kind = site_mode,
    });
    defer combined.deinit(allocator);

    const rendered = try combined.render(allocator, format);
    defer allocator.free(rendered);

    if (output_path) |path| try std.fs.cwd().writeFile(.{ .sub_path = path, .data = rendered });
    try std.fs.File.stdout().writeAll(rendered);
    try std.fs.File.stdout().writeAll("\n");
}

fn configureWindowsUtf8Console() void {
    if (@import("builtin").os.tag != .windows) return;
    const windows = std.os.windows;
    _ = windows.kernel32.SetConsoleOutputCP(65001);
}

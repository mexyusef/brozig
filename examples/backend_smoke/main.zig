const std = @import("std");
const brozig = @import("brozig");

pub fn main() !void {
    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    var args = try std.process.argsWithAllocator(allocator);
    defer args.deinit();
    _ = args.next();
    const backend_arg = args.next();
    const backend = if (backend_arg) |value|
        std.meta.stringToEnum(brozig.BackendKind, value) orelse brozig.BackendKind.auto
    else
        brozig.BackendKind.auto;

    var runtime = try brozig.Runtime.init(allocator, .{ .backend = backend });
    defer runtime.deinit();

    var browser = try runtime.newBrowser(.{ .name = "smoke" });
    defer browser.deinit();

    const page = try browser.newPage(.{});
    try page.navigate("about:smoke", .{
        .html =
        \\<!DOCTYPE html><html><head><title>smoke</title><script>localStorage.setItem("boot","ok");</script></head><body><main id="app">ready</main><input id="name" value=""><input id="toggle" type="checkbox"></body></html>
        ,
    });
    try page.waitUntil(.idle, 100);

    try page.typeText("#name", "brozig");
    try page.focus("#name");
    try page.insertText("-verified");
    try page.click("#toggle");

    const title = try page.evalString("document.title");
    defer allocator.free(title);
    const toggle_checked = try page.evalString("document.querySelector('#toggle').checked ? 'true' : 'false'");
    defer allocator.free(toggle_checked);

    const html = try page.dumpHtml();
    defer allocator.free(html);

    const app = page.querySelector("#app") orelse return error.SelectorNotFound;
    const rect = try page.getRect("#app");
    const active = page.activeElement();
    const active_id = if (active) |element| element.id orelse "" else "";
    const boot = page.local_storage.getItem("boot") orelse "";

    std.debug.print(
        "{{\"requested_backend\":\"{s}\",\"resolved_backend\":\"{s}\",\"title\":\"{s}\",\"app_text\":\"{s}\",\"active_id\":\"{s}\",\"local_storage_boot\":\"{s}\",\"toggle_checked\":\"{s}\",\"rect_width\":{d},\"html_contains_typed\":{}}}\n",
        .{
            @tagName(backend),
            @tagName(runtime.config.backend),
            title,
            app.text_content,
            active_id,
            boot,
            toggle_checked,
            rect.width,
            std.mem.indexOf(u8, html, "value=\"brozig-verified\"") != null,
        },
    );
}

const std = @import("std");
const brozig = @import("brozig");

pub fn main() !void {
    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    var args = try std.process.argsWithAllocator(allocator);
    defer args.deinit();

    _ = args.next();
    const command = args.next() orelse {
        try printUsage();
        return;
    };

    if (std.mem.eql(u8, command, "serve")) {
        try runServe(allocator, &args);
        return;
    }
    if (std.mem.eql(u8, command, "example")) {
        try runExample(allocator, &args);
        return;
    }
    if (std.mem.eql(u8, command, "smoke")) {
        try runSmoke(allocator, &args);
        return;
    }
    if (std.mem.eql(u8, command, "fetch")) {
        try runFetch(allocator, &args);
        return;
    }
    if (std.mem.eql(u8, command, "profiles")) {
        try runProfiles(allocator);
        return;
    }
    if (std.mem.eql(u8, command, "help")) {
        try printUsage();
        return;
    }

    std.debug.print("unknown command: {s}\n\n", .{command});
    try printUsage();
}

fn printUsage() !void {
    std.debug.print(
        \\brozig
        \\  Multi-backend browser runtime and local automation server.
        \\
        \\usage:
        \\  brozig <command> [arguments]
        \\
        \\commands:
        \\  serve [backend] [host] [port]
        \\    Start a long-running local browser/CDP server.
        \\    backends: auto | bun | webview2 | playwright | v8_netsurf
        \\    examples:
        \\      brozig serve
        \\      brozig serve bun 127.0.0.1 9222
        \\      brozig serve playwright 127.0.0.1 9333
        \\
        \\  example [backend]
        \\    Run a simple in-process page example and print title/html.
        \\    examples:
        \\      brozig example
        \\      brozig example webview2
        \\      brozig example bun
        \\
        \\  smoke [backend]
        \\    Run a backend verification flow covering DOM, input, storage, and rects.
        \\    examples:
        \\      brozig smoke
        \\      brozig smoke bun
        \\      brozig smoke webview2
        \\
        \\  fetch <url> [url...]
        \\  fetch [--raw] [--out <path>] <url> [url...]
        \\    Fetch one or more URLs.
        \\    default: print JSON with status/title/body length
        \\    --raw: print raw HTML to stdout
        \\    --out <path>: save raw HTML to a file (single URL recommended)
        \\    examples:
        \\      brozig fetch https://example.com
        \\      brozig fetch https://example.com https://www.nytimes.com
        \\      brozig fetch --raw https://example.com
        \\      brozig fetch --raw --out example.html https://example.com
        \\
        \\  help
        \\    Print this help text.
        \\
        \\  profiles
        \\    Print the backend capability/profile summary for this host.
        \\
        \\common use cases:
        \\  1. Start a local automation server:
        \\     brozig serve bun 127.0.0.1 9222
        \\
        \\  2. Verify a backend on this machine:
        \\     brozig smoke bun
        \\     brozig smoke webview2
        \\
        \\  3. Quick browser sanity check:
        \\     brozig example bun
        \\
        \\  4. Use as a lightweight fetch/title probe:
        \\     brozig fetch https://example.com
        \\     brozig fetch --raw https://example.com
        \\
        \\  5. Connect external clients after starting serve:
        \\     node examples/clients/raw_cdp.mjs http://127.0.0.1:9222
        \\     node examples/clients/playwright_connect.mjs http://127.0.0.1:9222
        \\     node examples/clients/puppeteer_connect.mjs http://127.0.0.1:9222
        \\
        \\  6. Run the headless-style "first test" flow:
        \\     node examples/headless_style/first_test_raw_cdp.mjs http://127.0.0.1:9222
        \\
        \\  7. Inspect the supported backend profiles on this host:
        \\     brozig profiles
        \\
        \\notes:
        \\  - normal page commands prefer host-appropriate backends through `auto`
        \\  - serve resolves `auto` through CDP-capable backends
        \\  - `webview2` is the Windows-native direct page backend, but serve/CDP parity is still pending
        \\  - `v8_netsurf` remains declared but unsupported on this platform
        \\
    , .{});
}

fn parseBackend(value: ?[]const u8) brozig.BackendKind {
    return if (value) |v|
        std.meta.stringToEnum(brozig.BackendKind, v) orelse .auto
    else
        .auto;
}

fn runServe(allocator: std.mem.Allocator, args: *std.process.ArgIterator) !void {
    const backend = parseBackend(args.next());
    const host = args.next() orelse "127.0.0.1";
    const port_arg = args.next() orelse "9222";
    const port = try std.fmt.parseUnsigned(u16, port_arg, 10);

    var app = try brozig.ServeApp.init(allocator, .{
        .backend = backend,
        .browser_name = "brozig-serve",
        .host = host,
        .port = port,
        .initial_html = "<!DOCTYPE html><html><head><title>brozig serve</title></head><body><main id=\"app\">ready</main></body></html>",
    });
    defer app.deinit();
    try app.serve();
}

fn runExample(allocator: std.mem.Allocator, args: *std.process.ArgIterator) !void {
    const backend = parseBackend(args.next());

    var runtime = try brozig.Runtime.init(allocator, .{ .backend = backend });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{ .name = "example" });
    defer browser.deinit();

    const page = try browser.newPage(.{});
    try page.navigate("about:example", .{
        .html = "<!DOCTYPE html><html><head><title>brozig example</title></head><body><main id=\"app\" class=\"hero\">Hello brozig</main></body></html>",
    });
    try page.waitUntil(.load, 100);

    const title = try page.evalString("document.title");
    defer allocator.free(title);
    const html = try page.dumpHtml();
    defer allocator.free(html);

    std.debug.print("title: {s}\n", .{title});
    std.debug.print("html: {s}\n", .{html});
}

fn runSmoke(allocator: std.mem.Allocator, args: *std.process.ArgIterator) !void {
    const backend = parseBackend(args.next());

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

fn runFetch(allocator: std.mem.Allocator, args: *std.process.ArgIterator) !void {
    var raw = false;
    var out_path: ?[]const u8 = null;
    var first_url: ?[]const u8 = null;

    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--raw")) {
            raw = true;
            continue;
        }
        if (std.mem.eql(u8, arg, "--out")) {
            out_path = args.next() orelse return error.InvalidArgument;
            continue;
        }
        first_url = arg;
        break;
    }

    const url = first_url orelse {
        std.debug.print("fetch requires at least one URL\n", .{});
        return error.InvalidArgument;
    };

    var client = brozig.HttpClient.init(allocator, "brozig-fetch/0.1", false, null);
    defer client.deinit();

    if (raw) {
        try fetchAndPrintRaw(&client, url, out_path);
        while (args.next()) |next_url| {
            std.debug.print("\n<!-- brozig fetch raw: {s} -->\n", .{next_url});
            try fetchAndPrintRaw(&client, next_url, null);
        }
        return;
    }

    try fetchAndPrint(&client, url);
    while (args.next()) |next_url| {
        try fetchAndPrint(&client, next_url);
    }
}

fn runProfiles(allocator: std.mem.Allocator) !void {
    var stdout_buffer: [4096]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buffer);
    try brozig.BackendProfiles.writeProfilesReport(allocator, &stdout_writer.interface);
    try stdout_writer.interface.flush();
}

fn fetchAndPrint(client: *brozig.HttpClient, url: []const u8) !void {
    var response = try client.fetch(url);
    defer response.deinit();

    const title = extractTitle(response.body) orelse "";
    std.debug.print(
        "{{\"url\":\"{s}\",\"status\":{d},\"title\":\"{s}\",\"body_len\":{d}}}\n",
        .{ url, response.status, title, response.body.len },
    );
}

fn fetchAndPrintRaw(client: *brozig.HttpClient, url: []const u8, out_path: ?[]const u8) !void {
    var response = try client.fetch(url);
    defer response.deinit();

    if (out_path) |path| {
        try std.fs.cwd().writeFile(.{
            .sub_path = path,
            .data = response.body,
        });
        const message = try std.fmt.allocPrint(client.allocator, "saved raw html from {s} to {s}\n", .{ url, path });
        defer client.allocator.free(message);
        try std.fs.File.stdout().writeAll(message);
        return;
    }

    try std.fs.File.stdout().writeAll(response.body);
    try std.fs.File.stdout().writeAll("\n");
}

fn extractTitle(html: []const u8) ?[]const u8 {
    const open = std.mem.indexOf(u8, html, "<title") orelse return null;
    const open_end = std.mem.indexOfScalarPos(u8, html, open, '>') orelse return null;
    const close = std.mem.indexOfPos(u8, html, open_end + 1, "</title>") orelse return null;
    return std.mem.trim(u8, html[open_end + 1 .. close], &std.ascii.whitespace);
}

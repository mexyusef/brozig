const std = @import("std");
const Page = @import("../page/page.zig").Page;

pub const Adapter = struct {
    allocator: std.mem.Allocator,
    page: *Page,

    pub fn init(allocator: std.mem.Allocator, page: *Page) Adapter {
        return .{
            .allocator = allocator,
            .page = page,
        };
    }

    pub fn handle(self: *Adapter, input_json: []const u8) ![]u8 {
        var arena_state = std.heap.ArenaAllocator.init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const Input = struct {
            id: ?u64 = null,
            method: []const u8,
            params: ?std.json.Value = null,
        };

        const parsed = try std.json.parseFromSlice(Input, arena, input_json, .{});
        defer parsed.deinit();

        var response = Response{ .id = parsed.value.id, .result = std.json.Value{ .object = .init(arena) } };
        try dispatch(self, arena, parsed.value.method, parsed.value.params, &response.result.object);
        var writer: std.Io.Writer.Allocating = .init(arena);
        defer writer.deinit();
        try std.json.Stringify.value(response, .{}, &writer.writer);
        const slice = try writer.toOwnedSlice();
        defer arena.free(slice);
        return self.allocator.dupe(u8, slice);
    }
};

const Response = struct {
    id: ?u64,
    result: std.json.Value,
};

fn dispatch(self: *Adapter, allocator: std.mem.Allocator, method: []const u8, params: ?std.json.Value, out: *std.json.ObjectMap) !void {
    if (std.mem.eql(u8, method, "Browser.getVersion")) {
        try out.put("product", .{ .string = "brozig/0.2" });
        try out.put("protocolVersion", .{ .string = "brozig-cdp/1" });
        try out.put("revision", .{ .string = "brozig" });
        try out.put("userAgent", .{ .string = "brozig/0.2" });
        try out.put("jsVersion", .{ .string = "brozig" });
        return;
    }
    if (std.mem.eql(u8, method, "Browser.close") or
        std.mem.eql(u8, method, "Target.setDiscoverTargets") or
        std.mem.eql(u8, method, "Target.setAutoAttach") or
        std.mem.eql(u8, method, "Page.enable") or
        std.mem.eql(u8, method, "DOM.enable") or
        std.mem.eql(u8, method, "Runtime.enable") or
        std.mem.eql(u8, method, "Network.enable") or
        std.mem.eql(u8, method, "Network.disable") or
        std.mem.eql(u8, method, "Log.enable") or
        std.mem.eql(u8, method, "Runtime.runIfWaitingForDebugger") or
        std.mem.eql(u8, method, "Browser.setDownloadBehavior") or
        std.mem.eql(u8, method, "Browser.grantPermissions"))
    {
        try out.put("ok", .{ .bool = true });
        return;
    }
    if (std.mem.eql(u8, method, "Browser.getWindowForTarget")) {
        try out.put("windowId", .{ .integer = 1 });
        var bounds = std.json.Value{ .object = .init(allocator) };
        try bounds.object.put("left", .{ .integer = 0 });
        try bounds.object.put("top", .{ .integer = 0 });
        try bounds.object.put("width", .{ .integer = 1280 });
        try bounds.object.put("height", .{ .integer = 720 });
        try out.put("bounds", bounds);
        return;
    }
    if (std.mem.eql(u8, method, "Target.getTargets")) {
        const title = if (self.page.document.asConst()) |doc| doc.title else "";
        var target_info = std.json.Value{ .object = .init(allocator) };
        try target_info.object.put("targetId", .{ .string = "page-1" });
        try target_info.object.put("type", .{ .string = "page" });
        try target_info.object.put("title", .{ .string = try allocator.dupe(u8, title) });
        try target_info.object.put("url", .{ .string = try allocator.dupe(u8, self.page.url) });
        try target_info.object.put("attached", .{ .bool = true });
        try target_info.object.put("canAccessOpener", .{ .bool = false });
        var infos = std.json.Array.init(allocator);
        try infos.append(target_info);
        try out.put("targetInfos", .{ .array = infos });
        return;
    }
    if (std.mem.eql(u8, method, "Target.getTargetInfo")) {
        const title = if (self.page.document.asConst()) |doc| doc.title else "";
        var target_info = std.json.Value{ .object = .init(allocator) };
        try target_info.object.put("targetId", .{ .string = "page-1" });
        try target_info.object.put("type", .{ .string = "page" });
        try target_info.object.put("title", .{ .string = try allocator.dupe(u8, title) });
        try target_info.object.put("url", .{ .string = try allocator.dupe(u8, self.page.url) });
        try target_info.object.put("attached", .{ .bool = true });
        try target_info.object.put("canAccessOpener", .{ .bool = false });
        try out.put("targetInfo", target_info);
        return;
    }
    if (std.mem.eql(u8, method, "Target.createTarget") or
        std.mem.eql(u8, method, "Target.attachToTarget") or
        std.mem.eql(u8, method, "Target.attachToBrowserTarget"))
    {
        try out.put("targetId", .{ .string = "page-1" });
        try out.put("sessionId", .{ .string = "page-session-1" });
        return;
    }
    if (std.mem.eql(u8, method, "Target.createBrowserContext")) {
        try out.put("browserContextId", .{ .string = "default" });
        return;
    }
    if (std.mem.eql(u8, method, "Target.detachFromTarget")) {
        try out.put("detached", .{ .bool = true });
        return;
    }
    if (std.mem.eql(u8, method, "Target.closeTarget")) {
        try out.put("success", .{ .bool = true });
        return;
    }
    if (std.mem.eql(u8, method, "Page.navigate")) {
        const url = getStringParam(params, "url") orelse return error.MissingUrl;
        var report = try self.page.navigateForReport(url, .{}, .load, 2_000);
        defer report.deinit(self.page.allocator);
        try out.put("url", .{ .string = try allocator.dupe(u8, report.final_url) });
        try out.put("frameId", .{ .string = "frame-1" });
        try out.put("loaderId", .{ .string = "loader-1" });
        return;
    }
    if (std.mem.eql(u8, method, "Page.reload")) {
        try self.page.reload();
        try out.put("reloaded", .{ .bool = true });
        return;
    }
    if (std.mem.eql(u8, method, "Page.getFrameTree")) {
        const frame_tree = try buildFrameTree(allocator, self.page);
        try out.put("frameTree", frame_tree);
        return;
    }
    if (std.mem.eql(u8, method, "Page.getNavigationHistory")) {
        var entries = std.json.Array.init(allocator);
        for (self.page.history.items, 0..) |entry, index| {
            var history_entry = std.json.Value{ .object = .init(allocator) };
            try history_entry.object.put("id", .{ .integer = @intCast(index + 1) });
            try history_entry.object.put("url", .{ .string = try allocator.dupe(u8, entry) });
            try history_entry.object.put("title", .{ .string = if (index == self.page.history_index and self.page.document.asConst() != null)
                try allocator.dupe(u8, self.page.document.asConst().?.title)
            else
                try allocator.dupe(u8, "") });
            try entries.append(history_entry);
        }
        try out.put("currentIndex", .{ .integer = @intCast(self.page.history_index) });
        try out.put("entries", .{ .array = entries });
        return;
    }
    if (std.mem.eql(u8, method, "Page.getLayoutMetrics")) {
        var visual = std.json.Value{ .object = .init(allocator) };
        try visual.object.put("pageX", .{ .integer = 0 });
        try visual.object.put("pageY", .{ .integer = 0 });
        try visual.object.put("clientWidth", .{ .integer = 1280 });
        try visual.object.put("clientHeight", .{ .integer = 720 });
        try visual.object.put("scale", .{ .integer = 1 });
        try out.put("visualViewport", visual);
        return;
    }
    if (std.mem.eql(u8, method, "Page.addScriptToEvaluateOnNewDocument")) {
        const source = getStringParam(params, "source") orelse return error.MissingExpression;
        const identifier = try self.page.script_manager.addScriptToEvaluateOnNewDocument(source);
        defer self.page.allocator.free(identifier);
        try out.put("identifier", .{ .string = try allocator.dupe(u8, identifier) });
        return;
    }
    if (std.mem.eql(u8, method, "Page.removeScriptToEvaluateOnNewDocument")) {
        const identifier = getStringParam(params, "identifier") orelse return error.MissingKey;
        try out.put("removed", .{ .bool = self.page.script_manager.removeScriptToEvaluateOnNewDocument(identifier) });
        return;
    }
    if (std.mem.eql(u8, method, "Runtime.evaluate")) {
        const expr = getStringParam(params, "expression") orelse return error.MissingExpression;
        const value = try self.page.evalString(expr);
        defer self.page.allocator.free(value);
        try out.put("value", .{ .string = try allocator.dupe(u8, value) });
        try out.put("result", try runtimeRemoteObject(allocator, value));
        return;
    }
    if (std.mem.eql(u8, method, "DOM.getDocument")) {
        try out.put("root", try documentNode(allocator, self.page));
        return;
    }
    if (std.mem.eql(u8, method, "DOM.getOuterHTML")) {
        const selector = getStringParam(params, "selector");
        if (selector) |sel| {
            const node = self.page.querySelector(sel) orelse return error.SelectorNotFound;
            try out.put("outerHTML", .{ .string = try outerHtmlForNode(allocator, node) });
        } else {
            const html = try self.page.dumpHtml();
            defer self.page.allocator.free(html);
            try out.put("outerHTML", .{ .string = try allocator.dupe(u8, html) });
        }
        return;
    }
    if (std.mem.eql(u8, method, "DOM.querySelector")) {
        const selector = getStringParam(params, "selector") orelse return error.MissingSelector;
        const node = self.page.querySelector(selector) orelse return error.SelectorNotFound;
        try out.put("tagName", .{ .string = try allocator.dupe(u8, node.tag_name) });
        if (node.id) |id| try out.put("id", .{ .string = try allocator.dupe(u8, id) });
        try out.put("nodeId", .{ .integer = 1 });
        return;
    }
    if (std.mem.eql(u8, method, "DOM.querySelectorAll")) {
        const selector = getStringParam(params, "selector") orelse return error.MissingSelector;
        const nodes = try self.page.querySelectorAll(selector);
        defer self.page.allocator.free(nodes);
        var node_ids = std.json.Array.init(allocator);
        for (nodes, 0..) |_, idx| {
            try node_ids.append(.{ .integer = @intCast(idx + 1) });
        }
        try out.put("nodeIds", .{ .array = node_ids });
        return;
    }
    if (std.mem.eql(u8, method, "Input.click")) {
        const selector = getStringParam(params, "selector") orelse return error.MissingSelector;
        try self.page.click(selector);
        try out.put("ok", .{ .bool = true });
        return;
    }
    if (std.mem.eql(u8, method, "Input.insertText")) {
        const text = getStringParam(params, "text") orelse return error.MissingText;
        if (getStringParam(params, "selector")) |selector| {
            try self.page.typeText(selector, text);
        } else {
            try self.page.insertText(text);
        }
        try out.put("ok", .{ .bool = true });
        return;
    }
    if (std.mem.eql(u8, method, "Input.focus")) {
        const selector = getStringParam(params, "selector") orelse return error.MissingSelector;
        try self.page.focus(selector);
        try out.put("ok", .{ .bool = true });
        return;
    }
    if (std.mem.eql(u8, method, "Network.enable") or std.mem.eql(u8, method, "Network.disable")) {
        try out.put("ok", .{ .bool = true });
        return;
    }
    if (std.mem.eql(u8, method, "Network.getCookies")) {
        const cookies = std.json.Array.init(allocator);
        try out.put("cookies", .{ .array = cookies });
        return;
    }
    if (std.mem.eql(u8, method, "Network.setExtraHTTPHeaders")) {
        try out.put("ok", .{ .bool = true });
        return;
    }
    if (std.mem.eql(u8, method, "Storage.getItem")) {
        const key = getStringParam(params, "key") orelse return error.MissingKey;
        const scope = getStringParam(params, "scope") orelse "local";
        const value = if (std.mem.eql(u8, scope, "session"))
            self.page.session_storage.getItem(key) orelse ""
        else
            self.page.local_storage.getItem(key) orelse "";
        try out.put("value", .{ .string = try allocator.dupe(u8, value) });
        return;
    }
    if (std.mem.eql(u8, method, "Storage.setItem")) {
        const key = getStringParam(params, "key") orelse return error.MissingKey;
        const value = getStringParam(params, "value") orelse return error.MissingText;
        const scope = getStringParam(params, "scope") orelse "local";
        if (std.mem.eql(u8, scope, "session")) {
            try self.page.session_storage.setItem(key, value);
        } else {
            try self.page.local_storage.setItem(key, value);
        }
        try out.put("ok", .{ .bool = true });
        return;
    }
    return error.UnknownMethod;
}

fn getStringParam(params: ?std.json.Value, name: []const u8) ?[]const u8 {
    const value = params orelse return null;
    if (value != .object) return null;
    const field = value.object.get(name) orelse return null;
    if (field != .string) return null;
    return field.string;
}

fn runtimeRemoteObject(allocator: std.mem.Allocator, value: []const u8) !std.json.Value {
    var result = std.json.Value{ .object = .init(allocator) };
    try result.object.put("type", .{ .string = "string" });
    try result.object.put("value", .{ .string = try allocator.dupe(u8, value) });
    try result.object.put("description", .{ .string = try allocator.dupe(u8, value) });
    return result;
}

fn buildFrameTree(allocator: std.mem.Allocator, page: *Page) !std.json.Value {
    var root_frame = std.json.Value{ .object = .init(allocator) };
    try root_frame.object.put("id", .{ .string = "frame-1" });
    try root_frame.object.put("loaderId", .{ .string = "loader-1" });
    try root_frame.object.put("url", .{ .string = try allocator.dupe(u8, page.url) });
    try root_frame.object.put("mimeType", .{ .string = "text/html" });

    var frame_tree = std.json.Value{ .object = .init(allocator) };
    try frame_tree.object.put("frame", root_frame);

    const iframes = try page.querySelectorAll("iframe");
    defer page.allocator.free(iframes);
    if (iframes.len == 0) return frame_tree;

    var children = std.json.Array.init(allocator);
    for (iframes, 0..) |iframe, idx| {
        var child_frame = std.json.Value{ .object = .init(allocator) };
        try child_frame.object.put("id", .{ .string = try std.fmt.allocPrint(allocator, "frame-{d}", .{idx + 2}) });
        try child_frame.object.put("loaderId", .{ .string = try std.fmt.allocPrint(allocator, "loader-{d}", .{idx + 2}) });
        try child_frame.object.put("url", .{ .string = try allocator.dupe(u8, iframe.getAttribute("src") orelse "about:blank") });
        try child_frame.object.put("mimeType", .{ .string = "text/html" });
        if (iframe.id) |id| {
            try child_frame.object.put("name", .{ .string = try allocator.dupe(u8, id) });
        }

        var child_tree = std.json.Value{ .object = .init(allocator) };
        try child_tree.object.put("frame", child_frame);
        try children.append(child_tree);
    }
    try frame_tree.object.put("childFrames", .{ .array = children });
    return frame_tree;
}

fn documentNode(allocator: std.mem.Allocator, page: *Page) !std.json.Value {
    var root = std.json.Value{ .object = .init(allocator) };
    try root.object.put("nodeId", .{ .integer = 1 });
    try root.object.put("backendNodeId", .{ .integer = 1 });
    try root.object.put("nodeType", .{ .integer = 9 });
    try root.object.put("nodeName", .{ .string = "#document" });
    try root.object.put("localName", .{ .string = "" });
    try root.object.put("nodeValue", .{ .string = "" });

    var children = std.json.Array.init(allocator);
    if (page.querySelector("html")) |html| {
        var html_node = std.json.Value{ .object = .init(allocator) };
        try html_node.object.put("nodeId", .{ .integer = 2 });
        try html_node.object.put("backendNodeId", .{ .integer = 2 });
        try html_node.object.put("nodeType", .{ .integer = 1 });
        try html_node.object.put("nodeName", .{ .string = "HTML" });
        try html_node.object.put("localName", .{ .string = try allocator.dupe(u8, html.tag_name) });
        try html_node.object.put("nodeValue", .{ .string = "" });
        try html_node.object.put("childNodeCount", .{ .integer = 0 });
        try children.append(html_node);
    }
    try root.object.put("childNodeCount", .{ .integer = @intCast(children.items.len) });
    try root.object.put("children", .{ .array = children });
    return root;
}

fn outerHtmlForNode(allocator: std.mem.Allocator, node: @import("../dom/document.zig").DomElement) ![]const u8 {
    var attrs_writer: std.Io.Writer.Allocating = .init(allocator);
    defer attrs_writer.deinit();
    for (node.attributes) |attr| {
        try attrs_writer.writer.print(" {s}=\"{s}\"", .{ attr.name, attr.value });
    }
    return std.fmt.allocPrint(allocator, "<{s}{s}>{s}</{s}>", .{
        node.tag_name,
        attrs_writer.written(),
        node.inner_html,
        node.tag_name,
    });
}

test "adapter handles basic commands" {
    var runtime = try @import("../runtime/runtime.zig").Runtime.init(std.testing.allocator, .{ .backend = .bun });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});
    try page.navigate("about:cdp", .{ .html = "<!DOCTYPE html><html><head><title>cdp</title></head><body><main id=\"app\">Hello</main></body></html>" });

    var adapter = Adapter.init(std.testing.allocator, page);
    const response = try adapter.handle("{\"id\":1,\"method\":\"Runtime.evaluate\",\"params\":{\"expression\":\"document.title\"}}");
    defer std.testing.allocator.free(response);
    try std.testing.expect(std.mem.indexOf(u8, response, "\"cdp\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, response, "\"type\":\"string\"") != null);
}

test "adapter handles page and target style commands" {
    var runtime = try @import("../runtime/runtime.zig").Runtime.init(std.testing.allocator, .{ .backend = .bun });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});
    try page.navigate("about:cdp", .{ .html = "<!DOCTYPE html><html><head><title>cdp</title></head><body><main id=\"app\">Hello</main><iframe id=\"child-a\" src=\"https://child-a.local/\"></iframe><iframe id=\"child-b\" src=\"https://child-b.local/\"></iframe></body></html>" });

    var adapter = Adapter.init(std.testing.allocator, page);
    const target_info = try adapter.handle("{\"id\":2,\"method\":\"Target.getTargetInfo\"}");
    defer std.testing.allocator.free(target_info);
    try std.testing.expect(std.mem.indexOf(u8, target_info, "\"page-1\"") != null);

    const frame_tree = try adapter.handle("{\"id\":3,\"method\":\"Page.getFrameTree\"}");
    defer std.testing.allocator.free(frame_tree);
    try std.testing.expect(std.mem.indexOf(u8, frame_tree, "\"frame-1\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, frame_tree, "\"childFrames\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, frame_tree, "\"https://child-a.local/\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, frame_tree, "\"https://child-b.local/\"") != null);

    const dom_all = try adapter.handle("{\"id\":4,\"method\":\"DOM.querySelectorAll\",\"params\":{\"selector\":\"main\"}}");
    defer std.testing.allocator.free(dom_all);
    try std.testing.expect(std.mem.indexOf(u8, dom_all, "\"nodeIds\"") != null);

    const document = try adapter.handle("{\"id\":5,\"method\":\"DOM.getDocument\"}");
    defer std.testing.allocator.free(document);
    try std.testing.expect(std.mem.indexOf(u8, document, "\"#document\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, document, "\"HTML\"") != null);
}

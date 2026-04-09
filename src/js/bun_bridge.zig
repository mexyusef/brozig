const std = @import("std");

pub const Attr = struct {
    name: []const u8,
    value: []const u8,
};

pub const Element = struct {
    tag_name: []const u8,
    id: ?[]const u8,
    class_name: ?[]const u8,
    text_content: []const u8,
    inner_html: []const u8,
    attributes: []Attr,
};

pub const Rect = struct {
    x: i32,
    y: i32,
    width: i32,
    height: i32,
};

pub const StorageEntry = struct {
    key: []const u8,
    value: []const u8,
};

pub const LifecycleEventKind = enum {
    navigation_started,
    dom_content_loaded,
    load_completed,
    idle,
    navigation_failed,
    selector_wait_failed,
    backend_disconnected,
};

pub const LifecycleEvent = struct {
    kind: LifecycleEventKind,
    url: ?[]const u8 = null,
    message: ?[]const u8 = null,

    pub fn deinit(self: *const LifecycleEvent, allocator: std.mem.Allocator) void {
        if (self.url) |value| allocator.free(value);
        if (self.message) |value| allocator.free(value);
    }
};

pub const State = struct {
    title: []const u8,
    url: []const u8,
    html: []const u8,
    ready_state: []const u8,
    last_error: ?[]const u8,
    history_length: usize,
    history_index: usize,
    history_urls: [][]const u8,
    pending_work_items: usize,
    local_storage: []StorageEntry,
    session_storage: []StorageEntry,

    pub fn deinit(self: *State, allocator: std.mem.Allocator) void {
        allocator.free(self.title);
        allocator.free(self.url);
        allocator.free(self.html);
        allocator.free(self.ready_state);
        if (self.last_error) |value| allocator.free(value);
        for (self.history_urls) |entry| {
            allocator.free(entry);
        }
        allocator.free(self.history_urls);
        for (self.local_storage) |entry| {
            allocator.free(entry.key);
            allocator.free(entry.value);
        }
        allocator.free(self.local_storage);
        for (self.session_storage) |entry| {
            allocator.free(entry.key);
            allocator.free(entry.value);
        }
        allocator.free(self.session_storage);
    }
};

pub const EvalResult = union(enum) {
    string: []const u8,
    number: f64,
    boolean: bool,
    null: void,

    pub fn deinit(self: *EvalResult, allocator: std.mem.Allocator) void {
        switch (self.*) {
            .string => |value| allocator.free(value),
            else => {},
        }
    }
};

pub const CdpInfo = struct {
    ws_url: []const u8,

    pub fn deinit(self: *CdpInfo, allocator: std.mem.Allocator) void {
        allocator.free(self.ws_url);
    }
};

pub const Bridge = struct {
    allocator: std.mem.Allocator,
    child: std.process.Child,
    stdin: std.fs.File,
    stdout: std.fs.File,
    stderr: std.fs.File,
    cwd: []const u8,

    pub fn init(allocator: std.mem.Allocator) !Bridge {
        return initCommand(allocator, &.{ "bun", "run", "bun/runtime.ts" });
    }

    pub fn initCommand(allocator: std.mem.Allocator, argv: []const []const u8) !Bridge {
        const cwd = try discoverRuntimeCwd(allocator);
        errdefer allocator.free(cwd);

        var child = std.process.Child.init(argv, allocator);
        child.stdin_behavior = .Pipe;
        child.stdout_behavior = .Pipe;
        child.stderr_behavior = .Pipe;
        child.cwd = cwd;
        try child.spawn();

        return .{
            .allocator = allocator,
            .child = child,
            .stdin = child.stdin.?,
            .stdout = child.stdout.?,
            .stderr = child.stderr.?,
            .cwd = cwd,
        };
    }

    pub fn deinit(self: *Bridge) void {
        _ = self.child.kill() catch {};
        _ = self.child.wait() catch {};
        self.allocator.free(self.cwd);
    }

    pub fn initPage(self: *Bridge, url: []const u8, html: []const u8) !State {
        return self.decodeState(try self.request(.{
            .command = "init",
            .url = url,
            .html = html,
        }));
    }

    pub fn setContent(self: *Bridge, url: []const u8, html: []const u8) !State {
        return self.decodeState(try self.request(.{
            .command = "setContent",
            .url = url,
            .html = html,
        }));
    }

    pub fn snapshot(self: *Bridge) !State {
        return self.decodeState(try self.request(.{
            .command = "snapshot",
        }));
    }

    pub fn eval(self: *Bridge, expression: []const u8) !EvalResult {
        const parsed = try self.request(.{
            .command = "eval",
            .expression = expression,
        });
        defer parsed.deinit();
        const root = parsed.value;
        try ensureOk(root);
        const result_node = root.object.get("result") orelse return error.InvalidBridgeResponse;
        return decodeEval(self.allocator, result_node);
    }

    pub fn exec(self: *Bridge, script: []const u8) !State {
        return self.decodeState(try self.request(.{
            .command = "exec",
            .script = script,
        }));
    }

    pub fn dumpHtml(self: *Bridge) ![]const u8 {
        const parsed = try self.request(.{ .command = "dumpHtml" });
        defer parsed.deinit();
        const root = parsed.value;
        try ensureOk(root);
        const html = root.object.get("html") orelse return error.InvalidBridgeResponse;
        return dupString(self.allocator, html);
    }

    pub fn querySelector(self: *Bridge, selector: []const u8) !?Element {
        const parsed = try self.request(.{
            .command = "querySelector",
            .selector = selector,
        });
        defer parsed.deinit();
        const root = parsed.value;
        try ensureOk(root);
        const element_node = root.object.get("element") orelse return error.InvalidBridgeResponse;
        if (element_node == .null) return null;
        return try decodeElement(self.allocator, element_node);
    }

    pub fn querySelectorAll(self: *Bridge, selector: []const u8) ![]Element {
        const parsed = try self.request(.{
            .command = "querySelectorAll",
            .selector = selector,
        });
        defer parsed.deinit();
        const root = parsed.value;
        try ensureOk(root);
        const elements_node = root.object.get("elements") orelse return error.InvalidBridgeResponse;
        if (elements_node != .array) return error.InvalidBridgeResponse;
        const elements = try self.allocator.alloc(Element, elements_node.array.items.len);
        errdefer self.allocator.free(elements);
        for (elements_node.array.items, 0..) |item, i| {
            elements[i] = try decodeElement(self.allocator, item);
        }
        return elements;
    }

    pub fn activeElement(self: *Bridge) !?Element {
        const parsed = try self.request(.{ .command = "activeElement" });
        defer parsed.deinit();
        const root = parsed.value;
        try ensureOk(root);
        const element_node = root.object.get("element") orelse return error.InvalidBridgeResponse;
        if (element_node == .null) return null;
        return try decodeElement(self.allocator, element_node);
    }

    pub fn click(self: *Bridge, selector: []const u8) !State {
        return self.decodeState(try self.request(.{
            .command = "click",
            .selector = selector,
        }));
    }

    pub fn typeText(self: *Bridge, selector: []const u8, text: []const u8) !State {
        return self.decodeState(try self.request(.{
            .command = "typeText",
            .selector = selector,
            .text = text,
        }));
    }

    pub fn insertText(self: *Bridge, text: []const u8) !State {
        return self.decodeState(try self.request(.{
            .command = "insertText",
            .text = text,
        }));
    }

    pub fn focus(self: *Bridge, selector: []const u8) !State {
        return self.decodeState(try self.request(.{
            .command = "focus",
            .selector = selector,
        }));
    }

    pub fn waitForSelector(self: *Bridge, selector: []const u8, timeout_ms: u32) !State {
        return self.decodeState(try self.request(.{
            .command = "waitForSelector",
            .selector = selector,
            .timeoutMs = timeout_ms,
        }));
    }

    pub fn drainLifecycleEvents(self: *Bridge) ![]LifecycleEvent {
        const parsed = try self.request(.{ .command = "drainLifecycleEvents" });
        defer parsed.deinit();
        const root = parsed.value;
        try ensureOk(root);
        const events_node = root.object.get("events") orelse return error.InvalidBridgeResponse;
        if (events_node != .array) return error.InvalidBridgeResponse;
        const out = try self.allocator.alloc(LifecycleEvent, events_node.array.items.len);
        errdefer self.allocator.free(out);
        for (events_node.array.items, 0..) |item, i| {
            out[i] = try decodeLifecycleEvent(self.allocator, item);
        }
        return out;
    }

    pub fn getRect(self: *Bridge, selector: []const u8) !Rect {
        const parsed = try self.request(.{
            .command = "getRect",
            .selector = selector,
        });
        defer parsed.deinit();
        const root = parsed.value;
        try ensureOk(root);
        const rect = root.object.get("rect") orelse return error.InvalidBridgeResponse;
        return .{
            .x = @intCast(try expectInteger(rect.object.get("x") orelse return error.InvalidBridgeResponse)),
            .y = @intCast(try expectInteger(rect.object.get("y") orelse return error.InvalidBridgeResponse)),
            .width = @intCast(try expectInteger(rect.object.get("width") orelse return error.InvalidBridgeResponse)),
            .height = @intCast(try expectInteger(rect.object.get("height") orelse return error.InvalidBridgeResponse)),
        };
    }

    pub fn back(self: *Bridge) !State {
        return self.decodeState(try self.request(.{ .command = "back" }));
    }

    pub fn forward(self: *Bridge) !State {
        return self.decodeState(try self.request(.{ .command = "forward" }));
    }

    pub fn reload(self: *Bridge) !State {
        return self.decodeState(try self.request(.{ .command = "reload" }));
    }

    pub fn startCdpServer(self: *Bridge, host: []const u8, port: u16) !CdpInfo {
        const parsed = try self.request(.{
            .command = "startCdpServer",
            .host = host,
            .port = port,
        });
        defer parsed.deinit();
        const root = parsed.value;
        try ensureOk(root);
        const cdp = root.object.get("cdp") orelse return error.InvalidBridgeResponse;
        return .{
            .ws_url = try dupString(self.allocator, cdp.object.get("wsUrl") orelse return error.InvalidBridgeResponse),
        };
    }

    fn request(self: *Bridge, payload: anytype) !std.json.Parsed(std.json.Value) {
        var writer: std.Io.Writer.Allocating = .init(self.allocator);
        defer writer.deinit();
        try std.json.Stringify.value(payload, .{}, &writer.writer);
        const request_json = try writer.toOwnedSlice();
        defer self.allocator.free(request_json);

        try self.stdin.writeAll(request_json);
        try self.stdin.writeAll("\n");

        while (true) {
            const line = try self.readLine();
            errdefer self.allocator.free(line);

            if (line.len == 0) {
                self.allocator.free(line);
                continue;
            }

            const parsed = std.json.parseFromSlice(std.json.Value, self.allocator, line, .{}) catch {
                std.log.warn("ignoring non-json bridge line: {s}", .{line});
                self.allocator.free(line);
                continue;
            };
            self.allocator.free(line);
            return parsed;
        }
    }

    fn readLine(self: *Bridge) ![]u8 {
        var out: std.ArrayListUnmanaged(u8) = .{};
        errdefer out.deinit(self.allocator);

        var buf: [1]u8 = undefined;
        while (true) {
            const amt = try self.stdout.read(&buf);
            if (amt == 0) {
                const stderr_output = self.stderr.readToEndAlloc(self.allocator, 64 * 1024) catch null;
                defer if (stderr_output) |output| self.allocator.free(output);
                if (stderr_output) |output| {
                    if (output.len != 0) std.log.err("brozig bridge stderr:\n{s}", .{output});
                }
                return error.EndOfStream;
            }
            if (buf[0] == '\n') break;
            try out.append(self.allocator, buf[0]);
        }
        return out.toOwnedSlice(self.allocator);
    }

    fn decodeState(self: *Bridge, parsed: std.json.Parsed(std.json.Value)) !State {
        defer parsed.deinit();
        const root = parsed.value;
        try ensureOk(root);
        const state = root.object.get("state") orelse return error.InvalidBridgeResponse;
        return decodeStateNode(self.allocator, state);
    }
};

fn discoverRuntimeCwd(allocator: std.mem.Allocator) ![]const u8 {
    const cwd = try std.fs.cwd().realpathAlloc(allocator, ".");
    errdefer allocator.free(cwd);
    if (runtimeAssetsExist(cwd)) return cwd;
    allocator.free(cwd);

    const exe_path = try std.fs.selfExePathAlloc(allocator);
    defer allocator.free(exe_path);

    var candidates: [4]?[]const u8 = .{ null, null, null, null };
    var candidate_count: usize = 0;

    if (std.fs.path.dirname(exe_path)) |exe_dir| {
        candidates[candidate_count] = try allocator.dupe(u8, exe_dir);
        candidate_count += 1;

        if (std.fs.path.dirname(exe_dir)) |parent| {
            candidates[candidate_count] = try allocator.dupe(u8, parent);
            candidate_count += 1;

            if (std.fs.path.dirname(parent)) |grandparent| {
                candidates[candidate_count] = try allocator.dupe(u8, grandparent);
                candidate_count += 1;
            }
        }
    }

    defer {
        for (candidates[0..candidate_count]) |maybe_candidate| {
            if (maybe_candidate) |candidate| allocator.free(candidate);
        }
    }

    for (candidates[0..candidate_count]) |maybe_candidate| {
        const candidate = maybe_candidate.?;
        if (runtimeAssetsExist(candidate)) {
            return allocator.dupe(u8, candidate);
        }
        const nested = try std.fs.path.join(allocator, &.{ candidate, "brozig" });
        defer allocator.free(nested);
        if (runtimeAssetsExist(nested)) {
            return allocator.dupe(u8, nested);
        }
    }

    return error.RuntimeAssetsNotFound;
}

fn runtimeAssetsExist(base_dir: []const u8) bool {
    var joined_buf: [std.fs.max_path_bytes]u8 = undefined;
    const bun_path = std.fmt.bufPrint(&joined_buf, "{s}\\bun\\runtime.ts", .{base_dir}) catch return false;
    if (std.fs.accessAbsolute(bun_path, .{})) {
        return true;
    } else |_| {}

    const playwright_path = std.fmt.bufPrint(&joined_buf, "{s}\\playwright\\runtime.ts", .{base_dir}) catch return false;
    if (std.fs.accessAbsolute(playwright_path, .{})) {
        return true;
    } else |_| {
        return false;
    }
}

fn ensureOk(root: std.json.Value) !void {
    const ok = root.object.get("ok") orelse return error.InvalidBridgeResponse;
    if (ok != .bool or !ok.bool) {
        const err_value = root.object.get("error") orelse return error.BridgeCommandFailed;
        if (err_value == .string) {
            const classified = classifyBridgeError(err_value.string);
            switch (classified) {
                error.Timeout,
                error.SelectorNotFound,
                error.NavigationFailed,
                => {},
                else => std.log.err("brozig bun bridge error: {s}", .{err_value.string}),
            }
            return classified;
        }
        return error.BridgeCommandFailed;
    }
}

fn classifyBridgeError(message: []const u8) anyerror {
    if (std.mem.eql(u8, message, "SelectorNotFound")) return error.SelectorNotFound;
    if (std.mem.eql(u8, message, "Timeout")) return error.Timeout;
    if (std.mem.startsWith(u8, message, "TimeoutException")) return error.Timeout;
    if (std.mem.startsWith(u8, message, "NavigationFailed:")) return error.NavigationFailed;
    if (std.mem.startsWith(u8, message, "UnsupportedCommand:startCdpServer")) return error.BackendDoesNotSupportCdp;
    if (std.mem.startsWith(u8, message, "UnknownCommand:")) return error.BackendProtocolError;
    if (std.mem.indexOf(u8, message, "No active DOM") != null) return error.PageNotReady;
    return error.BridgeCommandFailed;
}

test "bridge error classifier keeps stable user-facing errors" {
    try std.testing.expect(classifyBridgeError("SelectorNotFound") == error.SelectorNotFound);
    try std.testing.expect(classifyBridgeError("TimeoutException: timed out") == error.Timeout);
    try std.testing.expect(classifyBridgeError("UnsupportedCommand:startCdpServer") == error.BackendDoesNotSupportCdp);
}

fn decodeStateNode(allocator: std.mem.Allocator, node: std.json.Value) !State {
    return .{
        .title = try dupString(allocator, node.object.get("title") orelse return error.InvalidBridgeResponse),
        .url = try dupString(allocator, node.object.get("url") orelse return error.InvalidBridgeResponse),
        .html = try dupString(allocator, node.object.get("html") orelse return error.InvalidBridgeResponse),
        .ready_state = try dupString(allocator, node.object.get("readyState") orelse return error.InvalidBridgeResponse),
        .last_error = if (node.object.get("lastError")) |value| try dupOptionalString(allocator, value) else null,
        .history_length = @intCast(try expectInteger(node.object.get("historyLength") orelse return error.InvalidBridgeResponse)),
        .history_index = @intCast(try expectInteger(node.object.get("historyIndex") orelse return error.InvalidBridgeResponse)),
        .history_urls = try decodeHistoryUrls(
            allocator,
            node.object.get("historyUrls"),
            node.object.get("url") orelse return error.InvalidBridgeResponse,
            node.object.get("historyLength") orelse return error.InvalidBridgeResponse,
        ),
        .pending_work_items = if (node.object.get("pendingWorkItems")) |value|
            @intCast(try expectInteger(value))
        else
            0,
        .local_storage = try decodeStorageEntries(allocator, node.object.get("localStorage") orelse return error.InvalidBridgeResponse),
        .session_storage = try decodeStorageEntries(allocator, node.object.get("sessionStorage") orelse return error.InvalidBridgeResponse),
    };
}

fn decodeLifecycleEvent(allocator: std.mem.Allocator, node: std.json.Value) !LifecycleEvent {
    if (node != .object) return error.InvalidBridgeResponse;
    const kind_str = try expectString(node.object.get("kind") orelse return error.InvalidBridgeResponse);
    return .{
        .kind = std.meta.stringToEnum(LifecycleEventKind, kind_str) orelse return error.InvalidBridgeResponse,
        .url = if (node.object.get("url")) |value| try dupOptionalString(allocator, value) else null,
        .message = if (node.object.get("message")) |value| try dupOptionalString(allocator, value) else null,
    };
}

fn decodeHistoryUrls(
    allocator: std.mem.Allocator,
    maybe_urls: ?std.json.Value,
    url_node: std.json.Value,
    history_length_node: std.json.Value,
) ![][]const u8 {
    if (maybe_urls) |node| {
        if (node != .array) return error.InvalidBridgeResponse;
        const out = try allocator.alloc([]const u8, node.array.items.len);
        errdefer allocator.free(out);
        for (node.array.items, 0..) |item, i| {
            out[i] = try dupString(allocator, item);
        }
        return out;
    }

    const history_length: usize = @intCast(try expectInteger(history_length_node));
    const out = try allocator.alloc([]const u8, history_length);
    errdefer allocator.free(out);
    const url = try expectString(url_node);
    for (out) |*item| {
        item.* = try allocator.dupe(u8, url);
    }
    return out;
}

fn decodeStorageEntries(allocator: std.mem.Allocator, node: std.json.Value) ![]StorageEntry {
    if (node != .array) return error.InvalidBridgeResponse;
    const out = try allocator.alloc(StorageEntry, node.array.items.len);
    errdefer allocator.free(out);
    for (node.array.items, 0..) |item, i| {
        out[i] = .{
            .key = try dupString(allocator, item.object.get("key") orelse return error.InvalidBridgeResponse),
            .value = try dupString(allocator, item.object.get("value") orelse return error.InvalidBridgeResponse),
        };
    }
    return out;
}

fn decodeElement(allocator: std.mem.Allocator, node: std.json.Value) !Element {
    const attrs_node = node.object.get("attributes") orelse return error.InvalidBridgeResponse;
    if (attrs_node != .array) return error.InvalidBridgeResponse;
    const attrs = try allocator.alloc(Attr, attrs_node.array.items.len);
    errdefer allocator.free(attrs);
    for (attrs_node.array.items, 0..) |attr_node, i| {
        attrs[i] = .{
            .name = try dupString(allocator, attr_node.object.get("name") orelse return error.InvalidBridgeResponse),
            .value = try dupString(allocator, attr_node.object.get("value") orelse return error.InvalidBridgeResponse),
        };
    }

    return .{
        .tag_name = try dupString(allocator, node.object.get("tagName") orelse return error.InvalidBridgeResponse),
        .id = if (node.object.get("id")) |id_node| try dupOptionalString(allocator, id_node) else null,
        .class_name = if (node.object.get("className")) |class_node| try dupOptionalString(allocator, class_node) else null,
        .text_content = try dupString(allocator, node.object.get("textContent") orelse return error.InvalidBridgeResponse),
        .inner_html = try dupString(allocator, node.object.get("innerHTML") orelse return error.InvalidBridgeResponse),
        .attributes = attrs,
    };
}

fn decodeEval(allocator: std.mem.Allocator, node: std.json.Value) !EvalResult {
    const kind = try expectString(node.object.get("kind") orelse return error.InvalidBridgeResponse);
    if (std.mem.eql(u8, kind, "null")) return .{ .null = {} };
    if (std.mem.eql(u8, kind, "boolean")) {
        const value = node.object.get("boolean") orelse return error.InvalidBridgeResponse;
        if (value != .bool) return error.InvalidBridgeResponse;
        return .{ .boolean = value.bool };
    }
    if (std.mem.eql(u8, kind, "number")) {
        const value = node.object.get("number") orelse return error.InvalidBridgeResponse;
        return .{ .number = switch (value) {
            .float => value.float,
            .integer => @floatFromInt(value.integer),
            else => return error.InvalidBridgeResponse,
        } };
    }
    return .{ .string = try dupString(allocator, node.object.get("value") orelse return error.InvalidBridgeResponse) };
}

fn dupString(allocator: std.mem.Allocator, node: std.json.Value) ![]const u8 {
    return allocator.dupe(u8, try expectString(node));
}

fn dupOptionalString(allocator: std.mem.Allocator, node: std.json.Value) !?[]const u8 {
    if (node == .null) return null;
    const value = try allocator.dupe(u8, try expectString(node));
    return value;
}

fn expectString(node: std.json.Value) ![]const u8 {
    if (node != .string) return error.InvalidBridgeResponse;
    return node.string;
}

fn expectInteger(node: std.json.Value) !i64 {
    return switch (node) {
        .integer => node.integer,
        .float => @intFromFloat(node.float),
        else => error.InvalidBridgeResponse,
    };
}

const std = @import("std");
const Adapter = @import("adapter.zig").Adapter;
const Page = @import("../page/page.zig").Page;

const browser_target_id = "browser-1";
const page_target_id = "page-1";
const browser_ws_path = "/devtools/browser/" ++ browser_target_id;
const page_ws_path = "/devtools/page/" ++ page_target_id;
const frame_id = "frame-1";
const loader_id = "loader-1";
const browser_session_id = "browser-session-1";
const page_session_id = "page-session-1";

pub const Server = struct {
    allocator: std.mem.Allocator,
    page: *Page,
    ws_url: ?[]const u8 = null,
    browser_url: ?[]const u8 = null,
    tcp_server: ?std.net.Server = null,
    accept_thread: ?std.Thread = null,
    stop_flag: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    page_mutex: std.Thread.Mutex = .{},

    pub fn init(allocator: std.mem.Allocator, page: *Page) Server {
        return .{
            .allocator = allocator,
            .page = page,
        };
    }

    pub fn deinit(self: *Server) void {
        self.stop_flag.store(true, .release);
        if (self.tcp_server) |*server| {
            server.deinit();
            self.tcp_server = null;
        }
        if (self.accept_thread) |thread| {
            thread.join();
            self.accept_thread = null;
        }
        if (self.ws_url) |ws_url| {
            self.allocator.free(ws_url);
            self.ws_url = null;
        }
        if (self.browser_url) |browser_url| {
            self.allocator.free(browser_url);
            self.browser_url = null;
        }
    }

    pub fn start(self: *Server, listen_address: std.net.Address) ![]const u8 {
        if (self.ws_url) |existing| return existing;

        try self.bind(listen_address);
        self.accept_thread = try std.Thread.spawn(.{}, acceptLoop, .{self});

        std.log.info("brozig CDP websocket listening at {s}", .{self.ws_url.?});
        return self.ws_url.?;
    }

    pub fn endpoint(self: *const Server) ?[]const u8 {
        return self.ws_url;
    }

    pub fn address(self: *const Server) ?std.net.Address {
        return if (self.tcp_server) |server| server.listen_address else null;
    }

    pub fn serve(self: *Server, listen_address: std.net.Address) !void {
        if (self.ws_url == null) {
            try self.bind(listen_address);
            std.log.info("brozig CDP websocket listening at {s}", .{self.ws_url.?});
        }
        self.acceptLoop();
    }

    fn acceptLoop(self: *Server) void {
        while (!self.stop_flag.load(.acquire)) {
            const connection = self.tcp_server.?.accept() catch |err| {
                if (self.stop_flag.load(.acquire)) return;
                switch (err) {
                    error.SocketNotListening,
                    error.ConnectionAborted,
                    => return,
                    else => {
                        std.log.err("brozig cdp accept error: {s}", .{@errorName(err)});
                        continue;
                    },
                }
            };
            self.handleConnection(connection);
        }
    }

    fn bind(self: *Server, listen_address: std.net.Address) !void {
        var server = try listen_address.listen(.{ .reuse_address = true });
        errdefer server.deinit();

        const host = try formatHost(self.allocator, server.listen_address);
        defer self.allocator.free(host);

        const port = server.listen_address.getPort();
        self.browser_url = try std.fmt.allocPrint(self.allocator, "http://{s}:{d}", .{ host, port });
        errdefer {
            self.allocator.free(self.browser_url.?);
            self.browser_url = null;
        }
        self.ws_url = try std.fmt.allocPrint(self.allocator, "ws://{s}:{d}{s}", .{ host, port, browser_ws_path });
        errdefer {
            self.allocator.free(self.ws_url.?);
            self.ws_url = null;
        }

        self.stop_flag.store(false, .release);
        self.tcp_server = server;
    }

    fn handleConnection(self: *Server, connection: std.net.Server.Connection) void {
        defer connection.stream.close();

        var send_buffer: [4096]u8 = undefined;
        var recv_buffer: [8192]u8 = undefined;
        var connection_reader = connection.stream.reader(&recv_buffer);
        var connection_writer = connection.stream.writer(&send_buffer);
        var server: std.http.Server = .init(connection_reader.interface(), &connection_writer.interface);

        while (!self.stop_flag.load(.acquire)) {
            var request = server.receiveHead() catch |err| switch (err) {
                error.HttpConnectionClosing => return,
                else => {
                    std.log.err("brozig cdp receive head error: {s}", .{@errorName(err)});
                    return;
                },
            };

            switch (request.upgradeRequested()) {
                .websocket => |opt_key| {
                    const key = opt_key orelse {
                        self.respondPlainText(&request, .bad_request, "missing websocket key") catch {};
                        return;
                    };
                    self.handleWebSocketRequest(&request, key) catch |err| {
                        std.log.err("brozig cdp websocket error: {s}", .{@errorName(err)});
                        return;
                    };
                    return;
                },
                .other => |name| {
                    std.log.warn("brozig cdp unsupported upgrade request: {s}", .{name});
                    self.respondPlainText(&request, .bad_request, "unsupported upgrade") catch {};
                    return;
                },
                .none => {
                    self.handleHttpRequest(&request) catch |err| {
                        std.log.err("brozig cdp http request failed: {s}", .{@errorName(err)});
                        return;
                    };
                },
            }
        }
    }

    fn handleHttpRequest(self: *Server, request: *std.http.Server.Request) !void {
        const target = stripQuery(request.head.target);
        if (matchesPath(target, &.{ "/json/version", "/json/version/" })) {
            const body = try self.buildDiscoveryJson();
            defer self.allocator.free(body);
            return self.respondJson(request, body);
        }
        if (matchesPath(target, &.{ "/json", "/json/", "/json/list", "/json/list/" })) {
            const body = try self.buildTargetListJson();
            defer self.allocator.free(body);
            return self.respondJson(request, body);
        }
        if (std.mem.eql(u8, target, "/")) {
            const body = try self.buildDiscoveryJson();
            defer self.allocator.free(body);
            return self.respondJson(request, body);
        }
        return self.respondPlainText(request, .not_found, "not found");
    }

    fn handleWebSocketRequest(self: *Server, request: *std.http.Server.Request, key: []const u8) !void {
        const target = stripQuery(request.head.target);
        if (!std.mem.eql(u8, target, browser_ws_path) and !std.mem.eql(u8, target, page_ws_path)) {
            return self.respondPlainText(request, .not_found, "unknown websocket endpoint");
        }

        var socket = try request.respondWebSocket(.{ .key = key });
        try socket.flush();
        try self.serveWebSocket(&socket);
    }

    fn serveWebSocket(self: *Server, socket: *std.http.Server.WebSocket) !void {
        while (!self.stop_flag.load(.acquire)) {
            const message = socket.readSmallMessage() catch |err| switch (err) {
                error.ConnectionClose, error.EndOfStream => return,
                else => return err,
            };

            switch (message.opcode) {
                .ping => {
                    try socket.writeMessage(message.data, .pong);
                    continue;
                },
                .text, .binary => {
                    const response = try self.handleWebSocketMessage(message.data, socket);
                    defer self.allocator.free(response);
                    try socket.writeMessage(response, .text);
                },
                else => {},
            }
        }
    }

    fn handleWebSocketMessage(self: *Server, message: []const u8, socket: *std.http.Server.WebSocket) ![]u8 {
        const meta = parseMessageMeta(self.allocator, message) catch MessageMeta{};
        defer {
            if (meta.method) |value| self.allocator.free(value);
            if (meta.session_id) |value| self.allocator.free(value);
        }

        self.page_mutex.lock();
        defer self.page_mutex.unlock();

        var adapter = Adapter.init(self.allocator, self.page);
        const response = adapter.handle(message) catch |err| {
            return self.buildErrorResponse(meta, errorMessageFor(err));
        };

        if (meta.method) |method| {
            if (std.mem.eql(u8, method, "Target.setAutoAttach")) {
                try self.emitSessionReadyEvents(socket, meta.session_id);
            } else if (std.mem.eql(u8, method, "Page.navigate")) {
                try self.emitSessionReadyEvents(socket, meta.session_id);
            } else if (std.mem.eql(u8, method, "Target.detachFromTarget")) {
                try self.emitDetachedEvent(socket, meta.session_id orelse page_session_id);
            }
        }

        return response;
    }

    fn emitSessionReadyEvents(self: *Server, socket: *std.http.Server.WebSocket, requested_session_id: ?[]const u8) !void {
        const current_session_id = requested_session_id orelse page_session_id;
        const snapshot = self.snapshotTarget();

        const attached_event = .{
            .method = "Target.attachedToTarget",
            .params = .{
                .sessionId = current_session_id,
                .targetInfo = .{
                    .targetId = page_target_id,
                    .type = "page",
                    .title = snapshot.title,
                    .url = snapshot.url,
                    .attached = true,
                    .canAccessOpener = false,
                    .browserContextId = "default",
                },
                .waitingForDebugger = false,
            },
        };
        try self.writeJsonMessage(socket, attached_event);

        const frame_event = .{
            .method = "Page.frameNavigated",
            .sessionId = current_session_id,
            .params = .{
                .frame = .{
                    .id = frame_id,
                    .loaderId = loader_id,
                    .url = snapshot.url,
                    .securityOrigin = "null",
                    .mimeType = "text/html",
                },
            },
        };
        try self.writeJsonMessage(socket, frame_event);

        const now_seconds = @as(f64, @floatFromInt(std.time.milliTimestamp())) / 1000.0;
        const dom_loaded_event = .{
            .method = "Page.domContentEventFired",
            .sessionId = current_session_id,
            .params = .{ .timestamp = now_seconds },
        };
        try self.writeJsonMessage(socket, dom_loaded_event);

        const load_event = .{
            .method = "Page.loadEventFired",
            .sessionId = current_session_id,
            .params = .{ .timestamp = now_seconds },
        };
        try self.writeJsonMessage(socket, load_event);
    }

    fn emitDetachedEvent(self: *Server, socket: *std.http.Server.WebSocket, session_id: []const u8) !void {
        const event = .{
            .method = "Target.detachedFromTarget",
            .params = .{
                .sessionId = session_id,
                .targetId = page_target_id,
            },
        };
        try self.writeJsonMessage(socket, event);
    }

    fn buildDiscoveryJson(self: *Server) ![]u8 {
        const snapshot = self.snapshotTarget();
        const payload = .{
            .Browser = "brozig/0.2",
            .@"Protocol-Version" = "1.3",
            .protocolVersion = "brozig-cdp/1",
            .product = "brozig/0.2",
            .userAgent = "brozig/0.2",
            .title = snapshot.title,
            .url = snapshot.url,
            .webSocketDebuggerUrl = self.ws_url.?,
        };
        return stringifyJson(self.allocator, payload);
    }

    fn buildTargetListJson(self: *Server) ![]u8 {
        const snapshot = self.snapshotTarget();
        const host = self.browser_url.?;
        const payload = [_]struct {
            id: []const u8,
            type: []const u8,
            title: []const u8,
            url: []const u8,
            webSocketDebuggerUrl: []const u8,
            devtoolsFrontendUrl: []const u8,
        }{
            .{
                .id = page_target_id,
                .type = "page",
                .title = snapshot.title,
                .url = snapshot.url,
                .webSocketDebuggerUrl = try std.fmt.allocPrint(self.allocator, "{s}{s}", .{ trimTrailingSlash(host), page_ws_path }),
                .devtoolsFrontendUrl = "",
            },
        };
        defer self.allocator.free(payload[0].webSocketDebuggerUrl);
        return stringifyJson(self.allocator, payload);
    }

    fn snapshotTarget(self: *Server) struct { title: []const u8, url: []const u8 } {
        return .{
            .title = if (self.page.document.asConst()) |doc| doc.title else "",
            .url = self.page.url,
        };
    }

    fn respondJson(self: *Server, request: *std.http.Server.Request, body: []const u8) !void {
        _ = self;
        try request.respond(body, .{
            .extra_headers = &.{
                .{ .name = "Content-Type", .value = "application/json" },
            },
        });
    }

    fn respondPlainText(self: *Server, request: *std.http.Server.Request, status: std.http.Status, body: []const u8) !void {
        _ = self;
        try request.respond(body, .{
            .status = status,
            .extra_headers = &.{
                .{ .name = "Content-Type", .value = "text/plain" },
            },
        });
    }

    fn writeJsonMessage(self: *Server, socket: *std.http.Server.WebSocket, payload: anytype) !void {
        const json = try stringifyJson(self.allocator, payload);
        defer self.allocator.free(json);
        try socket.writeMessage(json, .text);
    }

    fn buildErrorResponse(self: *Server, meta: MessageMeta, message: []const u8) ![]u8 {
        const payload = .{
            .id = meta.id,
            .sessionId = meta.session_id,
            .@"error" = .{
                .code = -32000,
                .message = message,
            },
        };
        return stringifyJson(self.allocator, payload);
    }
};

const MessageMeta = struct {
    id: ?u64 = null,
    method: ?[]const u8 = null,
    session_id: ?[]const u8 = null,
};

fn parseMessageMeta(allocator: std.mem.Allocator, message: []const u8) !MessageMeta {
    const Parsed = struct {
        id: ?u64 = null,
        method: ?[]const u8 = null,
        sessionId: ?[]const u8 = null,
    };
    var parsed = try std.json.parseFromSlice(Parsed, allocator, message, .{});
    defer parsed.deinit();
    return .{
        .id = parsed.value.id,
        .method = if (parsed.value.method) |value| try allocator.dupe(u8, value) else null,
        .session_id = if (parsed.value.sessionId) |value| try allocator.dupe(u8, value) else null,
    };
}

fn errorMessageFor(err: anyerror) []const u8 {
    return switch (err) {
        error.SelectorNotFound => "SelectorNotFound",
        error.Timeout, error.PageNotReady => "Timeout",
        error.MissingUrl => "MissingUrl",
        error.MissingExpression => "MissingExpression",
        error.MissingSelector => "MissingSelector",
        error.MissingText => "MissingText",
        error.MissingKey => "MissingKey",
        error.UnknownMethod => "UnknownMethod",
        else => @errorName(err),
    };
}

fn stringifyJson(allocator: std.mem.Allocator, payload: anytype) ![]u8 {
    var writer: std.Io.Writer.Allocating = .init(allocator);
    defer writer.deinit();
    try std.json.Stringify.value(payload, .{}, &writer.writer);
    return writer.toOwnedSlice();
}

fn stripQuery(target: []const u8) []const u8 {
    const query_index = std.mem.indexOfScalar(u8, target, '?') orelse return target;
    return target[0..query_index];
}

fn matchesPath(target: []const u8, candidates: []const []const u8) bool {
    for (candidates) |candidate| {
        if (std.mem.eql(u8, target, candidate)) return true;
    }
    return false;
}

fn trimTrailingSlash(url: []const u8) []const u8 {
    if (url.len != 0 and url[url.len - 1] == '/') return url[0 .. url.len - 1];
    return url;
}

fn formatHost(allocator: std.mem.Allocator, address: std.net.Address) ![]const u8 {
    const full = try std.fmt.allocPrint(allocator, "{f}", .{address});
    defer allocator.free(full);
    const colon = std.mem.lastIndexOfScalar(u8, full, ':') orelse return allocator.dupe(u8, full);
    return allocator.dupe(u8, full[0..colon]);
}

test "cdp server serves discovery and websocket commands" {
    var runtime = try @import("../runtime/runtime.zig").Runtime.init(std.testing.allocator, .{ .backend = .bun });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{ .name = "cdp-server" });
    defer browser.deinit();
    const page = try browser.newPage(.{});
    try page.navigate("about:cdp", .{
        .html = "<!DOCTYPE html><html><head><title>cdp</title></head><body><main id=\"app\">Hello</main></body></html>",
    });

    var server = Server.init(std.testing.allocator, page);
    defer server.deinit();
    _ = try server.start(try std.net.Address.parseIp("127.0.0.1", 0));

    var client = std.http.Client{ .allocator = std.testing.allocator };
    defer client.deinit();

    const browser_url = server.browser_url.?;
    const version_url = try std.fmt.allocPrint(std.testing.allocator, "{s}/json/version", .{browser_url});
    defer std.testing.allocator.free(version_url);

    var response = try client.fetch(.{
        .location = .{ .url = version_url },
        .response_storage = .{ .dynamic = &std.ArrayList(u8).init(std.testing.allocator) },
    });
    defer response.deinit();
    defer response.response_storage.dynamic.deinit();

    try std.testing.expect(response.status == .ok);
    try std.testing.expect(std.mem.indexOf(u8, response.response_storage.dynamic.items, "webSocketDebuggerUrl") != null);

    const address = server.address().?;
    var stream = try std.net.tcpConnectToAddress(address);
    defer stream.close();

    var write_buffer: [1024]u8 = undefined;
    var writer = stream.writer(&write_buffer);
    const handshake = try std.fmt.allocPrint(std.testing.allocator,
        "GET {s} HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n",
        .{ browser_ws_path, address.getPort() });
    defer std.testing.allocator.free(handshake);
    try writer.interface.writeAll(handshake);
    try writer.interface.flush();

    var read_buffer: [4096]u8 = undefined;
    var reader = stream.reader(&read_buffer);
    const head = try readUntilHeaderEnd(std.testing.allocator, &reader.interface);
    defer std.testing.allocator.free(head);
    try std.testing.expect(std.mem.indexOf(u8, head, "101 Switching Protocols") != null);

    const request_json = "{\"id\":1,\"method\":\"Browser.getVersion\",\"params\":{}}";
    try writeClientTextFrame(&writer.interface, request_json);
    const frame = try readServerFrame(std.testing.allocator, &reader.interface);
    defer std.testing.allocator.free(frame);
    try std.testing.expect(std.mem.indexOf(u8, frame, "\"product\"") != null);
}

fn readUntilHeaderEnd(allocator: std.mem.Allocator, reader: *std.Io.Reader) ![]u8 {
    var bytes: std.ArrayListUnmanaged(u8) = .{};
    defer bytes.deinit(allocator);

    var byte: [1]u8 = undefined;
    while (true) {
        const amount = try reader.readSliceShort(&byte);
        if (amount.len == 0) return error.EndOfStream;
        try bytes.append(allocator, amount[0]);
        if (bytes.items.len >= 4 and std.mem.eql(u8, bytes.items[bytes.items.len - 4 ..], "\r\n\r\n")) {
            return bytes.toOwnedSlice(allocator);
        }
    }
}

fn writeClientTextFrame(writer: *std.Io.Writer, payload: []const u8) !void {
    const mask: [4]u8 = .{ 0x12, 0x34, 0x56, 0x78 };
    try writer.writeByte(0x81);
    if (payload.len <= 125) {
        try writer.writeByte(@as(u8, @intCast(payload.len)) | 0x80);
    } else return error.PayloadTooLarge;
    try writer.writeAll(&mask);

    var masked = try std.heap.page_allocator.alloc(u8, payload.len);
    defer std.heap.page_allocator.free(masked);
    for (payload, 0..) |byte, index| {
        masked[index] = byte ^ mask[index % mask.len];
    }
    try writer.writeAll(masked);
    try writer.flush();
}

fn readServerFrame(allocator: std.mem.Allocator, reader: *std.Io.Reader) ![]u8 {
    const first = (try reader.takeArray(2)).*;
    const payload_len = first[1] & 0x7f;
    if ((first[0] & 0x0f) != 0x1) return error.UnexpectedOpCode;
    if ((first[1] & 0x80) != 0) return error.UnexpectedMaskBit;

    const len: usize = switch (payload_len) {
        126 => try reader.takeInt(u16, .big),
        127 => @intCast(try reader.takeInt(u64, .big)),
        else => payload_len,
    };
    const data = try allocator.alloc(u8, len);
    errdefer allocator.free(data);
    const payload = try reader.take(len);
    @memcpy(data, payload);
    return data;
}

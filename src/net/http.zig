const std = @import("std");

pub const Header = struct {
    name: []const u8,
    value: []const u8,
};

pub const Headers = struct {
    allocator: std.mem.Allocator,
    items: std.ArrayListUnmanaged(Header) = .{},

    pub fn init(allocator: std.mem.Allocator) Headers {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Headers) void {
        for (self.items.items) |header| {
            self.allocator.free(header.name);
            self.allocator.free(header.value);
        }
        self.items.deinit(self.allocator);
    }

    pub fn append(self: *Headers, name: []const u8, value: []const u8) !void {
        try self.items.append(self.allocator, .{
            .name = try self.allocator.dupe(u8, name),
            .value = try self.allocator.dupe(u8, value),
        });
    }
};

pub const Request = struct {
    method: []const u8 = "GET",
    url: []const u8,
    headers: Headers,
    body: ?[]const u8 = null,

    pub fn deinit(self: *Request) void {
        self.headers.deinit();
    }
};

pub const Response = struct {
    allocator: std.mem.Allocator,
    status: u16,
    url: []const u8,
    final_url: []const u8,
    body: []const u8,
    headers: Headers,

    pub fn deinit(self: *Response) void {
        self.allocator.free(self.url);
        self.allocator.free(self.final_url);
        self.allocator.free(self.body);
        self.headers.deinit();
    }

    pub fn ok(self: *const Response) bool {
        return self.status >= 200 and self.status < 300;
    }

    pub fn contentType(self: *const Response) ?[]const u8 {
        for (self.headers.items.items) |header| {
            if (std.ascii.eqlIgnoreCase(header.name, "content-type")) return header.value;
        }
        return null;
    }
};

pub const HttpClient = struct {
    allocator: std.mem.Allocator,
    user_agent: []const u8,
    obey_robots: bool,
    proxy_url: ?[]const u8,
    inner: std.http.Client,

    pub fn init(allocator: std.mem.Allocator, user_agent: []const u8, obey_robots: bool, proxy_url: ?[]const u8) HttpClient {
        return .{
            .allocator = allocator,
            .user_agent = user_agent,
            .obey_robots = obey_robots,
            .proxy_url = proxy_url,
            .inner = .{ .allocator = allocator },
        };
    }

    pub fn deinit(self: *HttpClient) void {
        self.inner.deinit();
    }

    pub fn fetch(self: *HttpClient, url: []const u8) !Response {
        if (std.mem.startsWith(u8, url, "data:")) return fetchDataUri(self.allocator, url);
        if (std.mem.startsWith(u8, url, "file://")) return fetchFile(self.allocator, url);
        if (std.mem.startsWith(u8, url, "http://") or std.mem.startsWith(u8, url, "https://")) {
            if (self.obey_robots) try self.ensureRobotsAllowed(url);
            return fetchHttp(self, url);
        }
        if (std.mem.startsWith(u8, url, "about:")) {
            return .{
                .allocator = self.allocator,
                .status = 200,
                .url = try self.allocator.dupe(u8, url),
                .final_url = try self.allocator.dupe(u8, url),
                .body = try self.allocator.dupe(u8, ""),
                .headers = Headers.init(self.allocator),
            };
        }
        return error.UnsupportedScheme;
    }

    pub fn fetchText(self: *HttpClient, url: []const u8) ![]const u8 {
        var response = try self.fetch(url);
        defer response.deinit();
        return self.allocator.dupe(u8, response.body);
    }

    fn ensureRobotsAllowed(self: *HttpClient, url: []const u8) !void {
        const parsed = try std.Uri.parse(url);
        const host = parsed.host orelse return;
        const scheme = parsed.scheme;
        if (!std.mem.eql(u8, scheme, "http") and !std.mem.eql(u8, scheme, "https")) return;

        const default_port: u16 = if (std.mem.eql(u8, scheme, "https")) 443 else 80;
        const port = parsed.port orelse default_port;
        const robots_url = try std.fmt.allocPrint(self.allocator, "{s}://{s}:{d}/robots.txt", .{ scheme, host.percent_encoded, port });
        defer self.allocator.free(robots_url);

        var robots_response = fetchHttp(self, robots_url) catch return;
        defer robots_response.deinit();

        if (robots_response.status >= 400) return;

        const path = parsed.path.percent_encoded;
        if (!isPathAllowedByRobots(self.user_agent, path, robots_response.body)) {
            return error.RobotsTxtDisallowed;
        }
    }
};

fn fetchHttp(self: *HttpClient, url: []const u8) !Response {
    var body_writer: std.Io.Writer.Allocating = .init(self.allocator);
    defer body_writer.deinit();
    var headers = Headers.init(self.allocator);
    errdefer headers.deinit();
    if (self.proxy_url) |proxy_url| {
        try headers.append("x-brozig-proxy", proxy_url);
    }
    const result = try self.inner.fetch(.{
        .location = .{ .url = url },
        .headers = .{
            .user_agent = .{ .override = self.user_agent },
            .accept_encoding = .{ .override = "identity" },
        },
        .response_writer = &body_writer.writer,
    });

    return .{
        .allocator = self.allocator,
        .status = @intFromEnum(result.status),
        .url = try self.allocator.dupe(u8, url),
        .final_url = try self.allocator.dupe(u8, url),
        .body = try body_writer.toOwnedSlice(),
        .headers = headers,
    };
}

fn fetchFile(allocator: std.mem.Allocator, url: []const u8) !Response {
    const path_buf = try allocator.dupe(u8, url["file://".len..]);
    defer allocator.free(path_buf);

    var path = path_buf;
    if (path.len >= 3 and path[0] == '/' and std.ascii.isAlphabetic(path[1]) and path[2] == ':') {
        path = path[1..];
    }
    _ = std.Uri.percentDecodeInPlace(path);

    const file = try std.fs.openFileAbsolute(path, .{});
    defer file.close();
    const body = try file.readToEndAlloc(allocator, 10 * 1024 * 1024);

    var headers = Headers.init(allocator);
    try headers.append("content-type", "text/plain");
    return .{
        .allocator = allocator,
        .status = 200,
        .url = try allocator.dupe(u8, url),
        .final_url = try allocator.dupe(u8, url),
        .body = body,
        .headers = headers,
    };
}

fn fetchDataUri(allocator: std.mem.Allocator, url: []const u8) !Response {
    const comma = std.mem.indexOfScalar(u8, url, ',') orelse return error.InvalidDataUri;
    const meta = url[5..comma];
    const body_buf = try allocator.dupe(u8, url[comma + 1 ..]);
    const decoded = std.Uri.percentDecodeInPlace(body_buf);

    var headers = Headers.init(allocator);
    try headers.append("content-type", if (meta.len == 0) "text/plain" else meta);
    defer allocator.free(body_buf);
    return .{
        .allocator = allocator,
        .status = 200,
        .url = try allocator.dupe(u8, url),
        .final_url = try allocator.dupe(u8, url),
        .body = try allocator.dupe(u8, decoded),
        .headers = headers,
    };
}

fn isPathAllowedByRobots(user_agent: []const u8, path: []const u8, robots: []const u8) bool {
    var applies = false;
    var best_specificity: usize = 0;
    var blocked_by_len: usize = 0;
    var allowed_by_len: usize = 0;

    var lines = std.mem.tokenizeAny(u8, robots, "\r\n");
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, &std.ascii.whitespace);
        if (line.len == 0 or line[0] == '#') continue;
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const name = std.mem.trim(u8, line[0..colon], &std.ascii.whitespace);
        const value = std.mem.trim(u8, line[colon + 1 ..], &std.ascii.whitespace);

        if (std.ascii.eqlIgnoreCase(name, "user-agent")) {
            const match_any = std.mem.eql(u8, value, "*");
            const match_exact = asciiContainsIgnoreCase(user_agent, value);
            applies = match_any or match_exact;
            if (applies) {
                best_specificity = value.len;
            }
            continue;
        }

        if (!applies) continue;

        if (std.ascii.eqlIgnoreCase(name, "disallow")) {
            if (value.len == 0) continue;
            if (std.mem.startsWith(u8, path, value) and value.len >= blocked_by_len and best_specificity > 0) {
                blocked_by_len = value.len;
            }
        } else if (std.ascii.eqlIgnoreCase(name, "allow")) {
            if (value.len == 0) continue;
            if (std.mem.startsWith(u8, path, value) and value.len >= allowed_by_len and best_specificity > 0) {
                allowed_by_len = value.len;
            }
        }
    }

    return allowed_by_len >= blocked_by_len;
}

fn asciiContainsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (needle.len > haystack.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle.len], needle)) return true;
    }
    return false;
}

test "http client fetches data uri" {
    var client = HttpClient.init(std.testing.allocator, "brozig/test", false, null);
    defer client.deinit();

    var response = try client.fetch("data:text/plain,hello%20world");
    defer response.deinit();

    try std.testing.expectEqual(@as(u16, 200), response.status);
    try std.testing.expectEqualStrings("hello world", response.body);
}

test "robots parser blocks matching disallow" {
    try std.testing.expect(!isPathAllowedByRobots(
        "brozig/0.1",
        "/private/report",
        "User-agent: *\nDisallow: /private\n",
    ));
    try std.testing.expect(isPathAllowedByRobots(
        "brozig/0.1",
        "/public/report",
        "User-agent: *\nDisallow: /private\n",
    ));
    try std.testing.expect(isPathAllowedByRobots(
        "brozig/0.1",
        "/private/open",
        "User-agent: *\nDisallow: /private\nAllow: /private/open\n",
    ));
}

const std = @import("std");
const Page = @import("page.zig").Page;
const brozig_url = @import("../url.zig");

pub const ScriptKind = enum {
    javascript,
    module,
    importmap,
};

pub const ScriptMode = enum {
    normal,
    @"defer",
    async,
};

const ScriptSpec = struct {
    kind: ScriptKind,
    mode: ScriptMode,
    src: ?[]const u8 = null,
    code: []const u8 = "",
};

pub const ScriptManager = struct {
    allocator: std.mem.Allocator,
    static_scripts_done: bool = false,
    is_evaluating: bool = false,
    new_document_scripts: std.StringHashMapUnmanaged([]const u8) = .{},
    next_new_document_script_id: usize = 1,
    normal_scripts: std.ArrayListUnmanaged(ScriptSpec) = .{},
    defer_scripts: std.ArrayListUnmanaged(ScriptSpec) = .{},
    async_scripts: std.ArrayListUnmanaged(ScriptSpec) = .{},
    importmap: std.StringHashMapUnmanaged([]const u8) = .{},
    imported_modules: std.StringHashMapUnmanaged([]const u8) = .{},

    pub fn init(allocator: std.mem.Allocator) ScriptManager {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *ScriptManager) void {
        self.reset();
        var new_doc_it = self.new_document_scripts.iterator();
        while (new_doc_it.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.free(entry.value_ptr.*);
        }
        self.new_document_scripts.deinit(self.allocator);
        var import_it = self.importmap.iterator();
        while (import_it.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.free(entry.value_ptr.*);
        }
        self.importmap.deinit(self.allocator);

        var module_it = self.imported_modules.iterator();
        while (module_it.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.free(entry.value_ptr.*);
        }
        self.imported_modules.deinit(self.allocator);
    }

    pub fn reset(self: *ScriptManager) void {
        self.deinitScripts(&self.normal_scripts);
        self.deinitScripts(&self.defer_scripts);
        self.deinitScripts(&self.async_scripts);
        self.static_scripts_done = false;
        self.is_evaluating = false;
    }

    pub fn addScriptToEvaluateOnNewDocument(self: *ScriptManager, source: []const u8) ![]u8 {
        const identifier = try std.fmt.allocPrint(self.allocator, "{d}", .{self.next_new_document_script_id});
        self.next_new_document_script_id += 1;
        const gop = try self.new_document_scripts.getOrPut(self.allocator, identifier);
        if (!gop.found_existing) {
            gop.value_ptr.* = try self.allocator.dupe(u8, source);
        }
        return identifier;
    }

    pub fn removeScriptToEvaluateOnNewDocument(self: *ScriptManager, identifier: []const u8) bool {
        var it = self.new_document_scripts.iterator();
        while (it.next()) |entry| {
            if (!std.mem.eql(u8, entry.key_ptr.*, identifier)) continue;
            const owned_key = entry.key_ptr.*;
            const owned_value = entry.value_ptr.*;
            _ = self.new_document_scripts.remove(identifier);
            self.allocator.free(owned_key);
            self.allocator.free(owned_value);
            return true;
        }
        return false;
    }

    pub fn process(self: *ScriptManager, page: *Page, html: []const u8) !void {
        self.reset();
        try self.executeNewDocumentScripts(page);
        var scripts = try self.scanScripts(html);
        defer self.deinitScripts(&scripts);

        for (scripts.items) |script| {
            switch (script.mode) {
                .normal => try self.normal_scripts.append(self.allocator, try self.cloneScript(script)),
                .@"defer" => try self.defer_scripts.append(self.allocator, try self.cloneScript(script)),
                .async => try self.async_scripts.append(self.allocator, try self.cloneScript(script)),
            }
        }

        try self.evaluate(page);
        self.staticScriptsDone();
        try self.evaluate(page);
        try self.queueAsync(page);
    }

    pub fn resolveSpecifier(self: *ScriptManager, allocator: std.mem.Allocator, specifier: []const u8) ![]const u8 {
        if (self.importmap.get(specifier)) |resolved| {
            return allocator.dupe(u8, resolved);
        }
        return allocator.dupe(u8, specifier);
    }

    fn staticScriptsDone(self: *ScriptManager) void {
        self.static_scripts_done = true;
    }

    fn evaluate(self: *ScriptManager, page: *Page) !void {
        if (self.is_evaluating) return;
        self.is_evaluating = true;
        defer self.is_evaluating = false;

        try self.executeQueue(page, &self.normal_scripts);
        if (!self.static_scripts_done) return;

        page.documentIsLoaded();
        try self.executeQueue(page, &self.defer_scripts);
        if (self.async_scripts.items.len == 0) {
            page.documentIsComplete();
        }
    }

    fn executeNewDocumentScripts(self: *ScriptManager, page: *Page) !void {
        var it = self.new_document_scripts.iterator();
        while (it.next()) |entry| {
            var state = try page.engine.exec(entry.value_ptr.*);
            defer state.deinit(page.allocator);
            try page.applyState(&state);
        }
    }

    fn executeQueue(self: *ScriptManager, page: *Page, queue: *std.ArrayListUnmanaged(ScriptSpec)) !void {
        for (queue.items) |script| {
            try self.execute(page, script);
        }
        self.deinitScripts(queue);
    }

    fn execute(self: *ScriptManager, page: *Page, script: ScriptSpec) !void {
        const code = if (script.src) |src| blk: {
            if (script.kind == .module) {
                const resolved = try self.resolveSpecifier(page.allocator, src);
                defer page.allocator.free(resolved);
                if (self.imported_modules.get(resolved)) |cached| {
                    break :blk try self.allocator.dupe(u8, cached);
                }
                const loaded = try page.fetchTextResolved(resolved);
                const gop = try self.imported_modules.getOrPut(self.allocator, try self.allocator.dupe(u8, resolved));
                if (!gop.found_existing) {
                    gop.value_ptr.* = try self.allocator.dupe(u8, loaded);
                }
                break :blk loaded;
            }
            break :blk try page.fetchTextResolved(src);
        } else try self.allocator.dupe(u8, script.code);
        defer self.allocator.free(code);

        if (script.kind == .importmap) {
            try self.parseImportmap(page, code);
            return;
        }

        var state = try page.engine.exec(code);
        defer state.deinit(page.allocator);
        try page.applyState(&state);
    }

    fn queueAsync(self: *ScriptManager, page: *Page) !void {
        for (self.async_scripts.items) |script| {
            const code = if (script.src) |src|
                try page.fetchTextResolved(src)
            else
                try self.allocator.dupe(u8, script.code);
            defer self.allocator.free(code);
            try page.setTimeoutScript(code, 1);
        }
        self.deinitScripts(&self.async_scripts);
    }

    fn parseImportmap(self: *ScriptManager, page: *Page, code: []const u8) !void {
        var parsed = try std.json.parseFromSlice(std.json.Value, page.allocator, code, .{});
        defer parsed.deinit();
        if (parsed.value != .object) return;
        const imports = parsed.value.object.get("imports") orelse return;
        if (imports != .object) return;

        var it = imports.object.iterator();
        while (it.next()) |entry| {
            if (entry.value_ptr.* != .string) continue;
            const key = try self.allocator.dupe(u8, entry.key_ptr.*);
            const resolved_src = try brozig_url.resolve(page.allocator, page.url, entry.value_ptr.*.string);
            defer page.allocator.free(resolved_src);
            const resolved = try self.allocator.dupe(u8, resolved_src);
            const gop = try self.importmap.getOrPut(self.allocator, key);
            if (gop.found_existing) {
                self.allocator.free(gop.key_ptr.*);
                self.allocator.free(gop.value_ptr.*);
            }
            gop.key_ptr.* = key;
            gop.value_ptr.* = resolved;
        }
    }

    fn cloneScript(self: *ScriptManager, script: ScriptSpec) !ScriptSpec {
        return .{
            .kind = script.kind,
            .mode = script.mode,
            .src = if (script.src) |src| try self.allocator.dupe(u8, src) else null,
            .code = try self.allocator.dupe(u8, script.code),
        };
    }

    fn deinitScripts(self: *ScriptManager, queue: *std.ArrayListUnmanaged(ScriptSpec)) void {
        for (queue.items) |script| {
            if (script.src) |src| self.allocator.free(src);
            self.allocator.free(script.code);
        }
        queue.deinit(self.allocator);
        queue.* = .{};
    }

    fn scanScripts(self: *ScriptManager, html: []const u8) !std.ArrayListUnmanaged(ScriptSpec) {
        var list: std.ArrayListUnmanaged(ScriptSpec) = .{};
        var index: usize = 0;
        while (std.mem.indexOfPos(u8, html, index, "<script")) |start| {
            const open_end = std.mem.indexOfScalarPos(u8, html, start, '>') orelse break;
            const close = std.mem.indexOfPos(u8, html, open_end + 1, "</script>") orelse break;
            const attrs_src = html[start + "<script".len .. open_end];
            const code = std.mem.trim(u8, html[open_end + 1 .. close], &std.ascii.whitespace);

            var attrs = try parseAttributes(self.allocator, attrs_src);
            defer freeAttrs(self.allocator, &attrs);

            const src = findAttr(attrs.items, "src");
            const typ = findAttr(attrs.items, "type");
            const kind: ScriptKind = if (typ != null and std.ascii.eqlIgnoreCase(typ.?, "module"))
                .module
            else if (typ != null and std.ascii.eqlIgnoreCase(typ.?, "importmap"))
                .importmap
            else
                .javascript;

            const mode: ScriptMode = if (hasAttr(attrs.items, "async"))
                .async
            else if (kind == .module or hasAttr(attrs.items, "defer"))
                .@"defer"
            else
                .normal;

            try list.append(self.allocator, .{
                .kind = kind,
                .mode = mode,
                .src = if (src) |value| try self.allocator.dupe(u8, value) else null,
                .code = try self.allocator.dupe(u8, code),
            });

            index = close + "</script>".len;
        }
        return list;
    }
};

const Attr = struct {
    name: []const u8,
    value: []const u8,
};

fn parseAttributes(allocator: std.mem.Allocator, src: []const u8) !std.ArrayListUnmanaged(Attr) {
    var attrs: std.ArrayListUnmanaged(Attr) = .{};
    var index: usize = 0;
    while (index < src.len) {
        while (index < src.len and std.ascii.isWhitespace(src[index])) : (index += 1) {}
        if (index >= src.len) break;

        const name_start = index;
        while (index < src.len and src[index] != '=' and !std.ascii.isWhitespace(src[index])) : (index += 1) {}
        const name = std.mem.trim(u8, src[name_start..index], &std.ascii.whitespace);
        if (name.len == 0) break;

        while (index < src.len and std.ascii.isWhitespace(src[index])) : (index += 1) {}

        var value: []const u8 = "";
        if (index < src.len and src[index] == '=') {
            index += 1;
            while (index < src.len and std.ascii.isWhitespace(src[index])) : (index += 1) {}
            if (index < src.len and (src[index] == '"' or src[index] == '\'')) {
                const quote = src[index];
                index += 1;
                const value_start = index;
                while (index < src.len and src[index] != quote) : (index += 1) {}
                value = src[value_start..@min(index, src.len)];
                if (index < src.len) index += 1;
            }
        }

        try attrs.append(allocator, .{
            .name = try allocator.dupe(u8, name),
            .value = try allocator.dupe(u8, value),
        });
    }
    return attrs;
}

fn freeAttrs(allocator: std.mem.Allocator, attrs: *std.ArrayListUnmanaged(Attr)) void {
    for (attrs.items) |attr| {
        allocator.free(attr.name);
        allocator.free(attr.value);
    }
    attrs.deinit(allocator);
}

fn findAttr(attrs: []const Attr, name: []const u8) ?[]const u8 {
    for (attrs) |attr| {
        if (std.ascii.eqlIgnoreCase(attr.name, name)) return attr.value;
    }
    return null;
}

fn hasAttr(attrs: []const Attr, name: []const u8) bool {
    return findAttr(attrs, name) != null;
}

test "script manager supports add/remove script to evaluate on new document" {
    var runtime = try @import("../runtime/runtime.zig").Runtime.init(std.testing.allocator, .{ .backend = .bun });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});

    const identifier = try page.script_manager.addScriptToEvaluateOnNewDocument("window.__brozig_preload = 'ready';");

    try page.navigate("about:preload", .{
        .html = "<!DOCTYPE html><html><head><title>preload</title></head><body></body></html>",
    });

    const value = try page.evalString("window.__brozig_preload");
    defer std.testing.allocator.free(value);
    try std.testing.expectEqualStrings("ready", value);
    try std.testing.expect(page.script_manager.removeScriptToEvaluateOnNewDocument(identifier));
}

test "script manager keeps script ordering behavior close to browser order fixture" {
    var runtime = try @import("../runtime/runtime.zig").Runtime.init(std.testing.allocator, .{ .backend = .bun });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});

    try page.navigate("about:order", .{
        .html =
            "<!DOCTYPE html><html><head>" ++
            "<script>window.__order = 'a';</script>" ++
            "<script async>window.__order += 'd';</script>" ++
            "<script defer>window.__order += 'c';</script>" ++
            "<script>window.__order += 'b';</script>" ++
            "</head><body></body></html>",
    });
    try page.waitUntil(.idle, 100);

    const value = try page.evalString("window.__order");
    defer std.testing.allocator.free(value);
    try std.testing.expectEqualStrings("abcd", value);
}

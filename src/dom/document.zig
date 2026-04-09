const std = @import("std");

pub const Attribute = struct {
    name: []const u8,
    value: []const u8,
};

pub const DomElement = struct {
    index: usize,
    parent_index: ?usize = null,
    tag_name: []const u8,
    id: ?[]const u8 = null,
    class_name: ?[]const u8 = null,
    text_content: []const u8 = "",
    inner_html: []const u8 = "",
    attributes: []Attribute = &.{},

    pub fn getAttribute(self: DomElement, name: []const u8) ?[]const u8 {
        for (self.attributes) |attr| {
            if (std.mem.eql(u8, attr.name, name)) return attr.value;
        }
        return null;
    }
};

const SimpleSelector = struct {
    const AttributeOperator = enum {
        exists,
        equals,
        contains_word,
        prefix_or_exact,
        starts_with,
        ends_with,
        contains,
    };

    const AttributeSelector = struct {
        name: []const u8,
        op: AttributeOperator,
        value: ?[]const u8 = null,
    };

    universal: bool = false,
    tag_name: ?[]const u8 = null,
    id: ?[]const u8 = null,
    classes: [8][]const u8 = undefined,
    class_count: usize = 0,
    attrs: [8]AttributeSelector = undefined,
    attr_count: usize = 0,
};

pub const DomDocument = struct {
    allocator: std.mem.Allocator,
    html: []const u8,
    title: []const u8,
    body_inner_html: []const u8,
    elements: std.ArrayListUnmanaged(DomElement),

    pub fn parse(allocator: std.mem.Allocator, html: []const u8) !DomDocument {
        var doc = DomDocument{
            .allocator = allocator,
            .html = try allocator.dupe(u8, html),
            .title = "",
            .body_inner_html = "",
            .elements = .{},
        };
        errdefer doc.deinit();

        doc.title = try extractTagContents(allocator, html, "title") orelse try allocator.dupe(u8, "");
        doc.body_inner_html = try extractTagContents(allocator, html, "body") orelse try allocator.dupe(u8, "");
        try doc.scanElements();
        return doc;
    }

    pub fn deinit(self: *DomDocument) void {
        self.allocator.free(self.html);
        self.allocator.free(self.title);
        self.allocator.free(self.body_inner_html);
        for (self.elements.items) |element| {
            self.allocator.free(element.tag_name);
            self.allocator.free(element.text_content);
            self.allocator.free(element.inner_html);
            for (element.attributes) |attr| {
                self.allocator.free(attr.name);
                self.allocator.free(attr.value);
            }
            self.allocator.free(element.attributes);
        }
        self.elements.deinit(self.allocator);
    }

    pub fn serialize(self: *const DomDocument, allocator: std.mem.Allocator) ![]const u8 {
        return allocator.dupe(u8, self.html);
    }

    pub fn setTitle(self: *DomDocument, title: []const u8) !void {
        try self.replaceTagContents("title", title);
    }

    pub fn setBodyInnerHtml(self: *DomDocument, html: []const u8) !void {
        try self.replaceTagContents("body", html);
    }

    pub fn setTextContent(self: *DomDocument, selector: []const u8, text: []const u8) !void {
        const element = self.querySelector(selector) orelse return error.SelectorNotFound;
        try self.replaceSpecificElementContent(element.tag_name, selector, text);
    }

    pub fn setAttribute(self: *DomDocument, selector: []const u8, name: []const u8, value: []const u8) !void {
        const element = self.querySelector(selector) orelse return error.SelectorNotFound;
        try self.replaceSpecificOpenTag(element.tag_name, selector, name, value);
    }

    pub fn hasSelector(self: *const DomDocument, selector: []const u8) bool {
        return self.querySelector(selector) != null;
    }

    pub fn selectorIndex(self: *const DomDocument, selector: []const u8) ?usize {
        for (self.elements.items, 0..) |_, i| {
            if (matchesSelector(self, i, selector)) return i;
        }
        return null;
    }

    pub fn querySelector(self: *const DomDocument, selector: []const u8) ?DomElement {
        for (self.elements.items, 0..) |element, i| {
            if (matchesSelector(self, i, selector)) return element;
        }
        return null;
    }

    pub fn querySelectorAll(self: *const DomDocument, selector: []const u8, allocator: std.mem.Allocator) ![]DomElement {
        var matches: std.ArrayListUnmanaged(DomElement) = .{};
        errdefer matches.deinit(allocator);
        for (self.elements.items, 0..) |element, i| {
            if (matchesSelector(self, i, selector)) {
                try matches.append(allocator, element);
            }
        }
        return matches.toOwnedSlice(allocator);
    }

    pub fn getElementById(self: *const DomDocument, id: []const u8) ?DomElement {
        var buf: [256]u8 = undefined;
        const selector = std.fmt.bufPrint(&buf, "#{s}", .{id}) catch return null;
        return self.querySelector(selector);
    }

    pub fn childElementCount(self: *const DomDocument) usize {
        return self.elements.items.len;
    }

    pub fn closestElement(self: *const DomDocument, element_index: usize, selector: []const u8) ?DomElement {
        if (std.mem.trim(u8, selector, &std.ascii.whitespace).len == 0) return null;

        var cursor: ?usize = element_index;
        while (cursor) |index| {
            if (matchesSelector(self, index, selector)) {
                return self.elements.items[index];
            }
            cursor = self.elements.items[index].parent_index;
        }
        return null;
    }

    pub fn closest(self: *const DomDocument, from_selector: []const u8, selector: []const u8) ?DomElement {
        const start_index = self.selectorIndex(from_selector) orelse return null;
        return self.closestElement(start_index, selector);
    }

    fn scanElements(self: *DomDocument) !void {
        var index: usize = 0;
        var stack: std.ArrayListUnmanaged(usize) = .{};
        defer stack.deinit(self.allocator);

        while (index < self.html.len) {
            const open_rel = std.mem.indexOfScalarPos(u8, self.html, index, '<') orelse break;
            index = open_rel + 1;
            if (index >= self.html.len) break;

            const marker = self.html[index];
            if (marker == '!') {
                const comment_end = std.mem.indexOf(u8, self.html[index..], ">") orelse break;
                index += comment_end + 1;
                continue;
            }
            if (marker == '?') {
                const close = std.mem.indexOfScalarPos(u8, self.html, index, '>') orelse break;
                index = close + 1;
                continue;
            }
            if (marker == '/') {
                const close = std.mem.indexOfScalarPos(u8, self.html, index, '>') orelse break;
                if (stack.items.len > 0) _ = stack.pop();
                index = close + 1;
                continue;
            }

            const close = std.mem.indexOfScalarPos(u8, self.html, index, '>') orelse break;
            const tag_chunk = std.mem.trim(u8, self.html[index..close], &std.ascii.whitespace);
            if (tag_chunk.len == 0) {
                index = close + 1;
                continue;
            }

            const self_closing = tag_chunk[tag_chunk.len - 1] == '/';
            const normalized_chunk = if (self_closing)
                std.mem.trimRight(u8, tag_chunk[0 .. tag_chunk.len - 1], &std.ascii.whitespace)
            else
                tag_chunk;

            const tag_end = std.mem.indexOfAny(u8, normalized_chunk, &std.ascii.whitespace) orelse normalized_chunk.len;
            if (!isLikelyTagName(normalized_chunk[0..tag_end])) {
                index = close + 1;
                continue;
            }

            const tag_name = try asciiLowerDup(self.allocator, normalized_chunk[0..tag_end]);
            errdefer self.allocator.free(tag_name);

            const attrs_src = std.mem.trim(u8, normalized_chunk[tag_end..], &std.ascii.whitespace);
            const attr_slice = try parseAttributes(self.allocator, attrs_src);
            errdefer freeAttributes(self.allocator, attr_slice);

            const next_open = std.mem.indexOfScalarPos(u8, self.html, close + 1, '<') orelse self.html.len;
            const text_content = try self.allocator.dupe(u8, std.mem.trim(u8, self.html[close + 1 .. next_open], &std.ascii.whitespace));
            errdefer self.allocator.free(text_content);

            const inner_html = try extractTagContents(self.allocator, self.html, tag_name) orelse try self.allocator.dupe(u8, "");
            errdefer self.allocator.free(inner_html);
            const id = findAttr(attr_slice, "id");
            const class_name = findAttr(attr_slice, "class");
            const element_index = self.elements.items.len;

            try self.elements.append(self.allocator, .{
                .index = element_index,
                .parent_index = if (stack.items.len > 0) stack.items[stack.items.len - 1] else null,
                .tag_name = tag_name,
                .id = id,
                .class_name = class_name,
                .text_content = text_content,
                .inner_html = inner_html,
                .attributes = attr_slice,
            });

            if (!self_closing and !isVoidElement(tag_name)) {
                try stack.append(self.allocator, element_index);
            }

            index = close + 1;
        }
    }

    fn replaceTagContents(self: *DomDocument, tag_name: []const u8, new_contents: []const u8) !void {
        const new_html = try rebuildTagContents(self.allocator, self.html, tag_name, null, new_contents);
        defer self.allocator.free(new_html);
        try self.reloadFromHtml(new_html);
    }

    fn replaceSpecificElementContent(self: *DomDocument, tag_name: []const u8, selector: []const u8, new_contents: []const u8) !void {
        const new_html = try rebuildTagContents(self.allocator, self.html, tag_name, selector, new_contents);
        defer self.allocator.free(new_html);
        try self.reloadFromHtml(new_html);
    }

    fn reloadFromHtml(self: *DomDocument, html: []const u8) !void {
        const new_doc = try DomDocument.parse(self.allocator, html);
        self.deinit();
        self.* = new_doc;
    }

    fn replaceSpecificOpenTag(self: *DomDocument, tag_name: []const u8, selector: []const u8, attr_name: []const u8, attr_value: []const u8) !void {
        const new_html = try rebuildOpenTagAttribute(self.allocator, self.html, tag_name, selector, attr_name, attr_value);
        defer self.allocator.free(new_html);
        try self.reloadFromHtml(new_html);
    }
};

fn findAttr(attrs: []const Attribute, name: []const u8) ?[]const u8 {
    for (attrs) |attr| {
        if (std.mem.eql(u8, attr.name, name)) return attr.value;
    }
    return null;
}

fn matchesSelector(doc: *const DomDocument, element_index: usize, selector: []const u8) bool {
    const trimmed = std.mem.trim(u8, selector, &std.ascii.whitespace);
    if (trimmed.len == 0) return false;

    var parts: [16][]const u8 = undefined;
    var count: usize = 0;
    var it = std.mem.tokenizeAny(u8, trimmed, &std.ascii.whitespace);
    while (it.next()) |part| {
        if (count >= parts.len) return false;
        parts[count] = part;
        count += 1;
    }
    if (count == 0) return false;

    return matchesSelectorParts(doc, element_index, parts[0..count], count - 1);
}

fn matchesSelectorParts(doc: *const DomDocument, element_index: usize, parts: []const []const u8, part_index: usize) bool {
    const simple = parseSimpleSelector(parts[part_index]) catch return false;
    if (!matchesSimpleSelector(doc.elements.items[element_index], simple)) return false;
    if (part_index == 0) return true;

    var cursor = doc.elements.items[element_index].parent_index;
    while (cursor) |ancestor_index| {
        if (matchesSelectorParts(doc, ancestor_index, parts, part_index - 1)) return true;
        cursor = doc.elements.items[ancestor_index].parent_index;
    }
    return false;
}

fn parseSimpleSelector(selector: []const u8) !SimpleSelector {
    var simple = SimpleSelector{};
    if (selector.len == 0) return error.InvalidSelector;

    var index: usize = 0;
    while (index < selector.len) {
        switch (selector[index]) {
            '*' => {
                simple.universal = true;
                index += 1;
            },
            '#' => {
                index += 1;
                const start = index;
                while (index < selector.len and selector[index] != '.' and selector[index] != '#') : (index += 1) {}
                if (start == index) return error.InvalidSelector;
                simple.id = selector[start..index];
            },
            '.' => {
                index += 1;
                const start = index;
                while (index < selector.len and selector[index] != '.' and selector[index] != '#' and selector[index] != '[') : (index += 1) {}
                if (start == index or simple.class_count >= simple.classes.len) return error.InvalidSelector;
                simple.classes[simple.class_count] = selector[start..index];
                simple.class_count += 1;
            },
            '[' => {
                if (simple.attr_count >= simple.attrs.len) return error.InvalidSelector;
                const parsed = try parseAttributeSelector(selector, &index);
                simple.attrs[simple.attr_count] = parsed;
                simple.attr_count += 1;
            },
            else => {
                const start = index;
                while (index < selector.len and selector[index] != '.' and selector[index] != '#' and selector[index] != '[') : (index += 1) {}
                if (simple.tag_name != null) return error.InvalidSelector;
                simple.tag_name = selector[start..index];
            },
        }
    }

    if (!simple.universal and simple.tag_name == null and simple.id == null and simple.class_count == 0 and simple.attr_count == 0) {
        return error.InvalidSelector;
    }

    return simple;
}

fn matchesSimpleSelector(element: DomElement, simple: SimpleSelector) bool {
    if (simple.tag_name) |tag_name| {
        if (!std.ascii.eqlIgnoreCase(element.tag_name, tag_name)) return false;
    } else if (!simple.universal and simple.id == null and simple.class_count == 0 and simple.attr_count == 0) {
        return false;
    }

    if (simple.id) |id| {
        if (element.id == null or !std.mem.eql(u8, element.id.?, id)) return false;
    }

    if (simple.class_count > 0) {
        const classes = element.class_name orelse return false;
        for (simple.classes[0..simple.class_count]) |wanted| {
            if (!containsClass(classes, wanted)) return false;
        }
    }

    for (simple.attrs[0..simple.attr_count]) |attr| {
        const value = element.getAttribute(attr.name);
        switch (attr.op) {
            .exists => if (value == null) return false,
            .equals => if (value == null or !std.mem.eql(u8, value.?, attr.value.?)) return false,
            .contains_word => if (value == null or !containsClass(value.?, attr.value.?)) return false,
            .prefix_or_exact => if (value == null or !(std.mem.eql(u8, value.?, attr.value.?) or startsWithDashPrefix(value.?, attr.value.?))) return false,
            .starts_with => if (value == null or !std.mem.startsWith(u8, value.?, attr.value.?)) return false,
            .ends_with => if (value == null or !std.mem.endsWith(u8, value.?, attr.value.?)) return false,
            .contains => if (value == null or std.mem.indexOf(u8, value.?, attr.value.?) == null) return false,
        }
    }

    return true;
}

fn parseAttributeSelector(selector: []const u8, index: *usize) !SimpleSelector.AttributeSelector {
    if (selector[index.*] != '[') return error.InvalidSelector;
    index.* += 1;

    const name_start = index.*;
    while (index.* < selector.len and selector[index.*] != ']' and selector[index.*] != '=' and selector[index.*] != '~' and selector[index.*] != '|' and selector[index.*] != '^' and selector[index.*] != '$' and selector[index.*] != '*') : (index.* += 1) {}
    const name = std.mem.trim(u8, selector[name_start..index.*], &std.ascii.whitespace);
    if (name.len == 0) return error.InvalidSelector;

    if (index.* >= selector.len) return error.InvalidSelector;
    if (selector[index.*] == ']') {
        index.* += 1;
        return .{ .name = name, .op = .exists };
    }

    const op = if (selector[index.*] == '=') blk: {
        index.* += 1;
        break :blk SimpleSelector.AttributeOperator.equals;
    } else if (index.* + 1 < selector.len and selector[index.* + 1] == '=') blk: {
        const current = selector[index.*];
        index.* += 2;
        break :blk switch (current) {
            '~' => SimpleSelector.AttributeOperator.contains_word,
            '|' => SimpleSelector.AttributeOperator.prefix_or_exact,
            '^' => SimpleSelector.AttributeOperator.starts_with,
            '$' => SimpleSelector.AttributeOperator.ends_with,
            '*' => SimpleSelector.AttributeOperator.contains,
            else => return error.InvalidSelector,
        };
    } else return error.InvalidSelector;

    while (index.* < selector.len and std.ascii.isWhitespace(selector[index.*])) : (index.* += 1) {}
    if (index.* >= selector.len) return error.InvalidSelector;

    const value = if (selector[index.*] == '"' or selector[index.*] == '\'') blk: {
        const quote = selector[index.*];
        index.* += 1;
        const value_start = index.*;
        while (index.* < selector.len and selector[index.*] != quote) : (index.* += 1) {}
        if (index.* >= selector.len) return error.InvalidSelector;
        const parsed = selector[value_start..index.*];
        index.* += 1;
        break :blk parsed;
    } else blk: {
        const value_start = index.*;
        while (index.* < selector.len and selector[index.*] != ']') : (index.* += 1) {}
        break :blk std.mem.trim(u8, selector[value_start..@min(index.*, selector.len)], &std.ascii.whitespace);
    };

    while (index.* < selector.len and std.ascii.isWhitespace(selector[index.*])) : (index.* += 1) {}
    if (index.* >= selector.len or selector[index.*] != ']') return error.InvalidSelector;
    index.* += 1;

    return .{
        .name = name,
        .op = op,
        .value = value,
    };
}

fn startsWithDashPrefix(value: []const u8, wanted: []const u8) bool {
    return value.len > wanted.len and std.mem.startsWith(u8, value, wanted) and value[wanted.len] == '-';
}

fn containsClass(classes: []const u8, wanted: []const u8) bool {
    var it = std.mem.tokenizeScalar(u8, classes, ' ');
    while (it.next()) |class_name| {
        if (std.mem.eql(u8, class_name, wanted)) return true;
    }
    return false;
}

fn extractTagContents(allocator: std.mem.Allocator, html: []const u8, tag_name: []const u8) !?[]const u8 {
    const open = try std.fmt.allocPrint(allocator, "<{s}", .{tag_name});
    defer allocator.free(open);
    const open_start = std.mem.indexOf(u8, html, open) orelse return null;
    const open_end = std.mem.indexOfScalarPos(u8, html, open_start, '>') orelse return null;

    const close = try std.fmt.allocPrint(allocator, "</{s}>", .{tag_name});
    defer allocator.free(close);
    const close_start = std.mem.indexOfPos(u8, html, open_end + 1, close) orelse return null;

    return try allocator.dupe(u8, html[open_end + 1 .. close_start]);
}

fn asciiLowerDup(allocator: std.mem.Allocator, src: []const u8) ![]u8 {
    const out = try allocator.dupe(u8, src);
    _ = std.ascii.lowerString(out, out);
    return out;
}

fn rebuildTagContents(
    allocator: std.mem.Allocator,
    html: []const u8,
    tag_name: []const u8,
    selector: ?[]const u8,
    new_contents: []const u8,
) ![]u8 {
    var start_index: usize = 0;
    while (true) {
        const open = try std.fmt.allocPrint(allocator, "<{s}", .{tag_name});
        defer allocator.free(open);
        const open_start = std.mem.indexOfPos(u8, html, start_index, open) orelse return error.TagNotFound;
        const open_end = std.mem.indexOfScalarPos(u8, html, open_start, '>') orelse return error.InvalidHtml;
        const open_tag = html[open_start .. open_end + 1];

        if (selector) |sel| {
            if (!tagMatchesSelector(open_tag, tag_name, sel)) {
                start_index = open_end + 1;
                continue;
            }
        }

        const close = try std.fmt.allocPrint(allocator, "</{s}>", .{tag_name});
        defer allocator.free(close);
        const close_start = std.mem.indexOfPos(u8, html, open_end + 1, close) orelse return error.TagNotFound;

        return std.fmt.allocPrint(allocator, "{s}{s}{s}{s}", .{
            html[0 .. open_end + 1],
            new_contents,
            close,
            html[close_start + close.len ..],
        });
    }
}

fn rebuildOpenTagAttribute(
    allocator: std.mem.Allocator,
    html: []const u8,
    tag_name: []const u8,
    selector: []const u8,
    attr_name: []const u8,
    attr_value: []const u8,
) ![]u8 {
    var start_index: usize = 0;
    while (true) {
        const open = try std.fmt.allocPrint(allocator, "<{s}", .{tag_name});
        defer allocator.free(open);
        const open_start = std.mem.indexOfPos(u8, html, start_index, open) orelse return error.TagNotFound;
        const open_end = std.mem.indexOfScalarPos(u8, html, open_start, '>') orelse return error.InvalidHtml;
        const open_tag = html[open_start .. open_end + 1];
        if (!tagMatchesSelector(open_tag, tag_name, selector)) {
            start_index = open_end + 1;
            continue;
        }

        const replacement = if (attributeExists(open_tag, attr_name))
            try replaceAttributeValue(allocator, open_tag, attr_name, attr_value)
        else
            try appendAttribute(allocator, open_tag, attr_name, attr_value);
        defer allocator.free(replacement);

        return std.fmt.allocPrint(allocator, "{s}{s}{s}", .{
            html[0..open_start],
            replacement,
            html[open_end + 1 ..],
        });
    }
}

fn isLikelyTagName(tag_name: []const u8) bool {
    if (tag_name.len == 0) return false;
    if (!std.ascii.isAlphabetic(tag_name[0])) return false;
    for (tag_name) |ch| {
        if (!(std.ascii.isAlphanumeric(ch) or ch == '-' or ch == ':' or ch == '_')) return false;
    }
    return true;
}

fn isVoidElement(tag_name: []const u8) bool {
    return std.mem.eql(u8, tag_name, "area") or
        std.mem.eql(u8, tag_name, "base") or
        std.mem.eql(u8, tag_name, "br") or
        std.mem.eql(u8, tag_name, "col") or
        std.mem.eql(u8, tag_name, "embed") or
        std.mem.eql(u8, tag_name, "hr") or
        std.mem.eql(u8, tag_name, "img") or
        std.mem.eql(u8, tag_name, "input") or
        std.mem.eql(u8, tag_name, "link") or
        std.mem.eql(u8, tag_name, "meta") or
        std.mem.eql(u8, tag_name, "param") or
        std.mem.eql(u8, tag_name, "source") or
        std.mem.eql(u8, tag_name, "track") or
        std.mem.eql(u8, tag_name, "wbr");
}

fn attributeExists(open_tag: []const u8, attr_name: []const u8) bool {
    var buf: [128]u8 = undefined;
    const eq_pattern = std.fmt.bufPrint(&buf, "{s}=\"", .{attr_name}) catch return false;
    if (std.mem.indexOf(u8, open_tag, eq_pattern) != null) return true;
    const bare_pattern = std.fmt.bufPrint(&buf, " {s}", .{attr_name}) catch return false;
    return std.mem.indexOf(u8, open_tag, bare_pattern) != null;
}

fn replaceAttributeValue(allocator: std.mem.Allocator, open_tag: []const u8, attr_name: []const u8, attr_value: []const u8) ![]u8 {
    var pattern_buf: [128]u8 = undefined;
    const prefix = try std.fmt.bufPrint(&pattern_buf, "{s}=\"", .{attr_name});
    const attr_start = std.mem.indexOf(u8, open_tag, prefix) orelse return appendAttribute(allocator, open_tag, attr_name, attr_value);
    const value_start = attr_start + prefix.len;
    const value_end_rel = std.mem.indexOfScalarPos(u8, open_tag, value_start, '"') orelse return error.InvalidHtml;
    return std.fmt.allocPrint(allocator, "{s}{s}{s}", .{
        open_tag[0..value_start],
        attr_value,
        open_tag[value_end_rel..],
    });
}

fn appendAttribute(allocator: std.mem.Allocator, open_tag: []const u8, attr_name: []const u8, attr_value: []const u8) ![]u8 {
    if (open_tag.len == 0 or open_tag[open_tag.len - 1] != '>') return error.InvalidHtml;
    return std.fmt.allocPrint(allocator, "{s} {s}=\"{s}\">", .{
        open_tag[0 .. open_tag.len - 1],
        attr_name,
        attr_value,
    });
}

fn tagMatchesSelector(open_tag: []const u8, tag_name: []const u8, selector: []const u8) bool {
    const trimmed = std.mem.trim(u8, selector, &std.ascii.whitespace);
    if (trimmed.len == 0) return false;
    const simple = parseSimpleSelector(trimmed) catch return false;
    if (simple.tag_name) |wanted| {
        if (!std.ascii.eqlIgnoreCase(tag_name, wanted)) return false;
    } else if (simple.universal) {
        if (!isLikelyTagName(tag_name)) return false;
    }

    if (simple.id) |id| {
        var buf: [128]u8 = undefined;
        const pattern = std.fmt.bufPrint(&buf, "id=\"{s}\"", .{id}) catch return false;
        if (std.mem.indexOf(u8, open_tag, pattern) == null) return false;
    }

    if (simple.class_count > 0) {
        const class_attr = extractOpenTagAttribute(open_tag, "class") orelse return false;
        for (simple.classes[0..simple.class_count]) |wanted| {
            if (!containsClass(class_attr, wanted)) return false;
        }
    }

    return true;
}

fn extractOpenTagAttribute(open_tag: []const u8, attr_name: []const u8) ?[]const u8 {
    var buf: [128]u8 = undefined;
    const pattern = std.fmt.bufPrint(&buf, "{s}=\"", .{attr_name}) catch return null;
    const start = std.mem.indexOf(u8, open_tag, pattern) orelse return null;
    const value_start = start + pattern.len;
    const value_end = std.mem.indexOfScalarPos(u8, open_tag, value_start, '"') orelse return null;
    return open_tag[value_start..value_end];
}

fn parseAttributes(
    allocator: std.mem.Allocator,
    src: []const u8,
 ) ![]Attribute {
    var attrs: std.ArrayListUnmanaged(Attribute) = .{};
    errdefer {
        for (attrs.items) |attr| {
            allocator.free(attr.name);
            allocator.free(attr.value);
        }
        attrs.deinit(allocator);
    }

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
            } else {
                const value_start = index;
                while (index < src.len and !std.ascii.isWhitespace(src[index])) : (index += 1) {}
                value = src[value_start..index];
            }
        }

        try attrs.append(allocator, .{
            .name = try allocator.dupe(u8, name),
            .value = try allocator.dupe(u8, value),
        });
    }
    return attrs.toOwnedSlice(allocator);
}

fn freeAttributes(allocator: std.mem.Allocator, attrs: []Attribute) void {
    for (attrs) |attr| {
        allocator.free(attr.name);
        allocator.free(attr.value);
    }
    allocator.free(attrs);
}

test "document parse, query, serialize" {
    const html =
        "<!DOCTYPE html><html><head><title>brozig</title></head><body><main id=\"app\" class=\"hero\">Hello</main></body></html>";

    var doc = try DomDocument.parse(std.testing.allocator, html);
    defer doc.deinit();

    try std.testing.expectEqualStrings("brozig", doc.title);

    const by_id = doc.querySelector("#app").?;
    try std.testing.expectEqualStrings("main", by_id.tag_name);
    try std.testing.expectEqualStrings("Hello", by_id.text_content);

    const serialized = try doc.serialize(std.testing.allocator);
    defer std.testing.allocator.free(serialized);
    try std.testing.expectEqualStrings(html, serialized);
}

test "document supports compound selectors" {
    const html =
        "<html><body>" ++
        "<div id=\"compound-test\" class=\"container active\">Compound 1</div>" ++
        "<div class=\"container\">Compound 2</div>" ++
        "<span class=\"container active\">Compound 3</span>" ++
        "<div class=\"active\">Compound 4</div>" ++
        "</body></html>";

    var doc = try DomDocument.parse(std.testing.allocator, html);
    defer doc.deinit();

    const div_container = try doc.querySelectorAll("div.container", std.testing.allocator);
    defer std.testing.allocator.free(div_container);
    try std.testing.expectEqual(@as(usize, 2), div_container.len);
    try std.testing.expectEqualStrings("Compound 1", div_container[0].text_content);
    try std.testing.expectEqualStrings("Compound 2", div_container[1].text_content);

    const mixed = try doc.querySelectorAll(".container.active", std.testing.allocator);
    defer std.testing.allocator.free(mixed);
    try std.testing.expectEqual(@as(usize, 2), mixed.len);
    try std.testing.expectEqualStrings("Compound 1", mixed[0].text_content);
    try std.testing.expectEqualStrings("Compound 3", mixed[1].text_content);

    try std.testing.expect(doc.querySelector("div#compound-test") != null);
    try std.testing.expect(doc.querySelector("#compound-test.active") != null);
    try std.testing.expect(doc.querySelector("span#compound-test") == null);
}

test "document supports descendant selectors" {
    const html =
        "<html><body>" ++
        "<div id=\"descendant-container\">" ++
        "<p class=\"desc-text\">Direct child paragraph</p>" ++
        "<div class=\"nested\">" ++
        "<p class=\"desc-text\">Nested paragraph</p>" ++
        "<span><p class=\"deep\">Deeply nested paragraph</p></span>" ++
        "</div>" ++
        "<article><p class=\"desc-text\">Article paragraph</p></article>" ++
        "</div>" ++
        "<p class=\"desc-text\">Outside paragraph</p>" ++
        "<div id=\"complex\"><div class=\"outer\"><div class=\"middle\"><div class=\"inner\"><span id=\"target\">Target span</span></div></div></div></div>" ++
        "</body></html>";

    var doc = try DomDocument.parse(std.testing.allocator, html);
    defer doc.deinit();

    const div_ps = try doc.querySelectorAll("div p", std.testing.allocator);
    defer std.testing.allocator.free(div_ps);
    try std.testing.expectEqual(@as(usize, 4), div_ps.len);

    const nested = try doc.querySelectorAll("div.nested p.desc-text", std.testing.allocator);
    defer std.testing.allocator.free(nested);
    try std.testing.expectEqual(@as(usize, 1), nested.len);
    try std.testing.expectEqualStrings("Nested paragraph", nested[0].text_content);

    const target = try doc.querySelectorAll(".middle .inner span", std.testing.allocator);
    defer std.testing.allocator.free(target);
    try std.testing.expectEqual(@as(usize, 1), target.len);
    try std.testing.expectEqualStrings("Target span", target[0].text_content);
}

test "document supports closest ancestor matching" {
    const html =
        "<html><body>" ++
        "<div id=\"outer\" class=\"container\">" ++
        "<div id=\"middle\" class=\"wrapper\">" ++
        "<div id=\"inner\" class=\"box active\">" ++
        "<p id=\"paragraph\" class=\"text\">Content</p>" ++
        "</div></div></div>" ++
        "</body></html>";

    var doc = try DomDocument.parse(std.testing.allocator, html);
    defer doc.deinit();

    const self_match = doc.closest("#paragraph", "p.text").?;
    try std.testing.expectEqualStrings("paragraph", self_match.id.?);

    const inner = doc.closest("#paragraph", "div.box").?;
    try std.testing.expectEqualStrings("inner", inner.id.?);

    const outer = doc.closest("#paragraph", ".container").?;
    try std.testing.expectEqualStrings("outer", outer.id.?);

    try std.testing.expect(doc.closest("#paragraph", "table") == null);
    try std.testing.expect(doc.closest("#paragraph", "") == null);
}

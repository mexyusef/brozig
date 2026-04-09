const std = @import("std");
const backend = @import("backend.zig");
const diagnostics = @import("diagnostics.zig");
const Config = @import("../config.zig");

pub const SupportLevel = enum {
    recommended,
    supported,
    partial,
    unavailable,

    pub fn label(self: SupportLevel) []const u8 {
        return switch (self) {
            .recommended => "recommended",
            .supported => "supported",
            .partial => "partial",
            .unavailable => "unavailable",
        };
    }
};

pub const BackendProfile = struct {
    kind: Config.BackendKind,
    direct_page: SupportLevel,
    serve_cdp: SupportLevel,
    windows: SupportLevel,
    summary: []const u8,
};

pub fn profileForKind(kind: Config.BackendKind, host: diagnostics.HostDiagnostics) BackendProfile {
    return switch (kind) {
        .auto => .{
            .kind = .auto,
            .direct_page = .recommended,
            .serve_cdp = .recommended,
            .windows = if (host.webview2_recommended) .recommended else .supported,
            .summary = "Host-aware backend selection. Prefer this unless you need a specific backend for debugging or deployment.",
        },
        .bun => .{
            .kind = .bun,
            .direct_page = .supported,
            .serve_cdp = .recommended,
            .windows = .supported,
            .summary = "Best current shared fallback and serve/CDP backend. Useful for fast contract work, but do not treat it as proof of full browser-backed iframe or abort/timeout parity.",
        },
        .webview2 => .{
            .kind = .webview2,
            .direct_page = if (host.webview2_recommended) .recommended else .supported,
            .serve_cdp = .supported,
            .windows = .recommended,
            .summary = "Primary Windows-native page backend and real Windows serve/CDP path. Remaining differences are compatibility details such as the extra history bootstrap entry.",
        },
        .playwright => .{
            .kind = .playwright,
            .direct_page = .supported,
            .serve_cdp = .supported,
            .windows = .supported,
            .summary = "Browser-backed compatibility backend. Useful as a parity reference, but practical coverage still depends on local Playwright/Edge availability.",
        },
        .v8_netsurf => .{
            .kind = .v8_netsurf,
            .direct_page = .unavailable,
            .serve_cdp = .unavailable,
            .windows = .unavailable,
            .summary = "Declared parity target only. The upstream stack is not available on this Windows host today.",
        },
    };
}

pub fn writeProfilesReport(allocator: std.mem.Allocator, writer: anytype) !void {
    const host = try diagnostics.gatherHostDiagnostics(allocator);
    defer diagnostics.freeHostDiagnostics(allocator, host);

    try writer.writeAll("brozig backend profiles\n\n");
    for ([_]Config.BackendKind{ .auto, .webview2, .bun, .playwright, .v8_netsurf }) |kind| {
        const profile = profileForKind(kind, host);
        try writer.print("{s}\n", .{@tagName(kind)});
        try writer.print("  direct_page: {s}\n", .{profile.direct_page.label()});
        try writer.print("  serve_cdp: {s}\n", .{profile.serve_cdp.label()});
        try writer.print("  windows: {s}\n", .{profile.windows.label()});
        try writer.print("  summary: {s}\n", .{profile.summary});
        if (kind != .auto) {
            try writer.print("  capabilities_missing: {d}\n", .{backend.countMissingCapabilitiesForKind(kind)});
        }
        try writer.writeAll("\n");
    }
}

test "profiles report includes windows-native backend guidance" {
    var out: std.ArrayListUnmanaged(u8) = .{};
    defer out.deinit(std.testing.allocator);
    try writeProfilesReport(std.testing.allocator, out.writer(std.testing.allocator));
    try std.testing.expect(std.mem.indexOf(u8, out.items, "webview2") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.items, "serve_cdp") != null);
}

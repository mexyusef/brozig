const std = @import("std");
const backend_mod = @import("backend.zig");
const Config = @import("../config.zig");

pub const HostDiagnostics = struct {
    platform_supported_for_v8_netsurf: bool,
    webview2_recommended: bool,
    playwright_recommended: bool,
    wsl_available: bool,
    wsl_has_distribution: bool,
    docker_cli_available: bool,
    docker_daemon_available: bool,
    notes: []const []const u8,
};

pub fn gatherHostDiagnostics(allocator: std.mem.Allocator) !HostDiagnostics {
    const os = @import("builtin").os.tag;
    const platform_supported_for_v8_netsurf = os == .linux or os == .macos;
    const webview2_recommended = os == .windows;
    const playwright_recommended = true;

    const wsl_list = runCommand(allocator, &.{ "wsl.exe", "-l", "-v" }) catch null;
    defer if (wsl_list) |*res| res.deinit(allocator);

    const docker_version = runCommand(allocator, &.{ "docker", "version" }) catch null;
    defer if (docker_version) |*res| res.deinit(allocator);

    var notes: std.ArrayListUnmanaged([]const u8) = .{};
    defer notes.deinit(allocator);

    if (!platform_supported_for_v8_netsurf) {
        try notes.append(allocator, try allocator.dupe(u8, "This host OS is not one of the upstream-supported V8/NetSurf build targets."));
    }

    const wsl_available = wsl_list != null;
    const wsl_has_distribution = if (wsl_list) |res|
        std.mem.indexOf(u8, res.stderr, "has no installed distributions") == null and
            std.mem.indexOf(u8, res.stdout, "NAME") != null
    else
        false;
    if (wsl_available and !wsl_has_distribution) {
        try notes.append(allocator, try allocator.dupe(u8, "WSL is present but no Linux distribution is installed."));
    }
    if (!wsl_available) {
        try notes.append(allocator, try allocator.dupe(u8, "WSL is not available from this shell."));
    }

    const docker_cli_available = docker_version != null;
    const docker_daemon_available = if (docker_version) |res|
        std.mem.indexOf(u8, res.stderr, "docker daemon is not running") == null and
            std.mem.indexOf(u8, res.stderr, "cannot find the file specified") == null and
            std.mem.indexOf(u8, res.stdout, "Server:") != null
    else
        false;
    if (docker_cli_available and !docker_daemon_available) {
        try notes.append(allocator, try allocator.dupe(u8, "Docker CLI exists but the Docker daemon is not running."));
    }
    if (!docker_cli_available) {
        try notes.append(allocator, try allocator.dupe(u8, "Docker CLI is not available from this shell."));
    }

    return .{
        .platform_supported_for_v8_netsurf = platform_supported_for_v8_netsurf,
        .webview2_recommended = webview2_recommended,
        .playwright_recommended = playwright_recommended,
        .wsl_available = wsl_available,
        .wsl_has_distribution = wsl_has_distribution,
        .docker_cli_available = docker_cli_available,
        .docker_daemon_available = docker_daemon_available,
        .notes = try notes.toOwnedSlice(allocator),
    };
}

pub fn freeHostDiagnostics(allocator: std.mem.Allocator, diagnostics: HostDiagnostics) void {
    for (diagnostics.notes) |note| allocator.free(note);
    allocator.free(diagnostics.notes);
}

pub fn writeCompletionReport(
    allocator: std.mem.Allocator,
    writer: anytype,
    backend_kind: Config.BackendKind,
) !void {
    const diagnostics = try gatherHostDiagnostics(allocator);
    defer freeHostDiagnostics(allocator, diagnostics);

    try writer.print("brozig backend: {s}\n", .{@tagName(backend_kind)});
    try writer.print("platform_supported_for_v8_netsurf: {}\n", .{diagnostics.platform_supported_for_v8_netsurf});
    try writer.print("webview2_recommended: {}\n", .{diagnostics.webview2_recommended});
    try writer.print("playwright_recommended: {}\n", .{diagnostics.playwright_recommended});
    try writer.print("wsl_available: {}\n", .{diagnostics.wsl_available});
    try writer.print("wsl_has_distribution: {}\n", .{diagnostics.wsl_has_distribution});
    try writer.print("docker_cli_available: {}\n", .{diagnostics.docker_cli_available});
    try writer.print("docker_daemon_available: {}\n", .{diagnostics.docker_daemon_available});
    try writer.writeAll("\ncompletion items:\n");

    for (backend_mod.completion_items) |item| {
        const complete = backend_mod.supportsKind(backend_kind, item.capability);
        try writer.print("- {s}: {s}\n", .{
            @tagName(item.capability),
            if (complete) "complete" else "missing",
        });
        try writer.print("  {s}\n", .{item.description});
    }

    try writer.print("\nmissing_required_capabilities: {d}\n", .{backend_mod.countMissingCapabilitiesForKind(backend_kind)});
    if (diagnostics.notes.len != 0) {
        try writer.writeAll("\nhost notes:\n");
        for (diagnostics.notes) |note| {
            try writer.print("- {s}\n", .{note});
        }
    }
}

const CommandResult = struct {
    stdout: []const u8,
    stderr: []const u8,

    fn deinit(self: CommandResult, allocator: std.mem.Allocator) void {
        allocator.free(self.stdout);
        allocator.free(self.stderr);
    }
};

fn runCommand(allocator: std.mem.Allocator, argv: []const []const u8) !CommandResult {
    const result = try std.process.Child.run(.{
        .allocator = allocator,
        .argv = argv,
    });
    return .{
        .stdout = result.stdout,
        .stderr = result.stderr,
    };
}

test "completion report shows v8_netsurf is still missing capabilities" {
    var out: std.ArrayListUnmanaged(u8) = .{};
    defer out.deinit(std.testing.allocator);
    try writeCompletionReport(std.testing.allocator, out.writer(std.testing.allocator), .v8_netsurf);
    try std.testing.expect(std.mem.indexOf(u8, out.items, "missing_required_capabilities") != null);
}

const std = @import("std");
const Config = @import("../config.zig");
const bun_bridge = @import("../js/bun_bridge.zig");

pub const Capability = enum {
    page_lifecycle,
    javascript_execution,
    dom_querying,
    dom_mutation,
    script_pipeline,
    history_location,
    storage,
    automation_input,
    cdp_transport,
    cdp_runtime_domain,
    cdp_dom_domain,
    network_loading,
    backend_selectable,
    v8_embedder,
    netsurf_dom,
    renderer_layout,
};

pub const CompletionItem = struct {
    capability: Capability,
    required_for_v8_netsurf_completion: bool = true,
    description: []const u8,
};

pub const completion_items = [_]CompletionItem{
    .{ .capability = .backend_selectable, .description = "Backend selection is explicit and testable." },
    .{ .capability = .page_lifecycle, .description = "Page init, navigate, load-state, history, and reload flows exist." },
    .{ .capability = .javascript_execution, .description = "A real JavaScript backend evaluates and executes page scripts." },
    .{ .capability = .dom_querying, .description = "Document and element query APIs return real DOM-backed results." },
    .{ .capability = .dom_mutation, .description = "DOM mutation APIs update the live document." },
    .{ .capability = .script_pipeline, .description = "Normal, defer, async, module, and import-map script lifecycles are page-driven." },
    .{ .capability = .history_location, .description = "History and location semantics are maintained by the backend." },
    .{ .capability = .storage, .description = "localStorage and sessionStorage are backend-backed." },
    .{ .capability = .automation_input, .description = "Focus, click, typing, and active-element semantics are backend-backed." },
    .{ .capability = .cdp_transport, .description = "CDP traffic uses a real transport layer." },
    .{ .capability = .cdp_runtime_domain, .description = "Runtime/Page domain behavior is exposed over CDP." },
    .{ .capability = .cdp_dom_domain, .description = "DOM domain behavior is exposed over CDP." },
    .{ .capability = .network_loading, .description = "HTML and resource loading resolve through browser-style loaders." },
    .{ .capability = .v8_embedder, .description = "V8 isolate/context/embedder integration is implemented." },
    .{ .capability = .netsurf_dom, .description = "NetSurf/libdom-backed DOM interfaces are implemented." },
    .{ .capability = .renderer_layout, .description = "Layout-backed rect and attachment semantics exist." },
};

pub const Backend = union(enum) {
    bun: BunBackend,
    webview2: WebView2Backend,
    playwright: PlaywrightBackend,
    v8_netsurf: V8NetSurfBackend,

    pub fn init(allocator: std.mem.Allocator, kind: Config.BackendKind) !Backend {
        return switch (kind) {
            .auto => unreachable,
            .bun => .{ .bun = try BunBackend.init(allocator) },
            .webview2 => .{ .webview2 = try WebView2Backend.init(allocator) },
            .playwright => .{ .playwright = try PlaywrightBackend.init(allocator) },
            .v8_netsurf => .{ .v8_netsurf = try V8NetSurfBackend.init(allocator) },
        };
    }

    pub fn deinit(self: *Backend) void {
        switch (self.*) {
            .bun => |*backend| backend.deinit(),
            .webview2 => |*backend| backend.deinit(),
            .playwright => |*backend| backend.deinit(),
            .v8_netsurf => |*backend| backend.deinit(),
        }
    }

    pub fn initPage(self: *Backend, url: []const u8, html: []const u8) !bun_bridge.State {
        return switch (self.*) {
            .bun => |*backend| backend.bridge.initPage(url, html),
            .webview2 => |*backend| backend.initPage(url, html),
            .playwright => |*backend| backend.initPage(url, html),
            .v8_netsurf => |*backend| backend.initPage(url, html),
        };
    }

    pub fn setContent(self: *Backend, url: []const u8, html: []const u8) !bun_bridge.State {
        return switch (self.*) {
            .bun => |*backend| backend.bridge.setContent(url, html),
            .webview2 => |*backend| backend.setContent(url, html),
            .playwright => |*backend| backend.setContent(url, html),
            .v8_netsurf => |*backend| backend.setContent(url, html),
        };
    }

    pub fn snapshot(self: *Backend) !bun_bridge.State {
        return switch (self.*) {
            .bun => |*backend| backend.bridge.snapshot(),
            .webview2 => |*backend| backend.snapshot(),
            .playwright => |*backend| backend.snapshot(),
            .v8_netsurf => |*backend| backend.snapshot(),
        };
    }

    pub fn eval(self: *Backend, expression: []const u8) !bun_bridge.EvalResult {
        return switch (self.*) {
            .bun => |*backend| backend.bridge.eval(expression),
            .webview2 => |*backend| backend.eval(expression),
            .playwright => |*backend| backend.eval(expression),
            .v8_netsurf => |*backend| backend.eval(expression),
        };
    }

    pub fn exec(self: *Backend, script: []const u8) !bun_bridge.State {
        return switch (self.*) {
            .bun => |*backend| backend.bridge.exec(script),
            .webview2 => |*backend| backend.exec(script),
            .playwright => |*backend| backend.exec(script),
            .v8_netsurf => |*backend| backend.exec(script),
        };
    }

    pub fn dumpHtml(self: *Backend) ![]const u8 {
        return switch (self.*) {
            .bun => |*backend| backend.bridge.dumpHtml(),
            .webview2 => |*backend| backend.dumpHtml(),
            .playwright => |*backend| backend.dumpHtml(),
            .v8_netsurf => |*backend| backend.dumpHtml(),
        };
    }

    pub fn querySelector(self: *Backend, selector: []const u8) !?bun_bridge.Element {
        return switch (self.*) {
            .bun => |*backend| backend.bridge.querySelector(selector),
            .webview2 => |*backend| backend.querySelector(selector),
            .playwright => |*backend| backend.querySelector(selector),
            .v8_netsurf => |*backend| backend.querySelector(selector),
        };
    }

    pub fn querySelectorAll(self: *Backend, selector: []const u8) ![]bun_bridge.Element {
        return switch (self.*) {
            .bun => |*backend| backend.bridge.querySelectorAll(selector),
            .webview2 => |*backend| backend.querySelectorAll(selector),
            .playwright => |*backend| backend.querySelectorAll(selector),
            .v8_netsurf => |*backend| backend.querySelectorAll(selector),
        };
    }

    pub fn activeElement(self: *Backend) !?bun_bridge.Element {
        return switch (self.*) {
            .bun => |*backend| backend.bridge.activeElement(),
            .webview2 => |*backend| backend.activeElement(),
            .playwright => |*backend| backend.activeElement(),
            .v8_netsurf => |*backend| backend.activeElement(),
        };
    }

    pub fn click(self: *Backend, selector: []const u8) !bun_bridge.State {
        return switch (self.*) {
            .bun => |*backend| backend.bridge.click(selector),
            .webview2 => |*backend| backend.click(selector),
            .playwright => |*backend| backend.click(selector),
            .v8_netsurf => |*backend| backend.click(selector),
        };
    }

    pub fn focus(self: *Backend, selector: []const u8) !bun_bridge.State {
        return switch (self.*) {
            .bun => |*backend| backend.bridge.focus(selector),
            .webview2 => |*backend| backend.focus(selector),
            .playwright => |*backend| backend.focus(selector),
            .v8_netsurf => |*backend| backend.focus(selector),
        };
    }

    pub fn typeText(self: *Backend, selector: []const u8, text: []const u8) !bun_bridge.State {
        return switch (self.*) {
            .bun => |*backend| backend.bridge.typeText(selector, text),
            .webview2 => |*backend| backend.typeText(selector, text),
            .playwright => |*backend| backend.typeText(selector, text),
            .v8_netsurf => |*backend| backend.typeText(selector, text),
        };
    }

    pub fn insertText(self: *Backend, text: []const u8) !bun_bridge.State {
        return switch (self.*) {
            .bun => |*backend| backend.bridge.insertText(text),
            .webview2 => |*backend| backend.insertText(text),
            .playwright => |*backend| backend.insertText(text),
            .v8_netsurf => |*backend| backend.insertText(text),
        };
    }

    pub fn waitForSelector(self: *Backend, selector: []const u8, timeout_ms: u32) !bun_bridge.State {
        return switch (self.*) {
            .bun => |*backend| backend.bridge.waitForSelector(selector, timeout_ms),
            .webview2 => |*backend| backend.waitForSelector(selector, timeout_ms),
            .playwright => |*backend| backend.waitForSelector(selector, timeout_ms),
            .v8_netsurf => |*backend| backend.waitForSelector(selector, timeout_ms),
        };
    }

    pub fn drainLifecycleEvents(self: *Backend) ![]bun_bridge.LifecycleEvent {
        return switch (self.*) {
            .bun => |*backend| backend.bridge.drainLifecycleEvents(),
            .webview2 => |*backend| backend.drainLifecycleEvents(),
            .playwright => |*backend| backend.bridge.drainLifecycleEvents(),
            .v8_netsurf => |*backend| backend.drainLifecycleEvents(),
        };
    }

    pub fn getRect(self: *Backend, selector: []const u8) !bun_bridge.Rect {
        return switch (self.*) {
            .bun => |*backend| backend.bridge.getRect(selector),
            .webview2 => |*backend| backend.getRect(selector),
            .playwright => |*backend| backend.getRect(selector),
            .v8_netsurf => |*backend| backend.getRect(selector),
        };
    }

    pub fn back(self: *Backend) !bun_bridge.State {
        return switch (self.*) {
            .bun => |*backend| backend.bridge.back(),
            .webview2 => |*backend| backend.back(),
            .playwright => |*backend| backend.back(),
            .v8_netsurf => |*backend| backend.back(),
        };
    }

    pub fn forward(self: *Backend) !bun_bridge.State {
        return switch (self.*) {
            .bun => |*backend| backend.bridge.forward(),
            .webview2 => |*backend| backend.forward(),
            .playwright => |*backend| backend.forward(),
            .v8_netsurf => |*backend| backend.forward(),
        };
    }

    pub fn reload(self: *Backend) !bun_bridge.State {
        return switch (self.*) {
            .bun => |*backend| backend.bridge.reload(),
            .webview2 => |*backend| backend.reload(),
            .playwright => |*backend| backend.reload(),
            .v8_netsurf => |*backend| backend.reload(),
        };
    }

    pub fn startCdpServer(self: *Backend, host: []const u8, port: u16) !bun_bridge.CdpInfo {
        return switch (self.*) {
            .bun => |*backend| backend.bridge.startCdpServer(host, port),
            .webview2 => |*backend| backend.startCdpServer(host, port),
            .playwright => |*backend| backend.startCdpServer(host, port),
            .v8_netsurf => |*backend| backend.startCdpServer(host, port),
        };
    }

    pub fn autoExecutesScripts(self: *const Backend) bool {
        return switch (self.*) {
            .bun => false,
            .webview2 => true,
            .playwright => true,
            .v8_netsurf => false,
        };
    }

    pub fn supports(self: *const Backend, capability: Capability) bool {
        return supportsKind(switch (self.*) {
            .bun => .bun,
            .webview2 => .webview2,
            .playwright => .playwright,
            .v8_netsurf => .v8_netsurf,
        }, capability);
    }
};

pub fn supportsKind(kind: Config.BackendKind, capability: Capability) bool {
    return switch (kind) {
        .auto => false,
        .bun => BunBackend.supports(capability),
        .webview2 => WebView2Backend.supports(capability),
        .playwright => PlaywrightBackend.supports(capability),
        .v8_netsurf => V8NetSurfBackend.supports(capability),
    };
}

pub const BunBackend = struct {
    bridge: bun_bridge.Bridge,

    pub fn init(allocator: std.mem.Allocator) !BunBackend {
        return .{ .bridge = try bun_bridge.Bridge.init(allocator) };
    }

    pub fn deinit(self: *BunBackend) void {
        self.bridge.deinit();
    }

    pub fn supports(capability: Capability) bool {
        return switch (capability) {
            .page_lifecycle,
            .javascript_execution,
            .dom_querying,
            .dom_mutation,
            .script_pipeline,
            .history_location,
            .storage,
            .automation_input,
            .cdp_transport,
            .cdp_runtime_domain,
            .cdp_dom_domain,
            .network_loading,
            .backend_selectable,
            => true,
            .v8_embedder,
            .netsurf_dom,
            .renderer_layout,
            => false,
        };
    }
};

pub const WebView2Backend = struct {
    allocator: std.mem.Allocator,
    bridge: bun_bridge.Bridge,

    pub fn init(allocator: std.mem.Allocator) !WebView2Backend {
        try ensureWebView2SidecarBuilt(allocator);
        return .{
            .allocator = allocator,
            .bridge = try bun_bridge.Bridge.initCommand(allocator, &.{ "webview2-sidecar\\bin\\Debug\\net9.0-windows\\Brozig.WebView2Sidecar.exe" }),
        };
    }

    pub fn deinit(self: *WebView2Backend) void {
        self.bridge.deinit();
    }

    pub fn supports(capability: Capability) bool {
        return switch (capability) {
            .backend_selectable => true,
            .page_lifecycle,
            .javascript_execution,
            .dom_querying,
            .dom_mutation,
            .history_location,
            .storage,
            .automation_input,
            .cdp_transport,
            .cdp_runtime_domain,
            .cdp_dom_domain,
            .network_loading,
            .renderer_layout,
            => true,
            .script_pipeline,
            .v8_embedder,
            .netsurf_dom,
            => false,
        };
    }

    pub fn initPage(self: *WebView2Backend, url: []const u8, html: []const u8) !bun_bridge.State {
        return self.runStateWithRestart(.init_page, url, html);
    }
    pub fn setContent(self: *WebView2Backend, url: []const u8, html: []const u8) !bun_bridge.State { return self.runStateWithRestart(.set_content, url, html); }
    pub fn snapshot(self: *WebView2Backend) !bun_bridge.State { return self.runStateNoArgsWithRestart(.snapshot); }
    pub fn eval(self: *WebView2Backend, expression: []const u8) !bun_bridge.EvalResult { return self.runEvalWithRestart(expression); }
    pub fn exec(self: *WebView2Backend, script: []const u8) !bun_bridge.State { return self.runScriptWithRestart(.exec, script); }
    pub fn dumpHtml(self: *WebView2Backend) ![]const u8 { return self.runHtmlWithRestart(); }
    pub fn querySelector(self: *WebView2Backend, selector: []const u8) !?bun_bridge.Element { return self.runQueryWithRestart(selector); }
    pub fn querySelectorAll(self: *WebView2Backend, selector: []const u8) ![]bun_bridge.Element { return self.runQueryAllWithRestart(selector); }
    pub fn activeElement(self: *WebView2Backend) !?bun_bridge.Element { return self.runActiveElementWithRestart(); }
    pub fn click(self: *WebView2Backend, selector: []const u8) !bun_bridge.State { return self.runSelectorStateWithRestart(.click, selector); }
    pub fn focus(self: *WebView2Backend, selector: []const u8) !bun_bridge.State { return self.runSelectorStateWithRestart(.focus, selector); }
    pub fn typeText(self: *WebView2Backend, selector: []const u8, text: []const u8) !bun_bridge.State { return self.runTypeTextWithRestart(selector, text); }
    pub fn insertText(self: *WebView2Backend, text: []const u8) !bun_bridge.State { return self.runInsertTextWithRestart(text); }
    pub fn waitForSelector(self: *WebView2Backend, selector: []const u8, timeout_ms: u32) !bun_bridge.State { return self.runWaitForSelectorWithRestart(selector, timeout_ms); }
    pub fn drainLifecycleEvents(self: *WebView2Backend) ![]bun_bridge.LifecycleEvent { return self.runLifecycleEventsWithRestart(); }
    pub fn getRect(self: *WebView2Backend, selector: []const u8) !bun_bridge.Rect { return self.runRectWithRestart(selector); }
    pub fn back(self: *WebView2Backend) !bun_bridge.State { return self.runStateNoArgsWithRestart(.back); }
    pub fn forward(self: *WebView2Backend) !bun_bridge.State { return self.runStateNoArgsWithRestart(.forward); }
    pub fn reload(self: *WebView2Backend) !bun_bridge.State { return self.runStateNoArgsWithRestart(.reload); }
    pub fn startCdpServer(_: *WebView2Backend, _: []const u8, _: u16) !bun_bridge.CdpInfo { return error.BackendDoesNotSupportCdp; }

    const StateCall = enum { init_page, set_content };
    const SelectorStateCall = enum { click, focus };
    const NoArgStateCall = enum { snapshot, back, forward, reload };
    const ScriptCall = enum { exec };

    fn runStateWithRestart(self: *WebView2Backend, which: StateCall, url: []const u8, html: []const u8) !bun_bridge.State {
        return switch (which) {
            .init_page => self.bridge.initPage(url, html),
            .set_content => self.bridge.setContent(url, html),
        } catch |err| switch (err) {
            error.EndOfStream, error.BrokenPipe => {
                try self.restartBridge();
                return switch (which) {
                    .init_page => self.bridge.initPage(url, html),
                    .set_content => self.bridge.setContent(url, html),
                } catch |retry_err| return normalizeBackendError(retry_err);
            },
            else => return normalizeBackendError(err),
        };
    }

    fn runStateNoArgsWithRestart(self: *WebView2Backend, which: NoArgStateCall) !bun_bridge.State {
        return switch (which) {
            .snapshot => self.bridge.snapshot(),
            .back => self.bridge.back(),
            .forward => self.bridge.forward(),
            .reload => self.bridge.reload(),
        } catch |err| switch (err) {
            error.EndOfStream, error.BrokenPipe => {
                try self.restartBridge();
                return switch (which) {
                    .snapshot => self.bridge.snapshot(),
                    .back => self.bridge.back(),
                    .forward => self.bridge.forward(),
                    .reload => self.bridge.reload(),
                } catch |retry_err| return normalizeBackendError(retry_err);
            },
            else => return normalizeBackendError(err),
        };
    }

    fn runScriptWithRestart(self: *WebView2Backend, which: ScriptCall, script: []const u8) !bun_bridge.State {
        return switch (which) {
            .exec => self.bridge.exec(script),
        } catch |err| switch (err) {
            error.EndOfStream, error.BrokenPipe => {
                try self.restartBridge();
                return switch (which) {
                    .exec => self.bridge.exec(script),
                } catch |retry_err| return normalizeBackendError(retry_err);
            },
            else => return normalizeBackendError(err),
        };
    }

    fn runSelectorStateWithRestart(self: *WebView2Backend, which: SelectorStateCall, selector: []const u8) !bun_bridge.State {
        return switch (which) {
            .click => self.bridge.click(selector),
            .focus => self.bridge.focus(selector),
        } catch |err| switch (err) {
            error.EndOfStream, error.BrokenPipe => {
                try self.restartBridge();
                return switch (which) {
                    .click => self.bridge.click(selector),
                    .focus => self.bridge.focus(selector),
                } catch |retry_err| return normalizeBackendError(retry_err);
            },
            else => return normalizeBackendError(err),
        };
    }

    fn runEvalWithRestart(self: *WebView2Backend, expression: []const u8) !bun_bridge.EvalResult {
        return self.bridge.eval(expression) catch |err| switch (err) {
            error.EndOfStream, error.BrokenPipe => {
                try self.restartBridge();
                return self.bridge.eval(expression) catch |retry_err| return normalizeBackendError(retry_err);
            },
            else => return normalizeBackendError(err),
        };
    }

    fn runHtmlWithRestart(self: *WebView2Backend) ![]const u8 {
        return self.bridge.dumpHtml() catch |err| switch (err) {
            error.EndOfStream, error.BrokenPipe => {
                try self.restartBridge();
                return self.bridge.dumpHtml() catch |retry_err| return normalizeBackendError(retry_err);
            },
            else => return normalizeBackendError(err),
        };
    }

    fn runQueryWithRestart(self: *WebView2Backend, selector: []const u8) !?bun_bridge.Element {
        return self.bridge.querySelector(selector) catch |err| switch (err) {
            error.EndOfStream, error.BrokenPipe => {
                try self.restartBridge();
                return self.bridge.querySelector(selector) catch |retry_err| return normalizeBackendError(retry_err);
            },
            else => return normalizeBackendError(err),
        };
    }

    fn runQueryAllWithRestart(self: *WebView2Backend, selector: []const u8) ![]bun_bridge.Element {
        return self.bridge.querySelectorAll(selector) catch |err| switch (err) {
            error.EndOfStream, error.BrokenPipe => {
                try self.restartBridge();
                return self.bridge.querySelectorAll(selector) catch |retry_err| return normalizeBackendError(retry_err);
            },
            else => return normalizeBackendError(err),
        };
    }

    fn runActiveElementWithRestart(self: *WebView2Backend) !?bun_bridge.Element {
        return self.bridge.activeElement() catch |err| switch (err) {
            error.EndOfStream, error.BrokenPipe => {
                try self.restartBridge();
                return self.bridge.activeElement() catch |retry_err| return normalizeBackendError(retry_err);
            },
            else => return normalizeBackendError(err),
        };
    }

    fn runTypeTextWithRestart(self: *WebView2Backend, selector: []const u8, text: []const u8) !bun_bridge.State {
        return self.bridge.typeText(selector, text) catch |err| switch (err) {
            error.EndOfStream, error.BrokenPipe => {
                try self.restartBridge();
                return self.bridge.typeText(selector, text) catch |retry_err| return normalizeBackendError(retry_err);
            },
            else => return normalizeBackendError(err),
        };
    }

    fn runInsertTextWithRestart(self: *WebView2Backend, text: []const u8) !bun_bridge.State {
        return self.bridge.insertText(text) catch |err| switch (err) {
            error.EndOfStream, error.BrokenPipe => {
                try self.restartBridge();
                return self.bridge.insertText(text) catch |retry_err| return normalizeBackendError(retry_err);
            },
            else => return normalizeBackendError(err),
        };
    }

    fn runWaitForSelectorWithRestart(self: *WebView2Backend, selector: []const u8, timeout_ms: u32) !bun_bridge.State {
        return self.bridge.waitForSelector(selector, timeout_ms) catch |err| switch (err) {
            error.EndOfStream, error.BrokenPipe => {
                try self.restartBridge();
                return self.bridge.waitForSelector(selector, timeout_ms) catch |retry_err| return normalizeBackendError(retry_err);
            },
            else => return normalizeBackendError(err),
        };
    }

    fn runRectWithRestart(self: *WebView2Backend, selector: []const u8) !bun_bridge.Rect {
        return self.bridge.getRect(selector) catch |err| switch (err) {
            error.EndOfStream, error.BrokenPipe => {
                try self.restartBridge();
                return self.bridge.getRect(selector) catch |retry_err| return normalizeBackendError(retry_err);
            },
            else => return normalizeBackendError(err),
        };
    }

    fn runLifecycleEventsWithRestart(self: *WebView2Backend) ![]bun_bridge.LifecycleEvent {
        return self.bridge.drainLifecycleEvents() catch |err| switch (err) {
            error.EndOfStream, error.BrokenPipe => {
                try self.restartBridge();
                return self.bridge.drainLifecycleEvents() catch |retry_err| return normalizeBackendError(retry_err);
            },
            else => return normalizeBackendError(err),
        };
    }

    fn restartBridge(self: *WebView2Backend) !void {
        self.bridge.deinit();
        self.bridge = try bun_bridge.Bridge.initCommand(self.allocator, &.{ "webview2-sidecar\\bin\\Debug\\net9.0-windows\\Brozig.WebView2Sidecar.exe" });
    }
};

fn normalizeBackendError(err: anyerror) anyerror {
    return switch (err) {
        error.EndOfStream, error.BrokenPipe => error.BackendBridgeUnavailable,
        error.InvalidBridgeResponse, error.BridgeCommandFailed, error.UnknownMethod => error.BackendProtocolError,
        error.RuntimeAssetsNotFound => error.BackendRuntimeAssetsNotFound,
        error.WebView2SidecarBuildFailed => error.BackendSetupFailed,
        else => err,
    };
}

fn ensureWebView2SidecarBuilt(allocator: std.mem.Allocator) !void {
    const cwd = try std.fs.cwd().realpathAlloc(allocator, ".");
    defer allocator.free(cwd);

    const result = try std.process.Child.run(.{
        .allocator = allocator,
        .argv = &.{
            "dotnet",
            "build",
            "webview2-sidecar/Brozig.WebView2Sidecar.csproj",
            "--nologo",
            "--verbosity",
            "quiet",
        },
        .cwd = cwd,
    });
    defer allocator.free(result.stdout);
    defer allocator.free(result.stderr);

    if (result.term.Exited != 0) {
        if (result.stdout.len != 0) {
            std.log.err("webview2 sidecar build stdout:\n{s}", .{result.stdout});
        }
        if (result.stderr.len != 0) {
            std.log.err("webview2 sidecar build stderr:\n{s}", .{result.stderr});
        }
        return error.WebView2SidecarBuildFailed;
    }
}

pub const PlaywrightBackend = struct {
    bridge: bun_bridge.Bridge,

    pub fn init(allocator: std.mem.Allocator) !PlaywrightBackend {
        return .{
            .bridge = try bun_bridge.Bridge.initCommand(allocator, &.{ "bun", "run", "playwright/runtime.ts" }),
        };
    }

    pub fn deinit(self: *PlaywrightBackend) void {
        self.bridge.deinit();
    }

    pub fn supports(capability: Capability) bool {
        return switch (capability) {
            .backend_selectable => true,
            .page_lifecycle,
            .javascript_execution,
            .dom_querying,
            .dom_mutation,
            .history_location,
            .storage,
            .automation_input,
            .cdp_transport,
            .cdp_runtime_domain,
            .cdp_dom_domain,
            .network_loading,
            .renderer_layout,
            => true,
            .script_pipeline,
            .v8_embedder,
            .netsurf_dom,
            => false,
        };
    }

    pub fn initPage(self: *PlaywrightBackend, url: []const u8, html: []const u8) !bun_bridge.State { return self.bridge.initPage(url, html); }
    pub fn setContent(self: *PlaywrightBackend, url: []const u8, html: []const u8) !bun_bridge.State { return self.bridge.setContent(url, html); }
    pub fn snapshot(self: *PlaywrightBackend) !bun_bridge.State { return self.bridge.snapshot(); }
    pub fn eval(self: *PlaywrightBackend, expression: []const u8) !bun_bridge.EvalResult { return self.bridge.eval(expression); }
    pub fn exec(self: *PlaywrightBackend, script: []const u8) !bun_bridge.State { return self.bridge.exec(script); }
    pub fn dumpHtml(self: *PlaywrightBackend) ![]const u8 { return self.bridge.dumpHtml(); }
    pub fn querySelector(self: *PlaywrightBackend, selector: []const u8) !?bun_bridge.Element { return self.bridge.querySelector(selector); }
    pub fn querySelectorAll(self: *PlaywrightBackend, selector: []const u8) ![]bun_bridge.Element { return self.bridge.querySelectorAll(selector); }
    pub fn activeElement(self: *PlaywrightBackend) !?bun_bridge.Element { return self.bridge.activeElement(); }
    pub fn click(self: *PlaywrightBackend, selector: []const u8) !bun_bridge.State { return self.bridge.click(selector); }
    pub fn focus(self: *PlaywrightBackend, selector: []const u8) !bun_bridge.State { return self.bridge.focus(selector); }
    pub fn typeText(self: *PlaywrightBackend, selector: []const u8, text: []const u8) !bun_bridge.State { return self.bridge.typeText(selector, text); }
    pub fn insertText(self: *PlaywrightBackend, text: []const u8) !bun_bridge.State { return self.bridge.insertText(text); }
    pub fn waitForSelector(self: *PlaywrightBackend, selector: []const u8, timeout_ms: u32) !bun_bridge.State { return self.bridge.waitForSelector(selector, timeout_ms); }
    pub fn drainLifecycleEvents(self: *PlaywrightBackend) ![]bun_bridge.LifecycleEvent { return self.bridge.drainLifecycleEvents(); }
    pub fn getRect(self: *PlaywrightBackend, selector: []const u8) !bun_bridge.Rect { return self.bridge.getRect(selector); }
    pub fn back(self: *PlaywrightBackend) !bun_bridge.State { return self.bridge.back(); }
    pub fn forward(self: *PlaywrightBackend) !bun_bridge.State { return self.bridge.forward(); }
    pub fn reload(self: *PlaywrightBackend) !bun_bridge.State { return self.bridge.reload(); }
    pub fn startCdpServer(self: *PlaywrightBackend, host: []const u8, port: u16) !bun_bridge.CdpInfo { return self.bridge.startCdpServer(host, port); }
};

pub const V8NetSurfBackend = struct {
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator) !V8NetSurfBackend {
        return .{ .allocator = allocator };
    }

    pub fn deinit(_: *V8NetSurfBackend) void {}

    pub fn supports(capability: Capability) bool {
        return capability == .backend_selectable;
    }

    fn unsupported() anyerror {
        return error.UnsupportedBackendOnThisPlatform;
    }

    pub fn initPage(_: *V8NetSurfBackend, _: []const u8, _: []const u8) !bun_bridge.State {
        return unsupported();
    }

    pub fn setContent(_: *V8NetSurfBackend, _: []const u8, _: []const u8) !bun_bridge.State {
        return unsupported();
    }

    pub fn snapshot(_: *V8NetSurfBackend) !bun_bridge.State {
        return unsupported();
    }

    pub fn eval(_: *V8NetSurfBackend, _: []const u8) !bun_bridge.EvalResult {
        return unsupported();
    }

    pub fn exec(_: *V8NetSurfBackend, _: []const u8) !bun_bridge.State {
        return unsupported();
    }

    pub fn dumpHtml(_: *V8NetSurfBackend) ![]const u8 {
        return unsupported();
    }

    pub fn querySelector(_: *V8NetSurfBackend, _: []const u8) !?bun_bridge.Element {
        return unsupported();
    }

    pub fn querySelectorAll(_: *V8NetSurfBackend, _: []const u8) ![]bun_bridge.Element {
        return unsupported();
    }

    pub fn activeElement(_: *V8NetSurfBackend) !?bun_bridge.Element {
        return unsupported();
    }

    pub fn click(_: *V8NetSurfBackend, _: []const u8) !bun_bridge.State {
        return unsupported();
    }

    pub fn focus(_: *V8NetSurfBackend, _: []const u8) !bun_bridge.State {
        return unsupported();
    }

    pub fn typeText(_: *V8NetSurfBackend, _: []const u8, _: []const u8) !bun_bridge.State {
        return unsupported();
    }

    pub fn insertText(_: *V8NetSurfBackend, _: []const u8) !bun_bridge.State {
        return unsupported();
    }

    pub fn waitForSelector(_: *V8NetSurfBackend, _: []const u8, _: u32) !bun_bridge.State {
        return unsupported();
    }

    pub fn drainLifecycleEvents(self: *V8NetSurfBackend) ![]bun_bridge.LifecycleEvent {
        _ = self;
        return error.UnsupportedBackendOnThisPlatform;
    }

    pub fn getRect(_: *V8NetSurfBackend, _: []const u8) !bun_bridge.Rect {
        return unsupported();
    }

    pub fn back(_: *V8NetSurfBackend) !bun_bridge.State {
        return unsupported();
    }

    pub fn forward(_: *V8NetSurfBackend) !bun_bridge.State {
        return unsupported();
    }

    pub fn reload(_: *V8NetSurfBackend) !bun_bridge.State {
        return unsupported();
    }

    pub fn startCdpServer(_: *V8NetSurfBackend, _: []const u8, _: u16) !bun_bridge.CdpInfo {
        return unsupported();
    }
};

pub fn countMissingCapabilities(backend: *const Backend) usize {
    var missing: usize = 0;
    for (completion_items) |item| {
        if (item.required_for_v8_netsurf_completion and !backend.supports(item.capability)) {
            missing += 1;
        }
    }
    return missing;
}

pub fn countMissingCapabilitiesForKind(kind: Config.BackendKind) usize {
    var missing: usize = 0;
    for (completion_items) |item| {
        if (item.required_for_v8_netsurf_completion and !supportsKind(kind, item.capability)) {
            missing += 1;
        }
    }
    return missing;
}

test "bun backend closes all feasible non-v8 netsurf checklist items" {
    try std.testing.expect(supportsKind(.bun, .page_lifecycle));
    try std.testing.expect(supportsKind(.bun, .javascript_execution));
    try std.testing.expect(supportsKind(.bun, .dom_querying));
    try std.testing.expect(supportsKind(.bun, .backend_selectable));
    try std.testing.expect(!supportsKind(.bun, .v8_embedder));
    try std.testing.expect(!supportsKind(.bun, .netsurf_dom));
}

test "webview2 and playwright are explicit backend targets" {
    try std.testing.expect(supportsKind(.webview2, .backend_selectable));
    try std.testing.expect(supportsKind(.playwright, .backend_selectable));
}

test "v8_netsurf backend checklist remains explicit" {
    try std.testing.expect(supportsKind(.v8_netsurf, .backend_selectable));
    try std.testing.expect(!supportsKind(.v8_netsurf, .v8_embedder));
    try std.testing.expect(!supportsKind(.v8_netsurf, .netsurf_dom));
    try std.testing.expect(countMissingCapabilitiesForKind(.v8_netsurf) > 0);
}

test "backend error normalization keeps stable categories" {
    try std.testing.expect(normalizeBackendError(error.EndOfStream) == error.BackendBridgeUnavailable);
    try std.testing.expect(normalizeBackendError(error.InvalidBridgeResponse) == error.BackendProtocolError);
    try std.testing.expect(normalizeBackendError(error.RuntimeAssetsNotFound) == error.BackendRuntimeAssetsNotFound);
}

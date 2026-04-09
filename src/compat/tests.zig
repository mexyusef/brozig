const std = @import("std");
const builtin = @import("builtin");
const Adapter = @import("../cdp/adapter.zig").Adapter;
const DomDocument = @import("../dom/document.zig").DomDocument;
const Runtime = @import("../runtime/runtime.zig").Runtime;
const BackendKind = @import("../config.zig").BackendKind;

const NetworkFixtureServer = struct {
    allocator: std.mem.Allocator,
    child: std.process.Child,
    base_url: []u8,

    fn start(allocator: std.mem.Allocator) !NetworkFixtureServer {
        var child = std.process.Child.init(&[_][]const u8{
            "bun",
            "-e",
            \\const server = Bun.serve({
            \\  port: 0,
            \\  async fetch(req, srv) {
            \\    const url = new URL(req.url);
            \\    if (url.pathname === "/xhr") {
            \\      return new Response("1234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890", {
            \\        headers: { "content-type": "text/html; charset=utf-8", "content-length": "100", "access-control-allow-origin": "*" },
            \\      });
            \\    }
            \\    if (url.pathname === "/xhr/json") {
            \\      return new Response(JSON.stringify({ over: "9000!!!", updated_at: 1765867200000 }), {
            \\        headers: { "content-type": "application/json", "access-control-allow-origin": "*" },
            \\      });
            \\    }
            \\    if (url.pathname === "/xhr/post") {
            \\      return new Response(JSON.stringify({ method: req.method, body: await req.text() }), {
            \\        headers: { "content-type": "application/json", "access-control-allow-origin": "*" },
            \\      });
            \\    }
            \\    if (url.pathname === "/xhr/404") return new Response("Not Found", { status: 404 });
            \\    if (url.pathname === "/xhr/500") return new Response("Internal Server Error", { status: 500 });
            \\    if (url.pathname === "/xhr/redirect") return Response.redirect(new URL("/xhr", url), 302);
            \\    if (url.pathname === "/xhr/slow") {
            \\      await Bun.sleep(250);
            \\      return new Response("slow", {
            \\        headers: { "content-type": "text/plain; charset=utf-8", "access-control-allow-origin": "*" },
            \\      });
            \\    }
            \\    if (url.pathname === "/frame/one") {
            \\      return new Response("<!DOCTYPE html><html><body data-page=\"one\">frame-one</body></html>", {
            \\        headers: { "content-type": "text/html; charset=utf-8", "access-control-allow-origin": "*" },
            \\      });
            \\    }
            \\    if (url.pathname === "/frame/two") {
            \\      return new Response("<!DOCTYPE html><html><body data-page=\"two\">frame-two</body></html>", {
            \\        headers: { "content-type": "text/html; charset=utf-8", "access-control-allow-origin": "*" },
            \\      });
            \\    }
            \\    if (url.pathname === "/frame/message_receiver") {
            \\      return new Response("<!DOCTYPE html><script>window.addEventListener('message',function(e){if(e.data==='ping'){window.top.postMessage({data:'pong',origin:e.origin},'*');}});</script>", {
            \\        headers: { "content-type": "text/html; charset=utf-8", "access-control-allow-origin": "*" },
            \\      });
            \\    }
            \\    if (url.pathname === "/ws" && srv.upgrade(req)) return;
            \\    return new Response("Not Found", { status: 404 });
            \\  },
            \\  websocket: {
            \\    message(ws, msg) { ws.send(msg); }
            \\  }
            \\});
            \\console.log(server.port);
            \\setInterval(() => {}, 1000);
            ,
        }, allocator);
        child.stdout_behavior = .Pipe;
        child.stderr_behavior = .Pipe;
        try child.spawn();

        const stdout = child.stdout.?;
        var line: std.ArrayListUnmanaged(u8) = .{};
        defer line.deinit(allocator);
        while (true) {
            var buf: [1]u8 = undefined;
            const read_len = try stdout.read(&buf);
            if (read_len == 0) return error.UnexpectedEof;
            if (buf[0] == '\n') break;
            try line.append(allocator, buf[0]);
        }
        const port = try std.fmt.parseUnsigned(u16, std.mem.trim(u8, line.items, "\r\n\t "), 10);
        const base_url = try std.fmt.allocPrint(allocator, "http://127.0.0.1:{d}", .{port});
        return .{
            .allocator = allocator,
            .child = child,
            .base_url = base_url,
        };
    }

    fn deinit(self: *NetworkFixtureServer) void {
        self.allocator.free(self.base_url);
        _ = self.child.kill() catch null;
        _ = self.child.wait() catch {};
    }

    fn baseUrl(self: *const NetworkFixtureServer, allocator: std.mem.Allocator) ![]u8 {
        return allocator.dupe(u8, self.base_url);
    }

    fn wsUrl(self: *const NetworkFixtureServer, allocator: std.mem.Allocator) ![]u8 {
        return std.mem.replaceOwned(u8, allocator, self.base_url, "http://", "ws://");
    }

    fn frameUrl(self: *const NetworkFixtureServer, allocator: std.mem.Allocator) ![]u8 {
        return std.fmt.allocPrint(allocator, "{s}/frame/message_receiver", .{self.base_url});
    }
};

const WebSocketFixtureServer = struct {
    allocator: std.mem.Allocator,
    child: std.process.Child,
    ws_url: []u8,

    fn start(allocator: std.mem.Allocator) !WebSocketFixtureServer {
        var child = std.process.Child.init(&[_][]const u8{
            "bun",
            "-e",
            \\const server = Bun.serve({
            \\  port: 0,
            \\  fetch(req, srv) {
            \\    if (srv.upgrade(req)) return;
            \\    return new Response("no");
            \\  },
            \\  websocket: {
            \\    message(ws, msg) { ws.send(String(msg)); }
            \\  }
            \\});
            \\console.log(server.port);
            \\setInterval(() => {}, 1000);
            ,
        }, allocator);
        child.stdout_behavior = .Pipe;
        child.stderr_behavior = .Pipe;
        try child.spawn();

        const stdout = child.stdout.?;
        var line: std.ArrayListUnmanaged(u8) = .{};
        defer line.deinit(allocator);
        while (true) {
            var buf: [1]u8 = undefined;
            const read_len = try stdout.read(&buf);
            if (read_len == 0) return error.UnexpectedEof;
            if (buf[0] == '\n') break;
            try line.append(allocator, buf[0]);
        }
        const port = try std.fmt.parseUnsigned(u16, std.mem.trim(u8, line.items, "\r\n\t "), 10);
        const ws_url = try std.fmt.allocPrint(allocator, "ws://127.0.0.1:{d}", .{port});
        return .{
            .allocator = allocator,
            .child = child,
            .ws_url = ws_url,
        };
    }

    fn deinit(self: *WebSocketFixtureServer) void {
        self.allocator.free(self.ws_url);
        _ = self.child.kill() catch null;
        _ = self.child.wait() catch {};
    }
};

fn loadBrowserFixtureWithoutScripts(allocator: std.mem.Allocator, relative_path: []const u8) ![]u8 {
    const path = try std.fmt.allocPrint(allocator, "../browser/src/browser/tests/{s}", .{relative_path});
    defer allocator.free(path);
    const source = try std.fs.cwd().readFileAlloc(allocator, path, 1024 * 1024);
    errdefer allocator.free(source);

    var out: std.ArrayListUnmanaged(u8) = .{};
    errdefer out.deinit(allocator);

    var cursor: usize = 0;
    while (cursor < source.len) {
        const script_start_rel = std.mem.indexOfPos(u8, source, cursor, "<script");
        if (script_start_rel == null) {
            try out.appendSlice(allocator, source[cursor..]);
            break;
        }

        const script_start = script_start_rel.?;
        try out.appendSlice(allocator, source[cursor..script_start]);

        const script_end_rel = std.mem.indexOfPos(u8, source, script_start, "</script>");
        if (script_end_rel == null) break;
        cursor = script_end_rel.? + "</script>".len;
    }

    allocator.free(source);
    return out.toOwnedSlice(allocator);
}

fn assertBasicBackendContract(backend: BackendKind) !void {
    var runtime = try Runtime.init(std.testing.allocator, .{ .backend = backend });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});

    try page.navigate("about:contract", .{
        .html =
        "<!DOCTYPE html><html><head><title>contract</title></head><body><main id=\"app\">ready</main><input id=\"name\" value=\"\"><a id=\"next\" href=\"data:text/html,%3Chtml%3E%3Chead%3E%3Ctitle%3Enext%3C/title%3E%3C/head%3E%3Cbody%3Eok%3C/body%3E%3C/html%3E\">next</a></body></html>",
    });
    try page.waitUntil(.load, 1_000);

    const title = try page.evalString("document.title");
    defer std.testing.allocator.free(title);
    try std.testing.expectEqualStrings("contract", title);
    try std.testing.expectEqualStrings("ready", page.querySelector("#app").?.text_content);

    try page.typeText("#name", "brozig");
    try page.click("#next");
    try page.waitUntil(.load, 1_000);

    const next_title = try page.evalString("document.title");
    defer std.testing.allocator.free(next_title);
    try std.testing.expectEqualStrings("next", next_title);
    try std.testing.expect(page.history.items.len >= 2);
}

fn assertStorageFixtureSubset(backend: BackendKind) !void {
    var runtime = try Runtime.init(std.testing.allocator, .{ .backend = backend });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});

    try page.navigate("https://brozig.local/storage", .{ .html =
        "<!DOCTYPE html><html><head><title>storage</title></head><body>" ++
        "<script>" ++
        "localStorage.clear();" ++
        "sessionStorage.clear();" ++
        "localStorage.setItem('key1','value1');" ++
        "localStorage.setItem('key2','value2');" ++
        "localStorage.setItem('key1','updated_value1');" ++
        "sessionStorage.setItem('skey','svalue');" ++
        "</script>" ++
        "</body></html>",
    });
    try page.waitUntil(.load, 1_000);

    try std.testing.expectEqualStrings("updated_value1", page.local_storage.getItem("key1").?);
    try std.testing.expectEqualStrings("value2", page.local_storage.getItem("key2").?);
    try std.testing.expectEqualStrings("svalue", page.session_storage.getItem("skey").?);
    const local_storage_length = try page.evalString("String(localStorage.length)");
    defer std.testing.allocator.free(local_storage_length);
    try std.testing.expectEqualStrings("2", local_storage_length);
    try std.testing.expectEqual(@as(?[]const u8, null), page.local_storage.getItem("missing"));

    const storage_mutation = try page.evalString(
        "(localStorage.removeItem('key2'), localStorage.setItem('empty', ''), sessionStorage.removeItem('skey'), 'ok')",
    );
    defer std.testing.allocator.free(storage_mutation);
    try std.testing.expectEqualStrings("ok", storage_mutation);
    const refreshed_html = try page.dumpHtml();
    defer std.testing.allocator.free(refreshed_html);

    try std.testing.expectEqual(@as(?[]const u8, null), page.local_storage.getItem("key2"));
    try std.testing.expectEqualStrings("", page.local_storage.getItem("empty").?);
    try std.testing.expectEqual(@as(?[]const u8, null), page.session_storage.getItem("skey"));
}

fn assertHistoryFixtureSubset(backend: BackendKind) !void {
    var runtime = try Runtime.init(std.testing.allocator, .{ .backend = backend });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});

    try page.navigate("https://brozig.local/history/start", .{ .html =
        "<!DOCTYPE html><html><head><title>history</title></head><body>" ++
        "<script>" ++
        "window.popstateSeen = false;" ++
        "window.popstateStateJson = '';" ++
        "window.addEventListener('popstate', (event) => {" ++
        "window.popstateSeen = true;" ++
        "window.popstateStateJson = JSON.stringify(event.state);" ++
        "});" ++
        "history.scrollRestoration = 'manual';" ++
        "history.pushState({testInProgress:true}, '', '/history/one');" ++
        "history.pushState({testInProgress:false}, '', '/history/two');" ++
        "history.replaceState({new:'field',testComplete:true}, '');" ++
        "</script>" ++
        "</body></html>",
    });
    try page.waitUntil(.load, 1_000);

    const scroll_restoration = try page.evalString("history.scrollRestoration");
    defer std.testing.allocator.free(scroll_restoration);
    try std.testing.expectEqualStrings("manual", scroll_restoration);

    const href_before_back = try page.evalString("location.href");
    defer std.testing.allocator.free(href_before_back);
    try std.testing.expectEqualStrings("https://brozig.local/history/two", href_before_back);

    const state_before_back = try page.evalString("JSON.stringify(history.state)");
    defer std.testing.allocator.free(state_before_back);
    try std.testing.expectEqualStrings("{\"new\":\"field\",\"testComplete\":true}", state_before_back);

    const history_length = try page.evalString("String(history.length)");
    defer std.testing.allocator.free(history_length);
    if (backend == .webview2) {
        try std.testing.expectEqualStrings("4", history_length);
    } else {
        try std.testing.expectEqualStrings("3", history_length);
    }

    const history_back = try page.evalString("(history.back(), 'ok')");
    defer std.testing.allocator.free(history_back);
    try std.testing.expectEqualStrings("ok", history_back);
    try page.waitUntil(.idle, 1_000);

    const href_after_back = try page.evalString("location.href");
    defer std.testing.allocator.free(href_after_back);
    try std.testing.expectEqualStrings("https://brozig.local/history/one", href_after_back);

    const state_after_back = try page.evalString("JSON.stringify(history.state)");
    defer std.testing.allocator.free(state_after_back);
    try std.testing.expectEqualStrings("{\"testInProgress\":true}", state_after_back);

    const popstate_seen = try page.evalString("String(window.popstateSeen)");
    defer std.testing.allocator.free(popstate_seen);
    try std.testing.expectEqualStrings("true", popstate_seen);

    const popstate_state = try page.evalString("window.popstateStateJson");
    defer std.testing.allocator.free(popstate_state);
    try std.testing.expectEqualStrings("{\"testInProgress\":true}", popstate_state);
}

fn assertDocumentChildrenFixtureSubset(backend: BackendKind) !void {
    const html = try loadBrowserFixtureWithoutScripts(std.testing.allocator, "document/children.html");
    defer std.testing.allocator.free(html);

    var runtime = try Runtime.init(std.testing.allocator, .{ .backend = backend });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});

    try page.navigate("https://brozig.local/document-children", .{ .html = html });
    try page.waitUntil(.load, 1_000);

    const summary = try page.evalString(
        "JSON.stringify({length: document.children.length, tag: document.children[0]?.tagName ?? null, same: document.children[0] === document.documentElement})",
    );
    defer std.testing.allocator.free(summary);
    try std.testing.expectEqualStrings("{\"length\":1,\"tag\":\"HTML\",\"same\":true}", summary);
}

fn assertClassListFixtureSubset(backend: BackendKind) !void {
    const html = try loadBrowserFixtureWithoutScripts(std.testing.allocator, "element/class_list.html");
    defer std.testing.allocator.free(html);

    var runtime = try Runtime.init(std.testing.allocator, .{ .backend = backend });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});

    try page.navigate("https://brozig.local/class-list", .{ .html = html });
    try page.waitUntil(.load, 1_000);

    const class_ops = try page.evalString(
        "(function(){const div=document.getElementById('test1');div.classList.add('foo');div.classList.add('bar','baz');div.classList.remove('bar');div.classList.toggle('qux');return JSON.stringify({className:div.className,length:div.classList.length,containsFoo:div.classList.contains('foo'),containsBar:div.classList.contains('bar'),containsQux:div.classList.contains('qux')});})()",
    );
    defer std.testing.allocator.free(class_ops);
    try std.testing.expectEqualStrings("{\"className\":\"foo baz qux\",\"length\":3,\"containsFoo\":true,\"containsBar\":false,\"containsQux\":true}", class_ops);
}

fn assertDatasetFixtureSubset(backend: BackendKind) !void {
    const html = try loadBrowserFixtureWithoutScripts(std.testing.allocator, "element/dataset.html");
    defer std.testing.allocator.free(html);

    var runtime = try Runtime.init(std.testing.allocator, .{ .backend = backend });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});

    try page.navigate("https://brozig.local/dataset", .{ .html = html });
    try page.waitUntil(.load, 1_000);

    const dataset_summary = try page.evalString(
        "(function(){const read=document.getElementById('test');const write=document.getElementById('test-write');const bracket=document.getElementById('test-bracket');write.dataset.newAttr='value';write.dataset.fooBarBaz='qux';write.setAttribute('data-foo','original');write.dataset.foo='updated';bracket.setAttribute('data-foo','bar');bracket.setAttribute('data-hello-world','test');return JSON.stringify({foo:read.dataset.foo,helloWorld:read.dataset.helloWorld,newAttr:write.getAttribute('data-new-attr'),fooUpdated:write.getAttribute('data-foo'),camel:write.getAttribute('data-foo-bar-baz'),bracketFoo:bracket.dataset['foo'],bracketHello:bracket.dataset['helloWorld'],missing:String(read.dataset.nonExistent)});})()",
    );
    defer std.testing.allocator.free(dataset_summary);
    try std.testing.expectEqualStrings("{\"foo\":\"bar\",\"helloWorld\":\"test\",\"newAttr\":\"value\",\"fooUpdated\":\"updated\",\"camel\":\"qux\",\"bracketFoo\":\"bar\",\"bracketHello\":\"test\",\"missing\":\"undefined\"}", dataset_summary);
}

fn assertClosestFixtureSubset(backend: BackendKind) !void {
    const html = try loadBrowserFixtureWithoutScripts(std.testing.allocator, "element/closest.html");
    defer std.testing.allocator.free(html);

    var runtime = try Runtime.init(std.testing.allocator, .{ .backend = backend });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});

    try page.navigate("https://brozig.local/closest", .{ .html = html });
    try page.waitUntil(.load, 1_000);

    const closest_summary = try page.evalString(
        "(function(){const para=document.getElementById('paragraph');const inner=document.getElementById('inner');inner.setAttribute('data-test','value');inner.classList.add('active');let errorName='';try{para.closest('');}catch(err){errorName=err.name;}return JSON.stringify({self:para.closest('p.text')?.id ?? null,box:para.closest('.box.active')?.id ?? null,container:para.closest('div.container')?.id ?? null,data:para.closest('[data-test=\"value\"]')?.id ?? null,missing:para.closest('table') === null,error:errorName});})()",
    );
    defer std.testing.allocator.free(closest_summary);
    try std.testing.expectEqualStrings("{\"self\":\"paragraph\",\"box\":\"inner\",\"container\":\"outer\",\"data\":\"inner\",\"missing\":true,\"error\":\"SyntaxError\"}", closest_summary);
}

fn assertAttributesFixtureSubset(backend: BackendKind) !void {
    const html = try loadBrowserFixtureWithoutScripts(std.testing.allocator, "element/attributes.html");
    defer std.testing.allocator.free(html);

    var runtime = try Runtime.init(std.testing.allocator, .{ .backend = backend });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});

    try page.navigate("https://brozig.local/attributes", .{ .html = html });
    try page.waitUntil(.load, 1_000);

    const attributes_summary = try page.evalString(
        "(function(){const el=document.getElementById('attr1');const namesStart=Array.from(el.getAttributeNames());const missing=el.getAttribute('other');const idMixed=el.getAttribute('Id');const classUpper=el.getAttribute('CLASS');el.setAttribute('other','attr-1');const namesAfterSet=Array.from(el.getAttributeNames());const hasOther=el.hasAttribute('other');el.removeAttribute('other');const namesAfterRemove=Array.from(el.getAttributeNames());const toggleAdded=el.toggleAttribute('toggle-test');const toggleValue=el.getAttribute('toggle-test');const toggleRemoved=el.toggleAttribute('toggle-test');const div=document.createElement('div');const divHasBefore=div.hasAttributes();div.setAttribute('data-test','value');const divHasAfter=div.hasAttributes();let invalidError='';try{div.setAttribute('my attr','value');}catch(err){invalidError=err.name;}return JSON.stringify({missing,idMixed,classUpper,namesStart,namesAfterSet,hasOther,namesAfterRemove,toggleAdded,toggleValue,toggleRemoved,divHasBefore,divHasAfter,invalidError});})()",
    );
    defer std.testing.allocator.free(attributes_summary);
    try std.testing.expectEqualStrings("{\"missing\":null,\"idMixed\":\"attr1\",\"classUpper\":\"sHow\",\"namesStart\":[\"id\",\"class\"],\"namesAfterSet\":[\"id\",\"class\",\"other\"],\"hasOther\":true,\"namesAfterRemove\":[\"id\",\"class\"],\"toggleAdded\":true,\"toggleValue\":\"\",\"toggleRemoved\":false,\"divHasBefore\":false,\"divHasAfter\":true,\"invalidError\":\"InvalidCharacterError\"}", attributes_summary);
}

fn assertTextContentFixtureSubset(backend: BackendKind) !void {
    const html = try loadBrowserFixtureWithoutScripts(std.testing.allocator, "node/text_content.html");
    defer std.testing.allocator.free(html);

    var runtime = try Runtime.init(std.testing.allocator, .{ .backend = backend });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});

    try page.navigate("https://brozig.local/text-content", .{ .html = html });
    try page.waitUntil(.load, 1_000);

    const text_summary = try page.evalString(
        "(function(){const div=document.getElementById('id1');const div2=document.getElementById('id2');const before=div.textContent;div.textContent='world <p>!</p>';const after=div.textContent;div.innerHTML='d1 <p>hello</p>';const firstBefore=div.firstChild.textContent;div.firstChild.textContent='dd2d';const firstAfter=div.firstChild.textContent;const all=div.textContent;return JSON.stringify({before,after,div2:div2.textContent,documentText:String(document.textContent),firstBefore,firstAfter,all});})()",
    );
    defer std.testing.allocator.free(text_summary);
    try std.testing.expectEqualStrings("{\"before\":\"d1 hello\",\"after\":\"world <p>!</p>\",\"div2\":\"\\n  h1 { font-size: 1em; }\\n  \\n  This is a \\n  text\\n\",\"documentText\":\"null\",\"firstBefore\":\"d1 \",\"firstAfter\":\"dd2d\",\"all\":\"dd2dhello\"}", text_summary);
}

fn assertNetworkFixtureSubset(backend: BackendKind) !void {
    var fixture_server = try NetworkFixtureServer.start(std.testing.allocator);
    defer fixture_server.deinit();

    const base_url = try fixture_server.baseUrl(std.testing.allocator);
    defer std.testing.allocator.free(base_url);
    const page_url = try std.fmt.allocPrint(std.testing.allocator, "{s}/network-page", .{base_url});
    defer std.testing.allocator.free(page_url);
    var runtime = try Runtime.init(std.testing.allocator, .{ .backend = backend });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});
    try page.navigate(page_url, .{ .html = "<!DOCTYPE html><html><body></body></html>" });
    const start_template =
        \\(function(){
        \\  window.__networkResult='';
        \\  window.setTimeout(async()=>{
        \\    const finish=()=>{const marker=document.createElement('div');marker.id='network-done';document.body.appendChild(marker);};
        \\    try{
        \\      const withTimeout=(promise,label)=>Promise.race([promise,new Promise((_,reject)=>setTimeout(()=>reject(new Error(label)),1500))]);
        \\      const xhrRequest=(method,url,options={})=>new Promise((resolve,reject)=>{
        \\        const xhr=new XMLHttpRequest();
        \\        xhr.open(method,url,true);
        \\        if(options.timeout) xhr.timeout=options.timeout;
        \\        if(options.headers){for(const [name,value] of Object.entries(options.headers)) xhr.setRequestHeader(name,String(value));}
        \\        xhr.onload=()=>resolve({event:'load',status:xhr.status,statusText:xhr.statusText,responseText:xhr.responseText,responseURL:xhr.responseURL});
        \\        xhr.onerror=()=>reject(new Error('xhr-error:'+url));
        \\        xhr.onabort=()=>resolve({event:'abort'});
        \\        xhr.ontimeout=()=>resolve({event:'timeout'});
        \\        xhr.send(options.body ?? null);
        \\      });
        \\      const basicXhr=await withTimeout(xhrRequest('GET','__BASE__/xhr',{timeout:1000}),'xhr-basic-timeout');
        \\      const request=new Request('__BASE__/xhr',{method:'GET'});
        \\      const responseCtor=new Response('Hello',{status:201});
        \\      const responseCtorText=await responseCtor.text();
        \\      const fetchRes=await withTimeout(fetch('__BASE__/xhr/json'),'fetch-json-timeout');
        \\      const fetchJson=await withTimeout(fetchRes.json(),'fetch-json-body-timeout');
        \\      const fetchRedirectRes=await withTimeout(fetch('__BASE__/xhr/redirect'),'fetch-redirect-timeout');
        \\      const fetchRedirectText=await withTimeout(fetchRedirectRes.text(),'fetch-redirect-body-timeout');
        \\      const fetch404Res=await withTimeout(fetch('__BASE__/xhr/404'),'fetch-404-timeout');
        \\      const fetch404Text=await withTimeout(fetch404Res.text(),'fetch-404-body-timeout');
        \\      const fetch500Res=await withTimeout(fetch('__BASE__/xhr/500'),'fetch-500-timeout');
        \\      const fetch500Text=await withTimeout(fetch500Res.text(),'fetch-500-body-timeout');
        \\      const fetchPostRes=await withTimeout(fetch('__BASE__/xhr/post',{method:'POST',headers:{'content-type':'text/plain'},body:'fetch-body'}),'fetch-post-timeout');
        \\      const fetchPostJson=await withTimeout(fetchPostRes.json(),'fetch-post-body-timeout');
        \\      const xhrRedirect=await withTimeout(xhrRequest('GET','__BASE__/xhr/redirect',{timeout:1000}),'xhr-redirect-timeout');
        \\      const xhr404=await withTimeout(xhrRequest('GET','__BASE__/xhr/404',{timeout:1000}),'xhr-404-timeout');
        \\      const xhr500=await withTimeout(xhrRequest('GET','__BASE__/xhr/500',{timeout:1000}),'xhr-500-timeout');
        \\      const xhrPost=await withTimeout(xhrRequest('POST','__BASE__/xhr/post',{timeout:1000,headers:{'content-type':'text/plain'},body:'xhr-body'}),'xhr-post-timeout');
        \\      const xhrPostJson=JSON.parse(xhrPost.responseText);
        \\      window.__networkResult=JSON.stringify({
        \\        xhrTextLength:basicXhr.responseText.length,
        \\        requestUrl:request.url,
        \\        requestMethod:request.method,
        \\        responseStatus:responseCtor.status,
        \\        responseCtorText,
        \\        fetchStatus:fetchRes.status,
        \\        fetchOver:fetchJson.over,
        \\        fetchUpdatedAt:fetchJson.updated_at,
        \\        fetchRedirectStatus:fetchRedirectRes.status,
        \\        fetchRedirected:fetchRedirectRes.redirected,
        \\        fetchRedirectUrl:fetchRedirectRes.url,
        \\        fetchRedirectLength:fetchRedirectText.length,
        \\        fetch404Status:fetch404Res.status,
        \\        fetch404Ok:fetch404Res.ok,
        \\        fetch404Text,
        \\        fetch500Status:fetch500Res.status,
        \\        fetch500Ok:fetch500Res.ok,
        \\        fetch500Text,
        \\        fetchPostMethod:fetchPostJson.method,
        \\        fetchPostBody:fetchPostJson.body,
        \\        xhrRedirectStatus:xhrRedirect.status,
        \\        xhrRedirectUrl:xhrRedirect.responseURL,
        \\        xhrRedirectLength:xhrRedirect.responseText.length,
        \\        xhr404Status:xhr404.status,
        \\        xhr404Text:xhr404.responseText,
        \\        xhr500Status:xhr500.status,
        \\        xhr500Text:xhr500.responseText,
        \\        xhrPostMethod:xhrPostJson.method,
        \\        xhrPostBody:xhrPostJson.body
        \\      });
        \\    }catch(err){
        \\      window.__networkResult='ERROR:'+String((err&&err.message)||err);
        \\    }
        \\    finish();
        \\  },0);
        \\  return 'started';
        \\})()
    ;
    const start = try std.mem.replaceOwned(u8, std.testing.allocator, start_template, "__BASE__", base_url);
    defer std.testing.allocator.free(start);
    const start_result = try page.evalString(start);
    defer std.testing.allocator.free(start_result);
    try page.waitForSelector("#network-done", 5_000);
    const result = try page.evalString("window.__networkResult");
    defer std.testing.allocator.free(result);
    try std.testing.expect(std.mem.indexOf(u8, result, "ERROR:") == null);
    const expected = try std.fmt.allocPrint(
        std.testing.allocator,
        "{{\"xhrTextLength\":100,\"requestUrl\":\"{s}/xhr\",\"requestMethod\":\"GET\",\"responseStatus\":201,\"responseCtorText\":\"Hello\",\"fetchStatus\":200,\"fetchOver\":\"9000!!!\",\"fetchUpdatedAt\":1765867200000,\"fetchRedirectStatus\":200,\"fetchRedirected\":true,\"fetchRedirectUrl\":\"{s}/xhr\",\"fetchRedirectLength\":100,\"fetch404Status\":404,\"fetch404Ok\":false,\"fetch404Text\":\"Not Found\",\"fetch500Status\":500,\"fetch500Ok\":false,\"fetch500Text\":\"Internal Server Error\",\"fetchPostMethod\":\"POST\",\"fetchPostBody\":\"fetch-body\",\"xhrRedirectStatus\":200,\"xhrRedirectUrl\":\"{s}/xhr\",\"xhrRedirectLength\":100,\"xhr404Status\":404,\"xhr404Text\":\"Not Found\",\"xhr500Status\":500,\"xhr500Text\":\"Internal Server Error\",\"xhrPostMethod\":\"POST\",\"xhrPostBody\":\"xhr-body\"}}",
        .{ base_url, base_url, base_url },
    );
    defer std.testing.allocator.free(expected);
    try std.testing.expectEqualStrings(expected, result);
}

fn assertNetworkAbortTimeoutSubset(backend: BackendKind) !void {
    if (backend != .webview2) {
        // Abort/timeout coverage is currently gated on the native browser-backed Windows path.
        return;
    }

    var fixture_server = try NetworkFixtureServer.start(std.testing.allocator);
    defer fixture_server.deinit();

    const base_url = try fixture_server.baseUrl(std.testing.allocator);
    defer std.testing.allocator.free(base_url);
    const page_url = try std.fmt.allocPrint(std.testing.allocator, "{s}/network-abort-page", .{base_url});
    defer std.testing.allocator.free(page_url);

    var runtime = try Runtime.init(std.testing.allocator, .{ .backend = backend });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});
    try page.navigate(page_url, .{ .html = "<!DOCTYPE html><html><body></body></html>" });

    const start_template =
        \\(function(){
        \\  window.__networkAbortResult='';
        \\  window.setTimeout(async()=>{
        \\    const finish=()=>{const marker=document.createElement('div');marker.id='network-abort-done';document.body.appendChild(marker);};
        \\    try{
        \\      const xhrTimeout=await new Promise((resolve,reject)=>{
        \\        const xhr=new XMLHttpRequest();
        \\        xhr.open('GET','__BASE__/xhr/slow',true);
        \\        xhr.timeout=50;
        \\        xhr.onload=()=>resolve('load');
        \\        xhr.onerror=()=>resolve('error');
        \\        xhr.onabort=()=>resolve('abort');
        \\        xhr.ontimeout=()=>resolve('timeout');
        \\        xhr.send();
        \\      });
        \\      const fetchAbort=await (async()=>{
        \\        const controller=new AbortController();
        \\        const timer=setTimeout(()=>controller.abort(),50);
        \\        try{
        \\          await fetch('__BASE__/xhr/slow',{signal:controller.signal});
        \\          return 'completed';
        \\        }catch(err){
        \\          return String((err&&err.name)||(err&&err.message)||err);
        \\        }finally{
        \\          clearTimeout(timer);
        \\        }
        \\      })();
        \\      window.__networkAbortResult=JSON.stringify({xhrTimeout,fetchAbort});
        \\    }catch(err){
        \\      window.__networkAbortResult='ERROR:'+String((err&&err.message)||err);
        \\    }
        \\    finish();
        \\  },0);
        \\  return 'started';
        \\})()
    ;
    const start = try std.mem.replaceOwned(u8, std.testing.allocator, start_template, "__BASE__", base_url);
    defer std.testing.allocator.free(start);
    const start_result = try page.evalString(start);
    defer std.testing.allocator.free(start_result);
    try page.waitForSelector("#network-abort-done", 5_000);
    const result = try page.evalString("window.__networkAbortResult");
    defer std.testing.allocator.free(result);
    try std.testing.expect(std.mem.indexOf(u8, result, "ERROR:") == null);
    try std.testing.expect(std.mem.indexOf(u8, result, "\"xhrTimeout\":\"timeout\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, result, "\"fetchAbort\":\"AbortError\"") != null);
}

fn assertWebSocketFixtureSubset(backend: BackendKind) !void {
    if (backend == .bun and builtin.os.tag != .windows) {
        // Bun fallback can do WebSocket, but keep the browser-backed path as the parity gate.
    }

    var fixture_server = try WebSocketFixtureServer.start(std.testing.allocator);
    defer fixture_server.deinit();

    const html = try std.fmt.allocPrint(std.testing.allocator,
        "<!DOCTYPE html><html><body><script>" ++
            "window.__wsResult='';" ++
            "const ws=new WebSocket('{s}');" ++
            "ws.onopen=()=>ws.send('ping');" ++
            "ws.onmessage=(event)=>{{window.__wsResult=String(event.data);const marker=document.createElement('div');marker.id='ws-done';document.body.appendChild(marker);ws.close();}};" ++
            "ws.onerror=()=>{{window.__wsResult='ERROR';const marker=document.createElement('div');marker.id='ws-done';document.body.appendChild(marker);}};" ++
            "</script></body></html>",
        .{fixture_server.ws_url});
    defer std.testing.allocator.free(html);

    var runtime = try Runtime.init(std.testing.allocator, .{ .backend = backend });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});
    try page.navigate("https://brozig.local/websocket", .{ .html = html });
    try page.waitForSelector("#ws-done", 5_000);

    const result = try page.evalString("window.__wsResult");
    defer std.testing.allocator.free(result);
    try std.testing.expectEqualStrings("ping", result);
}

fn assertFramesPostMessageSubset(backend: BackendKind) !void {
    const html =
        "<!DOCTYPE html><html><body><iframe id='receiver'></iframe><script>" ++
        "window.__frameResult='';" ++
        "window.addEventListener('message',(e)=>{window.__frameResult=JSON.stringify({data:e.data});const marker=document.createElement('div');marker.id='frame-done';document.body.appendChild(marker);});" ++
        "const iframe=document.getElementById('receiver');" ++
        "iframe.contentWindow.addEventListener('message',function(e){if(e.data==='ping'){window.top.postMessage('pong','*');}});" ++
        "iframe.contentWindow.postMessage('ping','*');" ++
        "</script></body></html>";

    var runtime = try Runtime.init(std.testing.allocator, .{ .backend = backend });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});
    try page.navigate("https://brozig.local/frames", .{ .html = html });
    try page.waitForSelector("#frame-done", 5_000);

    const result = try page.evalString("window.__frameResult");
    defer std.testing.allocator.free(result);
    try std.testing.expectEqualStrings("{\"data\":\"pong\"}", result);
}

fn assertFramesNavigationSubset(backend: BackendKind) !void {
    if (backend != .webview2) {
        // Frame navigation coverage is currently gated on the Windows-native backend.
        return;
    }

    var fixture_server = try NetworkFixtureServer.start(std.testing.allocator);
    defer fixture_server.deinit();

    const base_url = try fixture_server.baseUrl(std.testing.allocator);
    defer std.testing.allocator.free(base_url);
    const page_url = try std.fmt.allocPrint(std.testing.allocator, "{s}/frames-host", .{base_url});
    defer std.testing.allocator.free(page_url);

    var runtime = try Runtime.init(std.testing.allocator, .{ .backend = backend });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});

    try page.navigate(page_url, .{ .html = "<!DOCTYPE html><html><body></body></html>" });
    try page.waitUntil(.load, 1_000);

    const start_template =
        \\(function(){
        \\  window.__frameNavResult='';
        \\  const done=()=>{const marker=document.createElement('div');marker.id='frame-nav-done';document.body.appendChild(marker);};
        \\  (async()=>{
        \\    try{
        \\      const withTimeout=(promise,label)=>Promise.race([promise,new Promise((_,reject)=>setTimeout(()=>reject(new Error(label)),1500))]);
        \\      const frameReply=(iframe,message)=>new Promise((resolve,reject)=>{
        \\        const childWindow=iframe.contentWindow;
        \\        const childDocument=iframe.contentDocument;
        \\        if(!childWindow || !childDocument || !childDocument.body){reject(new Error('missing-frame-state'));return;}
        \\        childWindow.addEventListener('message',(event)=>{
        \\          resolve({
        \\            page:childDocument.body.getAttribute('data-page'),
        \\            message:event.data,
        \\            href:childWindow.location.href,
        \\            text:childDocument.body.textContent.trim()
        \\          });
        \\        },{once:true});
        \\        childWindow.postMessage(message,'*');
        \\      });
        \\      const waitForLoad=(iframe)=>new Promise((resolve)=>iframe.addEventListener('load',resolve,{once:true}));
        \\      const iframe=document.createElement('iframe');
        \\      document.body.appendChild(iframe);
        \\      let loadCount=0;
        \\      let loadPromise=waitForLoad(iframe);
        \\      iframe.src='__BASE__/frame/one';
        \\      await withTimeout(loadPromise,'frame-one-load-timeout');
        \\      loadCount += 1;
        \\      const initialHref=iframe.contentWindow.location.href;
        \\      const initialText=iframe.contentDocument.body.textContent.trim();
        \\      const firstReply=await withTimeout(frameReply(iframe,'ping-one'),'frame-one-message-timeout');
        \\      loadPromise=waitForLoad(iframe);
        \\      iframe.src='__BASE__/frame/two';
        \\      await withTimeout(loadPromise,'frame-two-load-timeout');
        \\      loadCount += 1;
        \\      const navigatedHref=iframe.contentWindow.location.href;
        \\      const navigatedText=iframe.contentDocument.body.textContent.trim();
        \\      const secondReply=await withTimeout(frameReply(iframe,'ping-two'),'frame-two-message-timeout');
        \\      iframe.remove();
        \\      window.__frameNavResult=JSON.stringify({
        \\        loads:loadCount,
        \\        initialHref,
        \\        initialText,
        \\        navigatedHref,
        \\        navigatedText,
        \\        replies:[firstReply,secondReply],
        \\        detached:!iframe.isConnected && !document.body.contains(iframe)
        \\      });
        \\    }catch(err){
        \\      window.__frameNavResult='ERROR:'+String((err&&err.message)||err);
        \\    }finally{
        \\      done();
        \\    }
        \\  })();
        \\  return 'started';
        \\})()
    ;
    const start = try std.mem.replaceOwned(u8, std.testing.allocator, start_template, "__BASE__", base_url);
    defer std.testing.allocator.free(start);
    const start_result = try page.evalString(start);
    defer std.testing.allocator.free(start_result);
    try page.waitForSelector("#frame-nav-done", 5_000);
    const result = try page.evalString("window.__frameNavResult");
    defer std.testing.allocator.free(result);
    try std.testing.expect(std.mem.indexOf(u8, result, "ERROR:") == null);

    const expected = try std.fmt.allocPrint(
        std.testing.allocator,
        "{{\"loads\":2,\"initialHref\":\"{s}/frame/one\",\"initialText\":\"frame-one\",\"navigatedHref\":\"{s}/frame/two\",\"navigatedText\":\"frame-two\",\"replies\":[{{\"page\":\"one\",\"message\":\"ping-one\",\"href\":\"{s}/frame/one\",\"text\":\"frame-one\"}},{{\"page\":\"two\",\"message\":\"ping-two\",\"href\":\"{s}/frame/two\",\"text\":\"frame-two\"}}],\"detached\":true}}",
        .{ base_url, base_url, base_url, base_url },
    );
    defer std.testing.allocator.free(expected);
    try std.testing.expectEqualStrings(expected, result);
}

fn assertMutationObserverSubset(backend: BackendKind) !void {
    const html = try loadBrowserFixtureWithoutScripts(std.testing.allocator, "mutation_observer/mutation_observer.html");
    defer std.testing.allocator.free(html);

    var runtime = try Runtime.init(std.testing.allocator, .{ .backend = backend });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});
    try page.navigate("https://brozig.local/mutation", .{ .html = html });
    try page.waitUntil(.load, 1_000);

    const started = try page.evalString(
        "(function(){window.__mutationResult='';const el=document.getElementById('test-element-1');const observer=new MutationObserver((entries)=>{window.__mutationResult=JSON.stringify(entries.map((entry)=>({type:entry.type,name:entry.attributeName,oldValue:entry.oldValue,target:entry.target.id})));observer.disconnect();const marker=document.createElement('div');marker.id='mutation-done';document.body.appendChild(marker);});observer.observe(el,{attributes:true,attributeOldValue:true});el.setAttribute('data-foo','bar');el.setAttribute('class','changed');el.removeAttribute('data-foo');return 'started';})()",
    );
    defer std.testing.allocator.free(started);
    try page.waitForSelector("#mutation-done", 1_000);
    const result = try page.evalString("window.__mutationResult");
    defer std.testing.allocator.free(result);
    try std.testing.expectEqualStrings("[{\"type\":\"attributes\",\"name\":\"data-foo\",\"oldValue\":null,\"target\":\"test-element-1\"},{\"type\":\"attributes\",\"name\":\"class\",\"oldValue\":\"initial\",\"target\":\"test-element-1\"},{\"type\":\"attributes\",\"name\":\"data-foo\",\"oldValue\":\"bar\",\"target\":\"test-element-1\"}]", result);
}

fn assertShadowRootSubset(backend: BackendKind) !void {
    const html = try loadBrowserFixtureWithoutScripts(std.testing.allocator, "shadowroot/basic.html");
    defer std.testing.allocator.free(html);

    var runtime = try Runtime.init(std.testing.allocator, .{ .backend = backend });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});
    try page.navigate("https://brozig.local/shadow", .{ .html = html });
    try page.waitUntil(.load, 1_000);

    const result = try page.evalString(
        "(function(){const host=document.getElementById('host1');const openShadow=host.attachShadow({mode:'open'});openShadow.innerHTML='<p>Hello</p><span>World</span>';const closed=document.getElementById('host2').attachShadow({mode:'closed'});const host3=document.getElementById('host3');const third=host3.attachShadow({mode:'open'});const p=document.createElement('p');p.textContent='Test';third.appendChild(p);return JSON.stringify({openMode:openShadow.mode,openHost:openShadow.host===host,openVisible:host.shadowRoot===openShadow,closedMode:closed.mode,closedVisible:document.getElementById('host2').shadowRoot===null,inner:openShadow.innerHTML,first:openShadow.querySelector('p').textContent,children:third.childElementCount,appended:third.firstElementChild.textContent});})()",
    );
    defer std.testing.allocator.free(result);
    try std.testing.expectEqualStrings("{\"openMode\":\"open\",\"openHost\":true,\"openVisible\":true,\"closedMode\":\"closed\",\"closedVisible\":true,\"inner\":\"<p>Hello</p><span>World</span>\",\"first\":\"Hello\",\"children\":1,\"appended\":\"Test\"}", result);
}

fn assertCustomElementsSubset(backend: BackendKind) !void {
    const connected_html = try loadBrowserFixtureWithoutScripts(std.testing.allocator, "custom_elements/connected.html");
    defer std.testing.allocator.free(connected_html);
    const attribute_html = try loadBrowserFixtureWithoutScripts(std.testing.allocator, "custom_elements/attribute_changed.html");
    defer std.testing.allocator.free(attribute_html);
    const html = try std.fmt.allocPrint(std.testing.allocator, "{s}{s}", .{ connected_html, attribute_html });
    defer std.testing.allocator.free(html);

    var runtime = try Runtime.init(std.testing.allocator, .{ .backend = backend });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});
    try page.navigate("https://brozig.local/custom-elements", .{ .html = html });
    try page.waitUntil(.load, 1_000);

    const result = try page.evalString(
        "(function(){let connectedCount=0;class MyElement extends HTMLElement{connectedCallback(){connectedCount++;}}customElements.define('my-el-test',MyElement);const el=document.createElement('my-el-test');document.body.appendChild(el);let calls=[];class AttrElement extends HTMLElement{static get observedAttributes(){return ['data-foo'];}attributeChangedCallback(name,oldValue,newValue){calls.push({name,oldValue,newValue});}}customElements.define('attr-el-test',AttrElement);const attr=document.createElement('attr-el-test');attr.setAttribute('data-foo','value1');attr.setAttribute('data-foo','value2');return JSON.stringify({connectedCount,calls});})()",
    );
    defer std.testing.allocator.free(result);
    try std.testing.expectEqualStrings("{\"connectedCount\":1,\"calls\":[{\"name\":\"data-foo\",\"oldValue\":null,\"newValue\":\"value1\"},{\"name\":\"data-foo\",\"oldValue\":\"value1\",\"newValue\":\"value2\"}]}", result);
}

fn assertDomTraversalSubset(backend: BackendKind) !void {
    const tree_walker_html = try loadBrowserFixtureWithoutScripts(std.testing.allocator, "node/tree_walker.html");
    defer std.testing.allocator.free(tree_walker_html);
    const node_iterator_html = try loadBrowserFixtureWithoutScripts(std.testing.allocator, "node/node_iterator.html");
    defer std.testing.allocator.free(node_iterator_html);
    const html = try std.fmt.allocPrint(std.testing.allocator, "{s}{s}", .{ tree_walker_html, node_iterator_html });
    defer std.testing.allocator.free(html);

    var runtime = try Runtime.init(std.testing.allocator, .{ .backend = backend });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});
    try page.navigate("https://brozig.local/dom-traversal", .{ .html = html });
    try page.waitUntil(.load, 1_000);

    const result = try page.evalString(
        "(function(){const root=document.getElementById('root');const walker=document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT, function(node){if(node.id && node.id.startsWith('child')) return NodeFilter.FILTER_ACCEPT; return NodeFilter.FILTER_SKIP;});const w1=walker.nextNode()?.id ?? null;const w2=walker.nextNode()?.id ?? null;const w3=walker.nextNode()?.id ?? null;const container=document.createElement('div');container.innerHTML='<div class=\"accept\">A</div><div class=\"skip\"><div class=\"accept\">B</div></div><div class=\"accept\">C</div>';const iterator=document.createNodeIterator(container, NodeFilter.SHOW_ELEMENT, function(node){if(node.classList && node.classList.contains('accept')) return NodeFilter.FILTER_ACCEPT; return NodeFilter.FILTER_SKIP;});const i1=iterator.nextNode()?.textContent ?? null;const i2=iterator.nextNode()?.textContent ?? null;const i3=iterator.nextNode()?.textContent ?? null;return JSON.stringify({walker:[w1,w2,w3],iterator:[i1,i2,i3]});})()",
    );
    defer std.testing.allocator.free(result);
    try std.testing.expectEqualStrings("{\"walker\":[\"child1\",\"child2\",\"child3\"],\"iterator\":[\"A\",\"B\",\"C\"]}", result);
}

test "compat: basic fixture title and query" {
    const html = try std.fs.cwd().readFileAlloc(std.testing.allocator, "tests/fixtures/basic.html", 1024 * 1024);
    defer std.testing.allocator.free(html);
    var runtime = try @import("../runtime/runtime.zig").Runtime.init(std.testing.allocator, .{ .backend = .bun });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});
    try page.navigate("about:fixture", .{ .html = html });

    const title = try page.evalString("document.title");
    defer std.testing.allocator.free(title);
    try std.testing.expectEqualStrings("Fixture Basic", title);
    try std.testing.expectEqualStrings("fixture", page.querySelector("#app").?.text_content);
}

test "compat: interaction fixture click and type" {
    const html = try std.fs.cwd().readFileAlloc(std.testing.allocator, "tests/fixtures/interaction.html", 1024 * 1024);
    defer std.testing.allocator.free(html);
    var runtime = try @import("../runtime/runtime.zig").Runtime.init(std.testing.allocator, .{ .backend = .bun });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});
    try page.navigate("about:fixture", .{ .html = html });

    try page.typeText("#name", "brozig");
    try page.click("#toggle");
    const mutated = try page.dumpHtml();
    defer std.testing.allocator.free(mutated);
    try std.testing.expect(std.mem.indexOf(u8, mutated, "value=\"brozig\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, mutated, "checked=\"true\"") != null);
}

test "compat: cdp adapter fixture" {
    const html = try std.fs.cwd().readFileAlloc(std.testing.allocator, "tests/fixtures/basic.html", 1024 * 1024);
    defer std.testing.allocator.free(html);
    var runtime = try @import("../runtime/runtime.zig").Runtime.init(std.testing.allocator, .{ .backend = .bun });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});
    try page.navigate("about:fixture", .{ .html = html });

    var adapter = Adapter.init(std.testing.allocator, page);
    const response = try adapter.handle("{\"id\":7,\"method\":\"DOM.querySelector\",\"params\":{\"selector\":\"#app\"}}");
    defer std.testing.allocator.free(response);
    try std.testing.expect(std.mem.indexOf(u8, response, "\"main\"") != null);
}

test "compat: bun backend contract" {
    try assertBasicBackendContract(.bun);
}

test "compat: playwright backend contract" {
    try assertBasicBackendContract(.playwright);
}

test "compat: webview2 backend contract" {
    if (@import("builtin").os.tag != .windows) return error.SkipZigTest;
    try assertBasicBackendContract(.webview2);
}

test "compat: browser query_selector fixture subset" {
    var runtime = try @import("../runtime/runtime.zig").Runtime.init(std.testing.allocator, .{ .backend = .bun });
    defer runtime.deinit();
    var browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});
    try page.navigate("about:fixture", .{ .html =
        "<!DOCTYPE html><html><head><title>fixture</title></head><body>" ++
        "<div class=\"test-class\">div1</div>" ++
        "<span class=\"test-class\">span1</span>" ++
        "<h1>Heading 1</h1>" ++
        "<script id=\"byId\" name=\"test1\"></script>" ++
        "</body></html>",
    });

    try std.testing.expectEqualStrings("div1", page.querySelector(".test-class").?.text_content);
    try std.testing.expectEqualStrings("Heading 1", page.querySelector("h1").?.text_content);
    try std.testing.expectEqualStrings("test1", page.querySelector("#byId").?.getAttribute("name").?);
}

test "compat: browser fixture mcp_wait_for_selector subset" {
    const base_html = try loadBrowserFixtureWithoutScripts(std.testing.allocator, "mcp_wait_for_selector.html");
    defer std.testing.allocator.free(base_html);
    const html = try std.fmt.allocPrint(
        std.testing.allocator,
        "{s}<script>setTimeout(function(){{var el=document.createElement('div');el.id='delayed';el.textContent='Appeared after delay';document.body.appendChild(el);}},20);</script>",
        .{base_html},
    );
    defer std.testing.allocator.free(html);

    var runtime = try Runtime.init(std.testing.allocator, .{ .backend = .bun });
    defer runtime.deinit();
    const browser = try runtime.newBrowser(.{});
    defer browser.deinit();
    const page = try browser.newPage(.{});

    try page.navigate("about:wait-for-selector", .{ .html = html });
    try page.waitForSelector("#delayed", 500);
    try std.testing.expectEqualStrings("Appeared after delay", page.querySelector("#delayed").?.text_content);
}

test "compat: browser fixture query_selector_attributes subset" {
    const html = try loadBrowserFixtureWithoutScripts(std.testing.allocator, "document/query_selector_attributes.html");
    defer std.testing.allocator.free(html);

    var doc = try DomDocument.parse(std.testing.allocator, html);
    defer doc.deinit();

    const data_test_nodes = try doc.querySelectorAll("[data-test]", std.testing.allocator);
    defer std.testing.allocator.free(data_test_nodes);
    const typed_nodes = try doc.querySelectorAll("[type]", std.testing.allocator);
    defer std.testing.allocator.free(typed_nodes);
    const https_nodes = try doc.querySelectorAll("[href^=\"https://\"]", std.testing.allocator);
    defer std.testing.allocator.free(https_nodes);
    const disabled_buttons = try doc.querySelectorAll("button[disabled]", std.testing.allocator);
    defer std.testing.allocator.free(disabled_buttons);

    try std.testing.expectEqual(@as(usize, 2), data_test_nodes.len);
    try std.testing.expectEqual(@as(usize, 3), typed_nodes.len);
    try std.testing.expectEqual(@as(usize, 2), https_nodes.len);
    try std.testing.expectEqual(@as(usize, 1), disabled_buttons.len);
    try std.testing.expectEqualStrings("First", doc.querySelector("[data-test]").?.text_content);
    try std.testing.expectEqualStrings("username", doc.querySelector("input[type=\"text\"]").?.getAttribute("name").?);
}

test "compat: browser fixture storage subset" {
    const fixture = try std.fs.cwd().readFileAlloc(std.testing.allocator, "../browser/src/browser/tests/storage.html", 1024 * 1024);
    defer std.testing.allocator.free(fixture);

    try assertStorageFixtureSubset(.bun);
    try assertStorageFixtureSubset(.playwright);
    if (@import("builtin").os.tag == .windows) {
        try assertStorageFixtureSubset(.webview2);
    }
}

test "compat: browser fixture history subset" {
    const fixture = try std.fs.cwd().readFileAlloc(std.testing.allocator, "../browser/src/browser/tests/support/history.html", 1024 * 1024);
    defer std.testing.allocator.free(fixture);

    try assertHistoryFixtureSubset(.bun);
    try assertHistoryFixtureSubset(.playwright);
    if (@import("builtin").os.tag == .windows) {
        try assertHistoryFixtureSubset(.webview2);
    }
}

test "compat: browser fixture document children subset" {
    try assertDocumentChildrenFixtureSubset(.bun);
    try assertDocumentChildrenFixtureSubset(.playwright);
    if (@import("builtin").os.tag == .windows) {
        try assertDocumentChildrenFixtureSubset(.webview2);
    }
}

test "compat: browser fixture class_list subset" {
    try assertClassListFixtureSubset(.bun);
    try assertClassListFixtureSubset(.playwright);
    if (@import("builtin").os.tag == .windows) {
        try assertClassListFixtureSubset(.webview2);
    }
}

test "compat: browser fixture dataset subset" {
    try assertDatasetFixtureSubset(.bun);
    try assertDatasetFixtureSubset(.playwright);
    if (@import("builtin").os.tag == .windows) {
        try assertDatasetFixtureSubset(.webview2);
    }
}

test "compat: browser fixture closest subset" {
    try assertClosestFixtureSubset(.bun);
    try assertClosestFixtureSubset(.playwright);
    if (@import("builtin").os.tag == .windows) {
        try assertClosestFixtureSubset(.webview2);
    }
}

test "compat: browser fixture attributes subset" {
    try assertAttributesFixtureSubset(.bun);
    try assertAttributesFixtureSubset(.playwright);
    if (builtin.os.tag == .windows) {
        try assertAttributesFixtureSubset(.webview2);
    }
}

test "compat: browser fixture text_content subset" {
    try assertTextContentFixtureSubset(.bun);
    try assertTextContentFixtureSubset(.playwright);
    if (builtin.os.tag == .windows) {
        try assertTextContentFixtureSubset(.webview2);
    }
}

test "compat: browser fixture network subset" {
    try assertNetworkFixtureSubset(.bun);
    try assertNetworkFixtureSubset(.playwright);
    if (builtin.os.tag == .windows) {
        try assertNetworkFixtureSubset(.webview2);
    }
}

test "compat: browser fixture network abort timeout subset" {
    if (builtin.os.tag == .windows) {
        try assertNetworkAbortTimeoutSubset(.webview2);
    }
}

test "compat: browser fixture websocket subset" {
    const fixture = try std.fs.cwd().readFileAlloc(std.testing.allocator, "../browser/src/browser/tests/net/websocket.html", 1024 * 1024);
    defer std.testing.allocator.free(fixture);
    try assertWebSocketFixtureSubset(.bun);
    try assertWebSocketFixtureSubset(.playwright);
    if (builtin.os.tag == .windows) {
        try assertWebSocketFixtureSubset(.webview2);
    }
}

test "compat: browser fixture frames post_message subset" {
    try assertFramesPostMessageSubset(.bun);
    try assertFramesPostMessageSubset(.playwright);
    if (builtin.os.tag == .windows) {
        try assertFramesPostMessageSubset(.webview2);
    }
}

test "compat: browser fixture frames navigation subset" {
    if (builtin.os.tag == .windows) {
        try assertFramesNavigationSubset(.webview2);
    }
}

test "compat: browser fixture mutation_observer subset" {
    try assertMutationObserverSubset(.bun);
    try assertMutationObserverSubset(.playwright);
    if (builtin.os.tag == .windows) {
        try assertMutationObserverSubset(.webview2);
    }
}

test "compat: browser fixture shadowroot subset" {
    try assertShadowRootSubset(.bun);
    try assertShadowRootSubset(.playwright);
    if (builtin.os.tag == .windows) {
        try assertShadowRootSubset(.webview2);
    }
}

test "compat: browser fixture custom_elements subset" {
    try assertCustomElementsSubset(.bun);
    try assertCustomElementsSubset(.playwright);
    if (builtin.os.tag == .windows) {
        try assertCustomElementsSubset(.webview2);
    }
}

test "compat: browser fixture dom traversal subset" {
    try assertDomTraversalSubset(.bun);
    try assertDomTraversalSubset(.playwright);
    if (builtin.os.tag == .windows) {
        try assertDomTraversalSubset(.webview2);
    }
}

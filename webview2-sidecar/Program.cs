using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;
using System.Windows.Forms;

internal static class Program
{
    [STAThread]
    static void Main()
    {
        Console.InputEncoding = new UTF8Encoding(false);
        Console.OutputEncoding = new UTF8Encoding(false);
        ApplicationConfiguration.Initialize();
        using var host = new SidecarHost();
        host.StartProtocolLoop();
        Application.Run(host);
    }
}

internal sealed class SidecarHost : Form
{
    private const string HistoryShimPath = "/__brozig_history__";
    private sealed record RegisteredResponse(string ContentType, string Body, bool Once);
    private readonly WebView2 _webView = new() { Dock = DockStyle.Fill };
    private readonly JsonSerializerOptions _jsonOptions = new(JsonSerializerDefaults.Web);
    private string _logicalUrl = "about:blank";
    private readonly List<(string Url, string Html)> _history = [];
    private int _historyIndex = -1;
    private readonly string _hostFolder;
    private readonly string _blankPath;
    private string? _lastError;
    private readonly List<JsonObject> _lifecycleEvents = [];
    private readonly Dictionary<string, RegisteredResponse> _responseRegistry = new(StringComparer.Ordinal);

    public SidecarHost()
    {
        ShowInTaskbar = false;
        WindowState = FormWindowState.Minimized;
        Visible = false;
        Controls.Add(_webView);
        _hostFolder = Path.Combine(Path.GetTempPath(), "brozig-webview2");
        Directory.CreateDirectory(_hostFolder);
        _blankPath = Path.Combine(_hostFolder, "blank.html");
        File.WriteAllText(_blankPath, "<!DOCTYPE html><html><head><title></title></head><body></body></html>");
    }

    private static string EscapeInlineScript(string value) => value.Replace("</", "<\\/", StringComparison.Ordinal);

    private static string BuildHistoryShimScript(string baseLogicalUrl)
    {
        var encodedBase = JsonSerializer.Serialize(baseLogicalUrl);
        var encodedPath = JsonSerializer.Serialize(HistoryShimPath);
        return EscapeInlineScript($$"""
            (() => {
              const baseLogicalUrl = {{encodedBase}};
              const historyPath = {{encodedPath}};
              const originalPushState = history.pushState.bind(history);
              const originalReplaceState = history.replaceState.bind(history);
              let logicalLength = 1;

              const currentLogicalUrl = () => {
                const current = window.__brozigLogicalUrl;
                return typeof current === "string" && current.length > 0 ? current : baseLogicalUrl;
              };

              const logicalFromPhysical = () => {
                try {
                  const params = new URLSearchParams(window.location.search);
                  const encoded = params.get("logical");
                  return encoded ? decodeURIComponent(encoded) : null;
                } catch {
                  return null;
                }
              };

              const toPhysicalUrl = (logicalUrl) => {
                const physical = new URL(historyPath, window.location.origin);
                physical.searchParams.set("logical", encodeURIComponent(String(logicalUrl)));
                return physical.toString();
              };

              const resolveLogicalUrl = (nextUrl) => {
                if (nextUrl == null || nextUrl === "") return currentLogicalUrl();
                return new URL(String(nextUrl), currentLogicalUrl()).href;
              };

              window.__brozigLogicalUrl = logicalFromPhysical() ?? currentLogicalUrl();
              window.__brozigGetLogicalUrl = () => currentLogicalUrl();
              window.__brozigGetHistoryLength = () => logicalLength;
              try {
                Object.defineProperty(history, "length", {
                  configurable: true,
                  get() {
                    return logicalLength;
                  }
                });
              } catch {}
              window.__brozigSetLogicalUrl = (nextUrl) => {
                window.__brozigLogicalUrl = String(nextUrl);
                originalReplaceState(history.state, "", toPhysicalUrl(window.__brozigLogicalUrl));
              };

              history.pushState = ((state, unused, nextUrl) => {
                const logicalUrl = resolveLogicalUrl(nextUrl);
                window.__brozigLogicalUrl = logicalUrl;
                logicalLength += 1;
                return originalPushState(state, unused, toPhysicalUrl(logicalUrl));
              });

              history.replaceState = ((state, unused, nextUrl) => {
                const logicalUrl = resolveLogicalUrl(nextUrl);
                window.__brozigLogicalUrl = logicalUrl;
                return originalReplaceState(state, unused, toPhysicalUrl(logicalUrl));
              });

              window.addEventListener("popstate", () => {
                const logicalUrl = logicalFromPhysical();
                if (logicalUrl) window.__brozigLogicalUrl = logicalUrl;
              });

              originalReplaceState(history.state, "", toPhysicalUrl(currentLogicalUrl()));
            })();
            """);
    }

    private static string InjectHistoryShimHtml(string html, string baseLogicalUrl)
    {
        var scriptTag = $"<script>{BuildHistoryShimScript(baseLogicalUrl)}</script>";
        var headIndex = html.IndexOf("<head", StringComparison.OrdinalIgnoreCase);
        if (headIndex >= 0)
        {
            var headClose = html.IndexOf('>', headIndex);
            if (headClose >= 0)
            {
                return $"{html[..(headClose + 1)]}{scriptTag}{html[(headClose + 1)..]}";
            }
        }

        var htmlIndex = html.IndexOf("<html", StringComparison.OrdinalIgnoreCase);
        if (htmlIndex >= 0)
        {
            var htmlClose = html.IndexOf('>', htmlIndex);
            if (htmlClose >= 0)
            {
                return $"{html[..(htmlClose + 1)]}<head>{scriptTag}</head>{html[(htmlClose + 1)..]}";
            }
        }

        return $"<!DOCTYPE html><html><head>{scriptTag}</head><body>{html}</body></html>";
    }

    public void StartProtocolLoop()
    {
        Shown += (_, _) =>
        {
            Hide();
            _ = Task.Run(async () =>
            {
                try
                {
                    await RunProtocolLoopAsync();
                }
                finally
                {
                    await InvokeAsync(() =>
                    {
                        Close();
                        return Task.CompletedTask;
                    });
                }
            });
        };
    }

    public async Task RunProtocolLoopAsync()
    {
        await InvokeAsync(InitializeAsync);

        string? line;
        while ((line = await Console.In.ReadLineAsync()) is not null)
        {
            if (string.IsNullOrWhiteSpace(line)) continue;
            try
            {
                var input = JsonNode.Parse(line)!.AsObject();
                var response = await InvokeAsync(() => HandleCommand(input));
                Console.WriteLine(response.ToJsonString(_jsonOptions));
            }
            catch (Exception ex)
            {
                _lastError = ex.Message;
                Console.WriteLine(JsonSerializer.Serialize(new { ok = false, error = ex.Message }));
            }
        }
    }

    private Task InvokeAsync(Func<Task> action)
    {
        if (!InvokeRequired) return action();
        var tcs = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        BeginInvoke(new Action(async () =>
        {
            try
            {
                await action();
                tcs.SetResult();
            }
            catch (Exception ex)
            {
                tcs.SetException(ex);
            }
        }));
        return tcs.Task;
    }

    private Task<T> InvokeAsync<T>(Func<Task<T>> action)
    {
        if (!InvokeRequired) return action();
        var tcs = new TaskCompletionSource<T>(TaskCreationOptions.RunContinuationsAsynchronously);
        BeginInvoke(new Action(async () =>
        {
            try
            {
                tcs.SetResult(await action());
            }
            catch (Exception ex)
            {
                tcs.SetException(ex);
            }
        }));
        return tcs.Task;
    }

    private async Task InitializeAsync()
    {
        await _webView.EnsureCoreWebView2Async();
        _webView.CoreWebView2.SetVirtualHostNameToFolderMapping("appassets.brozig", _hostFolder, CoreWebView2HostResourceAccessKind.Allow);
        _webView.CoreWebView2.AddWebResourceRequestedFilter("*", CoreWebView2WebResourceContext.All);
        _webView.CoreWebView2.WebResourceRequested += (_, args) =>
        {
            if (!_responseRegistry.TryGetValue(args.Request.Uri, out var registered)) return;
            if (registered.Once) _responseRegistry.Remove(args.Request.Uri);
            var bytes = Encoding.UTF8.GetBytes(registered.Body);
            var stream = new MemoryStream(bytes);
            args.Response = _webView.CoreWebView2.Environment.CreateWebResourceResponse(stream, 200, "OK", $"Content-Type: {registered.ContentType}");
        };
        await WaitForNavigationAsync("https://appassets.brozig/blank.html");
    }

    private async Task<JsonObject> HandleCommand(JsonObject input)
    {
        var command = input["command"]!.GetValue<string>();
        return command switch
        {
            "init" or "setContent" => new JsonObject
            {
                ["ok"] = true,
                ["state"] = await SetContentAsync(input["url"]!.GetValue<string>(), input["html"]!.GetValue<string>(), true),
            },
            "snapshot" => new JsonObject { ["ok"] = true, ["state"] = await SnapshotStateAsync() },
            "eval" => new JsonObject
            {
                ["ok"] = true,
                ["result"] = await EvalAsync(input["expression"]!.GetValue<string>()),
                ["state"] = await SnapshotStateAsync(),
            },
            "exec" => new JsonObject
            {
                ["ok"] = true,
                ["state"] = await ExecAsync(input["script"]!.GetValue<string>()),
            },
            "dumpHtml" => new JsonObject
            {
                ["ok"] = true,
                ["html"] = (await SnapshotStateAsync())["html"]!.GetValue<string>(),
                ["state"] = await SnapshotStateAsync(),
            },
            "querySelector" => new JsonObject
            {
                ["ok"] = true,
                ["element"] = await QuerySelectorAsync(input["selector"]!.GetValue<string>()),
                ["state"] = await SnapshotStateAsync(),
            },
            "querySelectorAll" => new JsonObject
            {
                ["ok"] = true,
                ["elements"] = await QuerySelectorAllAsync(input["selector"]!.GetValue<string>()),
                ["state"] = await SnapshotStateAsync(),
            },
            "activeElement" => new JsonObject
            {
                ["ok"] = true,
                ["element"] = await ActiveElementAsync(),
                ["state"] = await SnapshotStateAsync(),
            },
            "click" => new JsonObject
            {
                ["ok"] = true,
                ["state"] = await ClickAsync(input["selector"]!.GetValue<string>()),
            },
            "focus" => new JsonObject
            {
                ["ok"] = true,
                ["state"] = await ExecAsync($@"(()=>{{const n=document.querySelector({JsonSerializer.Serialize(input["selector"]!.GetValue<string>())}); if(!n) throw new Error('SelectorNotFound'); n.focus();}})()"),
            },
            "typeText" => new JsonObject
            {
                ["ok"] = true,
                ["state"] = await ExecAsync($@"(()=>{{const n=document.querySelector({JsonSerializer.Serialize(input["selector"]!.GetValue<string>())}); if(!n) throw new Error('SelectorNotFound'); n.focus(); if('value' in n){{n.value={JsonSerializer.Serialize(input["text"]!.GetValue<string>())}; n.setAttribute('value', n.value);}} else {{n.textContent={JsonSerializer.Serialize(input["text"]!.GetValue<string>())};}} n.dispatchEvent(new Event('input', {{bubbles:true}})); n.dispatchEvent(new Event('change', {{bubbles:true}}));}})()"),
            },
            "insertText" => new JsonObject
            {
                ["ok"] = true,
                ["state"] = await ExecAsync($@"(()=>{{const n=document.activeElement; if(!n) return; if('value' in n){{n.value=(n.value ?? '') + {JsonSerializer.Serialize(input["text"]!.GetValue<string>())}; n.setAttribute('value', n.value);}} else {{n.textContent=(n.textContent ?? '') + {JsonSerializer.Serialize(input["text"]!.GetValue<string>())};}} n.dispatchEvent(new Event('input', {{bubbles:true}})); n.dispatchEvent(new Event('change', {{bubbles:true}}));}})()"),
            },
            "waitForSelector" => new JsonObject
            {
                ["ok"] = true,
                ["state"] = await WaitForSelectorAsync(input["selector"]!.GetValue<string>(), input["timeoutMs"]!.GetValue<int>()),
            },
            "drainLifecycleEvents" => new JsonObject
            {
                ["ok"] = true,
                ["events"] = DrainLifecycleEvents(),
            },
            "getRect" => new JsonObject
            {
                ["ok"] = true,
                ["rect"] = await ExecuteJsonAsync($@"(()=>{{const n=document.querySelector({JsonSerializer.Serialize(input["selector"]!.GetValue<string>())}); if(!n) throw new Error('SelectorNotFound'); const r=n.getBoundingClientRect(); return {{x:Math.round(r.x), y:Math.round(r.y), width:Math.round(r.width), height:Math.round(r.height)}};}})()"),
                ["state"] = await SnapshotStateAsync(),
            },
            "back" => new JsonObject { ["ok"] = true, ["state"] = await NavigateHistoryAsync(-1) },
            "forward" => new JsonObject { ["ok"] = true, ["state"] = await NavigateHistoryAsync(1) },
            "reload" => new JsonObject { ["ok"] = true, ["state"] = await NavigateHistoryAsync(0, true) },
            "startCdpServer" => throw new InvalidOperationException("UnsupportedCommand:startCdpServer"),
            _ => throw new InvalidOperationException($"UnknownCommand:{command}"),
        };
    }

    private async Task<JsonObject> SetContentAsync(string url, string html, bool pushHistory)
    {
        _logicalUrl = url;
        _lastError = null;
        PushLifecycleEvent("navigation_started", url: url);
        var injectedHtml = InjectHistoryShimHtml(html, url);
        if (Uri.TryCreate(url, UriKind.Absolute, out var absolute) &&
            (absolute.Scheme.Equals("http", StringComparison.OrdinalIgnoreCase) ||
             absolute.Scheme.Equals("https", StringComparison.OrdinalIgnoreCase)))
        {
            _responseRegistry[url] = new RegisteredResponse("text/html; charset=utf-8", html, true);
            await WaitForNavigationAsync(url);
        }
        else
        {
            await WaitForNavigationAsync("https://appassets.brozig/blank.html");
            await ExecuteScriptRawAsync($@"document.open();document.write({JsonSerializer.Serialize(injectedHtml)});document.close();");
        }
        var state = await SnapshotStateAsync();
        PushLifecycleEvent("dom_content_loaded", url: _logicalUrl);
        if (pushHistory)
        {
            if (_historyIndex + 1 < _history.Count) _history.RemoveRange(_historyIndex + 1, _history.Count - (_historyIndex + 1));
            _history.Add((url, state["html"]!.GetValue<string>()));
            _historyIndex = _history.Count - 1;
            state["historyLength"] = _history.Count;
            state["historyIndex"] = _historyIndex;
        }
        PushLifecycleEvent("load_completed", url: _logicalUrl);
        PushLifecycleEvent("idle", url: _logicalUrl);
        return state;
    }

    private async Task<JsonObject> SnapshotStateAsync()
    {
        var stateNode = await ExecuteJsonAsync("""
            (() => {
              const storageEntries = (storage) => {
                const out = [];
                for (let i = 0; i < storage.length; i += 1) {
                  const key = storage.key(i);
                  if (!key) continue;
                  out.push({ key, value: storage.getItem(key) ?? "" });
                }
                return out;
              };
              const html = `${document.doctype ? `<!DOCTYPE ${document.doctype.name}>` : "<!DOCTYPE html>"}${document.documentElement.outerHTML}`;
              return {
                title: document.title,
                url: typeof window.__brozigGetLogicalUrl === "function" ? window.__brozigGetLogicalUrl() : location.href,
                html,
                readyState: document.readyState,
                historyLength: typeof window.__brozigGetHistoryLength === "function" ? window.__brozigGetHistoryLength() : history.length,
                pendingWorkItems: document.readyState === "complete" ? 0 : 1,
                localStorage: storageEntries(localStorage),
                sessionStorage: storageEntries(sessionStorage)
              };
            })()
            """);
        var state = stateNode?.AsObject() ?? throw new InvalidOperationException("SnapshotStateMissing");
        state["url"] = state["url"]?.GetValue<string>() ?? _logicalUrl;
        _logicalUrl = state["url"]!.GetValue<string>();
        state["lastError"] = _lastError;
        state["historyLength"] = state["historyLength"]?.GetValue<int>() ?? _history.Count;
        state["historyIndex"] = Math.Max(_historyIndex, 0);
        state["historyUrls"] = new JsonArray(_history.Select(entry => JsonValue.Create(entry.Url)).ToArray());
        return state;
    }

    private async Task<JsonNode?> QuerySelectorAsync(string selector) =>
        await ExecuteJsonAsync($@"(()=>{{const n=document.querySelector({JsonSerializer.Serialize(selector)}); if(!(n instanceof Element)) return null; return snapshot(n); function snapshot(node){{return {{tagName:node.tagName.toLowerCase(), id:node.id || null, className:node.className || null, textContent:node.textContent ?? '', innerHTML:node.innerHTML, attributes:Array.from(node.attributes).map(a => ({{name:a.name, value:a.value}}))}};}}}})()");

    private async Task<JsonNode?> QuerySelectorAllAsync(string selector) =>
        await ExecuteJsonAsync($@"(()=>Array.from(document.querySelectorAll({JsonSerializer.Serialize(selector)})).map(node => ({{tagName:node.tagName.toLowerCase(), id:node.id || null, className:node.className || null, textContent:node.textContent ?? '', innerHTML:node.innerHTML, attributes:Array.from(node.attributes).map(a => ({{name:a.name, value:a.value}}))}})))()");

    private async Task<JsonNode?> ActiveElementAsync() =>
        await ExecuteJsonAsync("""
            (() => {
              const node = document.activeElement;
              if (!(node instanceof Element)) return null;
              return {
                tagName: node.tagName.toLowerCase(),
                id: node.id || null,
                className: node.className || null,
                textContent: node.textContent ?? "",
                innerHTML: node.innerHTML,
                attributes: Array.from(node.attributes).map(a => ({ name: a.name, value: a.value }))
              };
            })()
            """);

    private async Task<JsonObject> EvalAsync(string expression)
    {
        expression = expression.Trim();
        if (expression == "location.href")
        {
            var value = (await ExecuteJsonAsync("(()=>typeof window.__brozigGetLogicalUrl === 'function' ? window.__brozigGetLogicalUrl() : location.href)()"))?.GetValue<string>() ?? _logicalUrl;
            _logicalUrl = value;
            return new JsonObject { ["kind"] = "string", ["value"] = value };
        }
        if (expression == "history.length")
        {
            var value = (await ExecuteJsonAsync("(()=>typeof window.__brozigGetHistoryLength === 'function' ? window.__brozigGetHistoryLength() : history.length)()"))?.GetValue<int>() ?? _history.Count;
            return new JsonObject { ["kind"] = "number", ["number"] = value };
        }

        var result = await ExecuteJsonAsync($@"(()=>{{const value = eval({JsonSerializer.Serialize(expression)}); if(value === null || value === undefined) return {{kind:'null'}}; if(typeof value === 'string') return {{kind:'string', value}}; if(typeof value === 'number') return {{kind:'number', number:value}}; if(typeof value === 'boolean') return {{kind:'boolean', boolean:value}}; return {{kind:'string', value:JSON.stringify(value)}};}})()");
        return result!.AsObject();
    }

    private async Task<JsonObject> ExecAsync(string script)
    {
        await ExecuteScriptRawAsync(script);
        return await SnapshotStateAsync();
    }

    private async Task<JsonObject> WaitForSelectorAsync(string selector, int timeoutMs)
    {
        var deadline = DateTime.UtcNow.AddMilliseconds(timeoutMs);
        while (DateTime.UtcNow <= deadline)
        {
            var node = await QuerySelectorAsync(selector);
            if (node is not null && node.GetValueKind() != JsonValueKind.Null) return await SnapshotStateAsync();
            await Task.Delay(10);
        }
        _lastError = "Timeout";
        PushLifecycleEvent("selector_wait_failed", url: _logicalUrl, message: "Timeout");
        throw new TimeoutException("Timeout");
    }

    private async Task<JsonObject> ClickAsync(string selector)
    {
        var hrefNode = await ExecuteJsonAsync($@"(()=>{{const n=document.querySelector({JsonSerializer.Serialize(selector)}); if(!n) throw new Error('SelectorNotFound'); n.focus(); return n.getAttribute('href') ?? n.getAttribute('data-href');}})()");
        var href = hrefNode is JsonValue value ? value.GetValue<string?>() : null;
        if (!string.IsNullOrWhiteSpace(href))
        {
            var targetUrl = new Uri(new Uri(_logicalUrl.StartsWith("http", StringComparison.OrdinalIgnoreCase) || _logicalUrl.StartsWith("file://", StringComparison.OrdinalIgnoreCase)
                ? _logicalUrl
                : $"https://brozig.local/{Uri.EscapeDataString(_logicalUrl)}"), href).ToString();
            string html;
            try
            {
                html = await ReadUrlAsync(targetUrl);
            }
            catch (Exception ex)
            {
                _lastError = $"NavigationFailed:{ex.Message}";
                PushLifecycleEvent("navigation_failed", url: targetUrl, message: _lastError);
                throw new InvalidOperationException($"NavigationFailed:{ex.Message}");
            }
            return await SetContentAsync(targetUrl, html, true);
        }

        return await ExecAsync($@"(()=>{{const n=document.querySelector({JsonSerializer.Serialize(selector)}); if(!n) throw new Error('SelectorNotFound'); n.focus(); n.click(); if(n instanceof HTMLInputElement && n.type === 'checkbox'){{ if(n.checked) n.setAttribute('checked','true'); else n.removeAttribute('checked'); }} }})()");
    }

    private async Task<JsonObject> NavigateHistoryAsync(int delta, bool reload = false)
    {
        if (_history.Count == 0) return await SnapshotStateAsync();
        if (reload)
        {
            var current = _history[_historyIndex];
            return await SetContentAsync(current.Url, current.Html, false);
        }

        var next = Math.Max(0, Math.Min(_history.Count - 1, _historyIndex + delta));
        _historyIndex = next;
        var entry = _history[_historyIndex];
        return await SetContentAsync(entry.Url, entry.Html, false);
    }

    private async Task WaitForNavigationAsync(string url)
    {
        var tcs = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        void Handler(object? _, CoreWebView2NavigationCompletedEventArgs __) => tcs.TrySetResult();
        _webView.CoreWebView2.NavigationCompleted += Handler;
        try
        {
            _webView.CoreWebView2.Navigate(url);
            await tcs.Task.WaitAsync(TimeSpan.FromSeconds(10));
        }
        finally
        {
            _webView.CoreWebView2.NavigationCompleted -= Handler;
        }
    }

    private async Task<string> ExecuteScriptRawAsync(string script)
    {
        return await _webView.ExecuteScriptAsync(script);
    }

    private static async Task<string> ReadUrlAsync(string url)
    {
        if (url.StartsWith("data:text/html,", StringComparison.OrdinalIgnoreCase))
        {
            return Uri.UnescapeDataString(url["data:text/html,".Length..]);
        }
        if (url.StartsWith("about:", StringComparison.OrdinalIgnoreCase))
        {
            return "<!DOCTYPE html><html><head><title></title></head><body></body></html>";
        }
        if (url.StartsWith("file://", StringComparison.OrdinalIgnoreCase))
        {
            return await File.ReadAllTextAsync(new Uri(url).LocalPath);
        }

        using var client = new HttpClient();
        return await client.GetStringAsync(url);
    }

    private async Task<JsonNode?> ExecuteJsonAsync(string script)
    {
        var raw = await ExecuteScriptRawAsync(script);
        return JsonNode.Parse(raw);
    }

    private void PushLifecycleEvent(string kind, string? url = null, string? message = null)
    {
        var evt = new JsonObject
        {
            ["kind"] = kind,
            ["url"] = url,
            ["message"] = message,
        };
        _lifecycleEvents.Add(evt);
    }

    private JsonArray DrainLifecycleEvents()
    {
        var drained = new JsonArray(_lifecycleEvents.Select(evt => evt.DeepClone()).ToArray());
        _lifecycleEvents.Clear();
        return drained;
    }
}

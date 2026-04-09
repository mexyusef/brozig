import { chromium, type Browser, type BrowserContext, type Page } from "playwright";
import { JSDOM } from "jsdom";
import { createInterface } from "node:readline";
import { existsSync } from "node:fs";
import http from "node:http";
import https from "node:https";

type Attr = { name: string; value: string };
type ElementSnapshot = {
  tagName: string;
  id: string | null;
  className: string | null;
  textContent: string;
  innerHTML: string;
  attributes: Attr[];
};
type StorageEntry = { key: string; value: string };
type StateSnapshot = {
  title: string;
  url: string;
  html: string;
  readyState: string;
  lastError: string | null;
  historyLength: number;
  historyIndex: number;
  historyUrls: string[];
  pendingWorkItems: number;
  localStorage: StorageEntry[];
  sessionStorage: StorageEntry[];
};
type LifecycleEvent = {
  kind: "navigation_started" | "dom_content_loaded" | "load_completed" | "idle" | "navigation_failed" | "selector_wait_failed" | "backend_disconnected";
  url?: string;
  message?: string;
};
type HistoryEntry = { url: string; html: string };
type BackendMode = "playwright" | "fallback-jsdom";
type RegisteredResponse = {
  status: number;
  contentType: string;
  body: string;
  once: boolean;
};
type LoadedResponse = {
  status: number;
  statusText: string;
  url: string;
  headers: Headers;
  body: string;
};

const edgeCandidates = [
  "C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe",
  "C:/Program Files/Microsoft/Edge/Application/msedge.exe",
];
const PLAYWRIGHT_BLANK_URL = "https://brozig.local/__brozig_blank__";
const HISTORY_SHIM_PATH = "/__brozig_history__";

let browser: Browser | null = null;
let context: BrowserContext | null = null;
let page: Page | null = null;
let dom: JSDOM | null = null;
let logicalUrl = "about:blank";
let historyEntries: HistoryEntry[] = [];
let historyIndex = -1;
let cdpServer: ReturnType<typeof Bun.serve> | null = null;
let mode: BackendMode | null = null;
let startupError: string | null = null;
let lastError: string | null = null;
let lifecycleEvents: LifecycleEvent[] = [];
const responseRegistry = new Map<string, RegisteredResponse>();
const traceCdp = process.env.BROZIG_CDP_TRACE === "1";
const PAGE_TARGET_ID = "page-1";
const PAGE_SESSION_ID = "session-1";
const BROWSER_SESSION_ID = "browser-session-1";

function resolveEdgeExecutable(): string | null {
  for (const candidate of edgeCandidates) {
    if (existsSync(candidate)) return candidate;
  }
  return null;
}

async function withTimeout<T>(promise: Promise<T>, timeoutMs: number, label: string): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | null = null;
  try {
    return await Promise.race([
      promise,
      new Promise<T>((_, reject) => {
        timer = setTimeout(() => reject(new Error(`${label}: timeout after ${timeoutMs}ms`)), timeoutMs);
      }),
    ]);
  } finally {
    if (timer) clearTimeout(timer);
  }
}

function toDomUrl(url: string): string {
  if (url.startsWith("http://") || url.startsWith("https://") || url.startsWith("file://")) {
    return url;
  }
  return `https://brozig.local/${encodeURIComponent(url)}`;
}

function isManagedNetworkUrl(url: string): boolean {
  return url.startsWith("http://") || url.startsWith("https://");
}

function registerResponse(url: string, response: RegisteredResponse): void {
  responseRegistry.set(url, response);
}

function takeRegisteredResponse(url: string): RegisteredResponse | null {
  const response = responseRegistry.get(url);
  if (!response) return null;
  if (response.once) responseRegistry.delete(url);
  return response;
}

function serializeDocument(document: Document): string {
  const doctype = document.doctype ? `<!DOCTYPE ${document.doctype.name}>` : "<!DOCTYPE html>";
  return `${doctype}${document.documentElement.outerHTML}`;
}

function storageEntries(storage: Storage): StorageEntry[] {
  const out: StorageEntry[] = [];
  for (let i = 0; i < storage.length; i += 1) {
    const key = storage.key(i);
    if (key == null) continue;
    out.push({ key, value: storage.getItem(key) ?? "" });
  }
  return out;
}

function abortSignalError(signal: AbortSignal): Error {
  if (signal.reason === "timeout") {
    const error = new Error("timeout");
    error.name = "TimeoutError";
    return error;
  }
  return new DOMException("The operation was aborted.", "AbortError");
}

async function requestTextResponse(url: string, init: {
  method?: string;
  headers?: Headers;
  body?: BodyInit | null;
  signal?: AbortSignal;
} = {}, redirects = 0): Promise<LoadedResponse> {
  const registered = takeRegisteredResponse(url);
  if (registered) {
    return {
      status: registered.status,
      statusText: registered.status === 200 ? "OK" : String(registered.status),
      url,
      headers: new Headers({ "content-type": registered.contentType }),
      body: registered.body,
    };
  }
  if (url.startsWith("data:text/html,")) {
    return {
      status: 200,
      statusText: "OK",
      url,
      headers: new Headers({ "content-type": "text/html; charset=utf-8" }),
      body: decodeURIComponent(url.slice("data:text/html,".length)),
    };
  }
  if (url.startsWith("about:")) {
    return {
      status: 200,
      statusText: "OK",
      url,
      headers: new Headers({ "content-type": "text/html; charset=utf-8" }),
      body: "<!DOCTYPE html><html><head><title></title></head><body></body></html>",
    };
  }
  if (url.startsWith("file://")) {
    return {
      status: 200,
      statusText: "OK",
      url,
      headers: new Headers({ "content-type": "text/plain" }),
      body: await Bun.file(new URL(url)).text(),
    };
  }
  const parsed = new URL(url);
  const client = parsed.protocol === "https:" ? https : http;
  return await new Promise<LoadedResponse>((resolve, reject) => {
    const request = client.request(parsed, {
      method: init.method ?? "GET",
      headers: init.headers ? Object.fromEntries(init.headers.entries()) : undefined,
    }, async (response) => {
      if (response.statusCode && response.statusCode >= 300 && response.statusCode < 400 && response.headers.location && redirects < 5) {
        response.resume();
        try {
          resolve(await requestTextResponse(new URL(response.headers.location, url).href, init, redirects + 1));
        } catch (error) {
          reject(error);
        }
        return;
      }
      const chunks: Buffer[] = [];
      response.on("data", (chunk) => chunks.push(Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk)));
      response.on("end", () => {
        const headers = new Headers();
        for (const [name, value] of Object.entries(response.headers)) {
          if (Array.isArray(value)) headers.set(name, value.join(", "));
          else if (typeof value === "string") headers.set(name, value);
        }
        resolve({
          status: response.statusCode ?? 0,
          statusText: response.statusMessage ?? "",
          url,
          headers,
          body: Buffer.concat(chunks).toString("utf8"),
        });
      });
      response.on("error", reject);
    });
    request.on("error", reject);
    if (init.signal) {
      if (init.signal.aborted) {
        request.destroy(abortSignalError(init.signal));
        return;
      }
      init.signal.addEventListener("abort", () => request.destroy(abortSignalError(init.signal!)), { once: true });
    }
    if (init.body != null && init.method && init.method !== "GET" && init.method !== "HEAD") {
      request.write(typeof init.body === "string" ? init.body : String(init.body));
    }
    request.end();
  });
}

function createBrozigXmlHttpRequest(window: Window) {
  const target = window as any;
  const EventTargetCtor = target.EventTarget;
  const ReadyState = {
    UNSENT: 0,
    OPENED: 1,
    HEADERS_RECEIVED: 2,
    LOADING: 3,
    DONE: 4,
  } as const;

  return class BrozigXMLHttpRequest extends EventTargetCtor {
    static readonly UNSENT = ReadyState.UNSENT;
    static readonly OPENED = ReadyState.OPENED;
    static readonly HEADERS_RECEIVED = ReadyState.HEADERS_RECEIVED;
    static readonly LOADING = ReadyState.LOADING;
    static readonly DONE = ReadyState.DONE;

    readonly UNSENT = ReadyState.UNSENT;
    readonly OPENED = ReadyState.OPENED;
    readonly HEADERS_RECEIVED = ReadyState.HEADERS_RECEIVED;
    readonly LOADING = ReadyState.LOADING;
    readonly DONE = ReadyState.DONE;

    readyState = ReadyState.UNSENT;
    responseText = "";
    response = "";
    responseType = "";
    responseURL = "";
    status = 0;
    statusText = "";
    timeout = 0;
    onreadystatechange: ((event: Event) => void) | null = null;
    onload: ((event: Event) => void) | null = null;
    onerror: ((event: Event) => void) | null = null;
    onabort: ((event: Event) => void) | null = null;
    ontimeout: ((event: Event) => void) | null = null;

    #method = "GET";
    #url = "";
    #async = true;
    #headers = new Headers();
    #abortController: AbortController | null = null;
    #responseHeaders = new Headers();

    open(method: string, url: string, async = true): void {
      this.#method = method;
      this.#url = new URL(url, target.location.href).href;
      this.#async = async !== false;
      this.responseText = "";
      this.response = "";
      this.responseURL = "";
      this.status = 0;
      this.statusText = "";
      this.#headers = new Headers();
      this.#responseHeaders = new Headers();
      this.#setReadyState(ReadyState.OPENED);
    }

    setRequestHeader(name: string, value: string): void {
      this.#headers.set(name, value);
    }

    getResponseHeader(name: string): string | null {
      return this.#responseHeaders.get(name);
    }

    getAllResponseHeaders(): string {
      return Array.from(this.#responseHeaders.entries()).map(([name, value]) => `${name}: ${value}\r\n`).join("");
    }

    abort(): void {
      if (this.#abortController) {
        this.#abortController.abort();
        this.#abortController = null;
      }
      this.#dispatch("abort");
    }

    send(body?: BodyInit | null): void {
      const run = async () => {
        let timeoutId: ReturnType<typeof setTimeout> | null = null;
        try {
          this.#abortController = new AbortController();
          if (this.timeout > 0) {
            timeoutId = setTimeout(() => this.#abortController?.abort("timeout"), this.timeout);
          }
          const response = await requestTextResponse(this.#url, {
            method: this.#method,
            headers: this.#headers,
            body: body ?? undefined,
            signal: this.#abortController.signal,
          });
          this.status = response.status;
          this.statusText = response.statusText;
          this.responseURL = response.url;
          this.#responseHeaders = response.headers;
          this.#setReadyState(ReadyState.HEADERS_RECEIVED);
          const text = response.body;
          this.responseText = text;
          this.response = text;
          this.#setReadyState(ReadyState.LOADING);
          this.#setReadyState(ReadyState.DONE);
          this.#dispatch("load");
        } catch (error) {
          if (error instanceof Error && error.name === "TimeoutError") {
            this.#dispatch("timeout");
          } else if (error instanceof Error && error.name === "AbortError") {
            this.#dispatch("abort");
          } else {
            this.#dispatch("error");
          }
        } finally {
          if (timeoutId) clearTimeout(timeoutId);
          this.#abortController = null;
        }
      };
      if (this.#async) {
        void run();
      } else {
        throw new Error("Synchronous XMLHttpRequest is not supported");
      }
    }

    #setReadyState(next: number): void {
      this.readyState = next;
      this.#dispatch("readystatechange");
    }

    #dispatch(type: "readystatechange" | "load" | "error" | "abort" | "timeout"): void {
      const event = new target.Event(type);
      super.dispatchEvent(event);
      const handler = this[`on${type}` as const] as ((event: Event) => void) | null;
      handler?.call(this, event);
    }
  };
}

function installBrowserGlobals(window: Window): void {
  const target = window as any;
  if (typeof target.fetch !== "function" && typeof fetch === "function") target.fetch = fetch.bind(globalThis);
  if (typeof target.Headers !== "function" && typeof Headers === "function") target.Headers = Headers;
  if (typeof target.Request !== "function" && typeof Request === "function") target.Request = Request;
  if (typeof target.Response !== "function" && typeof Response === "function") target.Response = Response;
  target.XMLHttpRequest = createBrozigXmlHttpRequest(window);
  if (typeof target.WebSocket !== "function" && typeof WebSocket === "function") target.WebSocket = WebSocket;
  if (typeof URL.createObjectURL === "function" && typeof target.URL?.createObjectURL !== "function") target.URL.createObjectURL = URL.createObjectURL.bind(URL);
  if (typeof URL.revokeObjectURL === "function" && typeof target.URL?.revokeObjectURL !== "function") target.URL.revokeObjectURL = URL.revokeObjectURL.bind(URL);
}

function pushHistory(url: string, html: string): void {
  if (historyIndex + 1 < historyEntries.length) {
    historyEntries = historyEntries.slice(0, historyIndex + 1);
  }
  historyEntries.push({ url, html });
  historyIndex = historyEntries.length - 1;
}

function pushLifecycleEvent(kind: LifecycleEvent["kind"], extra: Omit<LifecycleEvent, "kind"> = {}): void {
  lifecycleEvents.push({ kind, ...extra });
}

function drainLifecycleEvents(): LifecycleEvent[] {
  const out = lifecycleEvents;
  lifecycleEvents = [];
  return out;
}

async function delay(ms: number): Promise<void> {
  await new Promise((resolve) => setTimeout(resolve, ms));
}

async function waitForDocument(window: Window): Promise<void> {
  if (window.document.readyState === "complete") {
    await delay(25);
    return;
  }

  await Promise.race([
    new Promise<void>((resolve) => {
      const finish = () => {
        window.removeEventListener("load", finish);
        resolve();
      };
      window.addEventListener("load", finish);
    }),
    delay(250),
  ]);
  await delay(25);
}

function installHistoryHooks(window: Window): void {
  const history = window.history;
  const originalPushState = history.pushState.bind(history);
  const originalReplaceState = history.replaceState.bind(history);
  let logicalLength = 1;
  const originalBack = history.back.bind(history);
  const originalForward = history.forward.bind(history);
  const logicalEntries: string[] = [logicalUrl];
  const stateEntries: unknown[] = [history.state];
  let logicalIndex = 0;

  const setWindowLogicalState = (): void => {
    (window as any).__brozigGetLogicalUrl = () => logicalUrl;
    (window as any).__brozigGetHistoryLength = () => logicalEntries.length;
  };

  const dispatchPopState = (state: unknown): void => {
    window.dispatchEvent(new window.PopStateEvent("popstate", { state }));
  };

  history.pushState = ((state: unknown, unused: string, url?: string | URL | null) => {
    originalPushState(state, unused, url);
    const nextUrl = url == null ? logicalUrl : new URL(String(url), logicalUrl).href;
    logicalUrl = nextUrl;
    logicalEntries.splice(logicalIndex + 1);
    stateEntries.splice(logicalIndex + 1);
    logicalEntries.push(nextUrl);
    stateEntries.push(state);
    logicalIndex = logicalEntries.length - 1;
    setWindowLogicalState();
    pushHistory(nextUrl, serializeDocument(window.document));
  }) as History["pushState"];

  history.replaceState = ((state: unknown, unused: string, url?: string | URL | null) => {
    originalReplaceState(state, unused, url);
    const nextUrl = url == null ? logicalUrl : new URL(String(url), logicalUrl).href;
    logicalUrl = nextUrl;
    logicalEntries[logicalIndex] = nextUrl;
    stateEntries[logicalIndex] = state;
    setWindowLogicalState();
    if (historyIndex < 0) return;
    historyEntries[historyIndex] = {
      url: nextUrl,
      html: serializeDocument(window.document),
    };
  }) as History["replaceState"];

  history.back = (() => {
    if (logicalIndex == 0) {
      originalBack();
      return;
    }
    logicalIndex -= 1;
    logicalUrl = logicalEntries[logicalIndex];
    originalReplaceState(stateEntries[logicalIndex] ?? null, "", logicalUrl);
    setWindowLogicalState();
    dispatchPopState(stateEntries[logicalIndex] ?? null);
  }) as History["back"];

  history.forward = (() => {
    if (logicalIndex + 1 >= logicalEntries.length) {
      originalForward();
      return;
    }
    logicalIndex += 1;
    logicalUrl = logicalEntries[logicalIndex];
    originalReplaceState(stateEntries[logicalIndex] ?? null, "", logicalUrl);
    setWindowLogicalState();
    dispatchPopState(stateEntries[logicalIndex] ?? null);
  }) as History["forward"];

  setWindowLogicalState();
}

function escapeInlineScript(value: string): string {
  return value.replace(/<\//g, "<\\/");
}

function historyShimScript(baseLogicalUrl: string): string {
  return escapeInlineScript(`(() => {
  const baseLogicalUrl = ${JSON.stringify(baseLogicalUrl)};
  const historyPath = ${JSON.stringify(HISTORY_SHIM_PATH)};
  const originalPushState = history.pushState.bind(history);
  const originalReplaceState = history.replaceState.bind(history);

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
  window.__brozigSetLogicalUrl = (nextUrl) => {
    window.__brozigLogicalUrl = String(nextUrl);
    originalReplaceState(history.state, "", toPhysicalUrl(window.__brozigLogicalUrl));
  };

  history.pushState = ((state, unused, nextUrl) => {
    const logicalUrl = resolveLogicalUrl(nextUrl);
    window.__brozigLogicalUrl = logicalUrl;
    logicalLength += 1;
    return originalPushState(state, unused, toPhysicalUrl(logicalUrl));
  }) as History["pushState"];

  history.replaceState = ((state, unused, nextUrl) => {
    const logicalUrl = resolveLogicalUrl(nextUrl);
    window.__brozigLogicalUrl = logicalUrl;
    return originalReplaceState(state, unused, toPhysicalUrl(logicalUrl));
  }) as History["replaceState"];

  window.addEventListener("popstate", () => {
    const logicalUrl = logicalFromPhysical();
    if (logicalUrl) window.__brozigLogicalUrl = logicalUrl;
  });

  originalReplaceState(history.state, "", toPhysicalUrl(currentLogicalUrl()));
})();`);
}

function injectHistoryShimHtml(html: string, baseLogicalUrl: string): string {
  const scriptTag = `<script>${historyShimScript(baseLogicalUrl)}</script>`;
  const headIndex = html.search(/<head\b[^>]*>/i);
  if (headIndex >= 0) {
    const headClose = html.indexOf(">", headIndex);
    if (headClose >= 0) {
      return `${html.slice(0, headClose + 1)}${scriptTag}${html.slice(headClose + 1)}`;
    }
  }

  const htmlIndex = html.search(/<html\b[^>]*>/i);
  if (htmlIndex >= 0) {
    const htmlClose = html.indexOf(">", htmlIndex);
    if (htmlClose >= 0) {
      return `${html.slice(0, htmlClose + 1)}<head>${scriptTag}</head>${html.slice(htmlClose + 1)}`;
    }
  }

  return `<!DOCTYPE html><html><head>${scriptTag}</head><body>${html}</body></html>`;
}

async function readUrl(url: string): Promise<string> {
  if (url.startsWith("data:text/html,")) return decodeURIComponent(url.slice("data:text/html,".length));
  if (url.startsWith("about:")) return "<!DOCTYPE html><html><head><title></title></head><body></body></html>";
  if (url.startsWith("file://")) return await Bun.file(new URL(url)).text();
  if (url.startsWith("http://") || url.startsWith("https://")) {
    try {
      const response = await fetch(url);
      return await response.text();
    } catch {
      return await readUrlWithCurl(url);
    }
  }
  throw new Error(`Unsupported URL: ${url}`);
}

async function readUrlWithCurl(url: string): Promise<string> {
  const proc = Bun.spawn(["curl", "-L", "--silent", "--show-error", url], {
    stdout: "pipe",
    stderr: "pipe",
  });
  const [stdout, stderr, exitCode] = await Promise.all([
    new Response(proc.stdout).text(),
    new Response(proc.stderr).text(),
    proc.exited,
  ]);
  if (exitCode !== 0) {
    throw new Error(stderr || `curl exited with code ${exitCode}`);
  }
  return stdout;
}

async function ensureMode(): Promise<BackendMode> {
  if (mode) return mode;

  if (process.env.BROZIG_PLAYWRIGHT_REAL !== "1") {
    startupError = "real Playwright browser startup disabled; using fallback-jsdom mode";
    mode = "fallback-jsdom";
    return mode;
  }

  try {
    const executablePath = resolveEdgeExecutable();
    browser = await withTimeout(
      chromium.launch({
        executablePath: executablePath ?? undefined,
        channel: executablePath ? undefined : "msedge",
        headless: true,
        timeout: 5000,
      }),
      6000,
      "playwright launch",
    );
    context = await browser.newContext();
    await context.route("**/*", async (route) => {
      const requestUrl = route.request().url();
      const registered = takeRegisteredResponse(requestUrl);
      if (registered) {
        await route.fulfill({
          status: registered.status,
          contentType: registered.contentType,
          body: registered.body,
        });
        return;
      }
      await route.continue();
    });
    page = await context.newPage();
    mode = "playwright";
  } catch (error) {
    startupError = error instanceof Error ? error.message : String(error);
    mode = "fallback-jsdom";
  }

  return mode;
}

function requireDom(): JSDOM {
  if (!dom) throw new Error("No active DOM");
  return dom;
}

async function createDom(url: string, html: string, pushEntry: boolean): Promise<StateSnapshot> {
  dom?.window.close();
  logicalUrl = url;
  dom = new JSDOM(html, {
    url: toDomUrl(url),
    resources: "usable",
    runScripts: "outside-only",
    pretendToBeVisual: true,
  });
  installBrowserGlobals(dom.window);
  installHistoryHooks(dom.window);
  await waitForDocument(dom.window);
  await runScriptsFallback();
  const serialized = serializeDocument(dom.window.document);
  if (pushEntry) pushHistory(logicalUrl, serialized);
  return snapshotStateFallback();
}

async function runScriptsFallback(): Promise<void> {
  const current = requireDom();
  const scripts = Array.from(current.window.document.querySelectorAll("script"));
  for (const script of scripts) {
    const src = script.getAttribute("src");
    const code = src
      ? await readUrl(new URL(src, current.window.location.href).href)
      : script.textContent ?? "";
    if (!code.trim()) continue;
    try {
      current.window.eval(code);
    } catch {
      // Real pages often assume browser globals that the fallback runtime does not expose.
      // Keep the document usable instead of aborting navigation on the first third-party script error.
    }
  }
}

function convertEvalResult(result: unknown): { kind: string; value?: string; number?: number; boolean?: boolean } {
  if (result == null || result === undefined) return { kind: "null" };
  if (typeof result === "string") return { kind: "string", value: result };
  if (typeof result === "number") return { kind: "number", number: result };
  if (typeof result === "boolean") return { kind: "boolean", boolean: result };
  if (mode === "fallback-jsdom" && result instanceof requireDom().window.Element) {
    return { kind: "string", value: result.outerHTML };
  }
  try {
    return { kind: "string", value: JSON.stringify(result) };
  } catch {
    return { kind: "string", value: String(result) };
  }
}

function cdpRemoteObject(result: unknown): Record<string, unknown> {
  if (result == null || result === undefined) return { type: "undefined" };
  if (typeof result === "string") return { type: "string", value: result, description: result };
  if (typeof result === "number") return { type: "number", value: result, description: String(result) };
  if (typeof result === "boolean") return { type: "boolean", value: result, description: String(result) };
  if (mode === "fallback-jsdom" && result instanceof requireDom().window.Element) {
    return { type: "string", value: result.outerHTML, description: result.outerHTML };
  }
  try {
    const value = JSON.stringify(result);
    return { type: "string", value, description: value };
  } catch {
    const value = String(result);
    return { type: "string", value, description: value };
  }
}

async function cdpDocumentRoot(): Promise<Record<string, unknown>> {
  if ((await ensureMode()) === "playwright") {
    return page!.evaluate(() => ({
      nodeId: 1,
      backendNodeId: 1,
      nodeType: 9,
      nodeName: "#document",
      localName: "",
      nodeValue: "",
      childNodeCount: document.documentElement ? 1 : 0,
      children: document.documentElement ? [{
        nodeId: 2,
        backendNodeId: 2,
        nodeType: 1,
        nodeName: document.documentElement.tagName,
        localName: document.documentElement.localName,
        nodeValue: "",
        childNodeCount: document.documentElement.childElementCount,
      }] : [],
    }));
  }
  const document = requireDom().window.document;
  return {
    nodeId: 1,
    backendNodeId: 1,
    nodeType: 9,
    nodeName: "#document",
    localName: "",
    nodeValue: "",
    childNodeCount: document.documentElement ? 1 : 0,
    children: document.documentElement ? [{
      nodeId: 2,
      backendNodeId: 2,
      nodeType: 1,
      nodeName: document.documentElement.tagName,
      localName: document.documentElement.localName,
      nodeValue: "",
      childNodeCount: document.documentElement.childElementCount,
    }] : [],
  };
}

function snapshotElement(node: Element): ElementSnapshot {
  return {
    tagName: node.tagName.toLowerCase(),
    id: node.id || null,
    className: node.className || null,
    textContent: node.textContent ?? "",
    innerHTML: node.innerHTML,
    attributes: Array.from(node.attributes).map((attr) => ({ name: attr.name, value: attr.value })),
  };
}

function querySelectorFallback(selector: string): ElementSnapshot | null {
  const current = requireDom();
  const node = current.window.document.querySelector(selector);
  if (!(node instanceof current.window.Element)) return null;
  return snapshotElement(node);
}

function querySelectorAllFallback(selector: string): ElementSnapshot[] {
  const current = requireDom();
  return Array.from(current.window.document.querySelectorAll(selector)).map((node) => snapshotElement(node));
}

function activeElementFallback(): ElementSnapshot | null {
  const current = requireDom();
  const node = current.window.document.activeElement;
  if (!(node instanceof current.window.Element)) return null;
  return snapshotElement(node);
}

function syntheticRect(selector: string): { x: number; y: number; width: number; height: number } {
  const current = requireDom();
  const nodes = Array.from(current.window.document.querySelectorAll("*"));
  const index = nodes.findIndex((node) => node.matches(selector));
  if (index < 0) throw new Error("SelectorNotFound");
  return {
    x: (index % 8) * 120,
    y: Math.floor(index / 8) * 44,
    width: 100,
    height: 32,
  };
}

async function clickFallback(selector: string): Promise<void> {
  const current = requireDom();
  const element = current.window.document.querySelector(selector);
  if (!(element instanceof current.window.HTMLElement)) throw new Error("SelectorNotFound");
  element.focus();

  if (element instanceof current.window.HTMLInputElement && element.type === "checkbox") {
    if (element.getAttribute("checked") === "false") {
      element.checked = false;
    }
    const nextChecked = !element.checked;
    element.dispatchEvent(new current.window.MouseEvent("click", { bubbles: true, cancelable: true }));
    element.checked = nextChecked;
    if (nextChecked) element.setAttribute("checked", "true");
    else element.removeAttribute("checked");
    return;
  }

  const href = element.getAttribute("href") ?? element.getAttribute("data-href");
  if (href) {
    const targetUrl = new URL(href, current.window.location.href).href;
    const html = await readUrl(targetUrl).catch((error) => {
      throw new Error(`NavigationFailed:${error instanceof Error ? error.message : String(error)}`);
    });
    await createDom(targetUrl, html, true);
    return;
  }

  element.dispatchEvent(new current.window.MouseEvent("click", { bubbles: true, cancelable: true }));
}

function typeTextFallback(selector: string, text: string): void {
  const current = requireDom();
  const element = current.window.document.querySelector(selector);
  if (!(element instanceof current.window.HTMLElement)) throw new Error("SelectorNotFound");
  element.focus();

  if (element instanceof current.window.HTMLInputElement || element instanceof current.window.HTMLTextAreaElement) {
    element.value = text;
    element.setAttribute("value", text);
  } else {
    element.textContent = text;
  }

  element.dispatchEvent(new current.window.Event("input", { bubbles: true }));
  element.dispatchEvent(new current.window.Event("change", { bubbles: true }));
}

function insertTextFallback(text: string): void {
  const current = requireDom();
  const element = current.window.document.activeElement;
  if (!(element instanceof current.window.HTMLElement)) return;

  if (element instanceof current.window.HTMLInputElement || element instanceof current.window.HTMLTextAreaElement) {
    const next = `${element.value}${text}`;
    element.value = next;
    element.setAttribute("value", next);
  } else {
    element.textContent = `${element.textContent ?? ""}${text}`;
  }

  element.dispatchEvent(new current.window.Event("input", { bubbles: true }));
  element.dispatchEvent(new current.window.Event("change", { bubbles: true }));
}

function focusFallback(selector: string): void {
  const current = requireDom();
  const element = current.window.document.querySelector(selector);
  if (!(element instanceof current.window.HTMLElement)) throw new Error("SelectorNotFound");
  element.focus();
}

async function goHistoryFallback(delta: number): Promise<StateSnapshot> {
  if (historyEntries.length === 0) return snapshotStateFallback();
  const next = Math.max(0, Math.min(historyEntries.length - 1, historyIndex + delta));
  historyIndex = next;
  const entry = historyEntries[historyIndex];
  return await createDom(entry.url, entry.html, false);
}

async function reloadFallback(): Promise<StateSnapshot> {
  if (historyIndex < 0) return snapshotStateFallback();
  const entry = historyEntries[historyIndex];
  const html = await readUrl(entry.url).catch(() => entry.html);
  historyEntries[historyIndex] = { url: entry.url, html };
  return await createDom(entry.url, html, false);
}

async function waitForSelectorFallback(selector: string, timeoutMs: number): Promise<void> {
  const started = Date.now();
  while (Date.now() - started <= timeoutMs) {
    if (requireDom().window.document.querySelector(selector)) return;
    await delay(10);
  }
  lastError = "Timeout";
  pushLifecycleEvent("selector_wait_failed", { url: logicalUrl, message: "Timeout" });
  throw new Error("Timeout");
}

function snapshotStateFallback(): StateSnapshot {
  if (!dom) {
    return {
      title: "",
      url: "about:blank",
      html: "<!DOCTYPE html><html><head><title></title></head><body></body></html>",
      readyState: "complete",
      lastError,
      historyLength: 0,
      historyIndex: 0,
      historyUrls: [],
      pendingWorkItems: 0,
      localStorage: [],
      sessionStorage: [],
    };
  }

  const { window } = dom;
  return {
    title: window.document.title,
    url: logicalUrl,
    html: serializeDocument(window.document),
    readyState: window.document.readyState,
    lastError,
    historyLength: historyEntries.length,
    historyIndex,
    historyUrls: historyEntries.map((entry) => entry.url),
    pendingWorkItems: window.document.readyState === "complete" ? 0 : 1,
    localStorage: (() => {
      try {
        return storageEntries(window.localStorage);
      } catch {
        return [];
      }
    })(),
    sessionStorage: (() => {
      try {
        return storageEntries(window.sessionStorage);
      } catch {
        return [];
      }
    })(),
  };
}

async function snapshotStatePlaywright(): Promise<StateSnapshot> {
  const p = page!;
  const state = await p.evaluate(() => {
    const entries = (storage: Storage) => {
      const out: StorageEntry[] = [];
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
      localStorage: entries(localStorage),
      sessionStorage: entries(sessionStorage),
    };
  });
  logicalUrl = String((state as any).url ?? logicalUrl);
  return {
    title: (state as any).title,
    url: logicalUrl,
    html: (state as any).html,
    readyState: (state as any).readyState,
    lastError,
    historyLength: Number((state as any).historyLength ?? historyEntries.length),
    historyIndex,
    historyUrls: historyEntries.map((entry) => entry.url),
    pendingWorkItems: (state as any).readyState === "complete" ? 0 : 1,
    localStorage: (state as any).localStorage,
    sessionStorage: (state as any).sessionStorage,
  };
}

async function snapshotState(): Promise<StateSnapshot> {
  return (await ensureMode()) === "playwright" ? snapshotStatePlaywright() : snapshotStateFallback();
}

async function setContent(url: string, html: string, pushEntryValue: boolean): Promise<StateSnapshot> {
  logicalUrl = url;
  lastError = null;
  pushLifecycleEvent("navigation_started", { url });
  if ((await ensureMode()) === "playwright") {
    const p = page!;
    if (isManagedNetworkUrl(url)) {
      registerResponse(url, {
        status: 200,
        contentType: "text/html; charset=utf-8",
        body: html,
        once: true,
      });
      await p.goto(url, { waitUntil: "load" });
    } else {
      const injectedHtml = injectHistoryShimHtml(html, url);
      registerResponse(PLAYWRIGHT_BLANK_URL, {
        status: 200,
        contentType: "text/html; charset=utf-8",
        body: "<!DOCTYPE html><html><head><title></title></head><body></body></html>",
        once: true,
      });
      await p.goto(PLAYWRIGHT_BLANK_URL, { waitUntil: "load" });
      await p.setContent(injectedHtml, { waitUntil: "load" });
    }
    const state = await snapshotStatePlaywright();
    if (pushEntryValue) pushHistory(url, state.html);
    pushLifecycleEvent("dom_content_loaded", { url: logicalUrl });
    pushLifecycleEvent("load_completed", { url: logicalUrl });
    pushLifecycleEvent("idle", { url: logicalUrl });
    return state;
  }
  const state = await createDom(url, html, pushEntryValue);
  pushLifecycleEvent("dom_content_loaded", { url: logicalUrl });
  pushLifecycleEvent("load_completed", { url: logicalUrl });
  pushLifecycleEvent("idle", { url: logicalUrl });
  return state;
}

async function querySelector(selector: string): Promise<ElementSnapshot | null> {
  if ((await ensureMode()) === "playwright") {
    return page!.evaluate((sel) => {
      const node = document.querySelector(sel);
      if (!(node instanceof Element)) return null;
      return {
        tagName: node.tagName.toLowerCase(),
        id: node.id || null,
        className: node.className || null,
        textContent: node.textContent ?? "",
        innerHTML: node.innerHTML,
        attributes: Array.from(node.attributes).map((attr) => ({ name: attr.name, value: attr.value })),
      };
    }, selector);
  }
  return querySelectorFallback(selector);
}

async function querySelectorAll(selector: string): Promise<ElementSnapshot[]> {
  if ((await ensureMode()) === "playwright") {
    return page!.evaluate((sel) => Array.from(document.querySelectorAll(sel)).map((node) => ({
      tagName: node.tagName.toLowerCase(),
      id: node.id || null,
      className: node.className || null,
      textContent: node.textContent ?? "",
      innerHTML: node.innerHTML,
      attributes: Array.from(node.attributes).map((attr) => ({ name: attr.name, value: attr.value })),
    })), selector);
  }
  return querySelectorAllFallback(selector);
}

async function activeElement(): Promise<ElementSnapshot | null> {
  if ((await ensureMode()) === "playwright") {
    return page!.evaluate(() => {
      const node = document.activeElement;
      if (!(node instanceof Element)) return null;
      return {
        tagName: node.tagName.toLowerCase(),
        id: node.id || null,
        className: node.className || null,
        textContent: node.textContent ?? "",
        innerHTML: node.innerHTML,
        attributes: Array.from(node.attributes).map((attr) => ({ name: attr.name, value: attr.value })),
      };
    });
  }
  return activeElementFallback();
}

async function evalExpression(expression: string): Promise<any> {
  expression = expression.trim();
  if ((await ensureMode()) === "playwright") {
    if (expression === "location.href") {
      const href = await page!.evaluate(() => typeof window.__brozigGetLogicalUrl === "function" ? window.__brozigGetLogicalUrl() : location.href);
      logicalUrl = String(href);
      return logicalUrl;
    }
    if (expression === "history.length") return await page!.evaluate(() => typeof window.__brozigGetHistoryLength === "function" ? window.__brozigGetHistoryLength() : history.length);
    return page!.evaluate(expression);
  }
  const current = requireDom().window as any;
  if (expression === "location.href") return typeof current.__brozigGetLogicalUrl === "function" ? current.__brozigGetLogicalUrl() : logicalUrl;
  if (expression === "history.length") return typeof current.__brozigGetHistoryLength === "function" ? current.__brozigGetHistoryLength() : historyEntries.length;
  return requireDom().window.eval(expression);
}

async function execScript(script: string): Promise<void> {
  if ((await ensureMode()) === "playwright") {
    await page!.evaluate(String(script));
    return;
  }
  requireDom().window.eval(script);
}

async function dumpHtml(): Promise<string> {
  const state = await snapshotState();
  return state.html;
}

async function clickSelector(selector: string): Promise<void> {
  if ((await ensureMode()) === "playwright") {
    await page!.locator(selector).click();
    return;
  }
  await clickFallback(selector);
}

async function focusSelector(selector: string): Promise<void> {
  if ((await ensureMode()) === "playwright") {
    await page!.locator(selector).focus();
    return;
  }
  focusFallback(selector);
}

async function typeText(selector: string, text: string): Promise<void> {
  if ((await ensureMode()) === "playwright") {
    await page!.locator(selector).fill(text);
    return;
  }
  typeTextFallback(selector, text);
}

async function insertText(text: string): Promise<void> {
  if ((await ensureMode()) === "playwright") {
    await page!.keyboard.insertText(text);
    return;
  }
  insertTextFallback(text);
}

async function waitForSelector(selector: string, timeoutMs: number): Promise<void> {
  if ((await ensureMode()) === "playwright") {
    try {
      await page!.waitForSelector(selector, { timeout: timeoutMs });
    } catch (error) {
      lastError = error instanceof Error ? error.message : String(error);
      pushLifecycleEvent("selector_wait_failed", { url: logicalUrl, message: lastError ?? undefined });
      throw error;
    }
    return;
  }
  await waitForSelectorFallback(selector, timeoutMs);
}

async function getRect(selector: string): Promise<{ x: number; y: number; width: number; height: number }> {
  if ((await ensureMode()) === "playwright") {
    return page!.locator(selector).evaluate((node) => {
      if (!(node instanceof Element)) throw new Error("SelectorNotFound");
      const r = node.getBoundingClientRect();
      return { x: Math.round(r.x), y: Math.round(r.y), width: Math.round(r.width), height: Math.round(r.height) };
    });
  }
  return syntheticRect(selector);
}

async function back(): Promise<StateSnapshot> {
  if (historyIndex > 0) {
    historyIndex -= 1;
    const entry = historyEntries[historyIndex];
    return setContent(entry.url, entry.html, false);
  }
  return snapshotState();
}

async function forward(): Promise<StateSnapshot> {
  if (historyIndex + 1 < historyEntries.length) {
    historyIndex += 1;
    const entry = historyEntries[historyIndex];
    return setContent(entry.url, entry.html, false);
  }
  return snapshotState();
}

async function reload(): Promise<StateSnapshot> {
  if (historyIndex >= 0) {
    const entry = historyEntries[historyIndex];
    const html = await readUrl(entry.url).catch(() => entry.html);
    historyEntries[historyIndex] = { url: entry.url, html };
    return setContent(entry.url, html, false);
  }
  return snapshotState();
}

function cdpResponse(input: any, result: Record<string, unknown>): any {
  const response: any = { id: input.id ?? null, result };
  if (input.sessionId) {
    response.sessionId = input.sessionId;
  }
  return response;
}

function cdpEvent(method: string, params: Record<string, unknown>, sessionId?: string): any {
  const event: any = { method, params };
  if (sessionId) {
    event.sessionId = sessionId;
  }
  return event;
}

async function pageTargetInfo() {
  const currentState = await snapshotState();
  return {
    targetId: PAGE_TARGET_ID,
    type: "page",
    title: currentState.title,
    url: logicalUrl,
    attached: true,
    canAccessOpener: false,
    browserContextId: "default",
  };
}

async function sessionReadyEvents() {
  return [
    cdpEvent("Target.attachedToTarget", {
      sessionId: PAGE_SESSION_ID,
      targetInfo: await pageTargetInfo(),
      waitingForDebugger: false,
    }),
    cdpEvent("Page.frameNavigated", {
      frame: {
        id: "frame-1",
        loaderId: "loader-1",
        url: logicalUrl,
        securityOrigin: "null",
        mimeType: "text/html",
      },
    }, PAGE_SESSION_ID),
    cdpEvent("Page.domContentEventFired", {
      timestamp: Date.now() / 1000,
    }, PAGE_SESSION_ID),
    cdpEvent("Page.loadEventFired", {
      timestamp: Date.now() / 1000,
    }, PAGE_SESSION_ID),
  ];
}

async function handleCdpMessage(input: any, emitEvent?: (event: any) => void): Promise<any> {
  if (traceCdp) {
    console.error(`[brozig playwright cdp] ${input.method}`);
  }
  const method = input.method;
  const params = input.params ?? {};
  const currentState = await snapshotState();
  const targetInfo = await pageTargetInfo();

  if (method === "Browser.getVersion") {
    return cdpResponse(input, {
      product: mode === "playwright" ? "brozig-playwright/0.2" : "brozig-playwright-fallback/0.2",
      protocolVersion: "brozig-cdp/1",
      fallbackReason: startupError,
    });
  }
  if (method === "Browser.close" || method === "Target.setDiscoverTargets" ||
      method === "Page.enable" || method === "DOM.enable" || method === "Runtime.enable" ||
      method === "Network.enable" || method === "Network.disable" || method === "Log.enable" ||
      method === "Runtime.runIfWaitingForDebugger" || method === "Browser.setDownloadBehavior" ||
      method === "Browser.grantPermissions") {
    return cdpResponse(input, {});
  }
  if (method === "Target.setAutoAttach") {
    if (emitEvent) {
      for (const event of await sessionReadyEvents()) {
        emitEvent(event);
      }
    }
    return cdpResponse(input, {});
  }
  if (method === "Target.getTargets") {
    return cdpResponse(input, { targetInfos: [targetInfo] });
  }
  if (method === "Target.getTargetInfo") {
    return cdpResponse(input, { targetInfo });
  }
  if (method === "Target.createBrowserContext") {
    return cdpResponse(input, { browserContextId: "default" });
  }
  if (method === "Target.attachToTarget") {
    return cdpResponse(input, { sessionId: PAGE_SESSION_ID });
  }
  if (method === "Target.attachToBrowserTarget") {
    return cdpResponse(input, { sessionId: BROWSER_SESSION_ID });
  }
  if (method === "Target.detachFromTarget") {
    if (emitEvent && params.sessionId) {
      emitEvent(cdpEvent("Target.detachedFromTarget", {
        sessionId: String(params.sessionId),
        targetId: PAGE_TARGET_ID,
      }));
    }
    return cdpResponse(input, {});
  }
  if (method === "Target.closeTarget") {
    return cdpResponse(input, { success: true });
  }
  if (method === "Page.getFrameTree") {
    return cdpResponse(input, {
      frameTree: {
        frame: {
          id: "frame-1",
          loaderId: "loader-1",
          url: logicalUrl,
          domainAndRegistry: "",
          securityOrigin: "null",
          mimeType: "text/html",
        },
      },
    });
  }
  if (method === "Page.getNavigationHistory") {
    return cdpResponse(input, {
      currentIndex: Math.max(0, historyIndex),
      entries: historyEntries.map((entry, index) => ({
        id: index + 1,
        url: entry.url,
        title: index === historyIndex ? currentState.title : "",
      })),
    });
  }
  if (method === "Page.navigate") {
    const html = await readUrl(params.url).catch((error) => {
      throw new Error(`NavigationFailed:${error instanceof Error ? error.message : String(error)}`);
    });
    const state = await setContent(params.url, html, true);
    if (emitEvent) {
      for (const event of await sessionReadyEvents()) {
        emitEvent(event);
      }
    }
    return cdpResponse(input, { url: state.url, frameId: "frame-1", loaderId: "loader-1" });
  }
  if (method === "Runtime.evaluate") {
    return cdpResponse(input, { result: cdpRemoteObject(await evalExpression(String(params.expression ?? ""))) });
  }
  if (method === "DOM.getDocument") {
    return cdpResponse(input, { root: await cdpDocumentRoot() });
  }
  if (method === "DOM.querySelector") {
    const element = await querySelector(params.selector);
    if (!element) throw new Error("SelectorNotFound");
    return cdpResponse(input, element);
  }
  if (method === "DOM.getOuterHTML") {
    if (params.selector) {
      const element = await querySelector(params.selector);
      if (!element) throw new Error("SelectorNotFound");
      return cdpResponse(input, { outerHTML: `<${element.tagName}>${element.innerHTML}</${element.tagName}>` });
    }
    return cdpResponse(input, { outerHTML: await dumpHtml() });
  }
  if (method === "Input.click") {
    await clickSelector(params.selector);
    return cdpResponse(input, { ok: true });
  }
  if (method === "Input.insertText") {
    if (params.selector) await typeText(params.selector, params.text);
    else await insertText(params.text);
    return cdpResponse(input, { ok: true });
  }
  if (method === "Storage.getItem") {
    const state = await snapshotState();
    const entries = params.scope === "session" ? state.sessionStorage : state.localStorage;
    return cdpResponse(input, { value: entries.find((entry) => entry.key === params.key)?.value ?? "" });
  }

  throw new Error(`UnknownMethod:${method}`);
}

function startCdpServer(host: string, port: number): { wsUrl: string } {
  if (cdpServer) return { wsUrl: `ws://${host}:${port}` };

  const discovery = () => JSON.stringify({
    Browser: "brozig-playwright/0.2",
    "Protocol-Version": "1.3",
    protocolVersion: "brozig-cdp/1",
    product: "brozig-playwright/0.2",
    webSocketDebuggerUrl: `ws://${host}:${port}`,
    fallbackReason: startupError,
  });
  const targetList = async () => JSON.stringify([{
    id: "page-1",
    type: "page",
    title: (await snapshotState()).title,
    url: logicalUrl,
    webSocketDebuggerUrl: `ws://${host}:${port}`,
  }]);

  cdpServer = Bun.serve({
    hostname: host,
    port,
    async fetch(req, server) {
      const url = new URL(req.url);
      if (url.pathname === "/json/version") {
        return new Response(discovery(), {
          headers: { "content-type": "application/json" },
        });
      }
      if (url.pathname === "/json" || url.pathname === "/json/list") {
        return new Response(await targetList(), {
          headers: { "content-type": "application/json" },
        });
      }
      if (server.upgrade(req)) return;
      return new Response(discovery(), {
        headers: { "content-type": "application/json" },
      });
    },
    websocket: {
      async message(ws, message) {
        let input: any = null;
        try {
          input = JSON.parse(String(message));
          const response = await handleCdpMessage(input, (event) => {
            ws.send(JSON.stringify(event));
          });
          ws.send(JSON.stringify(response));
        } catch (error) {
          const payload: any = {
            id: input?.id ?? null,
            error: {
              message: error instanceof Error ? error.message : String(error),
            },
          };
          if (input?.sessionId) {
            payload.sessionId = input.sessionId;
          }
          ws.send(JSON.stringify(payload));
        }
      },
    },
  });

  return { wsUrl: `ws://${host}:${port}` };
}

async function handleCommand(input: any): Promise<any> {
  try {
    switch (input.command) {
    case "init":
    case "setContent":
      return { ok: true, state: await setContent(input.url, input.html, true) };
    case "snapshot":
      return { ok: true, state: await snapshotState(), meta: { mode, startupError } };
    case "eval":
      return { ok: true, result: convertEvalResult(await evalExpression(String(input.expression ?? ""))), state: await snapshotState(), meta: { mode, startupError } };
    case "exec":
      await execScript(String(input.script ?? ""));
      return { ok: true, state: await snapshotState(), meta: { mode, startupError } };
    case "dumpHtml":
      return { ok: true, html: await dumpHtml(), state: await snapshotState(), meta: { mode, startupError } };
    case "querySelector":
      return { ok: true, element: await querySelector(input.selector), state: await snapshotState(), meta: { mode, startupError } };
    case "querySelectorAll":
      return { ok: true, elements: await querySelectorAll(input.selector), state: await snapshotState(), meta: { mode, startupError } };
    case "activeElement":
      return { ok: true, element: await activeElement(), state: await snapshotState(), meta: { mode, startupError } };
    case "click":
      await clickSelector(input.selector);
      return { ok: true, state: await snapshotState(), meta: { mode, startupError } };
    case "focus":
      await focusSelector(input.selector);
      return { ok: true, state: await snapshotState(), meta: { mode, startupError } };
    case "typeText":
      await typeText(input.selector, input.text);
      return { ok: true, state: await snapshotState(), meta: { mode, startupError } };
    case "insertText":
      await insertText(input.text);
      return { ok: true, state: await snapshotState(), meta: { mode, startupError } };
    case "waitForSelector":
      await waitForSelector(input.selector, input.timeoutMs);
      return { ok: true, state: await snapshotState(), meta: { mode, startupError } };
    case "drainLifecycleEvents":
      return { ok: true, events: drainLifecycleEvents(), meta: { mode, startupError } };
    case "getRect":
      return { ok: true, rect: await getRect(input.selector), state: await snapshotState(), meta: { mode, startupError } };
    case "back":
      return { ok: true, state: await back(), meta: { mode, startupError } };
    case "forward":
      return { ok: true, state: await forward(), meta: { mode, startupError } };
    case "reload":
      return { ok: true, state: await reload(), meta: { mode, startupError } };
    case "startCdpServer":
      return { ok: true, cdp: startCdpServer(input.host, input.port), meta: { mode, startupError } };
    default:
      throw new Error(`UnknownCommand:${input.command}`);
    }
  } catch (error) {
    lastError = error instanceof Error ? error.message : String(error);
    if (String(lastError).startsWith("NavigationFailed")) {
      pushLifecycleEvent("navigation_failed", { url: logicalUrl, message: lastError ?? undefined });
    }
    throw error;
  }
}

async function main(): Promise<void> {
  const rl = createInterface({ input: process.stdin, crlfDelay: Infinity });
  for await (const line of rl) {
    if (!line.trim()) continue;
    try {
      const input = JSON.parse(line);
      const response = await handleCommand(input);
      process.stdout.write(`${JSON.stringify(response)}\n`);
    } catch (error) {
      process.stdout.write(`${JSON.stringify({ ok: false, error: error instanceof Error ? error.message : String(error), meta: { mode, startupError } })}\n`);
    }
  }
}

main().catch((error) => {
  console.error(error);
  process.exit(1);
});

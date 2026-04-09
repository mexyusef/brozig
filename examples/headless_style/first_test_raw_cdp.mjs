const baseUrl = process.argv[2] ?? 'http://127.0.0.1:9222';
const targetUrl = process.argv[3] ?? 'https://en.wikipedia.org/wiki/Browser_automation';

const versionResp = await fetch(`${baseUrl}/json/version`);
const version = await versionResp.json();
const wsUrl = version.webSocketDebuggerUrl ?? baseUrl.replace(/^http/, 'ws');

const ws = new WebSocket(wsUrl);
await new Promise((resolve, reject) => {
  ws.addEventListener('open', resolve, { once: true });
  ws.addEventListener('error', reject, { once: true });
});

let id = 0;
function request(method, params = {}) {
  const current = ++id;
  return new Promise((resolve, reject) => {
    const onMessage = (event) => {
      const message = JSON.parse(String(event.data));
      if (message.id !== current) return;
      ws.removeEventListener('message', onMessage);
      if (message.error) reject(new Error(String(message.error)));
      else resolve(message.result);
    };
    ws.addEventListener('message', onMessage);
    ws.send(JSON.stringify({ id: current, method, params }));
  });
}

await request('Page.navigate', { url: targetUrl });
const title = await request('Runtime.evaluate', { expression: 'document.title' });
const links = await request('Runtime.evaluate', {
  expression: `JSON.stringify(
    Array.from(document.querySelectorAll('a[href]'))
      .map((anchor) => ({
        text: (anchor.textContent || '').trim(),
        href: anchor.href
      }))
      .filter((item) => item.text && item.href)
      .slice(0, 12)
  )`,
});

console.log(JSON.stringify({
  baseUrl,
  targetUrl,
  title,
  links: JSON.parse(links.value ?? '[]'),
}, null, 2));

ws.close();

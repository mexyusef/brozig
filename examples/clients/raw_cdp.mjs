const baseUrl = process.argv[2] ?? 'http://127.0.0.1:9222';

const versionResp = await fetch(`${baseUrl}/json/version`);
const version = await versionResp.json();
console.log(JSON.stringify({ step: 'version', version }, null, 2));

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

const browserVersion = await request('Browser.getVersion');
console.log(JSON.stringify({ step: 'Browser.getVersion', browserVersion }, null, 2));

const evalResult = await request('Runtime.evaluate', { expression: 'document.title' });
console.log(JSON.stringify({ step: 'Runtime.evaluate', evalResult }, null, 2));

ws.close();

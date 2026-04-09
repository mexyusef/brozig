import { chromium } from 'playwright';

const endpoint = process.argv[2] ?? 'http://127.0.0.1:9222';

const browser = await chromium.connectOverCDP(endpoint);
const contexts = browser.contexts();

console.log(JSON.stringify({
  endpoint,
  connected: true,
  contextCount: contexts.length,
}, null, 2));

await browser.close();

import puppeteer from 'puppeteer-core';

const browserURL = process.argv[2] ?? 'http://127.0.0.1:9222';

const browser = await puppeteer.connect({ browserURL });

console.log(JSON.stringify({
  browserURL,
  connected: true,
}, null, 2));

await browser.disconnect();

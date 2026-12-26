// Screenshot a page at a phone or desktop viewport through the Chrome DevTools protocol.
// Headless Chrome's --window-size cannot go below ~500 px on macOS; device emulation can.
//
// usage: node scripts/shot.mjs <url> <out.png> [width=390] [height=844]
// env:   SCHEME=light|dark   emulate prefers-color-scheme
//        COOKIE=<value>      send the karaoke_pass session cookie
//        KEY=<value>         value of KARAOKE_KEY, sets the cookie for you
//        CHROME=<path>       Chrome binary (default: the macOS app)
import { spawn } from 'node:child_process';
import { writeFileSync } from 'node:fs';

const [url, out, w = '390', h = '844'] = process.argv.slice(2);
if (!url || !out) throw new Error('usage: node scripts/shot.mjs <url> <out.png> [width] [height]');
const bin = process.env.CHROME ?? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const port = 9300 + Math.floor(Math.random() * 500);
const chrome = spawn(bin, ['--headless=new', `--remote-debugging-port=${port}`, `--user-data-dir=/tmp/karaoke-chrome-${port}`, 'about:blank'], { stdio: 'ignore' });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

try {
	let target;
	for (let i = 0; i < 50 && !target; i++) {
		await sleep(200);
		target = await fetch(`http://127.0.0.1:${port}/json`).then((r) => r.json()).then((t) => t.find((x) => x.type === 'page')).catch(() => null);
	}
	const ws = new WebSocket(target.webSocketDebuggerUrl);
	await new Promise((r) => (ws.onopen = r));
	let id = 0;
	const pending = new Map();
	ws.onmessage = (m) => { const d = JSON.parse(m.data); pending.get(d.id)?.(d.result); };
	const send = (method, params = {}) => new Promise((r) => { pending.set(++id, r); ws.send(JSON.stringify({ id, method, params })); });

	await send('Emulation.setDeviceMetricsOverride', { width: +w, height: +h, deviceScaleFactor: 2, mobile: +w < 700 });
	if (+w < 700) await send('Emulation.setUserAgentOverride', { userAgent: 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148 Safari/604.1' });
	if (process.env.SCHEME) await send('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: process.env.SCHEME }] });
	if (process.env.COOKIE) await send('Network.setCookie', { name: 'karaoke_pass', value: process.env.COOKIE, url: new URL('/', url).href, path: '/' });
	await send('Page.enable');
	await send('Page.navigate', { url });
	await sleep(1800);
	const { result } = await send('Runtime.evaluate', { expression: 'JSON.stringify({ scrollWidth: document.documentElement.scrollWidth, clientWidth: document.documentElement.clientWidth, height: document.documentElement.scrollHeight })' });
	const size = JSON.parse(result.value);
	// scrollWidth > clientWidth means the page scrolls sideways: a layout bug.
	console.log(JSON.stringify(size));
	const { data } = await send('Page.captureScreenshot', { format: 'png', captureBeyondViewport: true, clip: { x: 0, y: 0, width: +w, height: size.height, scale: 1 } });
	writeFileSync(out, Buffer.from(data, 'base64'));
	ws.close();
} finally {
	chrome.kill();
}

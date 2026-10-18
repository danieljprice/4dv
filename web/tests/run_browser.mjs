// Run the in-browser tests (and optionally screenshot the player) in headless Chrome.
//   node web/tests/run_browser.mjs [PAGE]          PAGE defaults to browser.html
//   node web/tests/run_browser.mjs --screenshot out.png URL
// Expects the dev server (web/serve.py) on port 8765.
import { spawn } from 'node:child_process';
import { mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const CHROME = process.env.CHROME ?? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const BASE = 'http://localhost:8765';
const args = process.argv.slice(2);
const shotIndex = args.indexOf('--screenshot');

const chrome = spawn(CHROME, ['--headless=new', '--remote-debugging-port=9333', '--window-size=1280,800',
  '--autoplay-policy=no-user-gesture-required',
  `--user-data-dir=${mkdtempSync(join(tmpdir(), 'fourdv-chrome-'))}`, 'about:blank'], { stdio: 'ignore' });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const pageLog = [];   // console messages and uncaught exceptions from the page

/** Minimal Chrome DevTools Protocol client for one page. */
async function connect() {
  for (let i = 0; i < 50; i++) {
    try {
      const pages = await (await fetch('http://localhost:9333/json')).json();
      const page = pages.find((p) => p.type === 'page');
      if (page) {
        const ws = new WebSocket(page.webSocketDebuggerUrl);
        await new Promise((r) => ws.addEventListener('open', r, { once: true }));
        let id = 0;
        const waiting = new Map();
        ws.addEventListener('message', (m) => {
          const msg = JSON.parse(m.data);
          if (msg.method === 'Runtime.consoleAPICalled') {
            pageLog.push(`console.${msg.params.type}: ${msg.params.args.map((a) => a.value ?? a.description).join(' ')}`);
          } else if (msg.method === 'Runtime.exceptionThrown') {
            const d = msg.params.exceptionDetails;
            pageLog.push(`exception: ${d.exception?.description ?? d.text} (${d.url}:${d.lineNumber})`);
          }
          waiting.get(msg.id)?.(msg);
          waiting.delete(msg.id);
        });
        return (method, params = {}) => new Promise((resolve) => {
          waiting.set(++id, resolve);
          ws.send(JSON.stringify({ id, method, params }));
        });
      }
    } catch { /* Chrome still starting */ }
    await sleep(200);
  }
  throw new Error('could not connect to Chrome');
}

/** Evaluate an expression in the page, polling until it is not undefined. */
async function waitFor(send, expr, timeoutMs = 60000) {
  for (const end = Date.now() + timeoutMs; Date.now() < end; await sleep(250)) {
    const r = await send('Runtime.evaluate', { expression: expr, returnByValue: true, awaitPromise: true });
    if (r.result?.result?.value !== undefined) return r.result.result.value;
  }
  throw new Error(`timed out waiting for ${expr}`);
}

let failed = false;
let send = null;
try {
  send = await connect();
  await send('Runtime.enable');
  if (shotIndex >= 0) {
    const [out, url] = args.slice(shotIndex + 1);
    await send('Page.navigate', { url });
    await waitFor(send, 'window.fourdvReady?.then(() => !document.getElementById("player").hidden || undefined)');
    await sleep(Number(process.env.SHOT_DELAY ?? 500));
    const shot = await send('Page.captureScreenshot', { format: 'png' });
    writeFileSync(out, Buffer.from(shot.result.data, 'base64'));
    console.log(`screenshot written to ${out}`);
  } else {
    const page = args[0] ?? 'browser.html';   // e.g. 'bench.html?src=/examples/x.4dv'
    await send('Page.navigate', { url: `${BASE}/web/tests/${page}` });
    const results = await waitFor(send, 'window.testResults');
    for (const r of results) {
      console.log(`${r.ok ? 'PASS' : 'FAIL'} ${r.name}${r.ok ? '' : ' ' + JSON.stringify(r.detail)}`);
    }
    failed = results.some((r) => !r.ok);
    console.log(`${results.filter((r) => r.ok).length}/${results.length} passed`);
  }
} catch (e) {
  console.error(e.message);
  if (send) {
    const r = await send('Runtime.evaluate', { returnByValue: true,
      expression: '[window.testProgress, location.href, document.readyState]' });
    console.error(`stalled at: ${JSON.stringify(r.result?.result?.value)}`);
  }
  if (pageLog.length) console.error('page log:\n  ' + pageLog.join('\n  '));
  failed = true;
} finally {
  chrome.kill();
}
process.exit(failed ? 1 : 0);

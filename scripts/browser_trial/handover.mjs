// Checks with the unchanged extension that Sabai can read only the tab it was handed, and loses it on another site.
// CHROME=<test browser> node handover.mjs <work folder>
import { spawn } from 'node:child_process';
import { createServer } from 'node:http';
import { mkdirSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const ext = resolve(dirname(fileURLToPath(import.meta.url)), '../../chrome-extension'), profile = join(resolve(process.argv[2]), 'handover-' + process.pid);
mkdirSync(profile, { recursive: true });
const server = createServer((q, r) => r.writeHead(200, { 'content-type': 'text/html' }).end('<h1>Hello</h1><a href="/b">Next</a>'));
await new Promise(r => server.listen(0, '127.0.0.1', r));
const port = server.address().port, one = `http://127.0.0.1:${port}/`, two = `http://localhost:${port}/`;
const chrome = spawn(process.env.CHROME, ['--remote-debugging-pipe', '--enable-unsafe-extension-debugging', `--user-data-dir=${profile}`, '--no-first-run', 'about:blank'], { stdio: ['ignore', 'ignore', 'ignore', 'pipe', 'pipe'] });
let n = 0, rest = ''; const waiting = {};
chrome.stdio[4].on('data', d => { const parts = (rest + d).split('\0'); rest = parts.pop(); for (const p of parts) { const m = JSON.parse(p); waiting[m.id]?.(m); } });
const send = (method, params = {}, sessionId) => new Promise((ok, no) => { waiting[++n] = m => m.error ? no(new Error(method + ': ' + m.error.message)) : ok(m.result); chrome.stdio[3].write(JSON.stringify({ id: n, method, params, sessionId }) + '\0'); });
const pause = ms => new Promise(r => setTimeout(r, ms));
try {
  const { id } = await send('Extensions.loadUnpacked', { path: ext });
  const { targetId } = await send('Target.createTarget', { url: one }), { targetId: otherId } = await send('Target.createTarget', { url: one + 'other' });
  await send('Target.activateTarget', { targetId }); await pause(1500);
  const filter = [{ type: 'tab' }, { type: 'page' }, { type: 'service_worker' }, { type: 'other' }];
  const targets = async () => (await send('Target.getTargets', { filter })).targetInfos;
  const tabs = (await targets()).filter(t => t.type === 'tab');
  const tab = tabs.find(t => t.url === one);
  const evaluate = async (session, expression) => { const r = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true }, session); return r.result.value ?? r.exceptionDetails?.exception?.description; };
  await send('Extensions.triggerAction', { id, targetId: tab.targetId }); await pause(2000);
  const panel = (await targets()).find(t => t.url.includes('panel.html'));
  console.log('panel opened for the tab:', !!panel);
  const { sessionId } = await send('Target.attachToTarget', { targetId: panel.targetId, flatten: true });
  const read = who => `(async () => { const mine = +new URLSearchParams(location.search).get('tab'); const all = (await chrome.tabs.query({})).map(t => t.id);
    const ids = ${who} ? [mine] : all.filter(i => i !== mine); const out = []; for (const tabId of ids) try { out.push((await chrome.scripting.executeScript({ target: { tabId }, func: () => document.querySelector('h1')?.innerText }))[0].result || 'empty'); } catch (e) { out.push('REFUSED: ' + e.message.slice(0, 70)); } return out.join(' / '); })()`;
  console.log('handed-over tab:', await evaluate(sessionId, read(true)));
  console.log('other tabs:     ', await evaluate(sessionId, read(false)));
  const { sessionId: pageSession } = await send('Target.attachToTarget', { targetId, flatten: true });
  await send('Page.navigate', { url: one + 'b' }, pageSession); await pause(1200);
  console.log('same site, next page:', await evaluate(sessionId, read(true)));
  await send('Page.navigate', { url: two }, pageSession); await pause(1200);
  console.log('after another site:', await evaluate(sessionId, read(true)));
} catch (e) { console.log('FAILED', e.message); }
chrome.kill(); server.close();

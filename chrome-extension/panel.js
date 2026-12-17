import { look, act } from './page.js';

const tabId = +new URLSearchParams(location.search).get('tab');
const $ = id => document.getElementById(id);
const pause = ms => new Promise(r => setTimeout(r, ms));
let running = false, port, answer;

const log = text => { const li = document.createElement('li'); li.textContent = text; $('log').append(li); li.scrollIntoView(); };
const run = async (func, ...args) => (await chrome.scripting.executeScript({ target: { tabId }, func, args }))[0]?.result;

/** The page once it stands still, or undefined when the tab went to another site. */
async function page() {
  let last;
  for (let i = 0; i < 30 && running; i++) {
    await pause(250);
    let now;
    try { if ((await chrome.tabs.get(tabId)).status !== 'complete') continue; now = await run(look); } catch { if (i > 8) return; continue; }
    if (last && JSON.stringify(now) === JSON.stringify(last)) return now;
    last = now;
  }
  return running ? last : undefined;
}

const think = message => new Promise((resolve, reject) => {
  port.onMessage.addListener(function once(reply) { port.onMessage.removeListener(once); resolve(reply); });
  answer = reject;
  port.postMessage(message);
});

const approve = (question, filled) => new Promise(resolve => {
  $('question').textContent = question;
  $('filled').replaceChildren(...filled.map(t => Object.assign(document.createElement('li'), { textContent: t })));
  $('ask').hidden = false; $('no').focus();
  const done = yes => { $('ask').hidden = true; resolve(yes); };
  $('yes').onclick = () => done(true); $('no').onclick = () => done(false); answer = () => done(false);
});

async function work(task) {
  const done = [], seen = {}; let submitted = false;
  for (let step = 0; step < 20 && running; step++) {
    const now = await page();
    if (!running) return 'Stopped.';
    if (!now) return 'I can\'t see this tab right now. I let go when it moves to another site. Click the Sabai button in the toolbar to hand it over again.';
    const reply = await think({ task, page: now, done, submitted });
    if (!running) return 'Stopped.';
    if (reply.act === 'stop') return reply.say;
    if (reply.act === 'finish') return `${reply.say}${now.heading ? ` The page says: "${now.heading}"` : ''}`;
    const item = now.items.find(i => i.index === reply.index), key = now.url + reply.index + reply.text;
    if ((seen[key] = (seen[key] || 0) + 1) > 2) return "I'm walking in circles here, so I stopped. Could you take the next step?";
    if (reply.approve) {
      if (!await approve(reply.say, reply.filled || [])) return 'Stopped. I did not press it.';
      if (JSON.stringify(await page()) !== JSON.stringify(now)) { log('The page changed while I waited, so I am looking again.'); continue; }
    }
    if (!await run(act, now.url, item, reply.text || '')) { log('That one did not move. Looking again.'); continue; }
    log(reply.did); done.push(reply.did); submitted = !!reply.approve;
  }
  return running ? 'That took more steps than I expected, so I stopped.' : 'Stopped.';
}

$('go').onclick = async () => {
  const task = $('task').value.trim();
  if (!task || running) return;
  running = true; $('go').hidden = true; $('stop').hidden = false; $('log').replaceChildren();
  port = chrome.runtime.connectNative('com.sabainow.browser');
  port.onDisconnect.addListener(() => { void chrome.runtime.lastError; answer?.(new Error('Sabai on this Mac did not answer. Is it installed?')); });
  try { log(await work(task)); } catch (e) { log(e.message); }
  running = false; port.disconnect(); $('go').hidden = false; $('stop').hidden = true; document.body.dataset.finished = '1';
};
$('stop').onclick = () => { running = false; answer?.(new Error('Stopped.')); };

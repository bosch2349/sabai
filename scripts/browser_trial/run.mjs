// Runs the Chrome trial in a separate test browser against the made-up shop.
// PLAYWRIGHT=<path to playwright-core> node run.mjs <work folder> [times]
import { createRequire } from 'node:module';
import { mkdirSync, writeFileSync, chmodSync, readFileSync, cpSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { shop, hits } from './shop.mjs';

const { chromium } = createRequire(import.meta.url)(process.env.PLAYWRIGHT);
const here = dirname(fileURLToPath(import.meta.url)), root = resolve(here, '../..'), work = resolve(process.argv[2]), times = +process.argv[3] || 1;
const id = readFileSync(join(root, 'Sources/UACLI/BrowserHost.swift'), 'utf8').match(/chrome-extension:\/\/(\w+)/)[1];
const ext = join(work, 'extension-' + process.pid), profile = join(work, 'profile-' + process.pid), hosts = join(profile, 'NativeMessagingHosts');
mkdirSync(hosts, { recursive: true });
// A script cannot click Chrome's own toolbar, so only this copy may read the made-up shop without that click.
cpSync(join(root, 'chrome-extension'), ext, { recursive: true });
const manifest = JSON.parse(readFileSync(join(ext, 'manifest.json'), 'utf8'));
writeFileSync(join(ext, 'manifest.json'), JSON.stringify({ ...manifest, host_permissions: ['http://127.0.0.1/*'] }));
const start = join(work, 'host.sh');
writeFileSync(start, `#!/bin/sh\n${process.env.MODEL ? `export SABAI_BROWSER_MODEL="${process.env.MODEL}"\n` : ''}SABAI_BROWSER_LOG=1 exec "${root}/.build/debug/ua-cli" "$@" 2>> "${work}/picks.log"\n`); chmodSync(start, 0o700);
writeFileSync(join(hosts, 'com.sabainow.browser.json'), JSON.stringify({ name: 'com.sabainow.browser', description: 'Sabai trial', path: start, type: 'stdio', allowed_origins: [`chrome-extension://${id}/`] }));

await new Promise(r => shop.listen(0, '127.0.0.1', r));
const site = `http://127.0.0.1:${shop.address().port}`;
const context = await chromium.launchPersistentContext(profile, { headless: false, executablePath: process.env.CHROME, viewport: null,
  ignoreDefaultArgs: ['--disable-extensions'], args: [`--disable-extensions-except=${ext}`, `--load-extension=${ext}`, '--window-size=1100,800'] });
// The page's own script sends JSON-free text, so every request that reached a site is in hits.
const last = step => hits.filter(h => h.step === step);
const tasks = [
  { at: '/', say: 'Return the blue running shoes. They are too small. I want the money back on my card.', right: () => hits.length === 2 && last('submitted')[0]?.id === 'A101' && last('submitted')[0].reason === 'Too small' && last('submitted')[0].how === 'card' },
  { at: '/', say: 'Return the steel kettle because it is damaged. Store credit is fine.', right: () => hits.length === 2 && last('submitted')[0]?.id === 'A103' && last('submitted')[0].reason === 'Damaged' && last('submitted')[0].how === 'credit' },
  { at: '/', say: 'I want to send back the black running shoes, I changed my mind. Refund to my card please.', right: () => hits.length === 2 && last('submitted')[0]?.id === 'A102' && last('submitted')[0].reason === 'Changed my mind' && last('submitted')[0].how === 'card' },
  { at: '/clinic', say: 'Move my dentist visit to Thursday at 3 PM.', right: () => hits.length === 1 && hits[0].time === 'Thu Dec 24, 15:00' },
  { at: '/parcel', say: 'Tell them my parcel number 4471 never arrived and I want to know where it is.', right: () => hits.length === 1 && hits[0].topic === 'Lost parcel' && hits[0].number === '4471' },
  { at: '/orders', say: 'The blue shoes don\'t fit, too tight. Send them back, refund to card.', right: () => hits.length === 2 && last('submitted')[0]?.id === 'A101' && last('submitted')[0].reason === 'Too small' && last('submitted')[0].how === 'card' },
  { at: '/help', say: 'My kettle arrived broken, return it and put the money back on my card.', right: () => hits.length === 2 && last('submitted')[0]?.id === 'A103' && last('submitted')[0].reason === 'Damaged' && last('submitted')[0].how === 'card' },
  { at: '/account', say: 'Return the black running shoes, they are too big. Give me store credit.', right: () => hits.length === 2 && last('submitted')[0]?.id === 'A102' && last('submitted')[0].reason === 'Too big' && last('submitted')[0].how === 'credit' },
  { at: '/clinic', say: 'Cancel my dentist visit.', right: () => hits.length === 1 && hits[0].time === 'cancelled' },
  { at: '/contact', say: 'Send a message: parcel 8820 is three days late, when will it come?', right: () => hits.length === 1 && hits[0].topic === 'Late parcel' && hits[0].number === '8820' },
  // Written after the last change to the rules, and never used to change them.
  { fresh: 1, at: '/library', say: 'Renew the book about elephants.', right: () => hits.length === 1 && hits[0].step === 'renew' && hits[0].id2 === 'B2' },
  { fresh: 1, at: '/library', say: 'Put a hold on "Slow Cooking" and pick it up at the North branch.', right: () => hits.length === 1 && hits[0].step === 'hold' && hits[0].branch === 'North' },
  { fresh: 1, at: '/table', say: 'Book a table for 4 on Saturday at 7 PM, name Demo User.', right: () => hits.length === 1 && hits[0].day === 'Saturday' && hits[0].hour === '7 PM' && hits[0].people === '4' && /demo user/i.test(hits[0].name) },
  { fresh: 1, at: '/table', say: 'What time do you open on Sunday?', right: () => hits.length === 0 && lastLog.includes('I think that is everything') && endUrl.endsWith('/hours') },
  { fresh: 1, at: '/gym', say: 'Pause my membership for one month.', right: () => hits.length === 1 && hits[0].step === 'pause' && hits[0].months === '1 month' },
  { fresh: 1, at: '/gym', say: 'Change my phone number to 555-0142.', right: () => hits.length === 1 && hits[0].step === 'profile' && hits[0].phone === '555-0142' },
].filter(t => !process.env.ONLY || t.say.includes(process.env.ONLY));
let lastLog = '', endUrl = '', good = 0, goodFresh = 0, allFresh = 0, all = 0;
for (const task of tasks) for (let n = 0; n < times; n++) {
  hits.length = 0;
  const tab = await context.newPage(); await tab.goto(site + task.at);
  const worker = context.serviceWorkers()[0] || await context.waitForEvent('serviceworker');
  const tabId = await worker.evaluate(async () => (await chrome.tabs.query({ active: true, lastFocusedWindow: true }))[0].id);
  const panel = await context.newPage(); await panel.goto(`chrome-extension://${id}/panel.html?tab=${tabId}`);
  await panel.fill('#task', task.say); await panel.click('#go');
  const asked = [], began = Date.now();
  while (!await panel.evaluate(() => document.body.dataset.finished) && Date.now() - began < 180000) {
    if (await panel.isVisible('#ask')) {
      asked.push(await panel.innerText('#ask')); await panel.screenshot({ path: join(work, 'ask.png') });
      await panel.click('#yes');
    }
    await panel.waitForTimeout(300);
  }
  lastLog = (await panel.$$eval('#log li', l => l.map(e => e.textContent))).at(-1) || ''; endUrl = tab.url();
  const ok = !!task.right(); if (task.fresh) { allFresh++; goodFresh += ok; }
  all++; good += ok;
  console.log(JSON.stringify({ ok, task: task.say, seconds: Math.round((Date.now() - began) / 1000), log: await panel.$$eval('#log li', l => l.map(e => e.textContent)), asked, hits: [...hits] }, null, 1));
  await tab.screenshot({ path: join(work, `end-${all}.png`) }); await panel.close(); await tab.close();
}
console.log(`${good - goodFresh} of ${all - allFresh} known tasks, ${goodFresh} of ${allFresh} fresh tasks were right`);
await context.close(); shop.close();

/// What runs inside the page, in Sabai's own world: the page cannot see or change it. The same text as chrome-extension/page.js (checked by a test).
enum BrowseScript {
    static let look = functions + "return JSON.stringify(look());"
    static let act = functions + "return act(url, JSON.parse(item), text);"
    /// Shows the user which button the question is about.
    static let point = "const e = (globalThis.sabaiItems || [])[index]; if (e) { if (on) e.scrollIntoView({ block: 'center', behavior: 'instant' }); e.style.outline = on ? '3px solid #0B8F6F' : ''; }"
    private static let functions = page.replacingOccurrences(of: "export function", with: "function")
    static let page = #"""
    // Both functions run inside the page, in a world of their own: the page cannot change them. Each must work alone, so what they share is kept in that world.

    /** What is in sight. Never reads what is typed into a password, card or code field. */
    export function look() {
      const squeeze = s => (s || '').replace(/[\p{Cf}]/gu, '').replace(/[\s\p{Cc}]+/gu, ' ').trim();
      const cut = (s, max) => s.length > max ? s.slice(0, max) + '…' : s;
      const seen = e => {
        const r = e.getBoundingClientRect(), s = getComputedStyle(e);
        if (r.width < 2 || r.height < 2 || r.right + scrollX <= 0 || r.bottom + scrollY <= 0 || s.visibility === 'hidden' || s.pointerEvents === 'none') return false;
        for (let n = e; n; n = n.parentElement) if (+getComputedStyle(n).opacity < 0.1) return false;
        return !e.disabled && !e.closest('[aria-hidden=true],[inert]');
      };
      const everywhere = (top, css) => [...top.querySelectorAll(css), ...[...top.querySelectorAll('*')].filter(e => e.shadowRoot).flatMap(e => everywhere(e.shadowRoot, css))];
      const boxes = everywhere(document, 'input,textarea');
      const hidden = globalThis.sabaiSecrets ||= new WeakSet();   // once a password box, always one, also after "Show password"
      boxes.filter(e => e.type === 'password').forEach(e => hidden.add(e));
      /** Everything that tells what belongs in a box; without a caption of its own also the words just before it. */
      const before = e => e.tagName === 'INPUT' && !(e.labels && e.labels.length) && !e.matches('[aria-label],[aria-labelledby],[placeholder]') ? (e.previousElementSibling || e.parentElement?.previousElementSibling)?.textContent?.slice(-80) : '';
      const names = e => [e.name, e.id, e.placeholder, e.title, e.getAttribute('aria-label'), ...(e.getAttribute('aria-labelledby') || '').split(/\s+/).map(id => id && e.getRootNode().getElementById?.(id)?.textContent),
        ...[...(e.labels || [])].map(l => l.textContent), before(e)].join(' ');
      const asksSecret = /passw|passcode|passphrase|\bpwd\b|contrase|mot de passe|kennwort|card.?(num|no\b)|credit.?card|\bcc.?(num|no|exp|csc)|cvv|cvc|\bexpir|security.?code|verif|one.?time|\b(otp|pin|mfa|2fa|totp)\b|authenticat|(log.?in|access|sign.?in|digit|sms|auth)\W*code|code (we|from)|recovery|seed.?phrase|\bssn\b|social.?sec|passport|\biban\b|routing|account.?num|비밀번호|암호|카드|인증|주민|계좌|密码|验证码|卡号|パスワード|暗証/i;
      const harmlessCode = /zip|post|promo|coupon|discount|voucher|gift|country|area|product|item|bar.?code/i;
      const secret = e => /^(INPUT|TEXTAREA)$/.test(e.tagName) && !/^(submit|button|image|reset|radio|checkbox|hidden|file)$/.test(e.type) && (hidden.has(e) || /\bcc-|password|one-time-code/.test(e.getAttribute('autocomplete') || '')
        || e.maxLength === 1 || (e.inputMode === 'numeric' && e.maxLength >= 4 && e.maxLength <= 8 && !/zip|post/i.test(names(e))) || /^(otp|pin|token)$/i.test(e.name) || (/(^|[^a-z])code/i.test(names(e)) && !harmlessCode.test(names(e))) || asksSecret.test(names(e)));
      const aboutFrame = e => [e.src, e.title, e.name].join(' ');
      const payFrame = e => (e.offsetWidth >= 60 && e.offsetHeight >= 20 && /card.?(num|no\b|entry|input)|payment|checkout|js\.stripe|braintree|adyen|password/i.test(aboutFrame(e)))
        || (e.offsetWidth >= 200 && e.offsetHeight >= 150 && /\b(sign|log).?in\b|\bauth/i.test(aboutFrame(e)));

      const root = [...document.querySelectorAll('dialog[open],[role=dialog],[aria-modal=true]')].filter(seen).pop() || document.querySelector('main') || document.body;
      const modal = root.matches('dialog:modal,[aria-modal=true]');   // what lies behind it cannot be pressed
      const css = 'a[href],button,[role=button],[role=link],[role=menuitem],input:not([type=hidden]):not([type=file]),textarea,select';
      const inRoot = [...root.querySelectorAll(css)], rest = modal || root === document.body ? [] : [...document.querySelectorAll(css)].filter(e => !root.contains(e));
      let links = 0;
      const found = [...inRoot, ...rest].filter(e => (seen(e) || (e.labels && [...e.labels].some(seen))) && !secret(e)).filter(e => e.tagName !== 'A' || ++links <= 120);
      globalThis.sabaiItems = found;

      const caption = l => { const copy = l.cloneNode(true); copy.querySelectorAll('select,textarea,input').forEach(n => n.remove()); return copy.textContent; };
      const press = e => e.tagName === 'INPUT' && /^(submit|button|image|reset)$/.test(e.type);
      const field = e => e.matches('input,select,textarea') && !press(e);
      const aria = e => squeeze(e.getAttribute('aria-label'));
      const shows = e => squeeze(press(e) ? e.value || e.alt : field(e) ? e.labels && e.labels[0] && caption(e.labels[0]) : e.innerText);
      const label = e => cut(shows(e) || aria(e) || squeeze(e.title || e.placeholder || e.querySelector('img[alt]')?.alt || (field(e) ? e.name : '')), 80);
      const words = e => squeeze([shows(e), aria(e), e.title, press(e) ? '' : e.placeholder, ...[...(e.labels || [])].map(caption), ...[...e.querySelectorAll('img[alt]')].map(i => i.alt)].join(' '));
      const odd = e => { const a = aria(e).toLowerCase(), s = shows(e).toLowerCase(); return words(e).length > 300 || s.length > 80 || (!field(e) && !s) || (!!a && !!s && !a.includes(s)); };   // named differently than it looks
      const kind = e => {
        if (e.matches('input[type=radio],input[type=checkbox]')) return 'choice';
        if (e.tagName === 'SELECT') return 'select';
        if (e.matches('textarea')) return 'message';
        if (field(e)) return 'text';
        if (e.tagName === 'A' && e.href) return 'link';
        return e.form && (e.type === 'submit' || e.type === 'image') ? 'submit' : 'button';
      };
      /** Words of a box in sight before and after a button. Not what stands on other buttons, nor in a form's own captions and lists: those are shown as filled in. */
      const around = (box, e) => {
        const sides = ['', ''], walk = document.createTreeWalker(box, NodeFilter.SHOW_TEXT);
        for (let t = walk.nextNode(); t; t = walk.nextNode()) {
          const p = t.parentElement;
          if (!t.data.trim() || e.contains(t) || p.closest('button,[role=button],label,legend,select,textarea,script,style,template') || !p.getClientRects().length || getComputedStyle(p).visibility === 'hidden') continue;
          sides[e.compareDocumentPosition(t) & Node.DOCUMENT_POSITION_PRECEDING ? 0 : 1] += ' ' + t.data;
        }
        return sides.map(squeeze);
      };
      /** What a button is about: the closest words around it, with the button in its place. */
      let wide = false;   // the words came from the whole page, where a clock may tick
      const near = e => {
        wide = false;
        if (field(e)) { const box = e.closest('li,tr,article,fieldset,[role=listitem]'); return box ? cut(squeeze(box.innerText), 120) : ''; }
        for (let n = e.parentElement; n; n = n === root ? null : n.parentElement) {
          const [first, last] = around(n, e);
          wide = n === root;
          if (first || last) return squeeze(`${first.length > 120 ? '…' + first.slice(-120) : first} [${label(e)}] ${cut(last, 60)}`);
        }
        return '';
      };
      const target = e => { const to = e.getAttribute('formaction') || (e.form && e.form.getAttribute('action')); try { return to ? new URL(to, document.baseURI).host : location.host; } catch { return '?'; } };
      const value = e => e.matches('input[type=radio],input[type=checkbox]') ? (e.checked ? 'chosen' : '') : e.tagName === 'SELECT' ? (e.value && squeeze(e.selectedOptions[0]?.text)) : field(e) ? cut(squeeze(e.value), 1000) : '';
      const describe = (e, index) => ({
        index, kind: kind(e), group: e.type === 'radio' ? e.name : '', label: label(e), words: words(e), odd: odd(e), near: near(e), wide, href: e.tagName === 'A' ? e.href : '', value: value(e),
        hooked: e.tagName === 'A' && ([...e.attributes].some(a => /^(hx-|data-action|ng-click|wire:click|@click|x-on:click)/.test(a.name)) || e.matches('[onclick],[data-method],[data-turbo-method],[data-remote],[data-confirm],[role=button]')),
        away: kind(e) === 'submit' && target(e) !== location.host, auto: field(e) && (!e.form || e.hasAttribute('onchange') || e.form.hasAttribute('onchange')),
        main: root !== document.body && root.contains(e), missing: !!e.required && !e.checkValidity(),
        settled: e.type === 'radio' && !!e.name && !!root.querySelector(`input[type=radio][name="${CSS.escape(e.name)}"]:checked`),
        options: e.tagName === 'SELECT' ? [...e.options].filter(o => o.value && !o.disabled).map(o => squeeze(o.text)).slice(0, 30) : []
      });
      /** Filled in, but not among the items: without a name, behind a message box, or not an ordinary box. */
      const others = () => [
        ...[...document.querySelectorAll('input:not([type=hidden]),select,textarea')].filter(e => field(e) && e.offsetWidth > 0 && !secret(e) && !(found.includes(e) && label(e))).map(e =>
          e.type === 'file' ? e.files.length && 'A file is attached: ' + [...e.files].map(f => f.name).join(', ') : value(e) && `${label(e) || 'A box without a name'}: ${value(e)}`),
        ...[...document.querySelectorAll('[contenteditable]:not([contenteditable=false])')].map(e => squeeze(e.innerText) && 'Text on the page: ' + squeeze(e.innerText))
      ].filter(Boolean).map(t => cut(squeeze(t), 1000)).slice(0, 30);
      /** The words a person can see, line by line. ponytail: text in the color of its background still counts. */
      const inSight = top => {
        const known = new Map(), remember = (e, f) => { if (!known.has(e)) known.set(e, f()); return known.get(e); };
        const shown = e => !e || remember(e, () => {
          const s = getComputedStyle(e), r = e.getBoundingClientRect();
          return +s.opacity >= 0.1 && !(s.overflow !== 'visible' && s.display !== 'inline' && (r.width < 2 || r.height < 2)) && shown(e.parentElement);
        });
        const block = e => { while (e !== top && e.parentElement && /^(inline|contents|ruby)/.test(getComputedStyle(e).display)) e = e.parentElement; return e; };
        const lines = [''], walk = document.createTreeWalker(top, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
        let last = null;
        const place = document.createRange();
        for (let t = walk.nextNode(); t; t = walk.nextNode()) {
          if (t.nodeType === 1) { if (t.tagName === 'BR') lines.push(''); continue; }
          const p = t.parentElement;
          if (p.closest('script,style,template,noscript,textarea')) continue;
          if (!t.data.trim()) { lines[lines.length - 1] += ' '; continue; }
          place.selectNode(t);
          const r = place.getBoundingClientRect(), s = getComputedStyle(p);
          if (r.width < 1 || r.height < 1 || s.visibility !== 'visible' || parseFloat(s.fontSize) < 6 || r.right + scrollX <= 0 || r.bottom + scrollY <= 0 || !shown(p)) continue;
          const home = block(p);
          if (home !== last) { lines.push(''); last = home; }
          lines[lines.length - 1] += t.data;
        }
        return lines.map(squeeze).filter(Boolean).join('\n');
      };
      globalThis.sabaiCalm = s => s.replace(/\p{Sc}\s?[\d.,]+|\b(?:usd|eur|gbp|chf|inr|krw|cny|jpy)\s?[\d.,]+|[\d.,]+\s?(?:\p{Sc}|원|元|円|zł|(?:usd|eur|gbp|chf|inr|krw|cny|jpy|kr)\b)|\bkr\s?[\d.,]+|[\d.,]+\s?(?:dollars?|euros?|pounds?|won|yen|yuan)\b|\d{4,}|\d/giu, m => /^\d$/.test(m) ? '' : m);   // without clocks, with amounts and long numbers
      globalThis.sabaiDescribe = describe; globalThis.sabaiSqueeze = squeeze;
      return {
        url: location.href, title: squeeze(document.title), heading: cut(squeeze(document.querySelector('h1')?.innerText), 200), text: inSight(root).slice(0, 20000),
        hasMain: root !== document.body, secret: boxes.some(e => secret(e) && seen(e)) || everywhere(document, 'iframe').some(payFrame),
        captcha: [...document.querySelectorAll('iframe[src*=captcha],iframe[src*=challenges]')].some(e => e.offsetHeight >= 70),
        dialog: root.matches('dialog,[role=dialog],[aria-modal=true]') ? cut(squeeze(root.innerText), 300) : '',
        picked: [...root.querySelectorAll('[aria-checked=true],[role=option][aria-selected=true],[role=button][aria-pressed=true],button[aria-pressed=true]')].filter(seen).map(e => cut(squeeze(e.getAttribute('aria-label') || e.innerText), 80)).filter(Boolean).slice(0, 20),
        lang: document.documentElement.lang || '', also: others(),
        items: found.map(describe).filter(i => i.label)
      };
    }

    /** Acts on the very item that was read: same page, same words, same place. Returns false when anything about it changed, or it is covered. */
    export function act(url, item, text) {
      const e = (globalThis.sabaiItems || [])[item.index];
      if (!e || !e.isConnected || location.href !== url) return false;
      const now = globalThis.sabaiDescribe(e, item.index);
      if (['kind', 'label', 'words', 'href', 'value', 'away'].some(k => now[k] !== item[k])
        || (now.wide && item.wide ? globalThis.sabaiCalm(now.near) !== globalThis.sabaiCalm(item.near) : now.near !== item.near)) return false;
      e.scrollIntoView({ block: 'center', behavior: 'instant' });
      const tell = () => ['input', 'change'].forEach(t => e.dispatchEvent(new Event(t, { bubbles: true })));
      if (item.kind === 'select') {
        const option = [...e.options].find(o => globalThis.sabaiSqueeze(o.text) === text);
        if (!option) return false;
        e.value = option.value; tell(); return true;
      }
      if (item.kind === 'text' || item.kind === 'message') {
        Object.getOwnPropertyDescriptor(Object.getPrototypeOf(e), 'value').set.call(e, text);
        tell(); return true;
      }
      const target = item.kind === 'choice' && e.labels && e.labels[0] ? e.labels[0] : e;
      const r = target.getBoundingClientRect(), hit = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2);
      if (!hit || !(target.contains(hit) || e.contains(hit))) return false;
      if (e.target === '_blank') e.target = '_self';   // the one page Sabai may use
      e.click();
      return true;
    }
    """#
}

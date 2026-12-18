/* D — editor first, as a working prototype. Plain JS, no requests, everything in memory. One App per device frame. */
(function () {
  'use strict';
  const I = K.I;
  const esc = (s) => String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
  const uid = () => Math.random().toString(36).slice(2, 9);
  const MIN = 60000, DAY = 86400000;
  const MON = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  const p2 = (n) => String(n).padStart(2, '0');
  const same = (a, b) => a.toDateString() === b.toDateString();
  const hhmm = (d) => p2(d.getHours()) + ':' + p2(d.getMinutes());
  function dshort(ts) { const d = new Date(ts), n = new Date(); if (same(d, n)) return hhmm(d); if (same(d, new Date(n - DAY))) return 'Yesterday'; return MON[d.getMonth()] + ' ' + d.getDate(); }
  function dlong(ts) { const d = new Date(ts); return MON[d.getMonth()] + ' ' + d.getDate() + ', ' + hhmm(d); }

  /* ---------- placeholder pictures (drawn here: no image is fetched) ---------- */
  const PHOTOS = {
    tram: K.photo(),
    harbor: '<svg viewBox="0 0 400 230" preserveAspectRatio="xMidYMid slice"><defs><linearGradient id="hb" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#9ec4d6"/><stop offset="1" stop-color="#e9efe9"/></linearGradient></defs><rect width="400" height="230" fill="url(#hb)"/><circle cx="90" cy="60" r="22" fill="#fff6dc"/><rect y="120" width="400" height="110" fill="#3f6f86"/><path d="M0 140h400M0 160h400M0 185h400" stroke="#7fb0c4" stroke-width="2" opacity=".6"/><path d="M120 150l60-50 60 50z" fill="#f3efe6"/><rect x="118" y="150" width="124" height="14" rx="6" fill="#2d3b46"/><path d="M280 160l40-36 40 36z" fill="#d9c6a1"/><rect x="278" y="160" width="84" height="12" rx="5" fill="#2d3b46"/></svg>',
    tiles: '<svg viewBox="0 0 400 230" preserveAspectRatio="xMidYMid slice"><defs><pattern id="tl" width="46" height="46" patternUnits="userSpaceOnUse"><rect width="46" height="46" fill="#f2efe6"/><circle cx="23" cy="23" r="15" fill="none" stroke="#2a5aa8" stroke-width="3"/><path d="M23 8v30M8 23h30" stroke="#2a5aa8" stroke-width="2"/><circle cx="23" cy="23" r="4" fill="#2a5aa8"/></pattern></defs><rect width="400" height="230" fill="url(#tl)"/><ellipse cx="200" cy="120" rx="95" ry="52" fill="#c4422a" opacity=".92"/><circle cx="165" cy="115" r="16" fill="#f4e7b5"/><circle cx="205" cy="125" r="16" fill="#f4e7b5"/><circle cx="240" cy="112" r="16" fill="#f4e7b5"/></svg>',
  };
  const PHOTO_ORDER = ['harbor', 'tiles', 'tram'];

  /* ---------- seeded fake notes ---------- */
  function seed() {
    const t = Date.now();
    const n = (title, ago, body, o = {}) => ({ id: uid(), title, committed: title, body, pinned: !!o.pinned, pub: !!o.pub, trashed: !!o.trashed, updated: t - ago, created: t - ago - (o.age || 3 * DAY) });
    return [
      n('Trip to Lisbon', 11 * MIN, `Flights booked for **March**. See [[Packing list]] and [[Budget 2027]].\n\n## To do\n- [x] Book flights\n- [ ] Reserve the hotel\n- [ ] Buy a rail pass\n\n- Pastel de nata at Manteigaria\n- Tram 28 early morning\n\n![tram28.jpg](photo:tram)\n\n> Go before the crowds arrive. *Bring cash.*\n\n![lisbon-guide.pdf](file:pdf "PDF · 3.4 MB · tap to open")\n`, { pinned: 1, pub: 1, age: 9 * DAY }),
      n('Packing list', 41 * MIN, `## Documents\n- [ ] Passport\n- [x] Travel insurance\n\n## Gear\n- [ ] Charger\n- [x] Camera\n- [ ] Rain jacket\n\nBack to [[Trip to Lisbon]].\n`),
      n('Budget 2027', 26 * 60 * MIN, `Rent, food, travel. The Lisbon trip is tracked in [[Trip to Lisbon]].\n\n1. Rent\n2. Food\n3. Travel\n\n> Review again in **June**.\n`, { pinned: 1 }),
      n('Meeting notes', 30 * 60 * MIN, `# Sync review\n\nAgenda for Thursday. Notes from [[Ideas]] go here.\n\n- [ ] Send the summary\n- [ ] Follow up on the token rollout\n- [x] Book the room\n\n## Decisions\n- Ship the *editor first* layout to the iPad first\n`),
      n('Reading list', 3 * DAY, `# Reading list\n\n- *The Pragmatic Programmer*\n- *Designing Data-Intensive Applications*\n- *A Pattern Language*\n\nNext up: finish the third before the [[Trip to Lisbon]].\n`),
      n('Recipe: shakshuka', 5 * DAY, `# Shakshuka\n\nEggs, tomatoes, peppers, cumin. **25 minutes.**\n\n![shakshuka.jpg](photo:tiles)\n\n1. Soften the peppers\n2. Add tomatoes and \`cumin\`\n3. Crack in the eggs, cover for 6 minutes\n`),
      n('Ideas', 7 * DAY, `# Ideas\n\nA notes app with the ink look: black, white, grey. See [[Meeting notes]].\n\n- [ ] Sketch the slide-over library\n- [ ] Try a command palette\n- [x] Pick a name\n`),
      n('Weekend hike', 9 * DAY, `## Weekend hike\n\nSintra, early start.\n\n![sintra.jpg](photo:harbor)\n\n- Water and snacks\n- Trail map in [[Packing list]]\n`),
      n('Old draft', 20 * DAY, `# Old draft\n\nNothing to see here.\n`, { trashed: 1 }),
    ];
  }

  /* ---------- Markdown: one raw line -> html whose textContent is the raw line (chips carry data-raw) ---------- */
  const EMB = /^!\[([^\]]*)\]\((photo|file):([^)\s"]*)(?: "([^"]*)")?\)\s*$/;
  const INL = /\[\[([^\]\n]+)\]\]|\*\*([^*\n]+)\*\*|\*([^*\n]+)\*|`([^`\n]+)`|\[([^\]\n]+)\]\(([^)\n]+)\)/g;
  function inline(s, exists) {
    let out = '', last = 0, m;
    INL.lastIndex = 0;
    while ((m = INL.exec(s))) {
      out += esc(s.slice(last, m.index));
      if (m[1] !== undefined) out += `<span class="wl${exists(m[1]) ? '' : ' miss'}" data-link="${esc(m[1])}"><span class="mk">[[</span>${esc(m[1])}<span class="mk">]]</span></span>`;
      else if (m[2] !== undefined) out += `<b><span class="mk">**</span>${esc(m[2])}<span class="mk">**</span></b>`;
      else if (m[3] !== undefined) out += `<i><span class="mk">*</span>${esc(m[3])}<span class="mk">*</span></i>`;
      else if (m[4] !== undefined) out += `<code><span class="mk">\`</span>${esc(m[4])}<span class="mk">\`</span></code>`;
      else out += `<span class="lk"><span class="mk">[</span>${esc(m[5])}<span class="mk">](${esc(m[6])})</span></span>`;
      last = m.index + m[0].length;
    }
    return out + esc(s.slice(last));
  }
  function lineHtml(raw, exists) {
    let m;
    if ((m = raw.match(EMB))) {
      const [, name, kind, key, extra] = m;
      const inner = kind === 'photo'
        ? `<div class="pic">${PHOTOS[key] || PHOTOS.tram}</div><div class="cap">${I('img', 15)}<span>${esc(name)}</span><span class="rm" data-rm="1" role="button" aria-label="Remove picture">${I('x', 15, 1.8)}</span></div>`
        : `${I('pdf', 22)}<div>${esc(name)}<small>${esc(extra || 'PDF')}</small></div><span class="rm" data-rm="1" role="button" aria-label="Remove file" style="margin-left:auto">${I('x', 15, 1.8)}</span>`;
      return `<div class="ln emb${kind === 'file' ? ' pdf' : ''}" contenteditable="false" data-raw="${esc(raw)}">${inner}</div>`;
    }
    let cls = 'ln', pre = '', rest = raw, wrap = false;
    if ((m = raw.match(/^(#{1,3}) /))) { cls += ' h' + m[1].length; pre = `<span class="mk">${m[0]}</span>`; rest = raw.slice(m[0].length); }
    else if ((m = raw.match(/^(\s*)- \[([ xX])\] /))) { const on = m[2] !== ' '; cls += ' task' + (on ? ' done' : ''); pre = esc(m[1]) + `<span class="chip tk${on ? ' on' : ''}" contenteditable="false" data-raw="${esc(m[0].slice(m[1].length))}" data-task="1"></span>`; rest = raw.slice(m[0].length); wrap = true; }
    else if ((m = raw.match(/^(\s*)[-*+] /))) { cls += ' li'; pre = esc(m[1]) + `<span class="chip bu" contenteditable="false" data-raw="${esc(m[0].slice(m[1].length))}"></span>`; rest = raw.slice(m[0].length); }
    else if ((m = raw.match(/^(\s*)(\d+)\. /))) { cls += ' num'; pre = esc(m[1]) + `<span class="mk">${m[2]}. </span>`; rest = raw.slice(m[0].length); }
    else if ((m = raw.match(/^> ?/))) { cls += ' q'; pre = `<span class="mk">${esc(m[0])}</span>`; rest = raw.slice(m[0].length); }
    const body = inline(rest, exists);
    const tail = body === '' ? '<br>' : '';
    return `<div class="${cls}">${pre}${wrap ? `<span class="tx">${body}</span>` : body}${tail}</div>`;
  }
  function nodeRaw(n) {
    if (n.nodeType === 3) return n.nodeValue.replace(/\u00a0/g, ' ');
    if (n.nodeType !== 1) return '';
    if (n.dataset && n.dataset.raw !== undefined) return n.dataset.raw;
    if (n.nodeName === 'BR') return '';
    let s = '';
    for (const c of n.childNodes) s += nodeRaw(c);
    return s;
  }
  const cmp = (a, b) => a.line - b.line || a.off - b.off;
  const ordered = (a, b) => (cmp(a, b) <= 0 ? [a, b] : [b, a]);

  /* ---------- search ---------- */
  const plain = (b) => b.replace(/^#{1,3} /gm, '').replace(/^(\s*)- \[[ xX]\] /gm, '$1').replace(/^\s*[-*+] /gm, '').replace(/\*\*|`/g, '').replace(/\[\[|\]\]/g, '').replace(/!\[[^\]]*\]\([^)]*\)/g, '').replace(/\s*\n\s*/g, ' ').trim();
  const terms = (q) => q.toLowerCase().split(/\s+/).filter(Boolean);
  function hl(text, ts) {
    if (!ts.length) return esc(text);
    const re = new RegExp('(' + ts.map((t) => t.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).join('|') + ')', 'ig');
    return text.split(re).map((p, i) => (i % 2 ? `<span class="hl">${esc(p)}</span>` : esc(p))).join('');
  }

  /* ---------- the app ---------- */
  let ACTIVE = null;
  class App {
    constructor(kind, host) {
      this.kind = kind; this.pad = kind === 'pad';
      this.notes = seed();
      this.openId = this.activeNotes().sort((a, b) => b.updated - a.updated)[0].id;
      this.history = []; this.mode = 'edit'; this.sort = 'modified'; this.filter = 'all';
      this.sync = 'synced'; this.lastRun = '3 received · 1 sent'; this.tokenSaved = true; this.serverUrl = 'https://twozero-api.wq0x2e82a.com';
      this.palSel = 0; this.palQ = ''; this.hist = []; this.hi = -1; this.picN = 1; this.lastSel = null;
      this.holdTyping = false; this.holdScroll = false; this.timers = {};
      this.build(host);
      this.show(true);
    }
    get cur() { return this.notes.find((n) => n.id === this.openId) || null; }
    activeNotes() { return this.notes.filter((n) => !n.trashed); }
    q(s) { return this.root.querySelector(s); }
    scale() { return this.root.getBoundingClientRect().width / this.root.offsetWidth || 1; }
    exists(name) { return this.notes.some((n) => !n.trashed && n.title.toLowerCase() === name.toLowerCase()); }

    /* ----- DOM ----- */
    build(host) {
      const pad = this.pad;
      const root = (this.root = document.createElement('div'));
      root.className = 'dev pd ' + this.kind;
      root.dataset.sync = 'synced';
      root.innerHTML = `${K.statusBar(pad)}
      <div class="body">
        <div class="dnav">
          <button class="ib pd-back" aria-label="Back" hidden>${I('back', 22)}</button>
          <button class="ib pd-grid" aria-label="Open library">${I('grid', 22)}</button>
          <div class="pd-ct"><span class="nt"></span><span class="pd-sy"><i></i><em data-sy></em></span></div>
          <div class="sp"></div>
          <button class="ib pd-find" aria-label="Search">${I('search', 21)}</button>
          ${pad ? `<button class="ib pd-eye" aria-label="Reading view">${I('eye', 21)}</button>` : ''}
          <button class="rb sm pd-new" aria-label="New note">${I('plus', 18, 1.6)}</button><span style="width:6px"></span>
          <button class="ib pd-more" aria-label="Note menu">${I('more', 21)}</button>
        </div>
        <div class="sep1"></div>
        <div class="pd-ground">
          <div class="pd-scroll"><div class="pd-doc">
            <div class="pd-ttl" contenteditable="plaintext-only" spellcheck="false" data-ph="Title" role="textbox" aria-label="Note title"></div>
            <div class="pd-meta"></div>
            <div class="live" contenteditable="true" spellcheck="false" role="textbox" aria-multiline="true" aria-label="Note text"></div>
            <div class="pd-tail"></div>
          </div></div>
          <div class="pd-empty" hidden>${I('note', 34, 1.2)}<h5>No notes</h5><p>Create one to start writing.</p><button class="btn w pd-new2">New note</button></div>
        </div>
        <div class="pd-fp hide"><div class="fmtpill" role="toolbar" aria-label="Format">
          <button class="f" data-f="H" aria-label="Heading">H</button><button class="f" data-f="B" aria-label="Bold"><span style="font-weight:800">B</span></button><button class="f" data-f="I" aria-label="Italic"><span class="it">I</span></button>
          <button class="f" data-f="list" aria-label="List">${I('list', 20)}</button><button class="f" data-f="task" aria-label="Task">${I('task', 20)}</button><button class="f" data-f="link" aria-label="Link">${I('link', 20)}</button><button class="f" data-f="img" aria-label="Picture">${I('img', 20)}</button>
        </div></div>
      </div>
      <div class="pd-edge"></div>
      <div class="pd-scrim lib"></div>
      <aside class="pd-drawer" aria-label="Library">
        <div class="dh"><div class="title-l">Notes</div><div class="sp"></div><button class="rb sm pd-sort" aria-label="Sort">${I('sort', 17)}</button><button class="rb sm pd-new" aria-label="New note">${I('plus', 18, 1.6)}</button></div>
        <button class="sbtn pd-open-pal">${I('search', 18)}<span>Search notes</span><span class="kc">⌘K</span></button>
        <div class="pills"><div class="pill pd-f-all" role="button" tabindex="0"></div><div class="pill pd-f-trash" role="button" tabindex="0"></div></div>
        <div class="pd-list"></div>
        <div class="df"><span class="chip pd-sy2"><i></i><em data-sy></em></span><button class="pd-gear" aria-label="Settings">${I('sliders', 22)}</button></div>
      </aside>
      <div class="pd-scrim pal"></div>
      <div class="pd-pal" role="dialog" aria-label="Search and commands">
        <div class="ph">${I('search', 20)}<input class="pd-pin" placeholder="Search notes and commands" autocomplete="off" spellcheck="false"><span class="kc">esc</span></div>
        <div class="rl"></div>
        ${pad ? `<div class="hint"><span><span class="kc">↑↓</span> move</span><span><span class="kc">↵</span> open</span><span><span class="kc">esc</span> close</span></div>` : ''}
      </div>
      <div class="pd-scrim set"></div>
      <section class="pd-set" aria-label="Settings"><div class="gb"></div>
        <div class="shead"><span>Settings</span><button class="dn pd-sdone">Done</button></div>
        <div class="pd-sbody"><form class="set" onsubmit="return false">
          <div class="sec"><div class="sl">Server</div>
            <div class="fl"><label>Server address</label><input class="in pd-url" spellcheck="false" autocomplete="off" aria-label="Server address"></div>
            <div class="fl"><label>API token</label><input class="in pd-tok" type="password" autocomplete="off" aria-label="API token"></div>
            <div class="nt">The token goes in the Keychain of this device and is sent as a bearer token with every sync request. (Fake here: nothing is stored or sent.)</div></div>
          <div class="sec"><div class="sl">Sync</div>
            <div style="display:flex;align-items:center;justify-content:space-between"><span class="chip pd-sy2"><i></i><em data-sy></em></span><button class="btn w pd-syncnow">Sync now</button></div>
            <div class="nt pd-last"></div></div>
          <div class="sec"><div class="sl">Notes</div><div class="srows">
            <div class="srow pd-s-sort" role="button" tabindex="0">${I('sort', 20)}Sort notes<span class="v"></span></div>
            <div class="srow pd-s-trash" role="button" tabindex="0">${I('trash', 20)}Trash<span class="v"></span><span class="ch">${I('chevr', 14, 2)}</span></div></div></div>
          <div class="sec"><div class="sl">Prototype</div><div class="nt">Notes live in memory for this device only.</div><div><button class="btn pd-reset">Reset this device’s notes</button></div></div>
        </form></div>
      </section>
      <div class="pd-toast" role="status"></div>
      <div class="hi"></div>`;
      host.appendChild(root);
      this.ed = this.q('.live'); this.ttl = this.q('.pd-ttl'); this.scroller = this.q('.pd-scroll');
      this.wire();
    }

    wire() {
      const on = (sel, ev, fn) => this.root.querySelectorAll(sel).forEach((el) => el.addEventListener(ev, fn));
      const root = this.root;
      root.addEventListener('pointerdown', () => { ACTIVE = this; markActive(); }, true);
      root.addEventListener('focusin', () => { ACTIVE = this; markActive(); });
      on('.pd-grid', 'click', () => this.setLib(true));
      on('.pd-back', 'click', () => this.back());
      on('.pd-find, .pd-open-pal', 'click', () => this.setPal(true));
      on('.pd-new, .pd-new2', 'click', () => this.newNote());
      on('.pd-eye', 'click', () => this.toggleMode());
      on('.pd-more', 'click', (e) => this.noteMenu(e.currentTarget));
      on('.pd-sort', 'click', (e) => this.sortMenu(e.currentTarget));
      on('.pd-gear', 'click', () => this.setSettings(true));
      on('.pd-sdone', 'click', () => this.setSettings(false));
      on('.pd-syncnow', 'click', () => this.syncNow());
      on('.pd-reset', 'click', () => resetApp(this));
      on('.pd-s-sort', 'click', (e) => this.sortMenu(e.currentTarget));
      on('.pd-s-trash', 'click', () => { this.setSettings(false); this.filter = 'trash'; this.renderLib(); this.setLib(true); });
      on('.pd-f-all', 'click', () => { this.filter = 'all'; this.renderLib(); });
      on('.pd-f-trash', 'click', () => { this.filter = 'trash'; this.renderLib(); });
      this.q('.pd-scrim.lib').addEventListener('click', () => {});
      this.q('.pd-scrim.pal').addEventListener('click', () => this.setPal(false));
      this.q('.pd-scrim.set').addEventListener('click', () => this.setSettings(false));
      const url = this.q('.pd-url'), tok = this.q('.pd-tok');
      url.value = this.serverUrl; url.addEventListener('change', () => { this.serverUrl = url.value; this.toast('Server address saved (fake)'); });
      tok.placeholder = 'Saved in the Keychain — type to replace';
      tok.addEventListener('change', () => { if (tok.value) { this.tokenSaved = true; tok.value = ''; this.toast('Token saved to the Keychain (fake)'); } });
      this.wireEditor(); this.wireDrawer(); this.wirePalette(); this.wireDrag(); this.wirePill();
      document.addEventListener('selectionchange', () => this.onSelectionChange());
    }

    /* ----- note state ----- */
    show(first) {
      const n = this.cur;
      this.q('.pd-empty').hidden = !!n;
      this.q('.pd-back').hidden = !this.history.length;
      if (!n) { this.ttl.textContent = ''; this.ed.innerHTML = ''; this.q('.pd-ct .nt').textContent = ''; this.q('.pd-meta').innerHTML = ''; this.updatePill(); return; }
      this.ttl.textContent = n.title;
      this.ed.innerHTML = n.body.split('\n').map((l) => lineHtml(l, (x) => this.exists(x))).join('');
      this.q('.pd-ct .nt').textContent = n.title;
      this.setModeAttrs();
      this.updateMeta();
      this.hist = [{ text: n.body, sel: null, t: 0 }]; this.hi = 0; this.lastSel = null;
      this.scroller.scrollTop = 0;
      this.setSyncUi();
      this.updatePill();
    }
    updateMeta() {
      const n = this.cur; if (!n) return;
      const words = (n.body.replace(/[#*>`\[\]!()-]/g, ' ').match(/\S+/g) || []).length;
      this.q('.pd-meta').innerHTML = `<span>${dlong(n.updated)}</span>${n.pub ? `<span class="g">${I('globe', 13)}public</span>` : ''}${n.pinned ? `<span class="g">${I('bm', 13, 1.5, true)}pinned</span>` : ''}<span>${words} word${words === 1 ? '' : 's'}</span>`;
    }
    setModeAttrs() {
      const edit = this.mode === 'edit';
      this.ed.contentEditable = edit ? 'true' : 'false';
      this.ttl.contentEditable = edit ? 'plaintext-only' : 'false';
      const eye = this.q('.pd-eye'); if (eye) { eye.innerHTML = I(edit ? 'eye' : 'edit', 21); eye.setAttribute('aria-label', edit ? 'Reading view' : 'Edit'); }
    }
    toggleMode() { this.mode = this.mode === 'edit' ? 'read' : 'edit'; this.setModeAttrs(); this.updatePill(); this.toast(this.mode === 'read' ? 'Reading view' : 'Editing'); }
    openNote(id, push = true) {
      if (!this.notes.some((n) => n.id === id)) return;
      this.commitTitle();
      if (push && this.openId && this.openId !== id) this.history.push(this.openId);
      this.openId = id; this.show();
    }
    back() {
      this.commitTitle();
      while (this.history.length) { const id = this.history.pop(); const n = this.notes.find((x) => x.id === id); if (n && !n.trashed) { this.openId = id; this.show(); return; } }
      this.show();
    }
    follow(name) {
      const hit = this.notes.find((n) => !n.trashed && n.title.toLowerCase() === name.toLowerCase());
      if (hit) return this.openNote(hit.id);
      if (this.notes.some((n) => n.trashed && n.title.toLowerCase() === name.toLowerCase())) return this.toast(`“${name}” is in the trash`);
      this.commitTitle();
      const n = this.makeNote(name, '');
      if (this.openId) this.history.push(this.openId);
      this.openId = n.id; this.show(); this.touchNote(n); this.toast(`Created “${name}”`);
    }
    makeNote(title, body) { const t = Date.now(); const n = { id: uid(), title, committed: title, body, pinned: false, pub: false, trashed: false, updated: t, created: t }; this.notes.push(n); return n; }
    newNote() {
      this.commitTitle();
      const max = this.notes.reduce((m, n) => { const r = n.title.match(/^new note \((\d+)\)$/); return r ? Math.max(m, +r[1]) : m; }, 0);
      const n = this.makeNote(`new note (${max + 1})`, '');
      if (this.openId) this.history.push(this.openId);
      this.openId = n.id; this.mode = 'edit';
      this.setLib(false); this.setPal(false); this.show(); this.touchNote(n);
      requestAnimationFrame(() => { this.ttl.focus(); const r = document.createRange(); r.selectNodeContents(this.ttl); const s = getSelection(); s.removeAllRanges(); s.addRange(r); });
    }
    pin(id) { const n = this.notes.find((x) => x.id === id); if (!n) return; n.pinned = !n.pinned; this.touchNote(n, true); this.toast(n.pinned ? 'Pinned' : 'Unpinned'); }
    setPublic(id) { const n = this.notes.find((x) => x.id === id); if (!n) return; n.pub = !n.pub; this.touchNote(n, true); this.toast(n.pub ? 'Public — anyone with the link can read it' : 'Private again'); }
    trash(id) {
      const n = this.notes.find((x) => x.id === id); if (!n) return;
      if (id === this.openId) this.commitTitle();
      n.trashed = true;
      this.history = this.history.filter((h) => h !== id);
      if (id === this.openId) { const next = this.activeNotes().sort((a, b) => b.updated - a.updated)[0]; this.openId = next ? next.id : null; this.show(); }
      this.setSync('local'); this.queueSync();
      this.renderLib();
      this.toast(`“${n.title}” moved to trash`, 'Undo', () => this.restore(id, true));
    }
    restore(id, open) { const n = this.notes.find((x) => x.id === id); if (!n) return; n.trashed = false; this.setSync('local'); this.queueSync(); if (open) { this.openNote(id, false); } else this.toast(`Restored “${n.title}”`); this.renderLib(); }
    purge(id) { this.notes = this.notes.filter((n) => n.id !== id); this.renderLib(); this.toast('Deleted for good'); }
    exportPdf() { const n = this.cur; if (n) this.toast(`Exported “${n.title}”.pdf (fake: nothing saved)`); }

    /* ----- sync pill ----- */
    touchNote(n, quiet) { n.updated = Date.now(); this.setSync('local'); this.queueSync(); if (n.id === this.openId) { this.updateMeta(); } if (!quiet) { } if (this.root.classList.contains('lib-open')) this.renderLib(); }
    queueSync() { clearTimeout(this.timers.s1); clearTimeout(this.timers.s2); this.timers.s1 = setTimeout(() => this.syncNow(), 1100); }
    syncNow() { clearTimeout(this.timers.s1); clearTimeout(this.timers.s2); this.setSync('syncing'); this.timers.s2 = setTimeout(() => { this.lastRun = '1 received · ' + (1 + Math.floor(Math.random() * 3)) + ' sent'; this.setSync('synced'); }, 1200); }
    setSync(s) { this.sync = s; this.root.dataset.sync = s; this.setSyncUi(); }
    setSyncUi() {
      const t = { local: 'Saved locally', syncing: 'Syncing…', synced: 'Synced just now' }[this.sync];
      this.root.querySelectorAll('[data-sy]').forEach((e) => (e.textContent = t));
      const l = this.q('.pd-last'); if (l) l.textContent = 'Last run: ' + this.lastRun + '. Notes are kept on this device first and sent to the server in the background; nothing waits on the network.';
    }

    /* ----- editor: selection <-> (line, offset) ----- */
    lines() { const l = []; for (const c of this.ed.childNodes) l.push(nodeRaw(c)); return l.length ? l : ['']; }
    posOf(node, offset) {
      const ed = this.ed;
      if (node === ed) { const k = ed.childNodes.length; if (offset >= k) { const l = Math.max(0, k - 1); return { line: l, off: k ? nodeRaw(ed.childNodes[l]).length : 0 }; } return { line: offset, off: 0 }; }
      let top = node; while (top && top.parentNode !== ed) top = top.parentNode;
      if (!top) return null;
      const line = [...ed.childNodes].indexOf(top);
      let count = 0, found = false;
      (function walk(n) {
        if (found) return;
        if (n === node) {
          if (n.nodeType === 3) count += offset;
          else if (n.dataset && n.dataset.raw !== undefined) count += offset > 0 ? n.dataset.raw.length : 0;
          else for (let i = 0; i < offset; i++) count += nodeRaw(n.childNodes[i]).length;
          found = true; return;
        }
        if (n.nodeType === 3) { count += n.nodeValue.length; return; }
        if (n.dataset && n.dataset.raw !== undefined) { count += n.dataset.raw.length; return; }
        for (const c of n.childNodes) { walk(c); if (found) return; }
      })(top);
      return { line, off: count };
    }
    getSel() {
      const s = getSelection();
      if (!s.rangeCount || !s.anchorNode || !this.ed.contains(s.anchorNode) || !this.ed.contains(s.focusNode)) return null;
      const a = this.posOf(s.anchorNode, s.anchorOffset), f = this.posOf(s.focusNode, s.focusOffset);
      return a && f ? { a, f } : null;
    }
    locate(line, off) {
      const ed = this.ed, top = ed.childNodes[line];
      if (!top) return { node: ed, offset: ed.childNodes.length };
      if (top.dataset && top.dataset.raw !== undefined) return { node: ed, offset: line + (off > 0 ? 1 : 0) };
      let acc = 0, res = null;
      (function walk(n) {
        if (res) return;
        if (n.nodeType === 3) { const L = n.nodeValue.length; if (off <= acc + L) { res = { node: n, offset: off - acc }; return; } acc += L; return; }
        if (n.dataset && n.dataset.raw !== undefined) { const L = n.dataset.raw.length; if (off <= acc + L) { const p = n.parentNode; const idx = [...p.childNodes].indexOf(n); res = { node: p, offset: off > acc ? idx + 1 : idx }; return; } acc += L; return; }
        if (n.nodeName === 'BR') return;
        for (const c of n.childNodes) { walk(c); if (res) return; }
      })(top);
      return res || { node: top, offset: top.childNodes.length };
    }
    setSel(a, f) {
      f = f || a;
      const A = this.locate(a.line, a.off), F = this.locate(f.line, f.off);
      this.ed.focus({ preventScroll: true });
      getSelection().setBaseAndExtent(A.node, A.offset, F.node, F.offset);
    }
    scrollCaret(line) {
      const el = this.ed.childNodes[line]; if (!el) return;
      const r = el.getBoundingClientRect(), b = this.scroller.getBoundingClientRect(), sc = this.scale();
      const low = b.bottom - 150 * sc, high = b.top + 24 * sc;
      if (r.bottom > low) this.scroller.scrollTop += (r.bottom - low) / sc;
      else if (r.top < high) this.scroller.scrollTop -= (high - r.top) / sc;
    }

    /* ----- editor: model-driven edits ----- */
    commit(lines, sel, o = {}) {
      const n = this.cur; if (!n) return;
      const text = lines.join('\n');
      const html = lines.map((l) => lineHtml(l, (x) => this.exists(x))).join('');
      const changed = text !== n.body;
      n.body = text;
      if (this.ed.innerHTML !== html) { this.ed.innerHTML = html; if (sel) this.setSel(sel.a, sel.f); }
      else if (o.force && sel) this.setSel(sel.a, sel.f);
      if (changed) {
        this.touchNote(n);
        const last = this.hist[this.hi], t = performance.now();
        const entry = { text, sel: sel && { a: sel.a, f: sel.f }, t };
        if (o.typing && last && last.t && t - last.t < 700 && this.hi === this.hist.length - 1) this.hist[this.hi] = entry;
        else { this.hist = this.hist.slice(0, this.hi + 1); this.hist.push(entry); this.hi = this.hist.length - 1; if (this.hist.length > 200) { this.hist.shift(); this.hi--; } }
      }
      if (sel) this.scrollCaret(sel.f.line);
      this.pillState();
    }
    undo(redo) {
      const i = this.hi + (redo ? 1 : -1); if (i < 0 || i >= this.hist.length) return;
      this.hi = i; const e = this.hist[i], n = this.cur;
      n.body = e.text; this.ed.innerHTML = e.text.split('\n').map((l) => lineHtml(l, (x) => this.exists(x))).join('');
      if (e.sel) this.setSel(e.sel.a, e.sel.f);
      this.touchNote(n);
    }
    replace(lines, a, b, text) {
      const before = lines[a.line].slice(0, a.off), after = lines[b.line].slice(b.off), parts = text.split(/\r?\n/);
      const nl = parts.slice(); nl[0] = before + nl[0]; const endLen = nl[nl.length - 1].length; nl[nl.length - 1] += after;
      lines.splice(a.line, b.line - a.line + 1, ...nl);
      const c = { line: a.line + parts.length - 1, off: endLen };
      return { lines, sel: { a: c, f: c } };
    }
    doEnter() {
      const s = this.getSel(); if (!s) return;
      const [a, b] = ordered(s.a, s.f), lines = this.lines();
      const cur = lines[a.line], before = cur.slice(0, a.off), after = lines[b.line].slice(b.off);
      let marker = '', next = '', m;
      if ((m = cur.match(/^(\s*)- \[[ xX]\] /))) { marker = m[0]; next = m[1] + '- [ ] '; }
      else if ((m = cur.match(/^(\s*)[-*+] /))) { marker = m[0]; next = m[0]; }
      else if ((m = cur.match(/^(\s*)(\d+)\. /))) { marker = m[0]; next = m[1] + (+m[2] + 1) + '. '; }
      else if ((m = cur.match(/^> /))) { marker = m[0]; next = '> '; }
      if (marker && a.off < marker.length) { marker = ''; next = ''; }
      if (marker && before === marker && after === '') { lines.splice(a.line, b.line - a.line + 1, ''); const c = { line: a.line, off: 0 }; return this.commit(lines, { a: c, f: c }, { force: true }); }
      lines.splice(a.line, b.line - a.line + 1, before, next + after);
      const c = { line: a.line + 1, off: next.length };
      this.commit(lines, { a: c, f: c }, { force: true });
    }

    /* format actions on the selection */
    wrapped(L, s, e, open, close) {
      if (L.slice(Math.max(0, s - open.length), s) === open && L.slice(e, e + close.length) === close) { if (open === '*' && L[s - 2] === '*' && L[s - 1] === '*' && L[e + 1] === '*') return 0; return 'out'; }
      const t = L.slice(s, e); if (t.length >= open.length + close.length && t.startsWith(open) && t.endsWith(close) && !(open === '*' && t.startsWith('**'))) return 'in';
      return 0;
    }
    wrapSel(lines, a, b, open, close) {
      if (cmp(a, b) === 0) { const L = lines[a.line]; let s = a.off, e = a.off; while (s > 0 && /[\w'’-]/.test(L[s - 1])) s--; while (e < L.length && /[\w'’-]/.test(L[e])) e++; a = { line: a.line, off: s }; b = { line: a.line, off: e }; }
      const segs = []; for (let l = a.line; l <= b.line; l++) { const s = l === a.line ? a.off : 0, e = l === b.line ? b.off : lines[l].length; if (e > s && !EMB.test(lines[l])) segs.push([l, s, e]); }
      if (!segs.length) { const L = lines[a.line]; lines[a.line] = L.slice(0, a.off) + open + close + L.slice(a.off); const c = { line: a.line, off: a.off + open.length }; return { lines, sel: { a: c, f: c } }; }
      const mode = this.wrapped(lines[segs[0][0]], segs[0][1], segs[0][2], open, close);
      let na = null, nb = null;
      segs.forEach(([l, s, e]) => {
        const L = lines[l];
        if (mode === 'out') { lines[l] = L.slice(0, s - open.length) + L.slice(s, e) + L.slice(e + close.length); var s2 = s - open.length, e2 = e - open.length; }
        else if (mode === 'in') { lines[l] = L.slice(0, s) + L.slice(s + open.length, e - close.length) + L.slice(e); s2 = s; e2 = e - open.length - close.length; }
        else { lines[l] = L.slice(0, s) + open + L.slice(s, e) + close + L.slice(e); s2 = s + open.length; e2 = e + open.length; }
        if (!na) na = { line: l, off: s2 }; nb = { line: l, off: e2 };
      });
      return { lines, sel: { a: na, f: nb } };
    }
    prefixSel(lines, a, b, fn) {
      for (let l = a.line; l <= b.line; l++) {
        if (EMB.test(lines[l])) continue;
        const old = lines[l]; lines[l] = fn(old); const d = lines[l].length - old.length;
        if (l === a.line) a = { line: l, off: Math.max(0, a.off + d) };
        if (l === b.line) b = { line: l, off: Math.max(0, b.off + d) };
      }
      return { lines, sel: { a, f: b } };
    }
    format(kind) {
      const n = this.cur; if (!n || this.mode !== 'edit') return;
      const s = this.getSel() || this.lastSel || (() => { const L = this.lines(); const c = { line: L.length - 1, off: L[L.length - 1].length }; return { a: c, f: c }; })();
      const [a, b] = ordered(s.a, s.f), lines = this.lines();
      let r;
      if (kind === 'B') r = this.wrapSel(lines, a, b, '**', '**');
      else if (kind === 'I') r = this.wrapSel(lines, a, b, '*', '*');
      else if (kind === 'link') r = this.wrapSel(lines, a, b, '[[', ']]');
      else if (kind === 'H') r = this.prefixSel(lines, a, b, (L) => { const m = L.match(/^(#{1,3}) /); return m ? L.slice(m[0].length) : '## ' + L.replace(/^(\s*)(- \[[ xX]\] |[-*+] )/, ''); });
      else if (kind === 'list') r = this.prefixSel(lines, a, b, (L) => /^(\s*)- \[[ xX]\] /.test(L) ? L.replace(/^(\s*)- \[[ xX]\] /, '$1- ') : /^(\s*)[-*+] /.test(L) ? L.replace(/^(\s*)[-*+] /, '$1') : '- ' + L.replace(/^#{1,3} /, ''));
      else if (kind === 'task') r = this.prefixSel(lines, a, b, (L) => /^(\s*)- \[[ xX]\] /.test(L) ? L.replace(/^(\s*)- \[[ xX]\] /, '$1') : /^(\s*)[-*+] /.test(L) ? L.replace(/^(\s*)[-*+] /, '$1- [ ] ') : '- [ ] ' + L.replace(/^#{1,3} /, ''));
      else if (kind === 'img') {
        const key = PHOTO_ORDER[(this.picN - 1) % 3], emb = `![photo-${this.picN++}.jpg](photo:${key})`;
        if (lines[b.line] === '') { lines.splice(b.line, 1, emb, ''); } else lines.splice(b.line + 1, 0, emb, '');
        const c = { line: (lines[b.line] === emb ? b.line : b.line + 1) + 1, off: 0 };
        r = { lines, sel: { a: c, f: c } };
      }
      if (r) this.commit(r.lines, r.sel, { force: true });
    }

    /* ----- editor events ----- */
    wireEditor() {
      const ed = this.ed, ttl = this.ttl;
      ed.addEventListener('keydown', (e) => {
        if (e.isComposing) return;
        const mod = e.metaKey || e.ctrlKey;
        if (e.key === 'Enter') { e.preventDefault(); this.holdType(); this.doEnter(); return; }
        if (mod && (e.key === 'b' || e.key === 'B')) { e.preventDefault(); this.format('B'); return; }
        if (mod && (e.key === 'i' || e.key === 'I')) { e.preventDefault(); this.format('I'); return; }
        if (mod && e.key.toLowerCase() === 'u') { e.preventDefault(); return; }
        if (mod && e.key.toLowerCase() === 'z') { e.preventDefault(); this.undo(e.shiftKey); return; }
        if (mod && e.key.toLowerCase() === 'y') { e.preventDefault(); this.undo(true); return; }
        if (!mod && (e.key.length === 1 || e.key === 'Backspace' || e.key === 'Delete')) this.holdType();
      });
      ed.addEventListener('beforeinput', (e) => { if (/^format|^insertFromDrop|^deleteByDrag/.test(e.inputType)) e.preventDefault(); });
      ed.addEventListener('input', (e) => { if (e.isComposing) return; this.onInput(); });
      ed.addEventListener('compositionend', () => this.onInput());
      ed.addEventListener('paste', (e) => {
        e.preventDefault(); const t = (e.clipboardData || window.clipboardData).getData('text/plain'); if (!t) return;
        const s = this.getSel(); if (!s) return; const [a, b] = ordered(s.a, s.f); const r = this.replace(this.lines(), a, b, t);
        this.commit(r.lines, r.sel, { force: true });
      });
      ed.addEventListener('drop', (e) => e.preventDefault());
      ed.addEventListener('click', (e) => {
        const t = e.target;
        const chip = t.closest && t.closest('[data-task]');
        if (chip) { const i = [...ed.childNodes].indexOf(chip.closest('.ln')); const L = this.lines(); L[i] = L[i].replace(/^(\s*)- \[([ xX])\] /, (m, sp, x) => `${sp}- [${x === ' ' ? 'x' : ' '}] `); this.commit(L, null); return; }
        const rm = t.closest && t.closest('[data-rm]');
        if (rm) { const i = [...ed.childNodes].indexOf(rm.closest('.ln')); const L = this.lines(); L.splice(i, 1); this.commit(L.length ? L : [''], null); return; }
        const wl = t.closest && t.closest('.wl');
        if (wl && getSelection().isCollapsed) this.follow(wl.dataset.link);
      });
      this.q('.pd-tail').addEventListener('click', () => { if (this.mode !== 'edit') return; const L = this.lines(); const c = { line: L.length - 1, off: L[L.length - 1].length }; this.setSel(c, c); });
      ttl.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); this.commitTitle(); const c = { line: 0, off: 0 }; this.setSel(c, c); } });
      ttl.addEventListener('input', () => {
        const n = this.cur; if (!n) return;
        n.title = ttl.textContent.replace(/\s+/g, ' ');
        this.q('.pd-ct .nt').textContent = n.title || 'Untitled';
        this.touchNote(n);
      });
      ttl.addEventListener('blur', () => this.commitTitle());
      this.scroller.addEventListener('scroll', () => { this.holdScroll = true; this.updatePill(); clearTimeout(this.timers.sc); this.timers.sc = setTimeout(() => { this.holdScroll = false; this.updatePill(); }, 450); }, { passive: true });
    }
    onInput() {
      const sel = this.getSel(); const lines = this.lines();
      this.commit(lines, sel, { typing: true });
    }
    commitTitle() {
      const n = this.cur; if (!n) return;
      let t = this.ttl.textContent.replace(/\s+/g, ' ').trim();
      if (!t) t = n.committed || 'Untitled';
      if (t === n.committed && t === n.title) { if (this.ttl.textContent !== t) this.ttl.textContent = t; return; }
      const old = n.committed; let c = 0;
      if (t.toLowerCase() !== old.toLowerCase()) for (const m of this.notes) m.body = m.body.replace(/\[\[([^\]\n]+)\]\]/g, (s, x) => (x.toLowerCase() === old.toLowerCase() ? (c++, `[[${t}]]`) : s));
      n.title = n.committed = t; this.ttl.textContent = t; this.q('.pd-ct .nt').textContent = t;
      if (c) { this.ed.innerHTML = n.body.split('\n').map((l) => lineHtml(l, (x) => this.exists(x))).join(''); this.toast(`Updated ${c} link${c > 1 ? 's' : ''} to “${t}”`); }
      this.renderLib();
    }
    holdType() { this.holdTyping = true; this.updatePill(); clearTimeout(this.timers.ty); this.timers.ty = setTimeout(() => { this.holdTyping = false; this.updatePill(); }, 1400); }

    /* ----- floating format pill ----- */
    wirePill() {
      const fp = this.q('.pd-fp');
      fp.addEventListener('pointerdown', (e) => e.preventDefault());
      fp.addEventListener('mousedown', (e) => e.preventDefault());
      fp.querySelectorAll('.f').forEach((b) => b.addEventListener('click', () => this.format(b.dataset.f)));
    }
    overlay() { return /lib-open|pal-open|set-open/.test(this.root.className) || !!this.q('.pd-menu'); }
    updatePill() {
      const show = !!this.cur && this.mode === 'edit' && !this.overlay() && !this.holdTyping && !this.holdScroll;
      this.q('.pd-fp').classList.toggle('hide', !show);
      if (show) this.pillState();
    }
    onSelectionChange() {
      const s = getSelection(); if (!s.rangeCount || !this.ed.contains(s.anchorNode)) return;
      const sel = this.getSel(); if (sel) this.lastSel = sel;
      if (sel && cmp(sel.a, sel.f) !== 0 && (this.holdTyping || this.holdScroll)) { this.holdTyping = false; this.holdScroll = false; clearTimeout(this.timers.ty); clearTimeout(this.timers.sc); this.updatePill(); }
      this.pillState();
    }
    pillState() {
      const s = this.getSel() || this.lastSel; if (!s || !this.cur) return;
      const [a, b] = ordered(s.a, s.f), L = this.lines(), line = L[a.line] || '';
      const set = (k, v) => { const el = this.q(`.pd-fp [data-f="${k}"]`); if (el) el.classList.toggle('on', !!v); };
      set('H', /^#{1,3} /.test(line)); set('list', /^\s*[-*+] (?!\[[ xX]\] )/.test(line)); set('task', /^\s*- \[[ xX]\] /.test(line));
      let ss = a.off, ee = b.off; if (a.line !== b.line || ss === ee) { const w = this.word(line, a.off); ss = w[0]; ee = w[1]; }
      set('B', ee > ss && this.wrapped(line, ss, ee, '**', '**')); set('I', ee > ss && this.wrapped(line, ss, ee, '*', '*')); set('link', ee > ss && this.wrapped(line, ss, ee, '[[', ']]'));
    }
    word(L, off) { let s = off, e = off; while (s > 0 && /[\w'’-]/.test(L[s - 1])) s--; while (e < L.length && /[\w'’-]/.test(L[e])) e++; return [s, e]; }

    keepVisible(box, el) {
      if (!box || !el) return;
      const b = box.getBoundingClientRect(), r = el.getBoundingClientRect(), sc = this.scale();
      if (r.bottom > b.bottom) box.scrollTop += (r.bottom - b.bottom) / sc + 4; else if (r.top < b.top) box.scrollTop -= (b.top - r.top) / sc + 4;
    }

    /* ----- library slide-over ----- */
    setLib(v) {
      if (v) { this.renderLib(); } this.root.classList.toggle('lib-open', v); this.updatePill();
      if (v) this.keepVisible(this.q('.pd-list'), this.q('.pd-list .nrow.sel'));
    }
    sorted(list) {
      const k = this.sort;
      return list.slice().sort((a, b) => k === 'title' ? a.title.localeCompare(b.title) : k === 'created' ? b.created - a.created : b.updated - a.updated);
    }
    renderLib() {
      const act = this.activeNotes(), tr = this.notes.filter((n) => n.trashed);
      this.q('.pd-f-all').className = 'pill pd-f-all' + (this.filter === 'all' ? ' on' : '');
      this.q('.pd-f-trash').className = 'pill pd-f-trash' + (this.filter === 'trash' ? ' on' : '');
      this.q('.pd-f-all').innerHTML = `Notes<span class="n">${act.length}</span>`;
      this.q('.pd-f-trash').innerHTML = `${I('trash', 14)}Trash<span class="n">${tr.length}</span>`;
      const row = (n, t) => `<div class="nrow${n.id === this.openId && !t ? ' sel' : ''}" data-id="${n.id}" tabindex="0" role="button"><div class="tx"><div class="tt">${n.pinned ? I('bm', 14, 1.5, true) : ''}<span>${esc(n.title || 'Untitled')}</span>${n.pub ? I('globe', 13) : ''}</div></div><div class="rt">${t ? `<button data-act="restore" aria-label="Restore ${esc(n.title)}" title="Restore">${I('undo', 17)}</button><button data-act="purge" aria-label="Delete ${esc(n.title)} for good" title="Delete for good">${I('x', 16)}</button>` : `<span class="dt">${dshort(n.updated)}</span>`}</div></div>`;
      let h = '';
      if (this.filter === 'trash') {
        h = tr.length ? `<div class="gh grp">Trash<span class="n">${tr.length}</span><span class="lnk" data-act="empty">Empty trash</span></div>` + this.sorted(tr).map((n) => row(n, true)).join('') : `<div class="pd-none">Trash is empty</div>`;
      } else {
        const pins = this.sorted(act.filter((n) => n.pinned)), rest = this.sorted(act.filter((n) => !n.pinned));
        if (pins.length) h += `<div class="gh grp">Pinned<span class="n">${pins.length}</span></div>` + pins.map((n) => row(n)).join('');
        if (rest.length) h += `<div class="gh grp">${pins.length ? 'Notes' : 'All notes'}<span class="n">${rest.length}</span></div>` + rest.map((n) => row(n)).join('');
        if (!h) h = `<div class="pd-none">No notes yet — tap + to write one</div>`;
      }
      this.q('.pd-list').innerHTML = h;
      const sv = this.q('.pd-s-sort .v'); if (sv) sv.textContent = { modified: 'Modified', created: 'Created', title: 'Title' }[this.sort];
      const st = this.q('.pd-s-trash .v'); if (st) st.textContent = tr.length + (tr.length === 1 ? ' note' : ' notes');
    }
    wireDrawer() {
      const list = this.q('.pd-list');
      let lp = null, longFired = false;
      list.addEventListener('click', (e) => {
        if (longFired) { longFired = false; return; }
        const act = e.target.closest('[data-act]'), row = e.target.closest('.nrow');
        if (act && act.dataset.act === 'empty') { this.notes = this.notes.filter((n) => !n.trashed); this.renderLib(); this.toast('Trash emptied'); return; }
        if (!row) return;
        const id = row.dataset.id;
        if (act) { e.stopPropagation(); return act.dataset.act === 'restore' ? this.restore(id) : this.purge(id); }
        const n = this.notes.find((x) => x.id === id);
        if (n && n.trashed) return this.toast('Restore it first (↺)');
        this.setLib(false); this.openNote(id);
      });
      list.addEventListener('keydown', (e) => { if (e.key === 'Enter' && e.target.classList.contains('nrow')) e.target.click(); });
      list.addEventListener('contextmenu', (e) => { const row = e.target.closest('.nrow'); if (!row) return; e.preventDefault(); this.rowMenu(row.dataset.id, e.clientX, e.clientY); });
      list.addEventListener('pointerdown', (e) => {
        if (e.pointerType === 'mouse') return; const row = e.target.closest('.nrow'); if (!row) return; const x = e.clientX, y = e.clientY;
        lp = setTimeout(() => { longFired = true; this.rowMenu(row.dataset.id, x, y); }, 520);
        const cancel = (ev) => { if (ev.type === 'pointermove' && Math.hypot(ev.clientX - x, ev.clientY - y) < 8) return; clearTimeout(lp); window.removeEventListener('pointermove', cancel); window.removeEventListener('pointerup', cancel); };
        window.addEventListener('pointermove', cancel); window.addEventListener('pointerup', cancel);
      });
    }

    /* ----- menus ----- */
    menu(items, x, y, anchorRight) {
      this.closeMenu();
      const back = document.createElement('div'); back.className = 'pd-mback'; back.addEventListener('pointerdown', (e) => { e.stopPropagation(); this.closeMenu(); });
      const m = document.createElement('div'); m.className = 'menu pd-menu'; m.setAttribute('role', 'menu');
      m.innerHTML = items.map((it, i) => it.sep ? '<div class="ms"></div>' : `<div class="mi${it.d ? ' d' : ''}${it.off ? ' off' : ''}" role="menuitem" data-i="${i}">${it.icon ? I(it.icon, 20) : '<span style="width:20px"></span>'}${esc(it.label)}${it.check ? `<span class="ck">${I('check', 16, 2)}</span>` : ''}</div>`).join('');
      m.addEventListener('click', (e) => { const mi = e.target.closest('.mi'); if (!mi) return; const it = items[+mi.dataset.i]; this.closeMenu(); it.run && it.run(); });
      this.root.append(back, m);
      const rr = this.root.getBoundingClientRect(), sc = this.scale();
      let left = (x - rr.left) / sc, top = (y - rr.top) / sc;
      const w = 230, h = items.length * 42 + 12;
      if (anchorRight) left -= w;
      left = Math.max(10, Math.min(left, this.root.offsetWidth - w - 10)); top = Math.max(60, Math.min(top, this.root.offsetHeight - h - 20));
      m.style.left = left + 'px'; m.style.top = top + 'px'; m.style.width = w + 'px';
      requestAnimationFrame(() => m.classList.add('in'));
      this.updatePill();
    }
    closeMenu() { this.root.querySelectorAll('.pd-menu,.pd-mback').forEach((e) => e.remove()); this.updatePill(); }
    noteMenu(btn) {
      const n = this.cur; if (!n) return;
      const r = btn.getBoundingClientRect();
      this.menu([
        { icon: 'bm', label: n.pinned ? 'Unpin' : 'Pin', run: () => this.pin(n.id) },
        { icon: 'globe', label: n.pub ? 'Make private' : 'Make public', run: () => this.setPublic(n.id) },
        { icon: 'share', label: 'Open in browser', off: !n.pub, run: () => this.toast('Opens the public page (fake)') },
        { icon: 'pdf', label: 'Export PDF', run: () => this.exportPdf() },
        { icon: 'edit', label: 'Rename', run: () => { this.ttl.focus(); const rg = document.createRange(); rg.selectNodeContents(this.ttl); const s = getSelection(); s.removeAllRanges(); s.addRange(rg); } },
        { icon: this.mode === 'edit' ? 'eye' : 'edit', label: this.mode === 'edit' ? 'Reading view' : 'Edit', run: () => this.toggleMode() },
        { sep: 1 },
        { icon: 'trash', label: 'Move to trash', d: 1, run: () => this.trash(n.id) },
      ], r.right, r.bottom, true);
    }
    rowMenu(id, x, y) {
      const n = this.notes.find((m) => m.id === id); if (!n) return;
      if (n.trashed) return this.menu([{ icon: 'undo', label: 'Restore', run: () => this.restore(id) }, { icon: 'x', label: 'Delete for good', d: 1, run: () => this.purge(id) }], x, y);
      this.menu([
        { icon: 'bm', label: n.pinned ? 'Unpin' : 'Pin', run: () => this.pin(id) },
        { icon: 'globe', label: n.pub ? 'Make private' : 'Make public', run: () => this.setPublic(id) },
        { icon: 'pdf', label: 'Export PDF', run: () => { const c = this.openId; this.exportPdfOf(n); } },
        { sep: 1 },
        { icon: 'trash', label: 'Move to trash', d: 1, run: () => this.trash(id) },
      ], x, y);
    }
    exportPdfOf(n) { this.toast(`Exported “${n.title}”.pdf (fake: nothing saved)`); }
    sortMenu(btn) {
      const r = btn.getBoundingClientRect();
      this.menu([['modified', 'Modified (new to old)'], ['created', 'Created (new to old)'], ['title', 'Title (A to Z)']].map(([k, l]) => ({ label: l, check: this.sort === k, run: () => { this.sort = k; this.renderLib(); } })), r.right, r.bottom, true);
    }
    toast(msg, action, fn) {
      const t = this.q('.pd-toast'); t.innerHTML = `<span>${esc(msg)}</span>${action ? `<b>${esc(action)}</b>` : ''}`;
      const b = t.querySelector('b'); if (b) b.onclick = () => { t.classList.remove('in'); fn(); };
      t.classList.add('in'); clearTimeout(this.timers.to); this.timers.to = setTimeout(() => t.classList.remove('in'), action ? 4500 : 2400);
    }

    /* ----- settings ----- */
    setSettings(v) { this.root.classList.toggle('set-open', v); if (v) { this.renderLib(); this.setSyncUi(); } this.updatePill(); }

    /* ----- command palette ----- */
    setPal(v) {
      const inp = this.q('.pd-pin');
      if (v) { this.closeMenu(); this.palQ = ''; inp.value = ''; this.palSel = 0; this.renderPal(); }
      this.root.classList.toggle('pal-open', v); this.updatePill();
      if (v) setTimeout(() => inp.focus({ preventScroll: true }), 30); else inp.blur();
    }
    actions() {
      const n = this.cur;
      const a = [{ id: 'new', icon: 'plus', label: 'New note', run: () => this.newNote() }];
      if (n) a.push(
        { id: 'pin', icon: 'bm', label: n.pinned ? 'Unpin this note' : 'Pin this note', run: () => this.pin(n.id) },
        { id: 'pub', icon: 'globe', label: n.pub ? 'Make private' : 'Make public', run: () => this.setPublic(n.id) },
        { id: 'pdf', icon: 'pdf', label: 'Export PDF', run: () => this.exportPdf() },
        { id: 'mode', icon: this.mode === 'edit' ? 'eye' : 'edit', label: this.mode === 'edit' ? 'Reading view' : 'Edit mode', run: () => this.toggleMode() },
        { id: 'del', icon: 'trash', label: 'Move to trash', run: () => this.trash(n.id) });
      a.push({ id: 'trash', icon: 'trash', label: 'Open trash', run: () => { this.filter = 'trash'; this.setLib(true); } },
        { id: 'set', icon: 'sliders', label: 'Settings', run: () => this.setSettings(true) },
        { id: 'sync', icon: 'cup', label: 'Sync now', run: () => this.syncNow() });
      return a;
    }
    palItems() {
      const q = this.palQ.trim(), ts = terms(q), items = [];
      if (!ts.length) {
        this.sorted(this.activeNotes()).slice(0, 4).forEach((n) => items.push({ g: 'Recent', kind: 'note', n, title: n.title, ex: plain(n.body).slice(0, 90), ts }));
        this.actions().forEach((a) => items.push({ g: 'Actions', kind: 'act', a, title: a.label, ts }));
        return items;
      }
      const hits = [];
      for (const n of this.activeNotes()) {
        const pb = plain(n.body), hay = (n.title + ' ' + pb).toLowerCase();
        if (!ts.every((t) => hay.includes(t))) continue;
        const inTitle = n.title.toLowerCase().includes(ts[0]);
        let ex = pb.slice(0, 90);
        if (!inTitle || ts.length > 1) { const i = pb.toLowerCase().indexOf(ts.find((t) => pb.toLowerCase().includes(t)) || ts[0]); const s = Math.max(0, i - 28); ex = (s > 0 ? '…' : '') + pb.slice(s, s + 96) + (s + 96 < pb.length ? '…' : ''); }
        hits.push({ n, rank: inTitle ? 0 : 1, ex });
      }
      hits.sort((x, y) => x.rank - y.rank || y.n.updated - x.n.updated).slice(0, 6).forEach((h) => items.push({ g: 'Notes', kind: 'note', n: h.n, title: h.n.title, ex: h.ex, ts }));
      this.actions().filter((a) => ts.every((t) => a.label.toLowerCase().includes(t))).forEach((a) => items.push({ g: 'Actions', kind: 'act', a, title: a.label, ts }));
      if (!this.notes.some((n) => !n.trashed && n.title.toLowerCase() === q.toLowerCase())) items.push({ g: 'Actions', kind: 'act', a: { icon: 'plus', run: () => this.createNamed(q) }, title: `New note “${q}”`, ts: [] });
      return items;
    }
    createNamed(t) { this.commitTitle(); const n = this.makeNote(t, ''); if (this.openId) this.history.push(this.openId); this.openId = n.id; this.show(); this.touchNote(n); }
    renderPal() {
      const items = (this.items = this.palItems());
      this.palSel = Math.max(0, Math.min(this.palSel, items.length - 1));
      let h = '', g = '';
      items.forEach((it, i) => {
        if (it.g !== g) { g = it.g; h += `<div class="pg">${g}</div>`; }
        const icon = it.kind === 'note' ? 'note' : it.a.icon;
        h += `<div class="pr${i === this.palSel ? ' on' : ''}" data-i="${i}" role="option"><span>${I(icon, 19)}</span><div class="pc"><div class="pt">${hl(it.title, it.ts)}</div>${it.kind === 'note' && it.ex ? `<div class="px">${hl(it.ex, it.ts)}</div>` : ''}</div><span class="d">${i === this.palSel ? '<span class="kc">↵</span>' : it.kind === 'note' ? dshort(it.n.updated) : ''}</span></div>`;
      });
      if (!items.length) h = '<div class="none">Nothing found</div>';
      this.q('.pd-pal .rl').innerHTML = h;
      this.keepVisible(this.q('.pd-pal .rl'), this.q('.pd-pal .pr.on'));
    }
    runPal(i) {
      const it = this.items[i]; if (!it) return;
      this.setPal(false); this.setLib(false);
      if (it.kind === 'note') this.openNote(it.n.id); else it.a.run();
    }
    wirePalette() {
      const inp = this.q('.pd-pin'), rl = this.q('.pd-pal .rl');
      inp.addEventListener('input', () => { this.palQ = inp.value; this.palSel = 0; this.renderPal(); });
      inp.addEventListener('keydown', (e) => {
        if (e.key === 'ArrowDown') { e.preventDefault(); this.palSel = Math.min(this.items.length - 1, this.palSel + 1); this.renderPal(); }
        else if (e.key === 'ArrowUp') { e.preventDefault(); this.palSel = Math.max(0, this.palSel - 1); this.renderPal(); }
        else if (e.key === 'Enter') { e.preventDefault(); this.runPal(this.palSel); }
      });
      rl.addEventListener('mousemove', (e) => { const r = e.target.closest('.pr'); if (r && +r.dataset.i !== this.palSel) { this.palSel = +r.dataset.i; rl.querySelectorAll('.pr').forEach((x) => { const on = +x.dataset.i === this.palSel; x.classList.toggle('on', on); x.querySelector('.d').innerHTML = on ? '<span class="kc">↵</span>' : (this.items[+x.dataset.i].kind === 'note' ? dshort(this.items[+x.dataset.i].n.updated) : ''); }); } });
      rl.addEventListener('click', (e) => { const r = e.target.closest('.pr'); if (r) this.runPal(+r.dataset.i); });
    }

    /* ----- edge swipe / drag the slide-over ----- */
    wireDrag() {
      const root = this.root, dr = this.q('.pd-drawer'), scr = this.q('.pd-scrim.lib'), edge = this.q('.pd-edge');
      const start = (e, fromOpen) => {
        if (e.button > 0) return;
        const target = e.currentTarget, sc = this.scale(), x0 = e.clientX, t0 = performance.now(), W = dr.offsetWidth, p0 = fromOpen ? 1 : 0;
        let moved = false, p = p0;
        const move = (ev) => {
          const dx = (ev.clientX - x0) / sc; if (!moved && Math.abs(dx) < 5) return; moved = true;
          p = Math.max(0, Math.min(1, p0 + dx / W)); root.classList.add('dragging');
          dr.style.transform = `translateX(${(p - 1) * 102}%)`; scr.style.opacity = p; scr.style.pointerEvents = 'auto';
        };
        const up = (ev) => {
          window.removeEventListener('pointermove', move); window.removeEventListener('pointerup', up); window.removeEventListener('pointercancel', up);
          root.classList.remove('dragging'); dr.style.transform = ''; scr.style.opacity = ''; scr.style.pointerEvents = '';
          if (!moved) { if (fromOpen && target === scr) this.setLib(false); return; }
          const v = (ev.clientX - x0) / sc / Math.max(1, performance.now() - t0);
          this.setLib(fromOpen ? !(p < 0.65 || v < -0.4) : (p > 0.35 || v > 0.4));
        };
        window.addEventListener('pointermove', move); window.addEventListener('pointerup', up); window.addEventListener('pointercancel', up);
      };
      edge.addEventListener('pointerdown', (e) => { if (!root.classList.contains('lib-open')) { this.renderLib(); start(e, false); } });
      dr.addEventListener('pointerdown', (e) => start(e, true));
      scr.addEventListener('pointerdown', (e) => start(e, true));
    }
  }

  /* ---------- page: frames, device toggle, shortcuts ---------- */
  const stage = document.getElementById('stage');
  const apps = {};
  const SIZE = { phone: [393, 852], pad: [1194, 834] };
  let mode = 'both';
  function mount() {
    stage.innerHTML = '';
    for (const k of ['phone', 'pad']) {
      const fig = document.createElement('figure'); fig.className = 'pdfig'; fig.dataset.k = k;
      fig.innerHTML = `<div class="scaler"></div><figcaption>${k === 'phone' ? 'iPhone 17 Pro' : 'iPad Pro 11″ (landscape)'}</figcaption>`;
      stage.appendChild(fig);
      apps[k] = new App(k, fig.querySelector('.scaler'));
    }
    ACTIVE = apps.pad; fit();
  }
  function resetApp(app) {
    const k = app.kind, fig = stage.querySelector(`.pdfig[data-k="${k}"]`), host = fig.querySelector('.scaler');
    Object.values(app.timers).forEach(clearTimeout);
    host.innerHTML = ''; apps[k] = new App(k, host); if (ACTIVE === app) ACTIVE = apps[k];
    window.__pd.apps = apps;
  }
  function fit() {
    const vis = ['phone', 'pad'].filter((k) => mode === 'both' || mode === k);
    const top = stage.getBoundingClientRect().top + scrollY, gap = 40;
    const availW = innerWidth - 48 - gap * (vis.length - 1), availH = innerHeight - top - 60;
    const sumW = vis.reduce((s, k) => s + SIZE[k][0] + 28, 0), maxH = Math.max(...vis.map((k) => SIZE[k][1] + 28));
    const s = Math.max(0.3, Math.min(1.2, availW / sumW, availH / maxH));
    stage.querySelectorAll('.pdfig').forEach((fig) => {
      const k = fig.dataset.k; fig.hidden = !vis.includes(k);
      const [w, h] = SIZE[k];
      fig.style.width = w * s + 28 + 'px'; fig.style.height = h * s + 28 + 22 + 'px';
      fig.querySelector('.scaler').style.transform = `scale(${s})`;
      fig.querySelector('figcaption').style.top = h * s + 28 + 4 + 'px';
    });
  }
  function markActive() { stage.querySelectorAll('.pdfig').forEach((f) => f.classList.toggle('active', apps[f.dataset.k] === ACTIVE)); }
  document.getElementById('seg').addEventListener('click', (e) => { const b = e.target.closest('button'); if (!b) return; mode = b.dataset.m; document.querySelectorAll('#seg button').forEach((x) => x.classList.toggle('on', x === b)); if (mode !== 'both') ACTIVE = apps[mode]; markActive(); fit(); });
  document.getElementById('reset').addEventListener('click', () => { mount(); markActive(); });
  addEventListener('resize', fit);
  document.addEventListener('keydown', (e) => {
    const app = (document.activeElement && Object.values(apps).find((a) => a.root.contains(document.activeElement))) || ACTIVE; if (!app) return;
    const editable = /^(INPUT|TEXTAREA)$/.test(e.target.tagName) || e.target.isContentEditable;
    if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'k') { e.preventDefault(); app.setPal(!app.root.classList.contains('pal-open')); return; }
    if (e.key === '/' && !editable && !e.metaKey && !e.ctrlKey) { e.preventDefault(); app.setPal(true); return; }
    if (e.key === 'Escape') {
      if (app.q('.pd-menu')) app.closeMenu(); else if (app.root.classList.contains('set-open')) app.setSettings(false); else if (app.root.classList.contains('pal-open')) app.setPal(false); else if (app.root.classList.contains('lib-open')) app.setLib(false);
    }
  });
  mount(); markActive();
  window.__pd = { apps, get mode() { return mode; } };
})();

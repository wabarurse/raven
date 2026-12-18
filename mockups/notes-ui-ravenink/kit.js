/* Shared pieces of every option: icons, sample notes, device frames, ravenink chrome, the note body, the keyboard. */
(function () {
  const K = (window.K = {});

  /* ---------- icons (ravenink's own path data, 24 box, 1.5 stroke, round caps) ---------- */
  K.I = (n, s = 22, sw = 1.5, fill = false) => {
    const d = window.ICONS[n];
    if (!d) throw new Error('no icon ' + n);
    const w = n === 'more' ? 2.2 : sw;
    return `<svg width="${s}" height="${s}" viewBox="0 0 24 24" fill="${fill ? 'currentColor' : 'none'}" stroke="currentColor" stroke-width="${w}" stroke-linecap="round" stroke-linejoin="round"><path d="${d}"/></svg>`;
  };
  const I = K.I;

  /* ---------- sample data (the same notes in every option) ---------- */
  K.notes = [
    { t: 'Trip to Lisbon', pin: 1, pub: 1, d: 'Today, 09:30', ds: 'Today', tasks: [1, 3], img: 1, pv: 'Flights booked for March. See Packing list and Budget 2027.', hit: 'Flights booked for March. See Packing list and Budget 2027. To do: Book flights, Reserve the hotel…' },
    { t: 'Budget 2027', pin: 1, d: 'Yesterday', ds: 'Yesterday', pv: 'Rent, food, travel. Spreadsheet lives in Trip to Lisbon.', hit: 'Rent, food, travel. Spreadsheet lives in Trip to Lisbon.' },
    { t: 'Packing list', d: 'Today, 09:00', ds: 'Today', tasks: [1, 3], pv: 'Passport, charger, camera. Back to Trip to Lisbon.', hit: 'Back to Trip to Lisbon.' },
    { t: 'Meeting notes', d: 'Yesterday', ds: 'Yesterday', tasks: [0, 2], pv: 'Agenda for the sync review. Send the summary. Follow up on the token rollout.' },
    { t: 'Reading list', d: 'Dec 16', ds: 'Earlier', pv: 'The Pragmatic Programmer, Designing Data-Intensive Applications, A Pattern Language.' },
    { t: 'Recipe: shakshuka', d: 'Dec 14', ds: 'Earlier', img: 1, pv: 'Eggs, tomatoes, peppers, cumin. 25 minutes.' },
    { t: 'Ideas', d: 'Dec 11', ds: 'Earlier', pv: 'A notes app with the ink look: black, white, grey.' },
    { t: 'new note (1)', d: 'Dec 9', ds: 'Earlier', pv: 'No text yet' },
  ];
  K.books = [
    { t: 'Maths', pages: 2, d: 'Today, 08:12', seed: 1 },
    { t: 'Sketches', pages: 1, d: 'Nov 14', seed: 2, light: 1 },
    { t: 'Lecture notes', pages: 14, d: 'Yesterday', seed: 3 },
    { t: 'Canvas', pages: 1, d: 'Nov 14', seed: 4 },
    { t: 'Journal', pages: 31, d: 'Dec 12', seed: 5 },
    { t: 'Project plan', pages: 6, d: 'Dec 8', seed: 6, light: 1 },
  ];

  /* ---------- the sample picture (a tram on a hill; content, so it keeps its colour) ---------- */
  K.photo = () => `<svg viewBox="0 0 400 230" preserveAspectRatio="xMidYMid slice"><defs><linearGradient id="sk" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#f3b27a"/><stop offset=".55" stop-color="#f6d9a8"/><stop offset="1" stop-color="#9dc0cf"/></linearGradient></defs><rect width="400" height="230" fill="url(#sk)"/><circle cx="300" cy="70" r="26" fill="#fff3d4"/><path d="M0 150 L70 105 L130 135 L200 90 L280 140 L340 110 L400 140 V230 H0Z" fill="#8a6f5a"/><path d="M0 175 L90 140 L170 170 L260 135 L400 180 V230 H0Z" fill="#5a4a40"/><rect x="120" y="150" width="120" height="44" rx="9" fill="#e5b82e"/><rect x="132" y="159" width="26" height="17" rx="2" fill="#2c3a44"/><rect x="166" y="159" width="26" height="17" rx="2" fill="#2c3a44"/><rect x="200" y="159" width="26" height="17" rx="2" fill="#2c3a44"/><circle cx="144" cy="198" r="6" fill="#222"/><circle cx="216" cy="198" r="6" fill="#222"/><path d="M140 150 L180 120 L225 150" stroke="#222" stroke-width="2" fill="none"/><rect y="200" width="400" height="30" fill="#3d3631"/></svg>`;

  /* ---------- handwriting covers for notebooks (E): seeded squiggles ---------- */
  K.ink = (seed, light) => {
    let s = seed * 9301 + 49297;
    const r = () => ((s = (s * 9301 + 49297) % 233280) / 233280);
    let p = '';
    const lines = 9 + (seed % 4);
    for (let i = 0; i < lines; i++) {
      const y = 22 + i * 17 + r() * 4, x0 = 14 + r() * 10, len = 40 + r() * 80;
      let d = `M${x0} ${y}`;
      for (let x = 0; x < len; x += 8) d += ` q4 ${-4 - r() * 4} 8 ${r() * 3 - 1.5}`;
      p += `<path d="${d}"/>`;
    }
    const stroke = light ? '#222' : '#fff';
    const blob = seed % 2 ? `<rect x="14" y="14" width="${46 + seed * 4}" height="26" fill="#00d1e0"/>` : '';
    return `<div class="ink"><svg viewBox="0 0 160 207" fill="none" stroke="${stroke}" stroke-width="1.4" stroke-linecap="round">${blob}${p}</svg></div>`;
  };

  /* ---------- frames ---------- */
  K.statusBar = (pad) => `<div class="sb"><span>${pad ? '9:41 AM &nbsp; Thu Dec 18' : '9:41'}</span><div class="island"></div><div class="r">${I('wifi', 16, 2)}<svg width="26" height="13" viewBox="0 0 26 13"><rect x=".5" y=".5" width="22" height="12" rx="3.5" fill="none" stroke="#fff" opacity=".5"/><rect x="2" y="2" width="19" height="9" rx="2" fill="#fff"/><rect x="23.5" y="4" width="2" height="5" rx="1" fill="#fff" opacity=".5"/></svg></div></div>`;
  K.dev = (kind, inner, bleed) => `<div class="dev ${kind}">${K.statusBar(kind === 'pad')}<div class="body${bleed ? ' bleed' : ''}">${inner}</div><div class="hi"></div></div>`;

  /* ---------- library header and pieces ---------- */
  K.round = (icon, o = {}) => `<div class="rb${o.solid ? ' solid' : ''}${o.sm ? ' sm' : ''}">${I(icon, o.size || 20, 1.6)}</div>`;
  K.search = (text, o = {}) => `<div class="srch${o.on ? ' on' : ''}"${o.w ? ` style="width:${o.w}px"` : ''}>${I('search', 18, 1.5)}${text ? `<span class="q">${text}${o.caret ? '<span class="caret"></span>' : ''}</span>` : `<span class="ph">${o.ph || 'Search notes'}</span>`}${text ? I('x', 14, 1.8) : ''}</div>`;
  K.pills = (items) => `<div class="pills">${items.map((p) => `<div class="pill${p[2] ? ' on' : ''}">${p[0]}${p[1] !== undefined ? `<span class="n">${p[1]}</span>` : ''}</div>`).join('')}</div>`;
  K.chip = (txt = 'Synced 2 min ago', off) => `<div class="chip${off ? ' off' : ''}"><i></i>${txt}</div>`;
  K.syncIcon = (n) => I(n.sync || 'cok', 15, 1.5);
  K.badges = (n) => `${n.pub ? I('globe', 15, 1.5) : ''}${n.img ? I('img', 15, 1.5) : ''}`;
  K.taskTxt = (n) => (n.tasks ? `${n.tasks[0]}/${n.tasks[1]} tasks` : '');

  /* A note as a miniature page: its first lines, drawn small on the cover's paper. */
  K.mini = (n) => {
    const body = {
      'Trip to Lisbon': `<p>Flights booked for <b>March</b>. See <u>Packing list</u> and <u>Budget 2027</u>.</p><h5>To do</h5><div class="tk"><b class="on"></b>Book flights</div><div class="tk"><b></b>Reserve the hotel</div><div class="tk"><b></b>Buy a rail pass</div><div class="ph">${K.photo()}</div>`,
      'Budget 2027': `<p>Rent, food, travel. Spreadsheet lives in <u>Trip to Lisbon</u>.</p><p>1. Rent<br>2. Food<br>3. Travel</p>`,
      'Packing list': `<div class="tk"><b></b>Passport</div><div class="tk"><b></b>Charger</div><div class="tk"><b class="on"></b>Camera</div><p>Back to <u>Trip to Lisbon</u>.</p>`,
      'Meeting notes': `<p>Agenda for the sync review.</p><div class="tk"><b></b>Send the summary</div><div class="tk"><b></b>Follow up on the token rollout</div>`,
      'Reading list': `<p>• The Pragmatic Programmer<br>• Designing Data-Intensive Applications<br>• A Pattern Language</p>`,
      'Recipe: shakshuka': `<p>Eggs, tomatoes, peppers, cumin. 25 minutes.</p><div class="ph">${K.photo()}</div><p>simmer 15 min</p>`,
      Ideas: `<p>A notes app with the ink look: black, white, grey.</p>`,
      'new note (1)': ``,
    }[n.t];
    return `<div class="mini"><h4>${n.t}</h4>${body}</div>`;
  };
  K.noteCard = (n, o = {}) => `<div class="card"><div class="cv">${K.mini(n)}${n.pin ? `<div class="bmk">${I('bm', 20, 1.5, true)}</div>` : ''}${n.img && o.badge ? `<div class="badge">IMG</div>` : ''}</div><div class="t">${n.t}</div><div class="m"><span class="tx">${n.d}${n.tasks ? ' · ' + K.taskTxt(n) : ''}</span>${n.pub ? I('globe', 15, 1.5) : ''}${I(n.sync || 'cok', 15, 1.5)}</div></div>`;
  K.bookCard = (b, o = {}) => `<div class="card"><div class="cv${b.light ? ' light' : ' grid'}">${K.ink(b.seed, b.light)}${o.typed ? `<div class="badge icon">${I('pen', 13, 1.8)}</div>` : ''}</div><div class="t">${b.t}</div><div class="m"><span class="tx">${b.pages} ${b.pages === 1 ? 'page' : 'pages'} · ${b.d}</span>${I('cok', 15, 1.5)}</div></div>`;

  /* highlight a term in a string */
  K.mark = (s, term) => (term ? s.replace(new RegExp('(' + term + ')', 'ig'), '<span class="hl">$1</span>') : s);

  /* ---------- keyboard ---------- */
  K.keyboard = (pad, key = 'search') => {
    const row = (s) => `<div class="kr">${[...s].map((c) => `<div class="k">${c}</div>`).join('')}</div>`;
    return `<div class="kbd${pad ? ' pad' : ''}">${row('qwertyuiop')}${row('asdfghjkl')}<div class="kr"><div class="k w">⇧</div>${[...'zxcvbnm'].map((c) => `<div class="k">${c}</div>`).join('')}<div class="k w">⌫</div></div><div class="kr"><div class="k w">123</div><div class="k sp"></div><div class="k go">${key}</div></div></div>`;
  };

  /* ---------- the note: Markdown text, shown as the native editor draws it ---------- */
  K.editor = (o = {}) => {
    const t = (txt, done) => `<div class="task${done ? ' done' : ''}"><div class="bx">${done ? I('check', 13, 2.6) : ''}</div><span>${txt}</span></div>`;
    return `<div class="ed${o.paper ? ' paper' : ''}" ${o.style ? `style="${o.style}"` : ''}>
      ${o.noTitle ? '' : `<div class="ttl">Trip to Lisbon</div>`}
      ${o.noMeta ? '' : `<div class="meta">Dec 18, 09:30 ${I('globe', 13)} public ${o.words ? ' · 126 words' : ''}</div>`}
      <p>Flights booked for <b><span class="mk">**</span>March<span class="mk">**</span></b>. See <span class="wl"><i>[[</i>Packing list<i>]]</i></span> and <span class="wl"><i>[[</i>Budget 2027<i>]]</i></span>.</p>
      <h2><span class="mk">## </span>To do</h2>
      ${t('Book flights', 1)}${t('Reserve the hotel')}${t('Buy a rail pass')}
      <div style="height:10px"></div>
      <div class="li"><i>•</i><span>Pastel de nata at Manteigaria</span></div>
      <div class="li"><i>•</i><span>Tram 28 early morning${o.cur ? '<span class="cur"></span>' : ''}</span></div>
      ${o.short ? '' : `<div class="emb"><div class="pic">${K.photo()}</div><div class="cap">${I('img', 15)} tram28.jpg · 1.2 MB</div></div>
      <blockquote>Go before the crowds arrive. <span class="lk">See the map</span></blockquote>
      <div class="pdfc">${I('pdf', 22)}<div>lisbon-guide.pdf<small>PDF · 3.4 MB · tap to open</small></div></div>`}
    </div>`;
  };

  /* ---------- ravenink notebook chrome, as note chrome ---------- */
  K.nav = (left, right, title, pad) => `<div class="nav">${left.map((i) => `<div class="ib${i[1] ? ' on' : ''}${i[2] ? ' off' : ''}">${I(i[0], 21, 1.5, i[3])}</div>`).join('')}<div class="sp"></div>${pad && title ? `<div class="ntitle">${title}${I('chev', 14, 2)}</div>` : ''}${right.map((i) => `<div class="ib${i[1] ? ' on' : ''}${i[2] ? ' off' : ''}">${I(i[0], 21, 1.5, i[3])}</div>`).join('')}</div>`;
  K.tabs = (list, active) => `<div class="tabs">${list.map((t, i) => `${i ? '<div class="sep"></div>' : ''}<div class="tab${i === active ? ' on' : ''}"><div class="x">${I('x', 15, 1.8)}</div><span>${t}</span></div>`).join('')}</div>`;
  K.tools = (a, active, extra) => `<div class="tools">${a.map((it) => (it === '|' ? '<div class="vs"></div>' : `<div class="slot${it === active ? ' on' : ''}">${K.fmt(it)}</div>`)).join('')}${extra || ''}</div>`;
  K.fmt = (k) => ({ H: '<span style="font-size:18px">H</span>', B: '<span style="font-weight:800">B</span>', i: '<span class="it">I</span>', list: I('list', 22, 1.5), task: I('task', 22, 1.5), link: I('link', 22, 1.5), img: I('img', 22, 1.5), pdf: I('pdf', 22, 1.5), clip: I('clip', 22, 1.5), code: I('code', 22, 1.5), quote: I('quote', 22, 1.5), find: I('find', 22, 1.5) }[k] || k);

  /* ---------- settings (ravenink's SettingsScreen: server, token, sync) ---------- */
  K.settingsFields = (o = {}) => `<div class="set">
    <div class="sec"><div class="sl">Server</div>
      <div class="fl"><label>Server address</label><div class="in">https://twozero-api.wq0x2e82a.com</div></div>
      <div class="fl"><label>API token</label><div class="in ph">Saved in the Keychain — type to replace</div></div>
      <div class="nt">The token goes in the Keychain of this device and is sent as a bearer token with every sync request.</div></div>
    <div class="sec"><div class="sl">Sync</div>
      <div style="display:flex;align-items:center;justify-content:space-between">${K.chip('Synced 2 min ago')}<div class="btn w">Sync now</div></div>
      <div class="nt">Last run: 3 received, 1 sent. Notes are kept on this device first and sent to the server in the background; nothing waits on the network.</div></div>
    ${o.extra || ''}
    <div class="sec"><div class="sl">Notes</div>
      <div class="srows"><div class="srow">${I('sort', 20)}Sort notes<span class="v">Modified</span></div><div class="srow">${I('trash', 20)}Trash<span class="v">2 notes</span><span class="ch">${I('chevr', 14, 2)}</span></div><div class="srow">${I('clip', 20)}Attachments<span class="v">3 files · 5.6 MB</span><span class="ch">${I('chevr', 14, 2)}</span></div></div></div>
  </div>`;

  K.settingsRows = () => `<div class="set" style="gap:22px">
    <div class="sec"><div class="sl">Server</div><div class="srows">
      <div class="srow">${I('cup', 20)}Server<span class="v">twozero-api.wq0x2e82a.com</span></div>
      <div class="srow">${I('lock', 20)}API token<span class="v">Saved in Keychain</span><span class="ch">${I('chevr', 14, 2)}</span></div></div></div>
    <div class="sec"><div class="sl">Sync</div><div class="srows">
      <div class="srow"><span class="chip"><i></i></span>Synced 2 min ago<span class="v" style="color:#fff;font-weight:600">Sync now</span></div>
      <div class="srow">${I('clock', 20)}Last run<span class="v">3 received · 1 sent</span></div></div></div>
    <div class="sec"><div class="sl">Notes</div><div class="srows">
      <div class="srow">${I('sort', 20)}Sort by<span class="v">Modified</span><span class="ch">${I('chevr', 14, 2)}</span></div>
      <div class="srow">${I('trash', 20)}Trash<span class="v">2</span><span class="ch">${I('chevr', 14, 2)}</span></div>
      <div class="srow">${I('clip', 20)}Attachments<span class="v">3</span><span class="ch">${I('chevr', 14, 2)}</span></div>
      <div class="srow">${I('pdf', 20)}Export PDF includes<span class="v">Pictures</span><span class="ch">${I('chevr', 14, 2)}</span></div></div></div>
    <div class="nt" style="padding:0 4px">Notes are kept on this device first and sent to the server in the background.</div>
  </div>`;

  /* the row-actions menu (long press on a note): bookmark, make public, export, trash */
  K.noteMenu = (style) => `<div class="menu" style="${style}"><div class="mi">${I('bm', 20)}Unpin</div><div class="mi">${I('globe', 20)}Make private</div><div class="mi">${I('share', 20)}Open in browser</div><div class="mi">${I('pdf', 20)}Export PDF</div><div class="ms"></div><div class="mi d">${I('trash', 20)}Move to trash</div></div>`;
  /* the note-actions menu (the … in the editor) */
  K.actionsMenu = (style) => `<div class="menu" style="${style}"><div class="mi">${I('find', 20)}Find in note</div><div class="mi">${I('clip', 20)}Attach photo, video or file</div><div class="mi">${I('bm', 20)}Remove bookmark</div><div class="mi">${I('globe', 20)}Make private</div><div class="mi">${I('share', 20)}Open in browser</div><div class="mi">${I('pdf', 20)}Export PDF</div><div class="ms"></div><div class="mi d">${I('trash', 20)}Delete</div></div>`;
})();

/* D  Editor first — the app opens on the last note; the library is a slide-over, search is a palette. */
(function () {
  const { I, dev, notes } = K;
  const base = (pad, o = {}) => `<div class="dnav"><div class="ib">${I('grid', 22)}</div><div class="ct">Trip to Lisbon<small>${pad ? '· saved' : ''}</small></div><div class="sp"></div><div class="ib">${I('search', 21)}</div><div class="ib">${I('eye', 21)}</div>${K.round('plus', { sm: 1, size: 18 })}<div style="width:10px"></div></div><div class="sep1"></div><div class="ground">${K.editor({ cur: 1, short: !pad && !o.long })}</div>${o.nofmt ? '' : `<div style="position:absolute;left:0;right:0;bottom:${pad ? 30 : 34}px;display:flex;justify-content:center"><div class="fmtpill">${['H', 'B', 'i', 'list', 'task', 'link', 'img', 'clip'].map((k, i) => `<div class="f${i === 0 ? ' on' : ''}">${K.fmt(k)}</div>`).join('')}</div></div>`}`;
  const drow = (n, sel) => `<div class="nrow${sel ? ' sel' : ''}"><div class="tx"><div class="tt">${n.pin ? I('bm', 14, 1.5, true) : ''}${n.t}</div></div><div class="rt"><span class="dt">${n.d.replace('Today, ', '')}</span></div></div>`;
  const drawer = (pad) => `<div class="drawer"><div class="dh"><div class="title-l">Notes</div><div class="sp"></div>${K.round('sort', { sm: 1, size: 17 })}${K.round('plus', { sm: 1, size: 18 })}</div><div style="padding:0 16px 10px">${K.search('', { ph: 'Search notes' })}</div><div class="pills" style="padding:0 16px 6px">${[['All', 8, 1], ['Pinned', 2], ['Files', 3]].map((p) => `<div class="pill${p[2] ? ' on' : ''}" style="height:30px;padding:0 13px;font-size:13px">${p[0]}<span class="n">${p[1]}</span></div>`).join('')}</div><div class="scroll" style="margin-top:4px">${notes.map((n, i) => drow(n, i === 0)).join('')}</div><div class="df">${K.chip('Synced 2 min ago')}${I('sliders', 22)}</div></div>`;
  const library = (pad) => `<div class="dev ${pad ? 'pad' : 'phone'}">${K.statusBar(pad)}<div class="body">${base(pad, { nofmt: 1 })}</div><div class="scrim" style="right:0"></div>${drawer(pad)}<div class="hi"></div></div>`;
  const editor = (pad) => dev(pad ? 'pad' : 'phone', base(pad, { long: 1 }));

  const palette = (pad) => {
    const hits = notes.filter((n) => n.hit).slice(0, 3);
    return `<div class="pal modal" style="${pad ? 'top:120px;width:640px' : 'top:70px;width:361px'};transform:translateX(-50%)" ><div class="ph">${I('search', 20)}<span style="flex:1;color:#fff">lisbon<span class="caret"></span></span><span class="kc">esc</span></div><div class="pg">Notes</div>${hits.map((n, i) => `<div class="pr${i === 0 ? ' on' : ''}">${I('note', 19)}<div style="min-width:0"><div style="white-space:nowrap">${K.mark(n.t, 'lisbon')}</div><div style="font-size:12px;color:var(--muted);white-space:nowrap;overflow:hidden;text-overflow:ellipsis;max-width:${pad ? 460 : 190}px">${K.mark(n.hit, 'Lisbon')}</div></div><span class="d">${i === 0 ? '<span class="kc">↵</span>' : n.d.replace('Today, ', '')}</span></div>`).join('')}<div class="pg">Files</div><div class="pr">${I('pdf', 19)}<div>${K.mark('lisbon-guide.pdf', 'lisbon')}</div><span class="d">3.4 MB</span></div><div class="pg">Actions</div><div class="pr">${I('plus', 19)}New note “lisbon”</div>${pad ? `<div class="hint"><span><span class="kc">↵</span> open</span><span><span class="kc">⌘↵</span> open in new tab</span><span><span class="kc">⌘N</span> new note</span></div>` : ''}</div>`;
  };
  const search = (pad) => `<div class="dev ${pad ? 'pad' : 'phone'}">${K.statusBar(pad)}<div class="body">${base(pad, { nofmt: 1 })}</div><div class="scrim"></div>${palette(pad)}${pad ? '' : K.keyboard(false)}<div class="hi"></div></div>`;

  const settings = (pad) => {
    const inner = `<div class="shead"><span>Settings</span><span class="dn">Done</span></div><div class="scroll">${K.settingsFields()}</div>`;
    return pad
      ? `<div class="dev pad">${K.statusBar(true)}<div class="body">${base(true, { nofmt: 1 })}</div><div class="scrim"></div><div style="position:absolute;right:0;top:0;bottom:0;width:520px;background:#000;border-left:1px solid var(--line);z-index:40;padding-top:24px;display:flex;flex-direction:column">${inner}</div><div class="hi"></div></div>`
      : `<div class="dev phone">${K.statusBar(false)}<div class="body">${base(false, { nofmt: 1 })}</div><div class="scrim"></div><div class="sheet" style="top:78px"><div class="gb"></div>${inner}</div><div class="hi"></div></div>`;
  };

  (window.OPTIONS = window.OPTIONS || []).push({
    id: 'd', letter: 'D', name: 'Editor first',
    idea: 'The app opens straight onto the last note — a writing app, not a file browser. The library slides over from the left (grid button / edge swipe), search is a command palette, settings is a sheet.',
    keeps: 'Everything (list with dates and pins, sort, filters Pinned / Files, search incl. attachments, [[links]] jump through the palette, sync chip, settings) — all one tap from the editor.',
    drops: 'A permanent library screen and covers; you lose the “scan the whole list at a glance” view (the drawer shows ~10 titles). Back-stack becomes “open another note”.',
    screens: { phone: { library: () => library(false), editor: () => editor(false), search: () => search(false), settings: () => settings(false) }, pad: { library: () => library(true), editor: () => editor(true), search: () => search(true), settings: () => settings(true) } },
  });
})();

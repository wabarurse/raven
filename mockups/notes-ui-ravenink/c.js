/* C  Tabs + sidebar — ravenink's open-note tabs; a tab bar (iPhone) / sidebar and three panes (iPad). */
(function () {
  const { I, dev, notes } = K;
  const tbar = (on) => `<div class="tbar">${[['note', 'Notes'], ['bm', 'Pinned'], ['search', 'Search'], ['clip', 'Files'], ['sliders', 'Settings']].map(([i, l]) => `<div class="ti${l === on ? ' on' : ''}">${I(i, 24, 1.5, l === on && i === 'bm')}<span>${l}</span></div>`).join('')}</div>`;
  const row = (n, sel, q) => `<div class="nrow${sel ? ' sel' : ''}" style="height:78px"><div class="tx"><div style="display:flex;align-items:center;gap:6px"><div class="tt" style="flex:1">${n.pin ? I('bm', 14, 1.5, true) : ''}${n.t}</div><span style="font-size:12px;color:var(--muted)">${n.d.replace('Today, ', '')}</span></div><div class="pv" style="white-space:normal;display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical;line-height:1.35">${q ? K.mark(n.hit || n.pv, q) : n.pv}</div></div></div>`;
  const phoneHead = (title, btns = '') => `<div class="libhead" style="padding-bottom:6px"><div class="title-l">${title}</div><div class="sp"></div><div class="btns">${btns}</div></div>`;
  const side = (on, rail) => rail
    ? `<div class="side rail"><div class="it" style="margin-bottom:14px;color:#fff">${I('sidebar', 22)}</div>${[['note', 'Notes'], ['bm', 'Pinned'], ['search', 'Search'], ['clip', 'Files'], ['trash', 'Trash']].map(([i, l]) => `<div class="it${l === on ? ' on' : ''}">${I(i, 21)}</div>`).join('')}<div class="foot" style="border:0;align-items:center"><div class="it">${I('sliders', 21)}</div></div></div>`
    : `<div class="side"><div class="brand">raven<span style="color:var(--muted)">${I('sidebar', 20)}</span></div>${[['note', 'Notes', 8], ['bm', 'Pinned', 2], ['search', 'Search'], ['clip', 'Files', 3], ['trash', 'Trash', 2]].map(([i, l, c]) => `<div class="it${l === on ? ' on' : ''}">${I(i, 20)}${l}${c !== undefined ? `<span class="c">${c}</span>` : ''}</div>`).join('')}<div class="gp">Open</div>${['Trip to Lisbon', 'Packing list', 'Budget 2027'].map((t, i) => `<div class="it" style="height:36px;font-size:14px;${i === 0 ? 'color:#fff' : ''}">${I('note', 17)}${t}</div>`).join('')}<div class="foot">${K.chip('Synced 2 min ago')}<div class="it" style="padding:0;height:34px">${I('sliders', 20)}Settings</div></div></div>`;
  const edcol = (o = {}) => `<div class="edcol">${K.nav(o.back ? [['back']] : [['grid']], [['undo', 0, 1], ['redo', 0, 1], ['bm', 1, 0, 1], ['eye'], ['more']], 'Trip to Lisbon', true)}${K.tabs(['Trip to Lisbon', 'Packing list', 'Budget 2027'], 0)}<div class="ground">${K.editor({ cur: 1, short: o.short, style: o.narrow ? 'width:600px' : '' })}</div></div>`;
  const listcol = (o = {}) => `<div class="listcol"><div class="lh"><div class="title-l">${o.title || 'Notes'}</div><div class="sp"></div>${K.round('sort', { sm: 1, size: 17 })}${K.round('plus', { sm: 1, size: 18 })}</div>${o.q !== undefined ? `<div style="padding:0 16px 10px">${K.search(o.q, { on: 1, caret: 1 })}</div>` : ''}<div class="scroll">${o.rows.join('')}</div></div>`;

  const library = (pad) => pad
    ? dev('pad', `<div class="hsplit">${side('Notes')}${listcol({ rows: notes.map((n, i) => row(n, i === 0)) })}${edcol({ short: 1, narrow: 1 })}</div>`)
    : dev('phone', `${phoneHead('Notes', K.round('sort', { size: 19 }) + K.round('plus'))}<div class="synrow" style="padding-bottom:6px">${K.chip('Synced 2 min ago')}</div><div class="scroll">${notes.map((n) => row(n)).join('')}</div>${tbar('Notes')}`);

  const editor = (pad) => pad
    ? dev('pad', `<div class="hsplit">${side('Notes', 1)}<div class="edcol">${K.nav([['sidebar'], ['share']], [['undo', 0, 1], ['redo', 0, 1], ['bm', 1, 0, 1], ['eye'], ['more']], 'Trip to Lisbon', true)}${K.tabs(['Trip to Lisbon', 'Packing list', 'Budget 2027', 'Meeting notes'], 0)}${K.tools(['H', 'B', 'i', '|', 'list', 'task', 'link', 'quote', 'code', '|', 'img', 'pdf'], 'H')}<div class="ground">${K.editor({ cur: 1 })}</div></div></div>`)
    : dev('phone', `${K.nav([['back']], [['undo', 0, 1], ['redo', 0, 1], ['bm', 1, 0, 1], ['more']], '', false)}${K.tabs(['Trip to Lis…', 'Packing…', 'Budget…'], 0)}<div class="ground">${K.editor({ cur: 1, short: 1 })}</div><div class="fmtbar" style="position:absolute;left:0;right:0;bottom:0;height:78px;align-items:flex-start;padding-top:4px">${['H', 'B', 'i', 'list', 'task', 'link', 'img', 'clip'].map((k, i) => `<div class="f${i === 0 ? ' on' : ''}" style="height:44px">${K.fmt(k)}</div>`).join('')}</div>`);

  const search = (pad) => {
    const hits = notes.filter((n) => n.hit).slice(0, 3);
    return pad
      ? dev('pad', `<div class="hsplit">${side('Search')}${listcol({ title: 'Search', q: 'lisbon', rows: [`<div class="gh">Notes<span class="n">3</span></div>`, ...hits.map((n, i) => row(n, i === 0, 'Lisbon')), `<div class="gh">Files<span class="n">1</span></div><div class="nrow"><div class="tx"><div class="tt">${I('pdf', 18)}<span>${K.mark('lisbon-guide.pdf', 'lisbon')}</span></div><div class="pv">PDF · 3.4 MB</div></div></div>`] })}${edcol({ short: 1, narrow: 1 })}</div>`)
      : dev('phone', `<div class="libhead" style="padding-bottom:10px;flex-wrap:nowrap"><div style="flex:1;min-width:0">${K.search('lisbon', { on: 1, caret: 1 })}</div><div class="cancel">Cancel</div></div><div class="scroll"><div class="gh">Notes<span class="n">3</span></div>${hits.map((n) => row(n, 0, 'Lisbon')).join('')}<div class="gh">Files<span class="n">1</span></div><div class="nrow"><div class="tx"><div class="tt">${I('pdf', 18)}<span>${K.mark('lisbon-guide.pdf', 'lisbon')}</span></div><div class="pv">PDF · 3.4 MB</div></div></div></div>${K.keyboard(false)}`);
  };

  const settings = (pad) => pad
    ? `<div class="dev pad">${K.statusBar(true)}<div class="body"><div class="hsplit">${side('Notes')}${listcol({ rows: notes.map((n, i) => row(n, i === 0)) })}${edcol({ short: 1, narrow: 1 })}</div></div><div class="scrim"></div><div class="modal" style="width:640px;height:700px"><div class="shead"><span>Settings</span><span class="dn">Done</span></div><div class="scroll">${K.settingsFields()}</div></div><div class="hi"></div></div>`
    : dev('phone', `${phoneHead('Settings')}<div class="scroll">${K.settingsFields()}</div>${tbar('Settings')}`);

  (window.OPTIONS = window.OPTIONS || []).push({
    id: 'c', letter: 'C', name: 'Tabs + sidebar',
    idea: 'Navigation like ravenink’s tab row: open notes are tabs across the top; iPhone gets a five-item tab bar (Notes · Pinned · Search · Files · Settings), iPad gets a sidebar + list + editor, with the sidebar collapsing to a rail.',
    keeps: 'Every list and place raven native has (notes, bookmarks, search, attachments, trash) becomes a first-class destination; the footer’s settings and sync move to the sidebar foot / Settings tab.',
    drops: 'ravenink’s cover wall and big search capsule in the library header (search is a tab); the single “notes” pane with icon buttons for places.',
    screens: { phone: { library: () => library(false), editor: () => editor(false), search: () => search(false), settings: () => settings(false) }, pad: { library: () => library(true), editor: () => editor(true), search: () => search(true), settings: () => settings(true) } },
  });
})();

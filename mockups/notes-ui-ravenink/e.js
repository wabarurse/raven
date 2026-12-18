/* E  Siblings — notes and handwritten notebooks live in one library, one tab row, one search. */
(function () {
  const { I, dev, notes, books } = K;
  const tg = (kind) => `<div class="tg">${kind === 'note' ? I('note', 13, 1.8) : I('pen', 13, 1.8)}</div>`;
  const noteC = (n) => `<div class="card"><div class="cv">${K.mini(n)}${tg('note')}${n.pin ? `<div class="bmk">${I('bm', 20, 1.5, true)}</div>` : ''}</div><div class="t">${n.t}</div><div class="m"><span class="tx">${n.d}</span>${n.pub ? I('globe', 15) : ''}${I('cok', 15)}</div></div>`;
  const bookC = (b) => `<div class="card"><div class="cv${b.light ? ' light' : ' grid'}">${K.ink(b.seed, b.light)}${tg('book')}${b.t === 'Sketches' ? `<div class="bmk" style="color:#000">${I('bm', 20, 1.5, true)}</div>` : ''}</div><div class="t">${b.t}</div><div class="m"><span class="tx">${b.pages} ${b.pages === 1 ? 'page' : 'pages'} · ${b.d}</span>${I('cok', 15)}</div></div>`;
  const mix = () => [noteC(notes[0]), bookC(books[0]), noteC(notes[1]), bookC(books[1]), noteC(notes[2]), bookC(books[2]), noteC(notes[3]), bookC(books[4]), noteC(notes[4]), bookC(books[5])];
  const hdr = (pad, o = {}) => `<div class="libhead"><div class="title-l">${o.title || 'Library'}</div><div class="sp"></div>${pad ? K.search(o.q, { on: !!o.q, caret: !!o.q }) : ''}<div class="btns">${K.round('sort', { size: 19 })}${K.round('sliders')}${K.round('plus')}</div>${pad ? '' : K.search(o.q, { on: !!o.q, caret: !!o.q })}</div>`;
  const segs = (on = 0, pad) => { const p = [['All', 14], ['Notes', 8], ['Notebooks', 6], ['Bookmarked', 3]]; return pad ? `<div class="synrow">${K.pills(p.map((x, i) => [...x, i === on]))}<div class="sp"></div>${K.chip('Synced 2 min ago')}</div>` : `${K.pills(p.map((x, i) => [...x, i === on]))}<div class="synrow">${K.chip('Synced 2 min ago')}</div>`; };
  const newMenu = (style) => `<div class="menu" style="${style}"><div class="mi">${I('note', 20)}New note<span class="sc">⌘N</span></div><div class="mi">${I('pen', 20)}New notebook<span class="sc">⇧⌘N</span></div><div class="ms"></div><div class="mi">${I('scan', 20)}Scan pages</div><div class="mi">${I('pdf', 20)}Import PDF or Goodnotes</div></div>`;

  const library = (pad) => dev(pad ? 'pad' : 'phone', `${hdr(pad)}${segs(0, pad)}<div class="scroll"><div class="wall">${mix().slice(0, pad ? 10 : 6).join('')}</div></div>`);

  const noteSide = (pad) => `<div class="edcol">${K.nav([['back'], ['grid'], ['share']], [['undo', 0, 1], ['redo', 0, 1], ['bm', 1, 0, 1], ['eye'], ['more']], pad ? 'Trip to Lisbon' : '', pad)}${K.tabsT(pad)}${K.tools(['H', 'B', 'i', '|', 'list', 'task', 'link', '|', 'img', 'pdf'], 'H')}<div class="ground"><div class="sheetpage" style="${pad ? 'width:auto;margin:14px' : ''}">${K.editor({ paper: 1, cur: 1, short: !pad, style: pad ? 'width:auto;padding:24px 28px' : '' })}</div></div></div>`;
  K.tabsT = (pad) => `<div class="tabs">${[['note', 'Trip to Lisbon'], ['book', 'Maths'], ['note', 'Packing list'], ['book', 'Sketches']].slice(0, pad ? 4 : 3).map(([k, t], i) => `${i ? '<div class="sep"></div>' : ''}<div class="tab${i === 0 ? ' on' : ''}"><div class="x">${I('x', 15, 1.8)}</div><span class="typeg" style="border:0;width:16px">${k === 'note' ? I('note', 14, 1.6) : I('pen', 14, 1.6)}</span><span>${pad ? t : t.split(' ')[0]}</span></div>`).join('')}</div>`;

  const editor = (pad) => {
    if (!pad) return dev('phone', `${K.nav([['back'], ['grid'], ['share']], [['undo', 0, 1], ['redo', 0, 1], ['bm', 1, 0, 1], ['more']], '', false)}${K.tabsT(false)}${K.tools(['H', 'B', 'i', '|', 'list', 'task', 'link', '|', 'img'], 'H')}<div class="ground"><div class="sheetpage">${K.editor({ paper: 1, cur: 1, short: 1 })}</div></div>`);
    const page = `<div class="edcol" style="border-left:1px solid var(--line)">${K.nav([['grid']], [['undo'], ['redo', 0, 1], ['bm'], ['newpage']], 'Maths', true)}<div class="tools">${['pen', 'er', 'las', 'img'].map((t, i) => `<div class="slot${i === 0 ? ' on' : ''}">${I(t, 22)}</div>`).join('')}<div class="vs"></div><div class="slot" style="width:100px"><svg width="40" height="6"><rect y="2" width="40" height="2" fill="#fff"/></svg></div><div class="vs"></div>${['#fff', '#f9a77a', '#ff5f4a', '#4cb0ff'].map((c, i) => `<div style="width:26px;height:26px;border-radius:50%;background:${c};margin:0 6px;${i === 0 ? 'box-shadow:0 0 0 2px #000,0 0 0 3.5px #fff' : ''}"></div>`).join('')}</div><div class="ground" style="display:flex;justify-content:center;padding-top:14px"><div style="width:360px;height:600px;background:var(--paper);background-image:linear-gradient(rgba(255,255,255,.05) 1px,transparent 1px),linear-gradient(90deg,rgba(255,255,255,.05) 1px,transparent 1px);background-size:14px 14px;position:relative;box-shadow:0 6px 24px rgba(0,0,0,.6)">${K.ink(1, 0).replace('viewBox="0 0 160 207"', 'viewBox="0 0 160 207" preserveAspectRatio="none"')}</div><div class="pagepill">1 <span class="d">of 2</span></div></div></div>`;
    return dev('pad', `${K.tabsT(true).replace('class="tabs"', 'class="tabs" style="flex:none"')}<div style="display:flex;flex:1;min-height:0"><div style="flex:1;display:flex;flex-direction:column;min-width:0">${K.nav([['back'], ['grid']], [['undo', 0, 1], ['redo', 0, 1], ['bm', 1, 0, 1], ['eye'], ['more']], 'Trip to Lisbon', true)}${K.tools(['H', 'B', 'i', '|', 'list', 'task', 'link', '|', 'img', 'pdf'], 'H')}<div class="ground"><div class="sheetpage" style="width:auto;margin:14px">${K.editor({ paper: 1, cur: 1, short: 1, style: 'width:auto;padding:24px 28px' })}</div></div></div><div style="flex:1;display:flex;flex-direction:column;min-width:0">${page.replace('class="edcol" style="border-left:1px solid var(--line)"', 'class="edcol" style="border-left:1px solid var(--line);flex:1"')}</div></div>`);
  };

  const search = (pad) => {
    const hits = [noteC(notes[0]), noteC(notes[1]), bookC({ ...books[1], t: 'Lisbon sketches' }), noteC(notes[2])];
    return dev(pad ? 'pad' : 'phone', `${hdr(pad, { q: 'lisbon' })}${pad ? `<div class="synrow">${K.pills([['All', 4, 1], ['Notes', 3], ['Notebooks', 1]])}</div>` : `${K.pills([['All', 4, 1], ['Notes', 3], ['Notebooks', 1]])}<div style="height:12px"></div>`}<div class="scroll"><div class="wall">${hits.join('')}</div></div>${K.keyboard(pad)}`);
  };

  const settings = (pad) => {
    const extra = `<div class="sec"><div class="sl">Notebooks</div><div class="srows"><div class="srow">${I('pen', 20)}Draw with Pencil only<span class="switch on"></span></div><div class="srow">${I('tpl', 20)}New page template<span class="v">Grid, dark</span><span class="ch">${I('chevr', 14, 2)}</span></div><div class="srow">${I('doc', 20)}Import from ravenh / Goodnotes<span class="ch" style="margin-left:auto">${I('chevr', 14, 2)}</span></div></div></div>`;
    const inner = `<div class="shead"><span>Settings</span><span class="dn">Done</span></div><div class="scroll">${K.settingsFields({ extra })}</div>`;
    if (!pad) return dev('phone', inner);
    return `<div class="dev pad">${K.statusBar(true)}<div class="body">${hdr(true)}${segs(0, true)}<div class="scroll"><div class="wall">${mix().join('')}</div></div></div><div class="scrim"></div><div class="modal" style="width:640px;height:760px">${inner}</div><div class="hi"></div></div>`;
  };

  const plusMenu = (pad) => (pad
    ? `<div class="dev pad">${K.statusBar(true)}<div class="body">${hdr(true)}${segs(0, true)}<div class="scroll"><div class="wall">${mix().join('')}</div></div></div><div class="scrim" style="background:rgba(0,0,0,.35)"></div>${newMenu('right:34px;top:96px')}<div class="hi"></div></div>`
    : `<div class="dev phone">${K.statusBar(false)}<div class="body">${hdr(false)}${segs(0, false)}<div class="scroll"><div class="wall">${mix().slice(0, 4).join('')}</div></div></div><div class="scrim" style="background:rgba(0,0,0,.35)"></div>${newMenu('right:16px;top:112px')}<div class="hi"></div></div>`);

  (window.OPTIONS = window.OPTIONS || []).push({
    id: 'e', letter: 'E', name: 'Siblings',
    idea: 'One library, one tab row, one search for both apps’ content: notes show their text as a cover, notebooks their ink, each with a small type glyph; + offers New note / New notebook. On iPad a note and a notebook page can sit side by side.',
    keeps: 'All of A (cover wall, tabs, tasks, [[links]], embeds, sync chip, settings) plus ravenink’s notebook screens untouched; the two apps could later share one shell.',
    drops: 'raven native stops being a stand-alone notes app: Settings gains a Notebooks section, and the filters gain a Notebooks pill. Biggest change, biggest payoff — a note could embed a notebook page.',
    screens: { phone: { library: () => library(false), editor: () => editor(false), search: () => search(false), settings: () => settings(false), menu: () => plusMenu(false) }, pad: { library: () => library(true), editor: () => editor(true), search: () => search(true), settings: () => settings(true), menu: () => plusMenu(true) } },
  });
})();

/* A  Cover wall — ravenink's library, with notes as covers. */
(function () {
  const { I, dev, notes } = K;
  const hdr = (pad, o = {}) => `<div class="libhead"><div class="title-l">${o.title || 'Notes'}</div><div class="sp"></div>${pad ? K.search(o.q, { on: !!o.q, caret: !!o.q }) : ''}<div class="btns">${K.round('sort', { size: 19 })}${K.round('trash', { size: 19 })}${K.round('sliders')}${K.round('plus')}</div>${pad ? '' : K.search(o.q, { on: !!o.q, caret: !!o.q })}</div>`;
  const sects = (pad, on = 0) => (pad
    ? `<div class="synrow">${K.pills([['Notes', 8, on === 0], ['Pinned', 2, on === 1], ['Attachments', 3, on === 2]])}<div class="sp"></div>${K.chip('Synced 2 min ago')}</div>`
    : `${K.pills([['Notes', 8, on === 0], ['Pinned', 2, on === 1], ['Attachments', 3, on === 2]])}<div class="synrow">${K.chip('Synced 2 min ago')}</div>`);
  const library = (pad) => dev(pad ? 'pad' : 'phone', `${hdr(pad)}${sects(pad)}<div class="scroll"><div class="wall">${notes.slice(0, pad ? 8 : 6).map((n) => K.noteCard(n)).join('')}</div></div>`);

  const editor = (pad) => {
    const tabs = ['Trip to Lisbon', 'Packing list', 'Budget 2027'];
    const nav = pad
      ? K.nav([['back'], ['grid'], ['share']], [['undo', 0, 1], ['redo', 0, 1], ['bm', 1, 0, 1], ['eye'], ['more']], 'Trip to Lisbon', true)
      : K.nav([['back'], ['grid'], ['share']], [['undo', 0, 1], ['redo', 0, 1], ['bm', 1, 0, 1], ['eye'], ['more']], '', false);
    return dev(pad ? 'pad' : 'phone', `${nav}${K.tabs(pad ? tabs : ['Trip to Lis…', 'Packing…', 'Budget…'], 0)}${K.tools(['H', 'B', 'i', '|', 'list', 'task', 'link', '|', 'img', 'pdf'], 'H')}<div class="ground"><div class="sheetpage">${K.editor({ paper: 1, cur: 1, noTitle: 0, short: !pad })}</div><div class="pagepill">126<span class="d">words</span></div></div>`);
  };

  const search = (pad) => {
    const res = notes.filter((n) => n.hit).slice(0, 3);
    const card = (n) => `<div class="card"><div class="cv">${K.mini(n)}${n.pin ? `<div class="bmk">${I('bm', 20, 1.5, true)}</div>` : ''}</div><div class="t">${n.t}</div><div class="exc">${K.mark(n.hit, 'Lisbon')}</div></div>`;
    return dev(pad ? 'pad' : 'phone', `${hdr(pad, { q: 'lisbon' })}<div class="synrow">${K.pills([['3 notes', undefined, 1], ['1 attachment']])}</div><div class="scroll"><div class="wall">${res.map(card).join('')}</div></div>${K.keyboard(pad)}`);
  };

  const settings = (pad) => {
    const inner = `<div class="shead"><span>Settings</span><span class="dn">Done</span></div><div class="scroll">${K.settingsFields()}</div>`;
    if (!pad) return dev('phone', inner);
    return `<div class="dev pad">${K.statusBar(true)}<div class="body">${hdr(true)}${sects(true)}<div class="scroll"><div class="wall">${notes.map((n) => K.noteCard(n)).join('')}</div></div></div><div class="scrim"></div><div class="modal" style="width:640px;height:700px">${inner}</div><div class="hi"></div></div>`;
  };

  (window.OPTIONS = window.OPTIONS || []).push({
    id: 'a', letter: 'A', name: 'Cover wall',
    idea: 'Exactly ravenink’s library: a wall of covers, each note drawn as a miniature first page; the editor is ravenink’s notebook screen with open-note tabs and a format row where the pen row sits.',
    keeps: 'Notes list with dates and pins (pin = bookmark ribbon), search, [[links]], tasks, picture and PDF embeds, Markdown text, sync status (chip), settings, make public, PDF export, long-press actions.',
    drops: 'The dense one-line list (you see ~6–10 notes per screen, not 14); the footer bar; violet accent (now white).',
    screens: { phone: { library: () => library(false), editor: () => editor(false), search: () => search(false), settings: () => settings(false) }, pad: { library: () => library(true), editor: () => editor(true), search: () => search(true), settings: () => settings(true) } },
  });
})();

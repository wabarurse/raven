/* B  Dense list — ravenink chrome, a plain list (phone) / table (iPad). */
(function () {
  const { I, dev, notes } = K;
  const groups = () => [['Pinned', notes.filter((n) => n.pin)], ['Today', notes.filter((n) => !n.pin && n.ds === 'Today')], ['Yesterday', notes.filter((n) => !n.pin && n.ds === 'Yesterday')], ['Earlier', notes.filter((n) => !n.pin && n.ds === 'Earlier')]];
  const hdr = (pad, o = {}) => `<div class="libhead"><div class="title-l">${o.title || 'Notes'}</div><div class="sp"></div>${pad ? K.search(o.q, { on: !!o.q, caret: !!o.q, w: 300 }) : ''}${o.cancel ? '<div class="cancel">Cancel</div>' : `<div class="btns">${K.round('sort', { size: 19 })}${K.round('sliders')}${K.round('plus')}</div>`}${pad ? '' : K.search(o.q, { on: !!o.q, caret: !!o.q })}</div>`;
  const pills = (pad, on = 0) => `<div class="${pad ? 'synrow' : ''}">${K.pills([['All', 8, on === 0], ['Pinned', 2, on === 1], ['Attachments', 3, on === 2], ['Trash', 2, on === 3]])}${pad ? `<div class="sp"></div>${K.chip('Synced 2 min ago')}` : ''}</div>${pad ? '' : `<div class="synrow">${K.chip('Synced 2 min ago')}</div>`}`;
  const prow = (n, sel) => `<div class="nrow${sel ? ' sel' : ''}"><div class="tx"><div class="tt">${n.pin ? I('bm', 14, 1.5, true) : ''}${n.t}</div><div class="pv">${n.pv}</div></div><div class="rt"><span class="dt">${n.d.replace('Today, ', '')}</span><span class="fs">${n.pub ? I('globe', 15) : ''}${n.img ? I('img', 15) : ''}${I(n.sync || 'cok', 15)}</span></div></div>`;
  const trow = (n, sel) => `<div class="tbl${sel ? ' sel' : ''}"><div class="tt">${n.pin ? I('bm', 15, 1.5, true) : '<span style="width:15px"></span>'}${n.t}</div><div class="pv">${n.pv}</div><div class="tprog">${n.tasks ? `<i><b style="width:${(n.tasks[0] / n.tasks[1]) * 100}%"></b></i>${n.tasks[0]}/${n.tasks[1]}` : ''}</div><div class="dt">${n.d}</div><div class="fs">${n.pub ? I('globe', 15) : ''}${n.img ? I('img', 15) : ''}${I('cok', 15)}</div></div>`;

  const library = (pad) => {
    const list = pad
      ? `<div class="tbl th"><div style="padding-left:23px">NAME</div><div>PREVIEW</div><div>TASKS</div><div>MODIFIED</div><div></div></div>${groups().map(([g, a]) => `<div class="gh grp" style="padding:12px 34px 6px">${g}<span class="n">${a.length}</span></div>${a.map((n) => trow(n)).join('')}`).join('')}`
      : groups().map(([g, a]) => `<div class="gh">${g}<span class="n">${a.length}</span></div>${a.map((n) => prow(n)).join('')}`).join('');
    return dev(pad ? 'pad' : 'phone', `${hdr(pad)}${pills(pad)}<div class="scroll">${list}</div>`);
  };

  const editor = (pad) => {
    const nav = K.nav([['back']], [['eye'], ['bm', 1, 0, 1], ['more']], 'Trip to Lisbon', true);
    const navPhone = `<div class="nav"><div class="ib">${I('back', 21)}</div><div class="ntitle" style="font-size:16px">Trip to Lisbon${I('chev', 14, 2)}</div><div class="sp"></div><div class="ib">${I('eye', 21)}</div><div class="ib on">${I('bm', 21, 1.5, true)}</div><div class="ib">${I('more', 21)}</div></div>`;
    const fmt = `<div class="fmtbar">${['H', 'B', 'i', 'list', 'task', 'link', 'quote', 'code', 'img', 'clip'].map((k, i) => `<div class="f${i === 0 ? ' on' : ''}">${K.fmt(k)}</div>`).join('')}</div>`;
    if (pad) return dev('pad', `${nav}<div class="sep1"></div><div class="ground">${K.editor({ cur: 1 })}</div>${fmt}`);
    return dev('phone', `${navPhone}<div class="sep1"></div><div class="ground">${K.editor({ cur: 1, short: 1 })}</div><div style="position:absolute;left:0;right:0;bottom:300px">${fmt}</div>${K.keyboard(false, 'return')}`);
  };

  const search = (pad) => {
    const res = notes.filter((n) => n.hit).slice(0, 3);
    const body = pad
      ? `<div class="tbl th"><div style="padding-left:23px">NAME</div><div>MATCH</div><div></div><div>MODIFIED</div><div></div></div>${res.map((n) => `<div class="tbl" style="height:64px"><div class="tt"><span style="width:15px"></span>${n.t}</div><div class="pv" style="white-space:normal;line-height:1.4">${K.mark(n.hit, 'Lisbon')}</div><div></div><div class="dt">${n.d}</div><div></div></div>`).join('')}<div class="gh grp" style="padding:14px 34px 6px">Attachments<span class="n">1</span></div><div class="tbl"><div class="tt">${I('pdf', 17)}${K.mark('<span>lisbon-guide.pdf</span>', 'lisbon')}</div><div class="pv">PDF · 3.4 MB</div><div></div><div class="dt">Dec 12</div><div></div></div>`
      : `<div class="gh">Notes<span class="n">3</span></div>${res.map((n) => `<div class="sr"><div class="tt">${n.pin ? I('bm', 14, 1.5, true) : ''}${n.t}<span class="sp"></span><span class="dt" style="font-size:12px;color:var(--muted);font-weight:400">${n.d.replace('Today, ', '')}</span></div><div class="ex">${K.mark(n.hit, 'Lisbon')}</div></div>`).join('')}<div class="gh">Attachments<span class="n">1</span></div><div class="sr"><div class="tt">${I('pdf', 18)}<span>${K.mark('lisbon-guide.pdf', 'lisbon')}</span></div><div class="ex">PDF · 3.4 MB</div></div>`;
    return dev(pad ? 'pad' : 'phone', `${hdr(pad, { q: 'lisbon', cancel: 1 })}<div class="scroll">${body}</div>${K.keyboard(pad)}`);
  };

  const settings = (pad) => {
    const inner = `<div class="shead"><span>Settings</span><span class="dn">Done</span></div><div class="scroll">${K.settingsRows()}</div>`;
    if (!pad) return dev('phone', inner);
    return `<div class="dev pad">${K.statusBar(true)}<div class="body">${hdr(true)}${pills(true)}<div class="scroll">${groups().map(([g, a]) => `<div class="gh grp" style="padding:12px 34px 6px">${g}</div>${a.map((n) => trow(n)).join('')}`).join('')}</div></div><div class="scrim"></div><div class="modal" style="width:620px;height:690px">${inner}</div><div class="hi"></div></div>`;
  };

  (window.OPTIONS = window.OPTIONS || []).push({
    id: 'b', letter: 'B', name: 'Dense list',
    idea: 'ravenink’s header, pills and chip, but the library is a plain scan-able list (iPhone) / sortable table (iPad) grouped Pinned · Today · Yesterday · Earlier, with a one-line preview and task progress.',
    keeps: 'Everything A keeps, plus the closest match to today’s list: one row per note, date on the right, pin on the left. Editor is one note at a time with a thin header and a format bar riding the keyboard.',
    drops: 'No cover images (nothing to look at, but 8–10 notes per screen); no open-note tabs (back to the list to switch); the footer bar moves into the header chip and Settings.',
    screens: { phone: { library: () => library(false), editor: () => editor(false), search: () => search(false), settings: () => settings(false) }, pad: { library: () => library(true), editor: () => editor(true), search: () => search(true), settings: () => settings(true) } },
  });
})();

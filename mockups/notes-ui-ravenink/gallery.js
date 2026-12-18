(function(){
  const $=(s)=>document.querySelector(s);
  const REF={
    ink:{ipad:[['library','Library: cover wall, round buttons, search, Notebooks / Bookmarked pills, sync chip'],['notebook-tabs','Notebook: nav row, equal-width tabs, tool row'],['library-menu','Long press on a cover'],['library-sort','Sort menu'],['settings','Settings (sheet)']],
          phone:[['library-empty','Empty library'],['library','Library'],['library-search','Search'],['library-menu','Long-press menu'],['notebook-tabs','Notebook with tabs'],['notebook-menu','Title menu on the phone'],['new-page-menu','Add-page menu'],['overview','Page overview'],['settings','Settings']]},
    native:{ipad:[['list','Notes list'],['search','Search'],['note-read','Note, reading'],['note-edit','Note, editing'],['actions','Note actions sheet'],['settings','Settings sheet']],
          phone:[['empty','First run / empty'],['list','Notes list'],['search','Search with excerpts'],['bookmarks','Bookmarks'],['trash','Trash'],['rowmenu','Long press on a row'],['note-read','Note, reading view'],['note-edit','Note, editing'],['actions','Note actions'],['settings','Settings sheet'],['syncpill','Sync pill tap']]},
  };
  function refSet(app,title,blurb){
    let h=`<h3>${title}</h3><p class="lead">${blurb}</p>`;
    for(const d of ['phone','ipad']){
      h+=`<p class="lead" style="margin-top:16px;color:#fff">${d==='phone'?'iPhone 17 Pro':'iPad Pro 11″ (landscape)'}</p><div class="refgrid">`+REF[app][d].map(([f,c])=>`<figure class="${d==='ipad'?'w':''}"><img src="ref/${app}-${d}-${f}.jpg" alt="${app} ${d} ${f}"><figcaption>${c}</figcaption></figure>`).join('')+`</div>`;
    }
    return h;
  }
  $('#refbody').innerHTML=
   `<div class="lead">ravenink = the look to copy. raven native = the features that must keep a home.</div>`+
   refSet('ink','ravenink (handwritten notes app)','Black chrome, header with search + round +, pills, cover wall; notebook with a nav row, tabs and a tool row. Tokens from <code>Theme/Mono.swift</code>:')+
   `<div class="tokens">${[['bg','#000000'],['p1','#0B0B0B'],['p2','#141414'],['p3','#1E1E1E'],['line','#2B2B2B'],['ring','#3A3A3A'],['paper','#2B2B2B'],['dim','#5E5E5E'],['muted','#8C8C8C'],['tool','#B8B8B8'],['nav','#C8C8C8'],['fg','#FFFFFF']].map(([n,c])=>`<span><i style="background:${c}"></i>${n} ${c}</span>`).join('')}<span>type: system; Library 34/30 bold · title 15–17 semibold · body 13–14 · caption 12</span><span>header buttons 40pt round, 1px #3A3A3A ring · search capsule 40pt · pills 34pt (selected = white fill, black text) · cover radius 4 · fields radius 10</span><span>icons: 24-box line icons, 1.5 stroke, round caps · motion 120–180 ms flat</span></div>`+
   refSet('native','raven native (today’s notes app)','Violet accent on #1E1E1E / #262626, Lucide icons, a single “notes” pane with a footer (raven, settings, sync pill) and bottom sheets. Same layout on iPhone and iPad (no iPad-specific layout).')+
   `<h3>What raven native has that every option below keeps</h3><div class="cols"><div><b>List:</b> notes (files) · bookmarks · trash · attachments catalogue · sort (modified / created / title) · dates · bookmark flags · public (globe) marker · pull to sync · long-press / swipe row actions (bookmark, move to trash, restore, delete forever).<br><b>Search:</b> full-text with highlighted excerpts, also matching attachment names.<br><b>Footer:</b> “raven”, settings gear, sync pill (“saved locally · retry sync”).</div><div><b>Note:</b> Markdown editor (headings, bold/italic, lists, task boxes, quotes, code, links, [[wiki links]] with rename rewriting links), reading / editing toggle, formatting bar, attach photo / video / file → embeds and PDF chips, find in note, bookmark, make public / private, open in browser, export PDF, delete to trash.<br><b>Settings:</b> server address, API token (Keychain), sync now.<br><b>No backlinks panel exists today</b> (only forward [[links]]); the options leave room for one but do not add it.</div></div>`;

  /* options */
  const names=[['phone','iPhone'],['pad','iPad']];
  const screens=[['library','Library'],['editor','Note editor'],['search','Search'],['settings','Settings']];
  $('#nav').innerHTML=`<a href="d.html" style="background:#fff;color:#000;font-weight:600">▶ D live</a><a href="#ref">Today</a>`+OPTIONS.map(o=>`<a href="#${o.id}">${o.letter} · ${o.name}</a>`).join('')+`<a href="#notes">Notes</a>`;
  $('#opts').innerHTML=OPTIONS.map(o=>{
    let h=`<section id="${o.id}"><h2><span class="l">${o.letter}</span>${o.name}</h2><p class="lead">${o.idea}</p>${o.id==='d'?'<a class="tryd2" href="d.html">▶ Open the clickable prototype of D</a>':''}<div class="facts"><b>Keeps</b><span>${o.keeps}</span><b>Drops / changes</b><span>${o.drops}</span></div>`;
    for(const [k,n] of names){
      h+=`<h3>${n}</h3><div class="devs ${k}">`+screens.concat(o.screens[k].menu?[['menu','New menu']]:[]).map(([s,sn])=>`<figure class="fig"><div class="fr ${k}" data-o="${o.id}" data-k="${k}" data-s="${s}"><div class="scaler">${o.screens[k][s]()}</div></div><figcaption>${o.letter} · ${n} · ${sn}</figcaption></figure>`).join('')+`</div>`;
    }
    return h+`</section>`;
  }).join('');
  /* zoom */
  const z=$('#zoom');
  z.onclick=()=>{z.hidden=true;z.innerHTML=''};
  document.body.addEventListener('click',(e)=>{
    const img=e.target.closest('.refgrid img'); if(img){z.innerHTML=`<img src="${img.src}">`;z.hidden=false;return}
    const fr=e.target.closest('.fr'); if(!fr)return;
    const o=OPTIONS.find(x=>x.id===fr.dataset.o); const k=fr.dataset.k;
    const sc=k==='pad'?Math.min(1,(innerWidth-80)/1220):1;
    z.innerHTML=`<div class="big" style="transform:scale(${sc});margin:20px 0 ${(sc-1)*834}px">${o.screens[k][fr.dataset.s]()}</div>`;z.hidden=false;
  });

  window.DESIGN_NOTES=`<p class="lead">Where each raven native feature lives in each option.</p><table><tr><th>Feature</th><th>A Cover wall</th><th>B Dense list</th><th>C Tabs + sidebar</th><th>D Editor first</th><th>E Siblings</th></tr>
  <tr><td>Notes list: dates, pins</td><td>Covers; date under, pin ribbon</td><td>Grouped rows; pin left, date right</td><td>Rows with 2-line preview</td><td>Slide-over drawer</td><td>Mixed cover wall</td></tr>
  <tr><td>Search + excerpts</td><td>Header capsule, covers with highlighted excerpt</td><td>Header capsule, rows with excerpt, attachments group</td><td>Search tab / sidebar place</td><td>Command palette</td><td>Header capsule, notes and notebooks together</td></tr>
  <tr><td>[[links]], tasks, embeds, Markdown</td><td colspan="5">Same editor text in every option: marks shown dim, tasks as white boxes, [[links]] underlined, pictures and PDF chips as bordered cards. Format row = the pen row’s slot in ravenink (A, C, E), a bar over the keyboard (B), or a floating pill (D).</td></tr>
  <tr><td>Sync status pill</td><td colspan="5">ravenink’s chip (dot + “Synced 2 min ago”), tap = Settings. Per-note cloud glyph on covers/rows (A, B, E) like ravenink.</td></tr>
  <tr><td>Settings (server, token)</td><td>Sheet / modal</td><td>Sheet / modal, grouped rows</td><td>Tab (phone), modal (iPad)</td><td>Sheet / side panel</td><td>Sheet / modal + notebook section</td></tr>
  <tr><td>Make public / share / PDF export</td><td colspan="5">Note “…” menu and long-press menu (see the Actions menu in today’s screenshots): Make public/private, Open in browser, Export PDF, Bookmark, Delete. Public notes carry a small globe on the cover / row.</td></tr>
  <tr><td>Trash, attachments</td><td>Header trash button, Attachments pill</td><td>Trash and Attachments pills</td><td>Sidebar entries</td><td>Drawer filter / palette</td><td>Filter pills; Trash in Settings</td></tr>
  <tr><td>Backlinks</td><td colspan="5">Not in raven native today; not added. A “Linked from” footer under the note would fit any option.</td></tr></table>
  <p class="lead" style="margin-top:20px">All options use ravenink’s tokens (black / #0B0B0B / #141414 / #2B2B2B, white selected, no accent colour), 40 pt round header buttons with a #3A3A3A ring, 34 pt pills, 4 pt cover corners, 1.5-stroke icons from ravenink’s own icon set (plus a few drawn in the same style: note, link, task, globe, sort). Violet goes away entirely; the only colour left is in pictures and ink swatches.</p>`;
  $('#designnotes').innerHTML=window.DESIGN_NOTES||'';
})();

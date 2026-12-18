# raven native in ravenink's look — UI mockup (no app code)

Static HTML/CSS/JS gallery: five directions (A Cover wall, B Dense list, C Tabs + sidebar, D Editor first, E Siblings), each with
library, note editor, search and settings on iPhone and iPad, under reference screenshots of today's ravenink and raven native
(`ref/`, taken on simulator clones with a loopback-pinned fake server).

    cd mockups/notes-ui-ravenink && python3 -m http.server 4321

`kit.css` / `kit.js` hold ravenink's tokens (`mobile/ink/ravenink/Theme/Mono.swift`) and its icon paths (`Theme/Icons.swift`); `a.js`…`e.js` are the options.

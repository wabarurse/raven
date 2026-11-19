export const DIFFERENCES: ReadonlyArray<readonly [string, string]> = [
  ["R", "Shift+R is refine (plan D8, owner question 5); vim's Replace mode is on gR. One constant: parse::SHIFT_R_IS_REFINE."],
  ["gR", "is vim's R (Replace mode), not vim's virtual-replace gR; they differ only on tabs."],
  ["U", "line undo is not provided (plan \u00a71.3): U does nothing."],
  ["Ctrl-Z", "undo in normal mode, as on the desktop; it never suspends (:suspend does)."],
  ["insert Ctrl-Z / Ctrl-Y", "undo / redo the insert run so far (desktop habit), not vim's Ctrl-Z / copy-from-above."],
  ["il al i* a* ic ac", "markdown text objects (link, emphasis, code span or fenced block); vim has none."],
  ["unnamed register", "is the system clipboard (clipboard=unnamedplus); text copied elsewhere is charwise unless it ends in a line break."],
  ["gj gk", "move by buffer line inside the engine; the editor page maps them to display rows (V5)."],
  ["regex", "vim patterns run on Rust's regex after translation: no \\zs \\ze, no back-references in patterns, \\< \\> are \\b."],
  ["recorded special keys", "a macro keeps arrows and Backspace as private-use chars, not vim's three-byte codes."],
];

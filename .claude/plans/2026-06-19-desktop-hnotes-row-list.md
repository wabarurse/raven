# Desktop Hnotes Row List

Make the desktop Handwritten Notes list match the mobile app's plain row layout (title + date, no thumbnail), consistent with how desktop's Notes list already looks.

1. Rewrite `desktop/src/renderer/src/features/hnotes/HnotesList.tsx`
   1. Replace the 3/4-column thumbnail grid (`HnoteCard`) with a single-column row list, mirroring `NotesList.tsx`'s row markup (title row + date subtext, hover-revealed delete button)
   2. Drop the `previewUrl` image rendering entirely — title falls back to `'Untitled'`, date formatted the same way as `NotesList.tsx` (`toLocaleDateString` month/day)
   3. Wire delete using `useDeleteHnote` (already used in mobile's `HnoteRow`) so the row delete button works like Notes' delete button
2. Adjust `desktop/src/renderer/src/features/hnotes/HnoteScreen.tsx` if needed
   1. The list pane is currently fixed at `340px` width sized for a card grid — narrow it to match `NotesList`'s `var(--list-width)` convention for visual consistency with the Notes pane
3. Verify
   1. Run the desktop app (or at least typecheck/build) and visually confirm the Hnotes pane now shows rows like Notes

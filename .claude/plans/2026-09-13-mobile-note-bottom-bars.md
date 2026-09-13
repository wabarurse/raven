---
id: mobile-note-bottom-bars
date: 2026-09-13
status: implemented-installed-verified-in-mirroring
scope: mobile-notes-viewing-and-editing-bars
---

# Mobile note bottom bars

## Observed through iPhone Mirroring

Obsidian's **Mobile Attachment Reference** note has one compact, rounded navigation bar while browsing: back, forward, search, new note, tab count, and sidebar. The same bar appears in Reading view and in Live Preview before focusing the editor. Tapping the note creates a cursor and replaces navigation with a horizontally scrolling editing toolbar. Undo, redo, links and formatting actions appear beside a fixed keyboard-dismiss control. Dismissing editing restores navigation. This happens with Mirroring's hardware keyboard even though no onscreen keyboard appears.

The installed TwoZero displayed both the formatting strip and the navigation bar before and after focusing a note. A synthetic note (`new note (54)`) reproduced this independently of attachment rendering. Its native navigation condition depended on `keyboardDidShow`, while the WebView always rendered formatting in Live Preview/Source mode.

## Fix

- Observe editable focus within the WebView (document, inline title, table cells and Find), and relay it with the note ID to React Native.
- Render **both bars natively**: display formatting only during an editing session, and navigation while browsing. Keep keyboard visibility separate for screen/safe-area layout. The mobile WebView has its own toolbar disabled.
- Keep the dismiss button visible while formatting actions scroll horizontally. Preserve the text selection when pressing formatting buttons.
- Return to navigation after dismissing, changing to Reading view, opening a native panel, leaving the app, or opening another note.
- Use a compact rounded navigation bar and an editing bar containing the existing core formatting actions plus an attachment shortcut. The shortcut opens Photo, File and Reuse attachment; existing picker-after-modal-dismiss handling is preserved.
- Desktop toolbar visibility remains user-controlled. Mobile uses the existing command bridge for formatting without changing selection.

## Verification

The bundled-editor test exercises focus without resizing, native Bold/Undo/Redo commands, retained selection, explicit blur, title focus, Source/Reading transitions and note changes. It also ensures the WebView does not duplicate native formatting controls. An inverted toolbar-visibility assertion failed as expected before being restored.

On the final installed iPhone build, Mirroring verified:

1. Opening the synthetic note shows only the rounded navigation bar.
2. Tapping the note body switches to the native formatting bar and keeps the cursor active.
3. Tapping Bold inserts Markdown in the note; Undo restores the previous body without leaving editing.
4. The fixed keyboard-dismiss button restores navigation.
5. The paperclip opens Photo/File/Reuse attachment; closing that panel returns to browsing.
6. Reading view keeps navigation, including when tapping the note text.

Final checks: desktop and mobile TypeScript passed; 28 unit/integration files / **201 tests** passed; all **28 built-Electron E2E tests** passed with no skips; backend `go vet ./...` and `go test ./...` passed. The signed iOS Release build succeeded and was installed on Richard's iPhone (`com.wabarurse.twozero2`). Editor build ID: `aab7a7748368`; installed native JS SHA-256: `ec4d1b88398e9664ea713a9cc3601bb1d687af120cdbf8df14006b798af51c11`.

Mirroring uses a hardware keyboard. Software-keyboard placement on the physical phone, horizontal touch swipes, and Android interaction were not manually verified. The native toolbar uses a horizontal ScrollView with a separate fixed dismiss button; keyboard events control layout only, while editor focus controls the selected bar.

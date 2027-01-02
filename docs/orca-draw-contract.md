# ravenink ↔ orca: the "ask" contract (v3)

The owner lassoes something in ravenink, types a question, and an AI agent answers by **drawing on its own card**, streamed live. The card floats beside the lassoed area; the owner's page is never drawn on. ravenink is the client; an agent on the owner's
devserver is the server. This file is canonical: ravenink's client (`InkAsk`, `mobile/ink/Sources/InkAsk`) is written against it, and so is the agent (which lives in the orca repo). The test
double is `mobile/ink/scripts/fake-orca.ts`. A change to the wire is a change to this file, the client, the fake and the agent, in one go.

**One request, one streamed response**, in the shape of an OpenAI chat completion, so any OpenAI-speaking agent can answer it. The text of the answer is the drawing: one op per line.

- **Address**: the Settings field holds the agent's base URL (for example `https://devserver.tailXXXX.ts.net/orcaxraven`, over the owner's tailnet); the request goes to `<base>/v1/chat/completions`.
  **No key, no login**: who may reach it is the tailnet ACL.
- **Coordinates**: the values of `page` and `selection` are page units (origin at the page's top left, y down; a Letter page is 612 × 792). **Every op is in card coordinates**: origin at the top left of the card's drawing area, x to the right, y down, one unit = one page unit. The drawing area is `raven.card.width` wide (360) and as tall as the answer needs: the client grows the card down to 6000 units.
- **Tolerance, both ways**: unknown fields and unknown ops are ignored; numbers may be written as strings (`"12.5"`). A reader never fails on what it does not know.
- **Limits**: a picture at most 2000 px on its long side **and at most 5,000,000 characters of base64** (a PNG file of at most 3.7 MB; the client scales it down until it fits); the request body at most 12 MB
  (413 above); an answer at most 2000 ops.
- **Page numbers** (`raven.page.number`, `count`) are 1-based and mean the notebook **as it was when the question was asked**, also when the owner adds, moves or deletes pages meanwhile. Ops have no page: the card is one
  page of its own. The agent reads the pages of the notebook itself, over MCP (read-only, at raven's backend), with `raven.notebook.id` and the page ids.

## The request

`POST <base>/v1/chat/completions`, `Content-Type: application/json`:

```json
{ "model": "raven", "stream": true, "messages": [ … ], "raven": { … } }
```

`messages` is the whole conversation: each earlier question a user message (text), each earlier answer an assistant message (its text exactly as received, op lines and all), and the newest question a user
message with two parts: `{ "type": "text", "text": question }` and `{ "type": "image_url", "image_url": { "url": "data:image/png;base64,…" } }`, the picture of the lassoed area (PNG, **opaque paper
background**, within the limits above). Only the newest turn carries a picture.

`raven` is about the newest turn:

| field | |
|---|---|
| `conversation` | uuid, the same for every follow-up in an open bar; a new lasso starts another |
| `notebook` | `{ id, title }`: `id` is the notebook's id as the server knows it (`/api/inknotes/<id>`, lower case) |
| `page` | `{ id, number (1-based), count, width, height, paper }` the page the lasso is on: `id` is the page's id in the notebook, `paper` is `"dark"` or `"light"`, what the owner sees, so the agent picks colours that can be read on it (the app also moves a colour it could not read on that paper into a readable range) |
| `selection` | `{ x, y, w, h, pixelsPerUnit }` where the lassoed part is on the page (page units) and how many picture pixels go to a unit |
| `card` | `{ width, usedHeight }` the card the answer is drawn on: `width` of its drawing area (360), `usedHeight` how far the earlier answers of this card reach down (0 for the first question). A follow-up answer starts below it (`y` ≥ `usedHeight` + 16) |
| `ink` | `{ color "RRGGBB", width }` the pen in hand, a size and legibility hint |

## The answer

Server-sent events (`Content-Type: text/event-stream`), OpenAI's `chat.completion.chunk`:

- The **first chunk** also carries a top-level `raven: { bubble: { name, desc? } }`: the agent the server picked. The app shows its name, small and quiet, by the bar.
- `choices[0].delta.content` is text, **split anywhere** (inside a line, inside a word; never inside one character: half an emoji is not JSON). The client buffers it to lines. **Each line is one op**, a JSON object (see "Ops"); it may carry an `id`, which an `undo`
  names (an op without one still works). `{"k":"say","text":"…"}`, or any line that is not JSON, is the answer's short text line (rare: the answer is mostly drawing; the client cuts it to 160 characters).
  A line that starts like an op and is not one (cut, malformed, an op the client does not know) is skipped without a word, and so is a code fence (three backticks).
  A line may be 64 KB long, an event 4 MB, the answer's whole text 4 MB (past that the ask is dropped).
- Then a chunk with `finish_reason`, then `data: [DONE]`.
- **Comment lines** (`: keep-alive`) are heartbeats, sent from the first second. The first op often takes 4 to 24 s: silence with heartbeats is never a failure. Nothing limits how long an answer takes.
- **Errors**: an OpenAI error object (`{ "error": { "message", … } }`), as the HTTP body of **400** (invalid), **403** (this device's Tailscale login is not allowed), **409** (this conversation is already answering),
  **413** (too large), **503** (busy: three answers at a time), or as a `data:` event inside the stream. The client shows the message as it is (403: "not allowed from this device").

There is no resume, no line number, no draw result and no cancel route. **Closing the connection is cancelling** (deleting the card does it). A connection that breaks, or sends no byte at all for 30 s, before `[DONE]` ends the ask as
**dropped**: what was drawn stays on the card, the card says so and offers "Ask again" with the question kept. Nothing is posted twice on its own, except after a **409**, which took nothing: the client
asks again after 1.5 s, at most 4 times, then says so. A close after `finish_reason` counts as the end. A **redirect is not followed**: the picture goes to the address in Settings and nowhere else.

## Ops

All ops may carry: `color` (`"RRGGBB"`, `#RRGGBB` or `RGB`; a bad colour is ignored), `width` (line width, units, clamped to 0.3 … 40;
default = the pen in hand, about 2).

| op | fields |
|---|---|
| `stroke` | `points`: `[[x, y], …]` or `[[x, y, pressure 0..1], …]`, 1 … 400 points. Freehand marks and shapes only, smoothed; pressure varies the width (0.5 = normal). Writing always goes through `text` |
| `line`, `arrow` | `from: [x, y]`, `to: [x, y]` (an arrow needs a length ≥ 1; a zero-length line is a dot) |
| `rect`, `ellipse`, `diamond` | `x, y, w, h` (negative `w`/`h` are flipped), optional `text` and `size` (see below) |
| `curve` | `points: [[x, y], …]`, 2 … 400: a smooth curve through the points |
| `text` | `x, y, size, text, maxWidth?, align?`. `size` = **line height**. `x, y` = top left (`align: "center"`: `x` is the middle of every line). `\n` and wrapping at `maxWidth`. The text never runs past **16 units from the card's right edge** (`card.width` − 16): with no `maxWidth` it wraps there, and a `maxWidth` that reaches farther is cut to it, so an `x` near the right edge wraps earlier (a centred text has the same margin on both sides) At most 1000 characters (Unicode code points). Drawn with a single-line stroke font (below) |
| `graph` | `x, y, w, h, xRange: [a, b], yRange: [c, d], fns: ["sin(x)"], axes: true`. The **client** evaluates the functions of x. 1 … 4 functions; the frame at least 20 × 20; range ends within ±1e12 and a range no narrower than a billionth of its larger end; axes cross at 0 when it is in range, else sit at the frame's edge, with ticks at round steps |
| `highlight` | `x, y, w, h`. Translucent ink (35 %) **on top of** the card's earlier ink (the writing shows through). Default colour yellow. Drawn as one shape with rounded ends |
| `undo` | `ids: ["d3"]`. Removes earlier ops of THIS answer, by the `id` their line carried, also ones still waiting to be drawn or half drawn. An id that is not there (an interrupted and restarted reply may undo ops that are gone) is **a no-op, not an error**. Its id may be used again after that; a second op with the id of one that is still there is skipped |

**A shape with text** (`rect`, `ellipse`, `diamond` + `text`): the text is centred inside the shape, wrapped to its width, and shrunk (down to size 6) until
it fits (text that does not fit at size 6 runs over the shape's edge); `size` is the most it may be (default 20). A shape too small to hold text is drawn without it. For an ellipse the text area is the
inscribed rectangle, for a diamond the inner half.

**Out of the card.** The card has a left, a right and a top edge; below, it grows with the drawing (up to 6000). A frame op (rect, ellipse, diamond, text, graph, highlight) that hangs over one of those edges by at most 40 units is **slid back
inside**; anything else is **clipped** at the edge (lines, strokes, curves and arrows are always clipped). An op with nothing left in the card is skipped.

**Skipped** too, without a word to the owner or the agent: non-finite numbers (`NaN`, `"inf"`), coordinates beyond ±1 000 000, too many points, empty text, a range that is empty,
too narrow or too large, an expression that does not parse, a required field missing or of the wrong type, an op past the 2000th, or a drawing that has grown
too large to hold (30,000 pen strokes or 500,000 curve points in all; ordinary answers use a few percent of that). The interpreter is forgiving where it can (numbers as strings,
slightly-off-card frames, a colour it cannot read), because nobody is told of an op that failed.

### Expressions (`graph.fns`)

Numbers, `x`, `pi` (or `π`), `e`, `+ - * / ^` (`^` right to left, `**` accepted), parentheses, unary minus (`-x^2` = −(x²), `2^-x` works),
**implicit multiplication** (`2x`, `2(x+1)`, `(x+1)(x-1)`, `x sin(x)`, `2pi`; it binds like `*`, so `1/2x` is `(1/2)x`), and the functions `sin cos tan asin acos atan sqrt abs ln log exp`
(radians; `ln` is natural, **`log` is base 10**; calls need parentheses). At most 200 characters and 32 levels of nesting. A function that is not a
number at some x (1/0, sqrt of a negative) leaves a gap; a jump across the whole height with a sign change (the asymptotes of tan x, 1/x) is not joined;
curves are clipped to the frame.

### The font

`text` is drawn with a bundled single-line font, no network: **EMS Tech** (handwriting-like; SIL Open Font License, derived from Architects Daughter)
for ASCII and Latin-1, with Greek and maths signs borrowed from Hershey Simplex or drawn to match. It has: ASCII; accented Latin-1 (other accents fall
back to the bare letter); Greek α–ω, Α–Ω; `± × ÷ ≤ ≥ ≠ ≈ ≡ ∞ √ ∫ ∑ ∏ ∂ ∇ ∈ ∩ ∪ ⊂ ⊃ ∝ ∴ ∠ ⊥ ∃ → ← ↑ ↓ ⇒ ° · − ′`; `² ³ ¹ ½ ¼ ¾ € £`; superscript and subscript
digits and `+ - = ( ) n x`. Not drawn: emoji and scripts it has no glyph for (they become `?`). **No fraction layout**: write `a/b` or `1/2`. `size` 16–24 reads well.

## Playback (why the server may send everything at once)

Ops are interpreted the moment they arrive and then **drawn at pen speed**, stroke by stroke, a stroke growing along its path: about 420 units a second, 0.05 s between strokes, faster when the waiting strokes
would take longer than 2 s so the pen is never more than about 2 s behind the stream. Deleting the card stops it at once.

## What ravenink does with the answer

Nothing of the owner's page is ever touched: **no ink is written to the page, and nothing is saved or synced** (cards live only while the notebook is open; saving is a later change).
The answer is drawn on a **card**, an `AskNotebook` of one page that floats above the page.

### In the app

- **Asking**: "Ask" is the first entry of the lasso's menu. It marks the lassoed area (a soft fill and a dashed outline that follow pan and zoom; white on dark paper, dark on light), lets the lasso go of it and opens a
  bar at the bottom: a text field and a send button, above the keyboard. No panel, no history. With no address in Settings, Ask opens Settings with a note.
- **The card**: 360 units wide, as tall as its answer, in page units (it pans and zooms with the page). It sits beside the lasso: to the right if there is room, else to the left, else below. A line runs from a dot
  at the lasso to the card. The card has a header (drag it there; a name, a collapse button and a delete button), a corner to resize, and collapses to a small circle (long press: open or delete). Several cards per page.
  A pen or a finger on the page works as before, around the card; a Pencil stroke on the card does not write on the page below.
- **Waiting**: "thinking…" in the card until the first stroke (4 to 24 s is normal), then the answer is drawn live at pen speed. The bubble's name is shown small in the header. The short `say` text is a line in the card.
- **Conversation**: a follow-up in the open bar keeps the conversation (it is sent with the questions and answers before it); the new answer is drawn **below** the earlier ones in the same card (`card.usedHeight`).
  A new lasso starts a new conversation and a new card.
- **Deleting**: the card's delete button (also while it is still drawing, and from the collapsed circle) removes it at once, with no question, and closes the connection of a running ask. One undo brings it back (its answers as they were).
  Leaving the notebook or switching tabs closes its cards; the app going to the background keeps them (the connection may break: then it is a drop); a killed app loses them.
- **Problems** are one short line in the card and "Ask again" (the typed question stays): "can't reach orca — on tailscale?", "not allowed from this device" (403), the server's own words for 409 / 503 and the agent's error,
  "the answer stopped early" (a drop; what was drawn stays).
- **Address**: Settings → Ask → one field, empty by default, no key. `-RAVENINK_FAKE_ORCA http://127.0.0.1:8917` points the app at `scripts/fake-orca.ts` and only at this machine (a test run reaches no other host).

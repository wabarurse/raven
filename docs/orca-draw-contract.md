# ravenink ↔ orca: the "ask" contract (v2)

The owner lassoes something in ravenink, types a question, and an AI agent answers by **drawing on the page**, streamed live. ravenink is the client; an agent on the owner's
devserver is the server. This file is canonical: ravenink's client (`InkAsk`, `mobile/ink/Sources/InkAsk`) is written against it, and so is the agent (which lives in the orca repo). The test
double is `mobile/ink/scripts/fake-orca.ts`. A change to the wire is a change to this file, the client, the fake and the agent, in one go.

**One request, one streamed response**, in the shape of an OpenAI chat completion, so any OpenAI-speaking agent can answer it. The text of the answer is the drawing: one op per line.

- **Address**: the Settings field holds the agent's base URL (for example `https://devserver.tailXXXX.ts.net/orcaxraven`, over the owner's tailnet); the request goes to `<base>/v1/chat/completions`.
  **No key, no login**: who may reach it is the tailnet ACL.
- **Coordinates**: page units, origin at the page's top left, y down. A Letter page is 612 × 792.
- **Tolerance, both ways**: unknown fields and unknown ops are ignored; numbers may be written as strings (`"12.5"`). A reader never fails on what it does not know.
- **Limits**: a picture at most 2000 px on its long side **and at most 5,000,000 characters of base64** (a PNG file of at most 3.7 MB; the client scales it down until it fits); the request body at most 12 MB
  (413 above); an answer at most 2000 ops.
- **Page numbers** (`page` of an op) are 1-based and mean the notebook **as it was when the question was asked** (`raven.page.number`, `count`), also when the owner adds, moves or deletes pages meanwhile.
  What is drawn on a page he deleted is dropped when he keeps the answer. The agent reads other pages of the notebook itself, over MCP (read-only, at raven's backend), with `raven.notebook.id` and the page ids.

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
| `free` | `[{ x, y, w, h }]` the largest empty areas of the page, biggest first, at most 5 |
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

There is no resume, no line number, no draw result and no cancel route. **Closing the connection is cancelling.** A connection that breaks, or sends no byte at all for 30 s, before `[DONE]` ends the ask as
**dropped**: what was drawn stays (to keep or clear), the bar says so and offers "Ask again" with the question kept. Nothing is posted twice on its own, except after a **409**, which took nothing: the client
asks again after 1.5 s, at most 4 times, then says so. A close after `finish_reason` counts as the end. A **redirect is not followed**: the picture goes to the address in Settings and nowhere else.

## Ops

All ops may carry: `color` (`"RRGGBB"`, `#RRGGBB` or `RGB`; a bad colour is ignored), `width` (line width, page units, clamped to 0.3 … 40;
default = the draft's pen, about 2), `page` (1-based page number; default: the asked page).

| op | fields |
|---|---|
| `stroke` | `points`: `[[x, y], …]` or `[[x, y, pressure 0..1], …]`, 1 … 400 points. Freehand marks and shapes only, smoothed; pressure varies the width (0.5 = normal). Writing always goes through `text` |
| `line`, `arrow` | `from: [x, y]`, `to: [x, y]` (an arrow needs a length ≥ 1; a zero-length line is a dot) |
| `rect`, `ellipse`, `diamond` | `x, y, w, h` (negative `w`/`h` are flipped), optional `text` and `size` (see below) |
| `curve` | `points: [[x, y], …]`, 2 … 400: a smooth curve through the points |
| `text` | `x, y, size, text, maxWidth?, align?`. `size` = **line height**. `x, y` = top left (`align: "center"`: `x` is the middle of every line). `\n` and wrapping at `maxWidth` (default: the page's edge). At most 1000 characters (Unicode code points). Drawn with a single-line stroke font (below) |
| `graph` | `x, y, w, h, xRange: [a, b], yRange: [c, d], fns: ["sin(x)"], axes: true`. The **client** evaluates the functions of x. 1 … 4 functions; the frame at least 20 × 20; range ends within ±1e12 and a range no narrower than a billionth of its larger end; axes cross at 0 when it is in range, else sit at the frame's edge, with ticks at round steps |
| `highlight` | `x, y, w, h`. Translucent ink (35 %) **on top of** the owner's ink (the page has no layer below it; the writing shows through). Default colour yellow. Drawn as one shape with rounded ends |
| `undo` | `ids: ["d3"]`. Removes earlier ops of THIS answer, by the `id` their line carried, also ones still waiting to be drawn or half drawn. An id that is not there (an interrupted and restarted reply may undo ops that are gone) is **a no-op, not an error**. Its id may be used again after that; a second op with the id of one that is still there is skipped |

**A shape with text** (`rect`, `ellipse`, `diamond` + `text`): the text is centred inside the shape, wrapped to its width, and shrunk (down to size 6) until
it fits (text that does not fit at size 6 runs over the shape's edge); `size` is the most it may be (default 20). A shape too small to hold text is drawn without it. For an ellipse the text area is the
inscribed rectangle, for a diamond the inner half.

**Out of the page.** A frame op (rect, ellipse, diamond, text, graph, highlight) that hangs over the page edge by at most 40 units is **slid back
onto the page**; anything else is **clipped** at the edge (lines, strokes, curves and arrows are always clipped). An op with nothing left on the page is skipped.

**Skipped** too, without a word to the owner or the agent: non-finite numbers (`NaN`, `"inf"`), coordinates beyond ±1 000 000, too many points, empty text, a range that is empty,
too narrow or too large, an expression that does not parse, a required field missing or of the wrong type, an op past the 2000th, or a drawing that has grown
too large to hold (30,000 pen strokes or 500,000 curve points in all; ordinary answers use a few percent of that). The interpreter is forgiving where it can (numbers as strings,
slightly-off-page frames, a colour it cannot read), because nobody is told of an op that failed.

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
would take longer than 2 s so the pen is never more than about 2 s behind the stream. The owner can keep the drawing (everything received so far, drawn or not) or clear it.

## What ravenink does with the answer

Nothing of the owner's ink is ever touched. The answer is a **draft**, held apart from the notebook (nothing is saved or synced). **Keep** puts every stroke into the notebook as ONE undoable step (ordinary
strokes: lasso-able, erasable, recolourable, synced); **clear** drops it.

### In the app

- **Asking**: "Ask" is the first entry of the lasso's menu. It marks the lassoed area (a soft fill and a dashed outline that follow pan and zoom; white on dark paper, dark on light), lets the lasso go of it and opens a
  bar at the bottom: a text field and a send button, above the keyboard. No panel, no history. With no address in Settings, Ask opens Settings with a note.
- **Waiting**: "thinking…" until the first stroke (4 to 24 s is normal), then "drawing…". The bubble's name is shown small beside it.
- **The draft**: drawn live over the page from its own layer (the page's ink is not rebuilt), a little closer to the paper's colour than his own ink, and it takes no touch: he can scroll, zoom and write meanwhile.
  Drawing on another page or out of view shows a small "drawing on page 3" hint that goes there only when tapped. Keep / Clear are on offer as soon as something is drawn.
- **Conversation**: a follow-up in the open bar keeps the conversation (it is sent with the questions and answers before it); each ask has a draft of its own and one Keep or Clear decides all of them, as one undo step.
  A new lasso starts a new conversation.
- **Decisions**: Clear, or the bar's close button = the draft goes and a running ask's connection is closed. Nothing saves a draft except Keep: **leaving the notebook, switching tabs or closing the bar clears it**; the app
  going to the background keeps it (the connection may break: then it is a drop); a killed app loses it (it is only in memory), and his own ink is saved as always.
- **Problems** are one short line and "Ask again" (the typed question stays): "can't reach orca — on tailscale?", "not allowed from this device" (403), the server's own words for 409 / 503 and the agent's error,
  "the answer stopped early" (a drop; what was drawn stays to keep).
- **Address**: Settings → Ask → one field, empty by default, no key. `-RAVENINK_FAKE_ORCA http://127.0.0.1:8917` points the app at `scripts/fake-orca.ts` and only at this machine (a test run reaches no other host).

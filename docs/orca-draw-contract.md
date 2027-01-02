# ravenink ↔ orca: the "ask" contract (v1)

The owner lassoes something in ravenink, types a question, and an AI agent answers by **drawing on the page**, streamed live. ravenink
is the client; an orca plugin on the owner's devserver is the server. This file is the canonical contract: ravenink's client (`InkAsk`,
`mobile/ink/Sources/InkAsk`) is written against it, and so is the plugin (which lives in the orca repo, not here). The test double is
`mobile/ink/scripts/fake-orca.ts`. A change to the wire is a change to this file, the client, the fake and the plugin, in one go.

- **Transport**: HTTP on the server's address (Settings → ask address; e.g. `https://devserver.tailXXXX.ts.net:8443`), over the owner's tailnet.
  The plugin listens on 127.0.0.1 behind `tailscale serve`. **No key, no login screen; the app sends nothing extra.** Who may reach it is the tailnet
  ACL, and the plugin also checks the Tailscale login that `tailscale serve` adds to each request: anyone but the owner gets 403. The plugin passes the picture, the question and the pages it asks for to its model provider (owner's decision, AGENTS.md "No external connections").
- **Coordinates**: page units, origin at the page's top left, y down. Every request carries the page size. A Letter page is 612 × 792.
- **Tolerance, both ways**: unknown fields and unknown line types are ignored. An unknown op is answered `unsupported`. Numbers may be written as
  strings (`"12.5"`). A reader never fails on what it does not know.
- **Limits**: a line at most 16 KB; an ask at most 2000 ops; a request or result body at most 12 MB (413 above); a picture at most 2000 px on its long side
  **and at most 5 MB (5,000,000 characters) of base64**, the model's limit: a PNG file of at most 3.7 MB. The client scales a picture down until it fits and never sends a larger one.
- **Page numbers** (`page` of an op, `pages` of a need) are 1-based and mean the notebook **as it was when the question was asked** (`page.number`, `page.count`),
  also when the owner adds, moves or deletes pages meanwhile. What is drawn on a page he deleted is dropped when he keeps the answer.

## POST /v1/ask

`Content-Type: application/json` (anything else: 400). Body:

| field | |
|---|---|
| `v` | `1` |
| `id` | uuid made by the client. Posting the same id again never asks twice: it returns the same stream from the start, also when the ask has finished (for at least 1 hour) |
| `question` | string |
| `notebook` | `{ id, title }` |
| `page` | `{ id, number (1-based), count, width, height }` the page the lasso is on |
| `selection` | `{ x, y, w, h, png (base64), pixelsPerUnit }` the lassoed part of the page (page units) and its picture: **opaque background** (the paper), within the picture limits above. The agent sees it with the question; no tool is needed |
| `free` | `[{ x, y, w, h }]` the largest empty areas of the page, biggest first, at most 5 |
| `ink` | `{ color "RRGGBB", width }` the pen in hand, a size and legibility hint |

Replies:

| status | meaning |
|---|---|
| 200 `application/x-ndjson` | the stream of lines (below) |
| 400 | invalid request, or wrong content type. Body `{ "error": "…" }` |
| 403 | the Tailscale login is not the owner's |
| 413 | body too large |
| 503 | 20 questions are already waiting, or the plugin is not set up yet. Body `{ "error": "…" }`: the reason, shown to the owner as it is. The client tries again 3 times (about 3.5 s) first, as when it gets no answer at all |

A request that is valid but whose selection picture is not a usable PNG, or is over the picture limits, gets **200 and then one `error` line** (no draw lines): the stream is
how the answer reports every failure that starts after the request was accepted.

## GET /v1/ask/{id}?after=N

The same stream from the first line after `n = N` (`N` may be 0). 404 if the server does not know the ask: after a plugin restart a finished
ask stays fetchable, a **running** ask ends with an `error` line (it is not resumed), and anything older than the retention is gone. The client shows
"the answer was lost" on a 404 and keeps what it drew so far.

**Any** drop is answered the same way: the client waits (backoff 0.5 s, doubled, at most 8 s) and GETs with `after` = the last line it applied.
A plugin reload is such a drop too (a 5xx answer to the GET, e.g. the 502 of `tailscale serve`, is waited out like a drop). After 8 tries in a row without a new line (about 40 s) the
client gives up and keeps what it drew. That is also how the error line of a restarted plugin arrives. (A POST that got no answer at all is posted again, same id.)

## Lines

One JSON object per line, `\n`-terminated, UTF-8. Lines are numbered `n = 1, 2, 3, …` **without gaps**, except `ping`, which has no `n`.

| line | |
|---|---|
| `{ n, t: "queued", ahead }` | another question is running; `ahead` ≥ 1 |
| `{ n, t: "start" }` | the agent started |
| `{ n, t: "draw", id, op }` | one drawing step. `id` is any unique string in the ask (`d3`, `d3r1`, …; gaps allowed); the client never draws an id twice |
| `{ n, t: "text", text }` | a delta of text; rare, the answer is mostly drawing |
| `{ n, t: "need", id, kind: "page", pages: [2], width: 1200 }` | the agent wants pictures of pages: `kind: "overview"`, `pages: [1..12]` asks for ONE numbered contact sheet |
| `{ n, t: "done", cancelled? }` | the end. `cancelled: true` after a cancel |
| `{ n, t: "error", message }` | the end, with a message for the owner |
| `{ t: "ping" }` | every 10 s when the stream is quiet |

Exactly one `done` or `error` is sent and it is always last. A draw line is sent as soon as its op is complete, not when the whole drawing is.

How the client reads it:

- **Silence is not failure.** The first op of an answer often takes 4–24 s, and a short answer may land as one burst at the end. The client treats the
  connection as dead only when **no line at all (pings included) arrives for 30 s** (the answer's headers included: send them, or a first line, at once), and then resumes with GET. Nothing limits how long an answer may take.
- A line that is not a JSON object, or has no `n` (other than `ping`), is skipped. A line with an `n` the client already applied is skipped (resumes
  may replay). An unknown `t`, or a known one with missing fields, still uses its `n`.
- A hole in `n` makes the client GET `after` = the last applied line once; if the server still skips the number the client accepts the hole and goes on.
- A draw or need `id` seen before is ignored.
- What arrives is **drawn at pen speed** (see "Playback"), so the server does not need to pace its lines.
- The client shows a "working" state from sending the question until the first op.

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
| `undo` | `ids: ["d3"]`. Removes earlier ops of THIS ask, by draw id, also ones still waiting to be drawn or half drawn. An id that is not there (an interrupted and restarted reply may undo ops that are gone) is **a no-op, not an error** |

**A shape with text** (`rect`, `ellipse`, `diamond` + `text`): the text is centred inside the shape, wrapped to its width, and shrunk (down to size 6) until
it fits (text that does not fit at size 6 runs over the shape's edge); `size` is the most it may be (default 20). A shape too small to hold text is drawn without it. For an ellipse the text area is the
inscribed rectangle, for a diamond the inner half.

**Out of the page.** A frame op (rect, ellipse, diamond, text, graph, highlight) that hangs over the page edge by at most 40 units is **slid back
onto the page**; anything else is **clipped** at the edge (lines, strokes, curves and arrows are always clipped). An op with nothing left on the page is answered `outside`.

**Refused** ops are answered `invalid`: non-finite numbers (`NaN`, `"inf"`), coordinates beyond ±1 000 000, too many points, empty text, a range that is empty,
too narrow or too large, an expression that does not parse, a required field missing or of the wrong type, an op past the 2000th, or a drawing that has grown
too large to hold (30,000 pen strokes or 500,000 curve points in all; ordinary answers use a few percent of that). The interpreter is forgiving where it can (numbers as strings,
slightly-off-page frames, a colour it cannot read), because a failed draw is only told to the agent with its next question.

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

Ops are interpreted the moment they arrive (so the result can be sent at once) and then **drawn at pen speed**, stroke by stroke, a stroke growing
along its path: about 420 units a second, 0.05 s between strokes, faster when the waiting strokes would take longer than 2 s so the pen is never
more than about 2 s behind the stream. The owner can finish it at once, keep it (everything received so far, drawn or not), or clear it.

## POST /v1/ask/{id}/result

Replies 204. Two bodies:

- **for a need**: `{ id, ok: true, images: [{ page, png (base64), width, height, unitsWidth, unitsHeight, free? }] }` or `{ id, ok: false, error }`.
  Each image: `page` = the page number (**0** for an overview sheet, which is ONE image whose numbers are drawn on the tiles), `width`/`height` pixels,
  `unitsWidth`/`unitsHeight` the page's size in units (so the agent can draw on it with `page: n`), `free` = that page's largest empty areas (at most 5).
  PNG with an opaque paper background, within the picture limits above, the body at most 12 MB (so 4 pages get about 3 MB of base64 each). A page that cannot be made to fit counts as not available.
  The client trims a need to 4 pages (12 for an overview) and 2000 px, and answers needs one at a time. The plugin waits at most 15 s for a need and then tells the agent the page is not available; the client gives up at 12 s with `ok: false`.
- **for draws**: `{ draws: [{ id, ok: true, bounds: {x,y,w,h} } | { id, ok: false, error: "unsupported" | "outside" | "invalid" }] }`, batched about every 250 ms. They are
  sent **when an op is accepted, not when it has finished playing**, and the last batch still goes after the final line (they tell the agent what failed, with its next
  question). The agent does not have to wait for them. `bounds` is the ink's box on the page (an undo: the box of what was removed, zeros when nothing was).

## POST /v1/ask/{id}/outcome

`{ kept: true | false }`: the owner tapped keep or clear; the agent may be told with the next question. 204.

## POST /v1/ask/{id}/cancel

The owner closed the ask. **202**, also when the ask has already finished; 404 if unknown. Best effort: the stream ends with `{ n, t: "done", cancelled: true }`;
the agent may still be running, and then the next question is answered `queued` first. The client stops applying lines at once, whatever the server does.

## GET /v1/health

`200 { v: 1, ok: true }`.

## What ravenink does with the answer

Nothing of the owner's ink is ever touched. The answer is a **draft** in another colour, held apart from the notebook (nothing is saved or synced). **Keep** puts every stroke
into the notebook as ONE undoable step (ordinary strokes: lasso-able, erasable, recolourable, synced); **clear** drops it.

### In the app (PR 2)

- **Asking**: "Ask" is the first entry of the lasso's menu. It marks the lassoed area (a soft fill and a dashed outline that follow pan and zoom), lets the lasso go of it and opens a bar at the
  bottom: a text field and a send button, above the keyboard. No panel, no history. With no address in Settings, Ask opens Settings with a note (the entry stays visible so the feature can be found).
- **Waiting**: "thinking…" (or "in the queue · n before you") until the first stroke; that is normal for 4 to 24 s. Then "drawing…".
- **The draft**: drawn live over the page from its own layer (the page's ink is not rebuilt), a little lighter than his own ink, and it takes no touch: he can scroll, zoom and write meanwhile. Drawing on another page
  or out of view shows a small "drawing on page 3" hint that goes there only when tapped. Keep / Clear are on offer as soon as something is drawn.
- **Decisions**: Keep = everything received so far, as ONE undo step (follow-ups included: one Keep or Clear decides them all). Clear, or the bar's close button = the draft goes; a running ask is cancelled
  (POST /cancel). Nothing saves a draft except Keep: **leaving the notebook, switching tabs or closing the bar clears it** (and cancels a running ask); the app going to the background keeps it
  (the stream resumes with GET ?after=N); a killed app loses it (it is only in memory), and his own ink is saved as always. A follow-up sends the same area again (the picture then shows the draft too) with its own draft.
- **Problems** are one short line and Try again (the typed question stays): "can't reach orca — on tailscale?", "not allowed from this device" (403), the server's own words for 503 and the agent's error line,
  "the answer was lost" (404 on resume; what was drawn stays to keep).
- **Page pictures** (`need`): the existing `PagePreviewRenderer`, off the main thread, one page at a time from the saved file (the notebook is saved first), at most 4 pages or one contact sheet of 12 tiles,
  each picture through `AskPicture.fit`. A 300-page notebook costs the pages asked for.
- **Address**: Settings → Ask → one field, empty by default, no key. `-RAVENINK_FAKE_ORCA http://127.0.0.1:8917` points the app at `scripts/fake-orca.ts` and only at this machine (a test run reaches no other host).


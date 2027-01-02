# raven MCP server (read only)

An agent (orca, or any MCP client on the tailnet) can look things up in your notes and handwritten notebooks. It can read. It cannot write, delete or change anything.

It lives in the same Go process as the API, at `/mcp` on the **private door** (the tailnet one). There is no key, no login and no OAuth: who may reach the private door is the tailnet ACL, same as the rest of the API. On the public door (the Dokploy domain) `/mcp` is a plain `404`.

## Add it to orca

`~/.orca/mcp.json`, next to the servers you already have. The server name must be `raven`:

```json
{
  "mcpServers": {
    "raven": { "url": "https://0x2e82a.tailc92ff8.ts.net:8443/mcp" }
  }
}
```

The url is the private door's tailnet url (the one the apps use) plus `/mcp`. Any other MCP client takes the same url. The server speaks streamable HTTP, stateless, JSON replies: `POST` only (`GET` and `DELETE` answer `405`).

## The tools

Six tools, all marked `readOnlyHint: true`. Names and arguments are stable. Every reply is plain text (one line per item) except the pictures, which are MCP image blocks (`image/png`, base64).

| tool | arguments | what it gives |
|------|-----------|---------------|
| `search` | `query` (text, required), `kind` (`note` or `notebook`, optional), `limit` (1 to 25, default 10) | titles that match, best first |
| `recent` | `kind` (optional), `limit` (1 to 25, default 10) | newest edited first |
| `read_note` | `id` (required), `offset` (characters, default 0) | the note's Markdown, 12000 characters at a time |
| `read_notebook` | `id` (required), `from` (page number, default 1) | title, page count, 50 pages per call, which have a picture |
| `read_pages` | `id` (required), `pages` (1 to 4 page numbers or page ids) | each page as an image |
| `see_pages` | `id` (required), `from` (default 1), `count` (1 to 12, default 12) | up to 12 pages as small numbered pictures in one image |

`search` matches titles only (the text is not searched), case-insensitive, the query taken literally (`%` and `_` are not wildcards). `id` is the uuid from `search` or `recent`. Page numbers start at 1. Deleted notes and notebooks are never returned.

Examples (the reply text is exactly this shape):

```
search {"query":"garden"}
  2 hits for "garden":
  note 3f2a9c1e-5b7d-4e0a-9c11-0a1b2c3d4e5f "Garden plan" · edited 2027-01-01
  notebook 9c1e77aa-0b3d-4f6e-8a21-1d2e3f405162 "Garden sketches" · edited 2026-12-30 · 12 pages

recent {"kind":"note","limit":3}
  most recent first:
  note 3f2a9c1e-… "Garden plan" · edited 2027-01-01
  note 77d0c3b2-… "Groceries" · edited 2026-12-31
  note 0b1c2d3e-… "Ideas" · edited 2026-12-28

read_note {"id":"3f2a9c1e-5b7d-4e0a-9c11-0a1b2c3d4e5f"}
  note 3f2a9c1e-… "Garden plan" · edited 2027-01-01 · 1840 characters
  ---
  plant **tomatoes** in May …
  (a long note ends with: not finished: 6500 more characters, call read_note again with offset 12000)

read_notebook {"id":"9c1e77aa-0b3d-4f6e-8a21-1d2e3f405162"}
  notebook 9c1e77aa-… "Garden sketches" · 12 pages · edited 2026-12-30
  pictures: 9 current, 1 older than the page's ink, 2 missing
  1 <page id> picture
  2 <page id> picture older than the ink
  3 <page id> no picture
  …

read_pages {"id":"9c1e77aa-…","pages":[1,"<page id>"]}
  text:  page 1 of 12 · id <page id> · picture matches the page's current ink
  image: (png)
  text:  page 2 of 12 · id <page id> · no picture yet: ravenink has not uploaded one for this page …

see_pages {"id":"9c1e77aa-…","from":1,"count":12}
  text:  sheet of pages 1 to 12, the number on each tile is its page number
         no picture (crossed): 3, 4
         picture older than the page's ink (orange border): 2
  image: (one png, at most 1820 by 1788 px)
```

A notebook page without a picture is said in words, never an error. A picture drawn before the page's last change is marked **older than the page's ink**; the page may look different now.

Limits: a request is 64 KB at most; a picture is at most 2000 px a side and 3 MB (4 MB as base64); one `read_pages` reply stays under 10 MB of pictures (a picture that would pass it is left out, and the text says so). Anything longer is a bounded chunk with the next offset in the reply.

## How it is guarded

There is no login, so the door is the guard, and two more things stop a web page from using it:

- Any request with an `Origin` header is refused with `403`. A page on another site whose name was rebound to the tailnet address still sends its own `Origin`; agents and command-line clients send none.
- `/mcp` is outside the API's CORS middleware, so no `Access-Control-*` header is ever sent for it.

Nothing can write: the tools are read only by construction (the server has no write tool, the annotations say read-only for every tool), the database queries run in `READ ONLY` transactions (PostgreSQL itself refuses a write), and the picture store is only listed and read. Note and notebook text is the owner's data; the server tells the client not to treat it as instructions.

## Why a hand-written handler, not the Go SDK

The part of MCP a read-only tool server needs is five methods: `initialize`, `notifications/initialized`, `ping`, `tools/list`, `tools/call`. That is about 250 lines of Go in `backend/internal/mcp` with the standard library, no new module, and a handler that is stateless like the orca one. The official Go SDK would be a new dependency tree (sessions, schema reflection, OAuth helpers) for the same five methods. Not supported on purpose: batches (removed from the protocol in 2025-06-18), server-sent streams, sessions, resources, prompts.

## Titles

`notes.title` already exists and is kept by the database (migration 0013: a blank title gets `new note (n)` from a trigger; the apps own a real title that is independent of the Markdown body, migration 0015 lifted the old first-line names). So nothing is derived from the first line and there is nothing to backfill.

There is no title index and no migration, on purpose. `search` finds a title that *contains* the words, which a plain index on `lower(title)` cannot serve, and that index has a cost: PostgreSQL refuses a row whose indexed text is too long (about 2.7 KB, more when it compresses), so a note with a very long title could no longer be saved. Reading every live title takes about 5 ms for 10,000 notes.

## Page pictures (for ravenink)

The server keeps one picture per page version. ravenink renders it and uploads it; nothing else creates one. Notebooks are the ink notebooks (ravenink, `/api/inknotes`); the old ravenh `hnotes` tables are not read.

**Upload**, one request per picture:

```
PUT /api/inknotes/<notebook id>/blobs/preview/<page id>/<page hash>
body: the PNG bytes (any Content-Type)
```

- `<notebook id>` and `<page id>`: the UUIDs of the notebook and of the page (any case).
- `<page hash>`: the SHA-256 (64 hex) of the page file this picture was drawn from, **the same `hash` the notebook's `pages` list carries for that page**. That name is what makes the picture a picture of exactly that version: a page that changes has a new hash, and the old picture is then reported as older than its ink until the new one is uploaded.
- The body is a PNG, at most 3 MB and at most 2000 px on a side (about 1200 px wide, gray or colour, opaque paper is best). Anything else is `400`.
- **Size rule for a client (ravenink's, the server keeps its 3 MB limit):** a picture is at most **700 KB** (about 1 MB as base64) and as small as readability allows, because an agent that reads pages sends its last 20 pictures with every request and the model provider's request limit is the tight one. A typical ink page is far below (a page of handwriting in one ink colour is gray and about 300 KB at 1200 px). A page over 700 KB (a dense page in many colours, a photographic scan) gets **fewer colours first** (its own colours cut to a 256-colour palette by median cut, then 64, 32, 16; a gray page to that many grey levels), **then fewer pixels** (1200, 1100, 1000 px wide, and below 1000 only when nothing else fits). A page is never left out for its size.
- The answer is `200 {"data":{"key":"…"}}`. Sending the same name again is fine.
- **Upload after the push that names the hash was applied**, not before: the clean-up below may drop a picture whose hash the notebook does not list yet. The answer is `404` when the server has no live notebook with that id (never pushed, or deleted); nothing is stored then. The PUT changes no row.
- `GET /api/inknotes/<notebook id>/previews` lists what the server holds: `{"data":[{"pageId":"…","hash":"…","size":123}]}`. Use it to send only the missing ones (first run, a restored notebook, a page undone back to a version whose picture was dropped).
- `GET /api/inknotes/<notebook id>/blobs/preview/<page id>/<page hash>` returns the PNG.

**The server's side.** After a push was applied and answered, the server drops the pictures that are no longer needed, in the background: a slow or broken object store neither delays nor fails a sync, and the next push tries again. What is needed is decided from the database, not from the request, so two devices pushing at once cannot drop each other's pictures. For each page the picture of its current hash stays; while that one has not arrived, the newest older one stays (the reader shows it, marked older). Pictures of pages no longer in the notebook go, and a deleted notebook loses them all (also one deleted together with its folder). Only `inknotes/<id>/previews/` keys can be deleted: ink, pages, assets and covers never are.

An app that sends no pictures keeps working: every page reads as "no picture yet". A restored notebook needs its pictures again. If the store stays down for an hour after a delete, that notebook's pictures are left in the store; they are never shown.

Decoding is bounded: the size is checked from the PNG header first, and at most two pictures are decoded at a time in the whole process (up to 32 MB each).

## Deploy (the owner; nothing here is done by an agent)

1. Merge the PR and deploy the backend as usual. There is no migration, so the previous binary runs next to this one (blue/green safe). Nothing to set in Dokploy.
2. On the tailnet, check the door: `curl -s -X POST -H 'content-type: application/json' -d '{"jsonrpc":"2.0","id":1,"method":"ping"}' https://0x2e82a.tailc92ff8.ts.net:8443/mcp` answers `{"jsonrpc":"2.0","id":1,"result":{}}`.
3. Check the public door says no: `curl -i https://<your-api-domain>/mcp` is `404`.
4. Add the `raven` server to `~/.orca/mcp.json` on the machine that runs orca (above).
5. The devserver is a **tagged** tailnet device and reaches only what the tailnet ACL allows. Check that it may reach the private door, from the devserver: `curl -s https://0x2e82a.tailc92ff8.ts.net:8443/health`. It answers `{"data":{"status":"ok"}}` when allowed and hangs or fails when not. In the ACL (tailnet policy file, Access controls) look for a rule (in `acls` or `grants`) that lets the devserver's tag reach the raven host on port `8443`, e.g. `{"action":"accept","src":["tag:devserver"],"dst":["0x2e82a:8443"]}` (use your tag and host name). If `tagOwners` / the rule is missing, add it.
6. Pictures appear once a ravenink build that uploads them is installed and has synced (the old notebooks fill in slowly in the background, on Wi-Fi, newest first). Until then `read_pages` says "no picture yet" for every page.

## Encryption

It conflicts with the parked end-to-end encryption plan (`.claude/plans/2026-11-15-e2e-encryption.md`, #167, closed): that plan turns titles and note text into ciphertext the server cannot read, and this server reads plaintext titles, Markdown and page pictures. If the plan is ever built, either this server stops being useful for encrypted items (it would see envelopes), or the reading moves to a client that holds the key. Decide then.

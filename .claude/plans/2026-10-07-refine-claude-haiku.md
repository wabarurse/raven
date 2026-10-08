---
id: feature/refine-claude-haiku
date: 2026-10-07
primitives: [tauri-command-channel, anthropic-messages-sse, api-key-file]
builds_on: [WAB-248]
gotchas:
  - "Claude Haiku 5.5 rejects any `temperature` (400); the `RefineModel.complete` option is gone. Effort goes in `output_config.effort` ('low' here). Thinking is left at the model's default (adaptive): the SSE parser only takes `text_delta`, so thinking deltas are skipped, not shown."
  - "The API key is a 0600 file `anthropic-api-key` in the app data dir (or TWOZERO_USER_DATA_DIR), read by the Rust side on every call. It is never sent to the webview, SQLite or sync. Save checks it with `/v1/messages/count_tokens` (free) so Settings can say 'Ready' or 'did not accept that key'."
  - "`reqwest` in src-tauri has no `json` feature: send `body.to_string()` with a content-type header. SSE chunks can split a multi-byte character — `SseData` buffers bytes, not strings."
  - "Rust raw strings: a JSON fixture containing `\"## Plan\"` ends an `r##\"…\"##` literal early; the tests use `r###\"…\"###`."
  - "v1 (Electron) still runs Gemma, now through the same single-pass system-prompt flow: `webLlmModel.foldSystem` prepends the system message to the first user turn (Gemma's template has no system role). The proofread pass, the temperature retry and the first-run download prompt are gone from the shared engine; v1 keeps its own install UI and `describeModel`."
  - "The user writes everything in lowercase and wants NO capitals in a refine ('no caps', 2026-10-07 — first misread as 'the answer lost its capitals'). Detecting the style (`lowercaseStyle`) failed on the second refine of a note the first refine had already capitalized, so lowercase is unconditional: every user turn asks for it and `forceLowercase` lowercases every word except all-caps acronyms, code, URLs, [[wiki links]] and #tags (idempotent). `restoreCasing` / `lowercaseStyle` are gone."
  - "Cost transparency is a stderr line, not UI: refine.rs prints `[refine] <model>: N input + M output tokens ≈ $x` per completion (Haiku 5.5 list price), visible in the `tauri dev` log / Console.app for the packaged app."
  - "The v2 harness bridge entry is `refine: { model, setApiKey }` (was `refineModel`); a spec's scripted model may expose `setApiKey` to see what Settings saved, and `window.__native.apiKeys` records every key."
---

# Refine with Claude Haiku 5.5 (desktop v2)

**Problem.** ✦ Refine ran Gemma 2 2B on WebGPU: a 1.5 GB download, a weak model that needed a proofread pass, a retry at a second temperature and a pile of output fix-ups, and still invented or echoed. The user wanted a smarter model with better instructions, paid for with their own API key.

**Result.**
- `shared/notesEngine/src/refine.ts`: one call per chunk, `REFINE_SYSTEM_PROMPT` as a `system` message (keep every fact, add nothing, short notes stay short, Markdown only), chunks of 30k chars, no temperature. `inventedContent` still drops an answer that writes a document around a one-liner; `cleanModelOutput` / `polishMarkdown` / `restoreCasing` stay. `RefineModel.name` feeds the pill and Settings; `RefineManager.name`.
- `desktop/v2/src-tauri/src/refine.rs`: `refine_has_key` / `refine_set_key` / `refine_clear_key` / `refine_check_key` / `refine_complete` (streams text deltas over a `Channel<String>`) / `refine_cancel` (flag checked between chunks). Errors say what to do (bad key, rate limit, overloaded, refusal).
- `desktop/v2/src/lib/claudeRefine.ts`: the `RefineModel` over those commands (`claude-haiku-5-5`, `max_tokens` 16000, `output_config.effort` low); `requestBody` is unit-tested.
- Settings → Refine (`RefineKeySetting.svelte`): password field, Save checks the key, status line, Remove key. The first-run download dialog (`RefineSetup.svelte`) and `RefineModelSetting.svelte` are deleted; a refine with no key shows "Add your Anthropic API key in Settings → Refine."
- `@mlc-ai/web-llm` removed from desktop/v2 (package, lockfile, Vite alias, tsconfig path).

**Cost.** About 1.7k input + 1.6k output tokens per 3k-character chunk at $0.10 / $0.50 per MTok: roughly a tenth of a cent per note.

**Specs.** `desktop/v2/e2e/note-refine.spec.ts` (Settings key flow incl. a refused key and Remove, refine without a key, background refine + Revert, one call with a system message, selection), `desktop/e2e/note-refine.spec.ts` (v1, same single-call assertions), `shared/notesEngine/src/refine.test.ts`, `desktop/v2/src/lib/claudeRefine.test.ts`, `cargo test` (key file + perms, SSE splitting, event parsing, error wording).

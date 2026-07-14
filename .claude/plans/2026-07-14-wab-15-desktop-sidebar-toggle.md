# WAB-15 — desktop: independent sidebar toggles (shadcn Sidebar)

## Context
The desktop app (`desktop/src/renderer`) has two fixed, non-collapsible columns:
- **Primary nav** (`components/Sidebar.tsx`, 220px) — Notes / Handwritten / Todos / Events / Habits / Graph / Settings.
- **Per-feature list** (each `features/*/XList.tsx`, 260px) — items within the active view.

Neither can be hidden, so on smaller windows the editor is cramped. WAB-15 asks to **toggle both independently, using the shadcn `sidebar` component for both**. shadcn is not yet installed (Tailwind v4 present; no `components.json`, `ui/`, `cn`, CVA/clsx/tailwind-merge/lucide/radix).

**Approved decisions:** primary collapses to an **icon rail** (Cmd+B); the list is **offcanvas** (fully hides, Cmd+J). **Wrap the existing lists** in shadcn chrome — keep `EntityListItem` rows/internals unchanged.

## Key design points
- **Two independent `SidebarProvider`s.** shadcn's provider tracks one sidebar (cookie + one keyboard shortcut). Primary provider wraps the app; a second provider wraps each feature screen for the list. The generated `sidebar.tsx` hard-codes shortcut `"b"` and cookie `sidebar_state` — I'll parametrize both via new `SidebarProvider` props (`keyboardShortcut`, `cookieName`) so primary = `b`/`sidebar_state`, list = `j`/`list_state` (otherwise Cmd+B toggles both and cookies collide).
- **Nested fixed-position containment.** shadcn `Sidebar` (variant `sidebar`) renders an in-flow spacer + a `position: fixed` panel anchored `left-0`. The nested list panel would anchor to the viewport and overlap the primary rail. Fix: give `FeatureShell`'s wrapper a CSS containing block (`transform: translateZ(0)` / `contain: layout paint`) so the nested `fixed` panel is scoped to the feature region. Verify visually.
- **Hand-scaffold, not the `shadcn init` CLI** — the CLI fights this repo's custom `electron.vite.config.ts` / `tsconfig.web.json` / `@renderer` alias and would rewrite `global.css`.

## Steps

1. **shadcn foundation**
   1. Add deps to `desktop/package.json`: `class-variance-authority`, `clsx`, `tailwind-merge`, `lucide-react`, `@radix-ui/react-slot`, `@radix-ui/react-tooltip`, `@radix-ui/react-separator`, `@radix-ui/react-dialog` (Sheet).
   2. Add `@` alias → `src/renderer/src` in **both** `electron.vite.config.ts` (renderer `resolve.alias`) and `tsconfig.web.json` (`paths`) — shadcn source imports `@/lib/utils`, `@/components/ui/*`, `@/hooks/use-mobile`.
   3. Create `src/renderer/src/lib/utils.ts` (`cn()`), `hooks/use-mobile.ts`, `components.json` (aliases pointed at `@renderer`, for future `shadcn add`).
   4. Add canonical shadcn **Tailwind-v4** `ui/` components: `sidebar.tsx`, `button.tsx`, `sheet.tsx`, `separator.tsx`, `skeleton.tsx`, `tooltip.tsx`, `input.tsx`. Edit `sidebar.tsx` `SidebarProvider` to accept `keyboardShortcut` + `cookieName` props (default `"b"` / `SIDEBAR_COOKIE_NAME`).

2. **Theme tokens** in `styles/global.css`
   1. Add a `:root` block with shadcn tokens mapped to the current neutral palette: `--background/--foreground/--muted/--muted-foreground/--accent/--accent-foreground/--border/--ring/--radius` and the `--sidebar*` set (`--sidebar`, `--sidebar-foreground`, `--sidebar-primary(-foreground)`, `--sidebar-accent(-foreground)`, `--sidebar-border`, `--sidebar-ring`).
   2. Add an `@theme inline { … }` block (Tailwind v4) so `bg-sidebar`, `text-sidebar-foreground`, `bg-sidebar-accent`, `border-sidebar-border`, etc. that `sidebar.tsx` uses resolve to utilities. Keep existing `--list-width`; drop reliance on the old `--sidebar-width` (shadcn owns it).

3. **Primary sidebar** → `components/AppSidebar.tsx` (replaces `Sidebar.tsx`)
   1. `<Sidebar collapsible="icon">` with `SidebarHeader` (keep the macOS traffic-light drag region), `SidebarContent` → `SidebarMenu` mapping the existing `VIEW_TABS` to `SidebarMenuButton` (add a lucide icon per view so the icon rail is meaningful), driven by `useAppState()`. `SidebarFooter` holds `<SyncStatusPill/>`.
   2. Delete old `components/Sidebar.tsx`.

4. **App shell** — `App.tsx`
   1. Wrap tree in primary `<SidebarProvider>` (default open). Render `<AppSidebar/>` + `<SidebarInset>` containing a slim top header with the primary `<SidebarTrigger/>` (+ drag region) and `<Content/>`.

5. **Reusable list shell** — new `components/FeatureShell.tsx`
   1. Props: `list: ReactNode`, `children: ReactNode`. Renders a nested `<SidebarProvider keyboardShortcut="j" cookieName="list_state">` inside a containing-block wrapper (step "nested fixed" above), a `<Sidebar side="left" collapsible="offcanvas">` (width set to the current 260px via `style={{ "--sidebar-width": "260px" }}`) whose `SidebarContent` renders `{list}`, a header row with the list `<SidebarTrigger/>`, and `<SidebarInset>{children}</SidebarInset>`.

6. **Adopt the shell in the 5 feature screens** (`NoteScreen`, `HnoteScreen`, `TodoScreen`, `EventScreen`, `HabitScreen`)
   1. Replace the current `<div flex h-full><XList/><div flex-1>…</div></div>` with `<FeatureShell list={<XList …/>}>{editor/detail}</FeatureShell>`. Existing per-screen toolbars (Link…/Delete) stay inside the shell children. Graph/Settings screens are untouched (no list).
   2. In each `XList.tsx`, strip only the outer sizing/chrome (`width: var(--list-width)`, `border-r`, `bg-neutral-950`) from the root `<div>` (that chrome now comes from the shadcn `Sidebar`); leave headers, `EntityListItem` rows, and handlers unchanged.

## Verification
1. `cd desktop && npm install` then `npm run typecheck` (runs `tsconfig.node` + `tsconfig.web`) — must pass.
2. `make dev-desktop` (or `cd desktop && npm run dev`) with the local stack; visually confirm:
   - Primary Cmd+B (and its trigger) collapses nav to an **icon rail**, icons still switch views.
   - List Cmd+J (and its trigger) **fully hides/shows** the per-feature list, independently of the primary state, on every feature screen.
   - Selecting notes/todos/etc. and the Link…/Delete toolbars still work; dark theme matches the current look.
3. `npm run build:unpack` to confirm a production renderer build succeeds (fixed-position containment behaves the same as dev).

## Housekeeping (post-approval, per repo conventions)
- Copy this plan to `desktop/.claude/plans/` … actually repo-root `.claude/plans/2026-07-14-wab-15-desktop-sidebar-toggle.md`.
- After implementation: Linear `[Branch Log]` comment on WAB-15, commit `feat: implement WAB-15 desktop: sidebar toggle`, push `wabarurse/wab-15-desktop-sidebar-toggle`, open PR (per the create-feature-branch skill).
- Update `.claude/memory-bank.md` with the shadcn-adoption + dual-provider decision.

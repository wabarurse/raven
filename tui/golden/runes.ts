// Svelte's `$state` rune, for the one `.svelte.ts` module the generator loads outside the Svelte
// compiler (the toast list behind shareLinks.ts): a plain value is all a single run needs. Import
// this before the module that needs it.
;(globalThis as { $state?: unknown }).$state = <T>(value: T): T => value

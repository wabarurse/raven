import {
  SearchCursor,
  SearchQuery,
  closeSearchPanel,
  findNext,
  findPrevious,
  getSearchQuery,
  setSearchQuery,
} from '@codemirror/search'
import type { EditorView, Panel } from '@codemirror/view'

/**
 * A deliberately minimal in-note find bar (WAB-9). The `@codemirror/search`
 * default panel exposes replace, regexp, case, whole-word and "all" controls —
 * far more than a notes app needs. This custom panel keeps just: a query input,
 * a live match count, prev/next, and close. Wire it into `search({ createPanel })`.
 */

function el<K extends keyof HTMLElementTagNameMap>(
  tag: K,
  className: string,
  style: Partial<CSSStyleDeclaration>,
): HTMLElementTagNameMap[K] {
  const node = document.createElement(tag)
  node.className = className
  Object.assign(node.style, style)
  return node
}

// Count matches for the current query so the bar can show "3 / 12".
function matchInfo(view: EditorView): { total: number; current: number } {
  const query = getSearchQuery(view.state)
  if (!query.search) return { total: 0, current: 0 }
  const { from } = view.state.selection.main
  const doc = view.state.doc
  let total = 0
  let current = 0
  try {
    const cursor = new SearchCursor(
      doc,
      query.search,
      0,
      doc.length,
      query.caseSensitive ? undefined : (s) => s.toLowerCase(),
    )
    while (!cursor.next().done) {
      total++
      if (cursor.value.from <= from && cursor.value.to >= from) current = total
    }
  } catch {
    return { total: 0, current: 0 }
  }
  return { total, current }
}

export function simpleSearchPanel(view: EditorView): Panel {
  const dom = el('div', 'cm-simple-search', {
    display: 'flex',
    alignItems: 'center',
    gap: '6px',
    padding: '6px 8px',
    background: '#171717',
    borderBottom: '1px solid #262626',
    fontSize: '13px',
  })
  // Let CodeMirror route Mod-f / Enter / Escape through its search keymap
  // instead of the DOM default; keydown handlers below cover the essentials.
  dom.addEventListener('mousedown', (e) => e.stopPropagation())

  const input = el('input', 'cm-simple-search-input', {
    flex: '1',
    minWidth: '0',
    background: '#262626',
    border: 'none',
    borderRadius: '4px',
    color: '#e5e5e5',
    padding: '4px 8px',
    outline: 'none',
  })
  input.setAttribute('placeholder', 'find in note…')
  input.setAttribute('aria-label', 'find in note')

  const count = el('span', 'cm-simple-search-count', {
    color: '#737373',
    fontVariantNumeric: 'tabular-nums',
    minWidth: '52px',
    textAlign: 'right',
  })

  const mkBtn = (label: string, title: string) => {
    const b = el('button', 'cm-simple-search-btn', {
      background: 'transparent',
      border: 'none',
      color: '#a3a3a3',
      cursor: 'pointer',
      padding: '2px 6px',
      borderRadius: '4px',
      lineHeight: '1',
    })
    b.type = 'button'
    b.textContent = label
    b.title = title
    return b
  }

  const prevBtn = mkBtn('‹', 'previous match (shift+enter)')
  const nextBtn = mkBtn('›', 'next match (enter)')
  const closeBtn = mkBtn('✕', 'close (esc)')

  function commitQuery(runFind: 'next' | 'prev' | 'none') {
    view.dispatch({
      effects: setSearchQuery.of(new SearchQuery({ search: input.value })),
    })
    if (input.value && runFind === 'next') findNext(view)
    else if (input.value && runFind === 'prev') findPrevious(view)
    refreshCount()
  }

  function refreshCount() {
    const { total, current } = matchInfo(view)
    count.textContent = input.value ? (total ? `${current}/${total}` : 'no results') : ''
  }

  input.addEventListener('input', () => commitQuery('none'))
  input.addEventListener('keydown', (e) => {
    if (e.key === 'Enter') {
      e.preventDefault()
      commitQuery(e.shiftKey ? 'prev' : 'next')
    } else if (e.key === 'Escape') {
      e.preventDefault()
      closeSearchPanel(view)
    }
  })
  prevBtn.addEventListener('click', () => commitQuery('prev'))
  nextBtn.addEventListener('click', () => commitQuery('next'))
  closeBtn.addEventListener('click', () => closeSearchPanel(view))

  dom.append(input, count, prevBtn, nextBtn, closeBtn)

  return {
    dom,
    top: true,
    mount() {
      // Seed the input from any existing query (e.g. reopened panel) and focus.
      const q = getSearchQuery(view.state)
      if (q.search) input.value = q.search
      refreshCount()
      input.focus()
      input.select()
    },
    update(u) {
      if (u.docChanged || u.selectionSet || u.transactions.some((t) => t.effects.length))
        refreshCount()
    },
  }
}

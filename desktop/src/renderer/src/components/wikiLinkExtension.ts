import { autocompletion, type CompletionContext, type CompletionResult } from '@codemirror/autocomplete'
import { syntaxTree } from '@codemirror/language'
import type { EditorState } from '@codemirror/state'
import { wikilinkExtension } from 'strata-editor'
import type { EntityType } from '../lib/api/types'

export type WikiLinkTarget = { type: EntityType; id: string; label: string }
type Options = {
  targets: () => WikiLinkTarget[]
  pick: (target: WikiLinkTarget) => void
  open: (type: EntityType, id: string) => void
}

function isLiteral(state: EditorState, from: number, pos: number): boolean {
  const prefix = state.sliceDoc(state.doc.lineAt(from).from, from)
  if ((prefix.match(/\\+$/)?.[0].length ?? 0) % 2 === 1) return true
  for (let node = syntaxTree(state).resolveInner(pos, -1); node; node = node.parent!) {
    if (/^(InlineCode|FencedCode|CodeBlock|HTMLBlock|Comment|Image)$/.test(node.name)) return true
    if (node.name === 'Link' && node.getChild('URL')) return true
  }
  return false
}

export function wikiLinkSource(options: Pick<Options, 'targets' | 'pick'>) {
  return (context: CompletionContext): CompletionResult | null => {
    if (!context.state.selection.main.empty) return null
    const match = context.matchBefore(/\[\[[^\[\]\n|]*$/)
    if (!match || isLiteral(context.state, match.from, context.pos)) return null
    const query = match.text.slice(2).toLowerCase()
    return {
      from: match.from,
      filter: false,
      options: options.targets()
        .filter((target) => target.label.toLowerCase().includes(query))
        .map((target) => ({
          label: target.label,
          apply(view, _completion, from, to) {
            const closers = view.state.sliceDoc(to, to + 2).match(/^\]{1,2}/)?.[0].length ?? 0
            const label = target.label.replace(/[\[\]|\r\n]/g, ' ')
            const insert = `[[${target.type}:${target.id}|${label}]]`
            view.dispatch({
              changes: { from, to: to + closers, insert },
              selection: { anchor: from + insert.length },
              userEvent: 'input.complete',
            })
            options.pick(target)
          },
        })),
    }
  }
}

export function wikiLinkExtension(options: Options) {
  return [
    autocompletion({ override: [wikiLinkSource(options)], activateOnTyping: true }),
    wikilinkExtension({
      triggerOn: 'click',
      onClick(target, _alias, event) {
        if (event.button !== 0) return
        const match = /^note:(.+)$/.exec(target)
        if (match) options.open('note', match[1])
      },
    }),
  ]
}

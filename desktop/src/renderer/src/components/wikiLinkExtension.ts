import { autocompletion, closeCompletion, type Completion, type CompletionContext, type CompletionResult } from '@codemirror/autocomplete'
import { syntaxTree } from '@codemirror/language'
import type { EditorState } from '@codemirror/state'
import type { EditorView } from '@codemirror/view'
import { wikilinkExtension } from 'strata-editor'
import type { EntityType } from '../lib/api/types'

export type WikiLinkTarget = { type: EntityType; id: string; label: string; target?: string; aliases?: string[]; section?: { name: string; level?: number } }
type Options = {
  targets: () => WikiLinkTarget[]
  pick: (target: WikiLinkTarget) => void
  create?: (name: string) => Promise<WikiLinkTarget>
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

function insertLink(view: EditorView, target: WikiLinkTarget, from: number, to: number, pick: Options['pick']) {
  const closers = view.state.sliceDoc(to, to + 2).match(/^\]{1,2}/)?.[0].length ?? 0
  const label = target.label.replace(/[\[\]|\r\n]/g, ' ')
  const insert = target.target ? `[[${target.target}]]` : `[[${target.type}:${target.id}|${label}]]`
  view.dispatch({
    changes: { from, to: to + closers, insert },
    selection: { anchor: from + insert.length },
    userEvent: 'input.complete',
  })
  pick(target)
}

export function wikiLinkSource(options: Pick<Options, 'targets' | 'pick' | 'create'>) {
  const creating = new WeakSet<EditorView>()
  return (context: CompletionContext): CompletionResult | null => {
    if (!context.state.selection.main.empty) return null
    const match = context.matchBefore(/\[\[[^\[\]\n|]*$/)
    if (!match || isLiteral(context.state, match.from, context.pos)) return null
    const query = match.text.slice(2)
    const hash = query.indexOf('#')
    const normalize = (text: string) => text.trim().normalize('NFC').toLocaleLowerCase()
    const completions: Completion[] = options.targets()
      .filter(target => {
        if (hash < 0) return !target.section && [target.label, ...(target.aliases ?? [])].some(name => normalize(name).includes(normalize(query)))
        if (!target.section) return false
        const note = normalize(query.slice(0, hash)), section = normalize(query.slice(hash + 1))
        const matchesNote = note
          ? [target.label.split('#')[0], target.target?.split('#')[0] ?? '', ...(target.aliases ?? [])].some(name => normalize(name) === note)
          : target.target?.startsWith('#')
        return matchesNote && normalize(target.section.name).includes(section)
      })
      .map((target) => ({
        label: target.label,
        detail: target.section ? target.section.level ? `Heading ${target.section.level}` : 'Block' : undefined,
        apply(view, _completion, from, to) {
          insertLink(view, target, from, to, options.pick)
        },
      }))
    const create = options.create
    if (create && hash < 0) {
      const name = query.trim()
      completions.push({
        label: query.trim() ? `Create new note: ${name}` : 'Create new note',
        async apply(view, _completion, from, to) {
          if (creating.has(view)) return
          creating.add(view)
          closeCompletion(view)
          const { doc, selection } = view.state
          let target: WikiLinkTarget
          try {
            target = await create(name)
          } catch {
            return
          } finally {
            creating.delete(view)
          }
          if (!view.dom.isConnected || view.state.doc !== doc || !view.state.selection.eq(selection)) return
          insertLink(view, target, from, to, options.pick)
        },
      })
    }
    return { from: match.from, filter: false, options: completions }
  }
}

export function wikiLinkExtension(options: Options) {
  return [
    autocompletion({ override: [wikiLinkSource(options)], activateOnTyping: true }),
    wikilinkExtension({
      triggerOn: 'click',
      onClick(target, _alias, event) {
        if (event.button !== 0) return
        const match = /^(note|hnote|todo|event|habit|file|email):(.+)$/.exec(target)
        if (match) options.open(match[1] as EntityType, match[2])
      },
    }),
  ]
}

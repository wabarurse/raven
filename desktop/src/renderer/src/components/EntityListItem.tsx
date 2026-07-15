import type { ReactNode } from 'react'

type Props = {
  title: string
  subtitle: string
  selected: boolean
  onSelect: () => void
  actions?: ReactNode
}

export function EntityListItem({ title, subtitle, selected, onSelect, actions }: Props) {
  return (
    <div
      onClick={onSelect}
      className={`group relative cursor-pointer border-b border-neutral-800/50 px-3 py-2.5 transition-colors ${
        selected ? 'bg-neutral-800' : 'hover:bg-neutral-900'
      }`}
    >
      <p className="truncate text-sm text-neutral-200">{title}</p>
      <p className="mt-0.5 text-xs text-neutral-600">{subtitle}</p>

      {actions && (
        <div className="absolute right-2 top-2 hidden items-center gap-1 group-hover:flex has-[[data-state=open]]:flex">
          {actions}
        </div>
      )}
    </div>
  )
}

import { useTodos, useCreateTodo, useUpdateTodo, useDeleteTodo } from '../../hooks/useTodos'
import { EntityListItem } from '../../components/EntityListItem'
import { EntityLinkButton } from '../../components/EntityLinkButton'
import { formatDate } from '../../lib/format'
import type { Todo } from '../../lib/api/types'

type Props = {
  selectedTodoId: string | undefined
  onSelect: (id: string) => void
}

export function TodosList({ selectedTodoId, onSelect }: Props) {
  const { data: todos = [] } = useTodos()
  const createTodo = useCreateTodo()
  const updateTodo = useUpdateTodo()
  const deleteTodo = useDeleteTodo()

  function handleCreate() {
    createTodo.mutate({ name: 'New todo' }, { onSuccess: (todo: Todo) => onSelect(todo.id) })
  }

  return (
    <div
      className="flex h-full w-full flex-col"
    >
      <div className="flex items-center justify-between border-b border-neutral-800 px-3 py-3">
        <span className="text-xs font-semibold uppercase tracking-wider text-neutral-500">
          Todos
        </span>
        <button
          onClick={handleCreate}
          disabled={createTodo.isPending}
          className="rounded-md bg-neutral-800 px-2 py-1 text-xs text-neutral-300 hover:bg-neutral-700 transition-colors disabled:opacity-50"
        >
          + New
        </button>
      </div>

      <div className="flex-1 overflow-y-auto">
        {todos.length === 0 && (
          <p className="px-4 py-6 text-center text-xs text-neutral-600">No todos yet</p>
        )}
        {todos.map((todo) => (
          <EntityListItem
            key={todo.id}
            title={todo.name || 'Untitled todo'}
            subtitle={todo.dueDate ? formatDate(todo.dueDate) : 'No due date'}
            selected={selectedTodoId === todo.id}
            onSelect={() => onSelect(todo.id)}
            actions={
              <>
                <EntityLinkButton entityType="todo" entityId={todo.id} />
                <button
                  onClick={(e) => {
                    e.stopPropagation()
                    updateTodo.mutate({ id: todo.id, body: { is_completed: !todo.isCompleted } })
                  }}
                  title={todo.isCompleted ? 'Mark incomplete' : 'Mark complete'}
                  className="rounded p-0.5 text-neutral-500 hover:text-green-400 transition-colors"
                >
                  {todo.isCompleted ? '☑' : '☐'}
                </button>
                <button
                  onClick={(e) => {
                    e.stopPropagation()
                    updateTodo.mutate({ id: todo.id, body: { is_pinned: !todo.isPinned } })
                  }}
                  title={todo.isPinned ? 'Unpin' : 'Pin'}
                  className="rounded p-0.5 text-neutral-500 hover:text-yellow-400 transition-colors"
                >
                  {todo.isPinned ? '📌' : '🖈'}
                </button>
                <button
                  onClick={(e) => {
                    e.stopPropagation()
                    deleteTodo.mutate(todo.id)
                  }}
                  title="Delete"
                  className="rounded p-0.5 text-neutral-500 hover:text-red-400 transition-colors"
                >
                  ×
                </button>
              </>
            }
          />
        ))}
      </div>
    </div>
  )
}

import { useState } from 'react'
import { TodosList } from './TodosList'
import { FeatureShell } from '../../components/FeatureShell'
import { LinkPicker } from '../../components/LinkPicker'
import { useTodos, useUpdateTodo, useDeleteTodo } from '../../hooks/useTodos'
import { useAppState } from '../../lib/appState'

export function TodoScreen() {
  const { selectedByView, setSelected } = useAppState()
  const selectedTodoId = selectedByView.todos
  const setSelectedTodoId = (id: string | undefined) => setSelected('todos', id)
  const [linkPickerOpen, setLinkPickerOpen] = useState(false)
  const { data: todos = [] } = useTodos()
  const updateTodo = useUpdateTodo()
  const deleteTodo = useDeleteTodo()

  const selectedTodo = todos.find((t) => t.id === selectedTodoId)

  return (
    <FeatureShell list={<TodosList selectedTodoId={selectedTodoId} onSelect={setSelectedTodoId} />}>
      <div className="flex flex-1 flex-col overflow-hidden">
        {selectedTodo ? (
          <>
            <div className="flex items-center justify-end gap-2 border-b border-neutral-800 px-4 py-2 shrink-0">
              <button
                onClick={() => setLinkPickerOpen(true)}
                className="rounded-md bg-neutral-800 px-2.5 py-1 text-xs text-neutral-300 hover:bg-neutral-700 transition-colors"
              >
                Link...
              </button>
              <button
                onClick={() => {
                  deleteTodo.mutate(selectedTodo.id)
                  setSelectedTodoId(undefined)
                }}
                className="rounded-md bg-neutral-800 px-2.5 py-1 text-xs text-neutral-300 hover:bg-red-900/40 hover:text-red-300 transition-colors"
              >
                Delete
              </button>
            </div>
            {linkPickerOpen && (
              <LinkPicker
                entityType="todo"
                entityId={selectedTodo.id}
                onClose={() => setLinkPickerOpen(false)}
              />
            )}

            <div className="flex-1 overflow-y-auto">
              <div className="mx-auto flex max-w-xl flex-col gap-4 px-10 py-10">
                <input
                  value={selectedTodo.name}
                  onChange={(e) =>
                    updateTodo.mutate({ id: selectedTodo.id, body: { name: e.target.value } })
                  }
                  className="w-full bg-transparent text-xl font-medium text-neutral-100 outline-none"
                  placeholder="Todo name"
                />

                <label className="flex items-center gap-2 text-sm text-neutral-400">
                  Due date
                  <input
                    type="date"
                    value={selectedTodo.dueDate ?? ''}
                    onChange={(e) =>
                      updateTodo.mutate({
                        id: selectedTodo.id,
                        body: { due_date: e.target.value || null },
                      })
                    }
                    className="rounded-md border border-neutral-800 bg-neutral-900 px-2 py-1 text-sm text-neutral-200 outline-none"
                  />
                </label>

                <label className="flex items-center gap-2 text-sm text-neutral-400">
                  <input
                    type="checkbox"
                    checked={selectedTodo.isCompleted}
                    onChange={(e) =>
                      updateTodo.mutate({
                        id: selectedTodo.id,
                        body: { is_completed: e.target.checked },
                      })
                    }
                  />
                  Completed
                </label>
              </div>
            </div>
          </>
        ) : (
          <div className="flex flex-1 items-center justify-center">
            <p className="text-sm text-neutral-600">Select a todo or create one</p>
          </div>
        )}
      </div>
    </FeatureShell>
  )
}

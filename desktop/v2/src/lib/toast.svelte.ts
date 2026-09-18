// Transient notices in the bottom-right corner (the v1 app used sonner). Also
// the module `sonner` resolves to in this app, so reused v1 code that calls
// `toast.success/error` reports here (see vite.config.ts).

export type Toast = { id: number; kind: 'success' | 'error' | 'info'; message: string }

class Toasts {
  items = $state<Toast[]>([])
  private next = 0

  push(kind: Toast['kind'], message: string, ms = 4000): void {
    const id = ++this.next
    this.items.push({ id, kind, message })
    setTimeout(() => this.dismiss(id), ms)
  }

  dismiss(id: number): void {
    this.items = this.items.filter((t) => t.id !== id)
  }
}

export const toasts = new Toasts()

export const toast = Object.assign((message: string) => toasts.push('info', message), {
  success: (message: string) => toasts.push('success', message),
  error: (message: string) => toasts.push('error', message, 6000),
  message: (message: string) => toasts.push('info', message),
})

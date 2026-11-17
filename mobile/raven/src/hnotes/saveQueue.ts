/** Serial saves per page. A flush includes in-flight writes and edits made during
 * those writes; failed pages stay dirty so an explicit retry cannot lose them. */
export class PageSaveQueue {
  private dirty = new Set<string>()
  private timers = new Map<string, ReturnType<typeof setTimeout>>()
  private running = new Map<string, Promise<void>>()
  constructor(private save: (id: string) => Promise<void>, private delay: number,
    private changed: (pending: boolean) => void = () => {}, private failed: (error: unknown) => void = () => {}) {}

  schedule(id: string): void {
    this.dirty.add(id)
    clearTimeout(this.timers.get(id))
    this.timers.set(id, setTimeout(() => { this.timers.delete(id); void this.flushPage(id).catch(this.failed) }, this.delay))
    this.changed(true)
  }

  async flushPage(id: string): Promise<void> {
    clearTimeout(this.timers.get(id))
    this.timers.delete(id)
    const active = this.running.get(id)
    if (active) { await active; if (this.dirty.has(id)) await this.flushPage(id); return }
    if (!this.dirty.delete(id)) return
    const task = this.save(id).catch((error) => { this.dirty.add(id); throw error }).finally(() => {
      this.running.delete(id)
      this.changed(this.dirty.size > 0 || this.running.size > 0)
    })
    this.running.set(id, task)
    await task
    if (this.dirty.has(id)) await this.flushPage(id)
  }

  async flush(): Promise<void> {
    // allSettled: even when one page fails, every other in-flight save must
    // settle before a caller can tear down the native canvas.
    while (this.dirty.size || this.running.size) {
      const results = await Promise.allSettled([...new Set([...this.dirty, ...this.running.keys()])].map((id) => this.flushPage(id)))
      const failure = results.find((r) => r.status === 'rejected')
      if (failure?.status === 'rejected') throw failure.reason
    }
  }

  forget(id: string): void {
    clearTimeout(this.timers.get(id)); this.timers.delete(id); this.dirty.delete(id)
    this.changed(this.dirty.size > 0 || this.running.size > 0)
  }
}

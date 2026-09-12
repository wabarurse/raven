import { apiFetch } from '../apiFetch'

/** A stuck connection must release the scheduler so reconnect/retry can run. */
export async function syncFetch<T>(base: string, path: string, options?: RequestInit): Promise<T> {
  const controller = new AbortController()
  const timer = setTimeout(() => controller.abort(), 20_000)
  try { return await apiFetch<T>(base, path, { ...options, signal: controller.signal }) }
  finally { clearTimeout(timer) }
}

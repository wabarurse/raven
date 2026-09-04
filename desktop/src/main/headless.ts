// WAB-178: decide whether this launch must stay off the user's screen.
//
// Automation harnesses (Playwright's `_electron`) start Electron with
// `--remote-debugging-port=0` (or `--remote-debugging-pipe`) so they can attach
// over CDP. Playwright's loader strips those from `process.argv`, but Electron
// still sees them on the Chromium command line, so `app.commandLine.hasSwitch`
// is a reliable "driven by a test" signal that needs no cooperation from the
// spec. `TWOZERO_HEADLESS` overrides the auto-detection in either direction:
// `1|true|yes|on` forces headless (any other launcher), anything else (`0`,
// `false`, empty, …) forces a visible window (watch a spec run).
//
// Pure — no Electron import — so it is unit-testable in jsdom.

const TRUTHY = new Set(['1', 'true', 'yes', 'on'])

export const AUTOMATION_SWITCHES = ['remote-debugging-port', 'remote-debugging-pipe'] as const

export function resolveHeadless(
  env: Record<string, string | undefined>,
  hasSwitch: (name: string) => boolean,
): boolean {
  const override = env.TWOZERO_HEADLESS
  if (override !== undefined) return TRUTHY.has(override.trim().toLowerCase())
  return AUTOMATION_SWITCHES.some((s) => hasSwitch(s))
}

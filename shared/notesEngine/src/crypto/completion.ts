/**
 * The step-5 report of a lost-device re-key (SPEC.md §5.7.4). Only
 * `verifyRekeyComplete` can issue one: reports are frozen and registered in a
 * module-private WeakSet, and `dropRetiredKeys` refuses any object that isn't
 * registered, so a caller can't skip verification by building
 * `{ complete: true, problems: [] }` by hand.
 */
export type RekeyCompletion = Readonly<{ rekeyKid: number; complete: boolean; problems: readonly string[] }>

const issued = new WeakSet<object>()

/** @internal used by verifyRekeyComplete only; not in the package index. */
export function issueCompletion(rekeyKid: number, problems: string[]): RekeyCompletion {
  const report = Object.freeze({ rekeyKid, complete: problems.length === 0, problems: Object.freeze([...problems]) })
  issued.add(report)
  return report
}

export const isIssuedCompletion = (c: unknown): c is RekeyCompletion => typeof c === 'object' && c !== null && issued.has(c)

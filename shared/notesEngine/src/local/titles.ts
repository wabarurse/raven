/** SQLite expressions shared by both local stores. Evaluate inside the write
 * statement so simultaneous creations cannot choose the same available number.
 * Include trashed notes so restoring one doesn't introduce a duplicate default.
 */
export function nextTitleSql(kind: 'note' | 'hnote'): string {
  const prefix = `new ${kind} (`
  const number = `CAST(substr(title, ${prefix.length + 1}, length(title) - ${prefix.length + 1}) AS INTEGER)`
  return `(SELECT '${prefix}' || (COALESCE(MAX(${number}), 0) + 1) || ')'
    FROM ${kind}s WHERE title = '${prefix}' || ${number} || ')')`
}

/** Give old unnamed rows stable titles once; preserve every existing name.
 * Hnotes are single-writer, so repaired names must be included in the next push.
 */
export function backfillTitlesSql(kind: 'note' | 'hnote'): string {
  return `WITH numbered AS MATERIALIZED (
    SELECT id, ROW_NUMBER() OVER (ORDER BY created_at, id) AS n FROM ${kind}s
    WHERE title IS NULL OR trim(title, char(9) || char(10) || char(13) || ' ') = ''
  ), base AS MATERIALIZED (SELECT ${nextTitleSql(kind)} AS title)
  UPDATE ${kind}s SET ${kind === 'hnote' ? 'dirty = 1,' : ''} title = 'new ${kind} (' ||
    (CAST(substr((SELECT title FROM base), ${`new ${kind} (`.length + 1}) AS INTEGER)
      + (SELECT n FROM numbered WHERE numbered.id = ${kind}s.id) - 1) || ')'
  WHERE id IN (SELECT id FROM numbered);`
}

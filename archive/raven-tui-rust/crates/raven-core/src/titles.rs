//! Default titles — a port of `shared/notesEngine/src/local/titles.ts`.
//!
//! The functions return SQLite expressions, evaluated inside the write statement so two
//! simultaneous creations cannot pick the same number. Trashed notes count, so restoring one
//! never produces a duplicate default. The text is byte-identical to the TypeScript's, which
//! `golden/expected/titles.json` pins.

/// Which store the title belongs to. The table is `<kind>s`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TitleKind {
    Note,
    Hnote,
}

impl TitleKind {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Note => "note",
            Self::Hnote => "hnote",
        }
    }

    fn prefix(self) -> String {
        format!("new {} (", self.as_str())
    }
}

/// An expression yielding the next free `new <kind> (N)` title.
pub fn next_title_sql(kind: TitleKind) -> String {
    let prefix = kind.prefix();
    let at = prefix.len() + 1;
    let number = format!("CAST(substr(title, {at}, length(title) - {at}) AS INTEGER)");
    format!(
        "(SELECT '{prefix}' || (COALESCE(MAX({number}), 0) + 1) || ')'\n    FROM {kind}s WHERE title = '{prefix}' || {number} || ')')",
        kind = kind.as_str()
    )
}

/// A statement that gives old unnamed rows stable titles once and keeps every existing name.
/// Handwritten notes are single-writer, so their repaired names are marked for the next push.
pub fn backfill_titles_sql(kind: TitleKind) -> String {
    let prefix = kind.prefix();
    let table = format!("{}s", kind.as_str());
    let dirty = if kind == TitleKind::Hnote { "dirty = 1," } else { "" };
    format!(
        "WITH numbered AS MATERIALIZED (\n    SELECT id, ROW_NUMBER() OVER (ORDER BY created_at, id) AS n FROM {table}\n    \
         WHERE title IS NULL OR trim(title, char(9) || char(10) || char(13) || ' ') = ''\n  \
         ), base AS MATERIALIZED (SELECT {next} AS title)\n  \
         UPDATE {table} SET {dirty} title = '{prefix}' ||\n    \
         (CAST(substr((SELECT title FROM base), {at}) AS INTEGER)\n      \
         + (SELECT n FROM numbered WHERE numbered.id = {table}.id) - 1) || ')'\n  \
         WHERE id IN (SELECT id FROM numbered);",
        next = next_title_sql(kind),
        at = prefix.len() + 1,
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_sql_is_byte_identical_to_the_typescript() {
        let golden: serde_json::Value =
            serde_json::from_str(include_str!("../../../../../tui/golden/expected/titles.json"))
                .expect("golden file parses");
        for kind in [TitleKind::Note, TitleKind::Hnote] {
            let expected = &golden["sql"][kind.as_str()];
            assert_eq!(next_title_sql(kind), expected["next"].as_str().expect("next"), "{kind:?} next");
            assert_eq!(
                backfill_titles_sql(kind),
                expected["backfill"].as_str().expect("backfill"),
                "{kind:?} backfill"
            );
        }
    }
}

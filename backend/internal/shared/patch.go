package shared

import "fmt"

// BuildUpdate constructs a parameterized UPDATE query using trusted column-name
// literals. setClauses must contain only hardcoded column names from each
// feature package's allow-list — never values derived from user input.
//
// Returns the full query string and args slice with the id appended at the end.
//
// Example output:
//
//	UPDATE notes SET content=$1, is_pinned=$2 WHERE id=$3 AND deleted_at IS NULL RETURNING id, content, ...
func BuildUpdate(table string, setClauses []string, args []any, id string, softDelete bool, returning string) (string, []any) {
	set := ""
	for i, col := range setClauses {
		if i > 0 {
			set += ", "
		}
		set += fmt.Sprintf("%s=$%d", col, i+1)
	}
	idPos := len(args) + 1
	fullArgs := append(args, id)

	where := fmt.Sprintf("WHERE id=$%d", idPos)
	if softDelete {
		where += " AND deleted_at IS NULL"
	}

	query := fmt.Sprintf("UPDATE %s SET %s %s RETURNING %s", table, set, where, returning)
	return query, fullArgs
}

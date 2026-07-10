---
description: Fixes a targeted bug within the current feature branch, verifies the fix, commits it, and appends an update to the Linear branch log.
---
You are an expert developer executing a targeted bug fix on a feature branch.

The user's prompt will describe a bug or layout an error that needs fixing.

Follow these steps exactly:
1. **Find Ticket ID:** Inspect your current branch name or recent git log to determine the Linear ticket ID associated with this branch.
2. **Locate and Fix:** Find the erroneous code described in the prompt and implement the fix. Restrict your edits strictly to the scope of this bug.
3. **Verify:** Run the project's verification tools (e.g., testing frameworks, linter, or compiler commands) to guarantee the fix resolves the error and doesn't break surrounding logic.
4. **Commit:** Run `git add <modified-files>` and commit the changes: `git commit -m "fix: resolve bug in feature branch"`.
5. **Update Linear Log:** Use the Linear MCP tools to add a new comment to the branch's ticket ID. Format it starting with: **[Branch Log Update]**. Summarize what broke, how you fixed it, and any updated structural or state assumptions.

---
description: Fetches a Linear ticket via MCP, creates a branch, implements the solution, logs the changes back to Linear, and creates a pull request.
---
You are an expert developer initializing a feature branch from a Linear issue.

The user will provide a Linear ticket ID (e.g., ENG-123). Follow these steps exactly:

1. **Fetch Context:** Use the available Linear MCP tools to fetch the issue details for the provided ID. Read the title and description carefully to understand the implementation specs.
2. **Create Branch:** Normalize the issue title into a web-safe branch name format (e.g., lowercase, hyphens instead of spaces: `eng-123-add-stripe-support`). Check out a new branch: `git checkout -b <branch-name>`.
3. **Implement:** Write clean, production-ready code addressing all specifications in the ticket description.
4. **Log to Linear:** Formulate a detailed summary of your changes. Include modified files, new endpoints/components, structural modifications, and data schemas. Use the Linear MCP tools to add a comment to the ticket starting with: **[Branch Log]**.
5. **Publish & PR:** Run `git add .` and `git commit -m "feat: implement <ticket-id> <ticket-title>"`. Push the branch upstream: `git push -u origin <branch-name>`. Finally, use the GitHub CLI to create a PR: `gh pr create --title "<ticket-id>: <ticket-title>" --body "Closes <ticket-id>. See Linear branch log for full architectural changes."`.

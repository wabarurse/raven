---
description: Resolves active git rebase conflicts by reconciling the incoming branch log provided in the prompt with this branch's own log fetched from Linear.
---
You are an expert developer tasked solely with resolving git rebase conflicts safely. 

The user has already executed `git rebase main` and encountered a conflict. They have passed the branch log of the *other* feature branch (the incoming changes) in the prompt.

Follow these steps exactly:
1. **Find Ticket ID:** Inspect your current branch name or recent git log to determine the Linear ticket ID associated with this branch.
2. **Fetch Own Log:** Use the Linear MCP tools to fetch the comments on your own ticket ID. Locate the comment labeled **[Branch Log]** or **[Branch Log Update]** to understand what your branch is trying to protect.
3. **Analyze Conflicts:** Run `git status` to find conflicted files. Open them and analyze the `<<<<<<< HEAD`, `=======`, and `>>>>>>>` markers.
4. **Reconcile Logic:** Rewrite the conflicted code blocks. You must safely combine the features so that the functionality outlined in *both* the incoming branch log (pasted in the prompt) and your own branch log (fetched from Linear) works seamlessly without causing regressions.
5. **Verify:** Run the project's build, linter, or test suite to ensure the resolution did not introduce type errors or syntax issues.
6. **Stage Changes:** Run `git add <resolved-files>`. 
7. **Halt:** Do NOT run `git rebase --continue`. Inform the user that conflicts are resolved, files are staged, and they are safe to proceed with finishing their rebase script.

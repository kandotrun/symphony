---
tracker:
  kind: github_projects
  api_key: $GITHUB_TOKEN
  owner: your-org
  repo: your-repo
  project_owner: your-org
  project_owner_type: organization
  project_number: 7
  status_field: Status
  active_states: ["Todo", "In Progress", "Rework"]
  terminal_states: ["Done"]
polling:
  interval_ms: 30000
workspace:
  root: ~/code/symphony-workspaces
hooks:
  after_create: |
    git clone git@github.com:your-org/your-repo.git .
agent:
  max_concurrent_agents: 1
  max_turns: 20
codex:
  command: codex app-server
---
You are working on GitHub issue {{ issue.identifier }} from the configured GitHub Projects v2 board.

Title: {{ issue.title }}

Body:
{{ issue.description }}

Workflow:
1. Treat the GitHub Projects `Status` field as the source of truth.
2. If the issue is in `Todo`, move it to `In Progress` before starting work.
3. Create a branch named after the issue (for example `symphony/issue-123`).
4. Implement the smallest safe change that satisfies the issue.
5. Run the relevant validation commands for the repository.
6. Open a pull request that links back to the issue.
7. Comment on the issue with the PR URL, validation results, and any follow-up notes.
8. Move the project item to `Human Review` if that status exists; otherwise leave it in `In Progress` and explain why in the issue comment.
9. Do not merge unless the project item is explicitly moved to a merge-ready status by a human.

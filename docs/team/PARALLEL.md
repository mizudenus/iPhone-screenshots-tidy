# Parallel agent workflow

Operating runbook for the Screenshot Vault agent team. `AGENTS.md` is the contract;
this file is the mechanical procedure. Local git only: no remote, no push.

## Isolation model

Each writer gets a branch and a worktree. `main` is the integration branch and is
only updated by Atlas (or the user) after review.

| Agent | Branch | Worktree | Owned paths |
|---|---|---|---|
| Atlas | `main` | repo root | `AGENTS.md`, `DEV_PLAN.md`, `docs/team/**`, integration |
| Iris | `agent/iris` | `.worktrees/iris` | `ios/**` |
| Echo | `agent/echo` | `.worktrees/echo` | `phase0/**`, `benchmarks/**` |
| Nova | `agent/nova` | `.worktrees/nova` | `docs/specs/**`, `design/**`, Canvas artifacts |
| Vera | `agent/vera` | `.worktrees/vera` | `tests/**`, `reports/**` |
| Sentinel | `agent/sentinel` | `.worktrees/sentinel` | `reports/governance/**`, audits |

Create the worktrees once (already done in this repo):

```sh
cd "$(git rev-parse --show-toplevel)"
for name in iris echo nova vera sentinel; do
  git worktree add -b "agent/$name" ".worktrees/$name" main
done
```

One writer per path. Reviewers may read any branch. A reviewer never edits another
agent's branch; findings go back to the writer or to Atlas.

Generated evidence is not committed: `.gitignore` excludes `reports/`, `samples`,
`smoke` output, `.venv`, `.scratch/`, `.worktrees/`, and `.locks/`. Keep only aggregate,
non-identifying evidence, and copy it to the main checkout when it must be shared.

## Daily loop

```sh
# Writer: start from current main, then work only in your worktree.
cd "$(git rev-parse --show-toplevel)/.worktrees/iris"
git merge main                   # bring in accepted integration work
git status
# ... edit only your owned paths ...
git add -A && git commit -m "<scope>: <why>"
```

Handoff to Atlas uses the `AGENTS.md` format: task, status, changed paths, evidence
(exact commands + results), risks, next owner.

```sh
# Atlas: review, then integrate one branch at a time.
cd "$(git rev-parse --show-toplevel)"
git status                       # must be clean
git log --oneline --graph --all --decorate -20
git checkout main
git merge --no-ff agent/iris
# run the owning gate on main before accepting the next branch
```

If a gate fails, return the exact command and output to the writer. Do not merge the
next branch until `main` is green.

## Shared resources

- Hardware is single-instance: one iPhone run and one simulator gate at a time.
  State the owner in the task brief. Do not start a second run to "save time".
- Cap long runs and report an ETA. Do not leave an unbounded job running.
- Each worktree has symlinks to the untracked `samples/` and `.venv/` so gates can
  run there. Create them with:

```sh
cd "$(git rev-parse --show-toplevel)"
for d in iris echo nova vera sentinel; do
  ln -sfn ../../samples ".worktrees/$d/samples"
  ln -sfn ../../.venv ".worktrees/$d/.venv"
done
```

- Worktree gate output stays in that worktree's untracked `reports/`. When evidence
  must be shared, copy only the aggregate file (for example `gate.json`) to the main
  checkout's `reports/phase1/...` through Vera.

## Task brief template

```
Task:
Owner:
Branch / worktree:
Owned paths:
Objective:
Acceptance criteria:
Evidence required:
Dependencies / shared hardware:
ETA:
Reviewers:
```

## Team creation in Qoder

The Desktop build exposes Team creation only through the UI; agents cannot create or
publish a Team themselves. Once the Atlas draft is saved:

1. Settings > Agent Teams > Create > Blank.
2. Leader: **Atlas · Coordinator**.
3. Members: Iris, Echo, Nova, Vera, Sentinel.
4. Publish/enable the Team, then select it in a new chat or submit a task.

Until the Team is published, parallel work still runs through separate agent
conversations against these worktrees; the Team adds a leader that can delegate
stages and aggregate results.

## Data governance

Every worktree follows the `AGENTS.md` data-governance section. Never print or commit
screenshots, OCR text, filenames, device identifiers, signing identities, or tokens.
Gate evidence is aggregate-only. Sentinel reviews permission, network, and data-flow
changes before integration; Vera confirms the evidence is reproducible and redacted.

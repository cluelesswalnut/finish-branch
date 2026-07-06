# finish-branch

**A local, resumable "finish this branch" pipeline — as a single Claude Code skill.**

`finish-branch` validates the branch you're on and ships it: **intent → sync-check →
review → test → document → lint → push → open PR**. It runs **in place on your current
branch** (or an isolated worktree if you ask), pushes straight to your **real remote**,
and opens a clean PR — then stops.

It's a distilled, self-driven take on [`no-mistakes`](https://github.com/kunchenguid/no-mistakes),
minus the machinery:

- **No gate repo, no proxy remote, no daemon.** Your branch, your `origin`.
- **Resumable.** Every step is recorded to a JSON state file; an interrupted run picks up
  where it left off instead of restarting.
- **Smaller pipeline.** No automatic rebase (it *warns and pauses* if you're behind the
  target), no CI polling, no waiting for the PR to merge.
- **Pure skill.** No binary to build; the agent drives it and reuses Claude Code's
  built-in `/code-review` and `/verify`.
- **A subagent per step.** Review, test, document, lint, push, and PR each run in their
  own dedicated subagent — the same isolation the standalone tool gets from separate
  agent processes — so the checks stay deep instead of surface-level.
- **Evidence in the PR, no commits by default.** Text evidence (CLI transcripts, logs, API
  responses) and hosted `url` artifacts are embedded *in* the pull request without touching
  the repo. Screenshots/GIFs are referenced by caption unless you opt into
  `evidence.commit_visuals` (the only automatic way to render them inline).

## Install

From this repo:

```powershell
# Windows / PowerShell
powershell -ExecutionPolicy Bypass -File .\install.ps1
```

```sh
# macOS / Linux / Git Bash
sh install.sh
```

Add `-Link` / `--link` to symlink instead of copy, so edits to `SKILL.md` take effect
immediately. The installer copies `SKILL.md` into `~/.claude/skills/finish-branch/` (and
`~/.agents/skills/finish-branch/`), making `/finish-branch` invocable.

## Use

```
/finish-branch                          # validate + ship the current (already-committed) branch
/finish-branch add a --json flag        # do the task, commit it, then validate + ship
/finish-branch --worktree               # run in an isolated worktree; working dir untouched
```

You can also ask in plain language: *"finish this branch"*, *"ship it but skip lint"*,
*"start fresh"*, *"validate but stop at push"*.

### Preconditions

- Your work is **committed** on a **feature branch** (not the default branch).
- `git` is available; `gh` (GitHub) or `glab` (GitLab), installed and authenticated, is
  needed only for the PR step.

## Configure (optional)

Drop a `.finish-branch.yaml` in your repo to pin the exact commands and targets — see
[`.finish-branch.example.yaml`](./.finish-branch.example.yaml):

```yaml
commands:
  test: "go test -race ./..."
  lint: "make lint"
  format: "gofmt -w ."
remote: origin
target_branch: main
ignore_patterns: []
review_effort: high
```

Without it, `finish-branch` auto-detects and uses sensible defaults.

## How resume works

Progress is written to `~/.finish-branch/<repo-key>/<branch>.json` after every step. A
step counts as done only if it passed **at the current HEAD**, so:

- Interrupted mid-run (HEAD unchanged)? Passed steps are skipped; you resume at the step
  that was running.
- A fix added a commit? The validation steps re-run against the new code automatically.

The state key is derived from the shared git directory, so a run started in place and one
in a worktree share the same file. Details in [`docs/state.md`](./docs/state.md).

## Docs

- [`docs/pipeline.md`](./docs/pipeline.md) — every step, finding handling, what's dropped
  vs upstream.
- [`docs/state.md`](./docs/state.md) — state file schema and resume semantics.
- [`test/e2e.md`](./test/e2e.md) — end-to-end walkthrough you can run to verify a change.
- [`SKILL.md`](./SKILL.md) — the skill itself (the single source of truth).

## License

MIT — see [LICENSE](./LICENSE).

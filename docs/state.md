# State & resume

Every run records progress to a JSON state file, so an interrupted run — a crash, a
closed session, a transient error — **resumes where it left off** instead of restarting.
This is the main thing `finish-branch` adds over a fire-and-forget pipeline.

## Where it lives

```
~/.finish-branch/<repo-key>/<branch-slug>.json
```

- **`<repo-key>`** identifies the repo stably across its main working tree and any linked
  worktree. It is derived from the shared git directory:

  ```sh
  git rev-parse --path-format=absolute --git-common-dir
  ```

  That absolute path is made filename-safe by replacing every `/`, `\`, and `:` with `-`.
  A worktree and its parent share the same `--git-common-dir`, so both resolve to the
  **same** state file — a run started in place can be resumed from a worktree and vice
  versa.

- **`<branch-slug>`** is the branch name with `/` replaced by `-`.

## Schema

```json
{
  "branch": "feat/foo",
  "target_branch": "main",
  "remote": "origin",
  "intent": "add a --json flag to the status command",
  "worktree": null,
  "steps": {
    "intent":   { "status": "passed",  "sha": "<sha>" },
    "sync":     { "status": "passed",  "sha": "<sha>" },
    "review":   { "status": "passed",  "sha": "<sha>", "note": "" },
    "test":     { "status": "failed",  "sha": "<sha>", "note": "TestFoo red" },
    "document": { "status": "pending" },
    "lint":     { "status": "pending" },
    "push":     { "status": "pending" },
    "pr":       { "status": "pending", "url": null }
  },
  "updated_at": "<iso8601>"
}
```

`status` ∈ `pending | passed | failed | skipped`. `sha` is the HEAD commit the step last
passed against. The file is written **after every step**, so it is always accurate to the
last completed step.

## The resume rule

At the start of every run:

1. Read the file (create fresh if absent) and read current HEAD.
2. A step is **already done** only if `status` is `passed`/`skipped` **and** `sha` equals
   current HEAD. A step that passed at an older commit is **stale** and re-runs.
3. Resume at the first not-done step.

### Why compare against HEAD

Tying "done" to the exact commit makes fixes correct for free: when a fix adds a commit
and advances HEAD, every earlier validation step becomes stale and re-runs against the new
code, while `push` and `pr` always target the current HEAD. Interrupted with HEAD
unchanged? Everything already passed is skipped and you resume exactly where you stopped.

## Managing state

- **Start over:** delete the file (or run with "fresh run" / `--fresh`). State is
  disposable — deleting it only forces a full run.
- **Inspect:** it's plain JSON; open it to see how far a run got and why it stopped
  (`note` fields carry the reason a step failed).

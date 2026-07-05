---
name: finish-branch
description: Validate and ship the current branch through a local, resumable pipeline - intent, code review, tests, docs, lint, push, and open a PR - running in place on your branch (or an optional worktree), pushing straight to your real remote. No gate repo, no daemon. Use when the user asks to finish, ship, gate, or validate a branch, wants to push safely and open a clean PR, or invokes /finish-branch.
user-invocable: true
---

# finish-branch

`finish-branch` validates the branch you are on and ships it: it runs code review,
tests, documentation, and lint over your committed changes, then pushes to your
real remote and opens a pull request. It runs **in place on your current branch**
(or, on request, in an isolated git worktree) and pushes straight to `origin` — there
is no gate repository, no local proxy remote, and no background daemon.

Every run records its progress to a small JSON **state file**, so a run that is
interrupted — a crash, a closed session, a transient error — **resumes where it left
off** instead of starting over.

You (the agent) drive the whole thing with ordinary `git`/`gh` commands and your
own file tools. Two of the steps delegate to Claude Code's built-in skills:
**`/code-review`** for review and **`/verify`** for test evidence. If those built-ins
are not available (e.g. you are not running inside Claude Code), fall back to doing
that step inline — see [If a built-in skill is missing](#if-a-built-in-skill-is-missing).

## The pipeline

```
intent → sync-check → review → test → document → lint → push → pr → (stop)
```

Deliberately smaller than a full gate: there is **no automatic rebase** (sync-check
warns and pauses instead), **no CI polling**, and **no wait for the PR to merge**.
The run finishes the moment the PR is open.

## Two ways to invoke

- **Validate-only** — bare `/finish-branch` (optionally with flag-style requests like
  "skip the lint step" or "use a worktree"). The user's work is already committed on a
  feature branch; validate it and ship it.
- **Task-first** — `/finish-branch <task>`, e.g. `/finish-branch add a --json flag to
  status`. First **do the work yourself**: inspect `git status`, preserve unrelated
  uncommitted changes, make the change, and **commit it on a feature branch** (create
  one first if the user is on the default branch). Then run the pipeline with the task
  as the intent.

Everything below applies once the work is committed on a feature branch.

## Flags the user may ask for

Translate natural-language requests into these behaviors:

| Request | Behavior |
|---|---|
| "use a worktree" / `--worktree` | Run in an isolated worktree (see [Worktree mode](#worktree-mode)). |
| "skip the lint step" / `--skip <steps>` | Mark those steps `skipped` for this run. |
| "start over" / "fresh run" / `--fresh` | Delete the state file first, then run from the top. |
| "don't open a PR" / "stop at push" | Skip the `pr` step. |

## State file — how resume works

**Location:** `~/.finish-branch/<repo-key>/<branch-slug>.json`.

- `<repo-key>` identifies the repository stably across the main working tree **and any
  linked worktree** of it. Compute it from the shared git directory:
  ```sh
  git rev-parse --path-format=absolute --git-common-dir
  ```
  Take that absolute path and make it filename-safe by replacing every `/`, `\`, and
  `:` with `-` and trimming any leading/trailing `-`. (A worktree and its parent repo
  share the same `--git-common-dir`, so both map to the same `<repo-key>` and therefore
  the same state file — a run started in place resumes from a worktree and vice-versa.)
- `<branch-slug>` is the branch name with `/` replaced by `-`.
- `~` is the user's home directory. Create the directory tree if it does not exist.

**Schema:**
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

`status` is one of `pending`, `passed`, `failed`, `skipped`. `sha` is the HEAD commit
the step last passed against.

**Resume rule.** At the start of every run:

1. Read the state file (or create a fresh one if none exists). Read current HEAD with
   `git rev-parse HEAD`.
2. For each step in pipeline order, it is **already done** only if `status == "passed"`
   (or `"skipped"`) **and** `sha == current HEAD`. A step that passed at an older SHA is
   **stale** — treat it as not done and re-run it.
3. Resume at the first step that is not already done. Tell the user what you are
   skipping and where you are resuming (e.g. "intent, sync-check, and review already
   passed at this commit — resuming at test").

**Write the state file after every step** — before moving to the next one — so an
interruption at any point leaves an accurate record. Update `updated_at` each write.

Because `sha` is compared to HEAD, a fix that adds a commit (advancing HEAD) correctly
invalidates the earlier validation steps, which then re-run against the new code. The
`push` and `pr` steps always run against the current HEAD.

## Finding triage (applies to review, test, document, lint)

Each check produces zero or more **findings**. Classify each one and act:

- **Safe fix** — mechanical, low-risk, does not change intended behavior (an ignored
  error return, a missing null check, a lint nit, a stale doc line). **Fix it yourself**,
  then re-run the step. Commit fixes with `finish-branch(<step>): <summary>`.
- **Ask-user** — the finding challenges the user's deliberate intent or changes product
  behavior. **Do not fix, approve, or skip it on your own.** Stop, relay the finding to
  the user verbatim (its file, location, and full description), and ask how to proceed.
  Then act on their answer.
- **No-op** — informational only; note it and move on.

If the user has given standing consent to drive the whole run unattended ("just ship
it", "don't check back", `--yes`), you may resolve ask-user findings on your best
judgment instead of stopping — but still report what you decided.

A step **fails** (record `failed`, stop the pipeline, tell the user what blocks it) when
a fix loop can't resolve a real problem within a few attempts, or a command errors
fatally. Never mark a step `passed` to move past a real failure.

## The steps

### 0. Preflight

- Confirm the work is **committed**: `git status --porcelain` should show no staged/
  unstaged changes you care about (untracked build noise is fine). If there are
  uncommitted changes that belong to the task, commit them on the feature branch first.
- Confirm HEAD is on a **feature branch**, not the repo's default branch. Find the
  default branch with `git symbolic-ref --short refs/remotes/origin/HEAD` (falls back to
  `main`/`master`). If on the default branch, stop and ask the user to name/create a
  feature branch.
- Load config (see [Config](#config)), resolve `remote` (default `origin`) and
  `target_branch` (default: the detected default branch).
- If `--worktree` was requested, set up the worktree now — [Worktree mode](#worktree-mode).
- Load/create the state file and apply the [resume rule](#state-file--how-resume-works).

### 1. Intent (required)

Resolve the user's intent — **what they set out to accomplish**, in their terms, not a
description of the diff. Use the first source that yields a real answer:

1. **Explicit argument** — the task text passed to `/finish-branch <task>` *is* the
   intent; use it, enriched with any decisions/tradeoffs you made doing the work.
2. **The current session** — if you already know the goal from this conversation, use it.
3. **Propose from evidence** — otherwise read the branch name, the commit messages
   (`git log <target>..HEAD`), and the diff, state the intent you infer, and ask the user
   to confirm or correct it.
4. **Ask** — if none of the above gives you a confident answer, ask the user for one or
   two sentences.

Store the resolved intent in the state file. It steers review, test, and the PR body:
a good intent lets review tell a deliberate choice from a mistake, so capture nuance —
the goal, key decisions, and anything that would look surprising in the diff to a
reviewer who only sees the code.

### 2. Sync-check (warn + pause — never auto-rebase)

Check whether the branch has fallen behind its target:

```sh
git fetch <remote> <target_branch>
git rev-list --count HEAD..<remote>/<target_branch>
```

- If the count is `0`, the branch is up to date — record `passed` and continue.
- If the count is `> 0`, **stop and warn**: "This branch is N commits behind
  `<remote>/<target_branch>`; a rebase may be needed before shipping." Offer the user a
  choice:
  - **(a)** they rebase themselves (`git rebase <remote>/<target_branch>`), then you
    resume the run; or
  - **(b)** proceed anyway without rebasing.

  **Never rebase automatically.** Record `passed` only after the user has chosen (note
  which choice in the step). This step replaces the dropped automatic rebase.

### 3. Review

Determine the review range: `base = git merge-base <remote>/<target_branch> HEAD`, review
`base..HEAD`. Filter out paths matching `ignore_patterns` from config.

Run **`/code-review`** at the configured effort (`review_effort`, default `high`) over
that diff, passing the intent as context. Triage the findings per
[Finding triage](#finding-triage-applies-to-review-test-document-lint): apply safe fixes
and re-review; escalate ask-user findings. Commit fixes as `finish-branch(review): <summary>`.

### 4. Test

- If `commands.test` is set, run it first as the baseline (via the platform shell). A
  non-zero exit is a failing finding.
- For behavior/UI/API changes, gather **evidence** that the change does what the intent
  says — use **`/verify`** to exercise the affected flow, or run targeted tests/manual
  checks. For UI/visual changes, capture reviewer-visible evidence (a screenshot or
  rendered output) when you can. Record a short testing summary and any artifact paths in
  the step note (they feed the PR body).
- If you added new test files, mention them to the user even when green.

Auto-fix genuine failures and re-run up to a few attempts; escalate anything that
challenges intent. Commit fixes as `finish-branch(test): <summary>`.

### 5. Document

Diff `base..HEAD` (excluding `ignore_patterns`). Find documentation the change implies —
READMEs, docs pages, doc-comments, help text — update everything you can resolve, and
report only unresolved gaps or judgment calls for the user. Commit doc changes as
`finish-branch(document): <summary>`. If there is no documentable surface, record
`skipped`.

### 6. Lint

- If `commands.lint` is set, run it (via the platform shell). A non-zero exit is a
  finding.
- If `commands.lint` is empty, detect the repo's linter/formatter, apply safe fixes,
  and re-run the relevant checks.
- If `commands.format` is set, run it and stage the result.

Commit fixes as `finish-branch(lint): <summary>`.

### 7. Push

Push the validated branch to the **real remote** — no gate. First stage and commit any
leftover pipeline changes (`finish-branch: apply fixes`).

Safety (a data-loss guard, ported from upstream in prose):

- `git fetch <remote> <branch>` to learn the current remote tip.
- **New branch** (remote has no such branch, or remote tip is an ancestor of HEAD):
  plain `git push <remote> <branch>`.
- **Existing branch that HEAD does not descend from:** the remote carries commits you
  have not incorporated. Compute `git rev-list --count <remote>/<branch>..HEAD` and the
  reverse. If the remote has commits not in HEAD, **refuse** to push and tell the user —
  do not clobber remote work. Only when you are intentionally rewriting history you
  already know about, push with `--force-with-lease=<branch>:<remote-tip-sha>`.
- If the remote already points at HEAD, treat push as done.

Record the pushed SHA.

### 8. PR (then stop)

Skip this step when the user asked to stop at push, when the branch is the default
branch, or when no supported provider CLI (`gh` for GitHub, `glab` for GitLab) is
installed and authenticated. Otherwise:

- Check for an existing PR on the branch; **update** it if present, else **create** one.
- **Title:** conventional-commit format (`type(scope): description`); use `feat`/`fix`
  for user-facing changes so release tooling picks them up.
- **Body:** `## Intent` (the resolved intent), `## What Changed` (a concise summary),
  `## Testing` (the evidence/summary from the test step), `## Checks` (which steps ran
  and any fixes the pipeline made).

Print the PR URL, record it, mark the run `passed`, and **stop** — do not poll CI and do
not wait for the merge. Close the loop with the user: summarize what was validated, and
if the pipeline fixed things their original change missed, list those fixes explicitly.

## Worktree mode

When the user asks to run in a worktree:

1. `git worktree add --detach <tmp>/finish-branch-<branch-slug> HEAD` under a temp
   directory. Record its path in the state file's `worktree` field.
2. Run the whole pipeline (review through push) inside that worktree, so the user's
   working directory is never touched. The state file is keyed by `--git-common-dir`,
   which the worktree shares with the main repo, so resume works across both.
3. Commits the pipeline makes land on the branch inside the worktree. Before/at push,
   the branch and the worktree HEAD are the same ref, so pushing publishes them.
4. When the run reaches a terminal outcome, fast-forward the user's checkout of the
   branch to the validated tip if needed, then remove the worktree with
   `git worktree remove`. If cleanup fails, tell the user the path so they can remove it.

## Config

Optional per-repo file `<repo>/.finish-branch.yaml`. All fields optional:

```yaml
commands:            # if omitted, auto-detect / use /verify
  test: "go test -race ./..."
  lint: "make lint"
  format: "gofmt -w ."
remote: origin       # real push target (default: origin)
target_branch: main  # default: the repo's detected default branch
ignore_patterns: []  # paths excluded from review and document
review_effort: high  # effort passed to /code-review
```

If the file is absent, use the defaults above. There is no global config.

## If a built-in skill is missing

`/code-review` and `/verify` ship inside Claude Code. If you are running somewhere they
are not available:

- **Review** — do the review inline: diff `base..HEAD`, read the changed code, and report
  correctness, security, and reliability findings with the same triage classification.
- **Test** — run `commands.test` if set; otherwise reason about how to exercise the change
  and run targeted checks yourself.

The pipeline, state file, and every other step are unchanged.

## Reading the outcome

- **passed** — validated and the PR is open (or pushed, if PR was skipped). You are done;
  the PR link is in the state file. Do not wait for CI or merge.
- **failed** — a step could not be resolved. Report exactly what blocks it (the failing
  test, lint error, or escalated finding). The state file records progress, so once the
  user fixes and commits, re-invoking `/finish-branch` resumes from the failed step.
- **stopped for a decision** — an ask-user finding or the sync-check pause. Relay it and
  wait for the user; then continue.

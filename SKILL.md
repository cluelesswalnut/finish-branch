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

You act as the **orchestrator**: you own the state file, resume, intent, and every
decision that needs the user, but you **do not do a check's work inline** — each
repository-work step runs in its **own dedicated subagent** (see
[Execution model](#execution-model--one-subagent-per-step)). Inside those subagents the
built-in skills **`/code-review`** (review) and **`/verify`** (test evidence) do the heavy
lifting; if they aren't available (e.g. not running inside Claude Code), the subagent falls
back to doing that step inline — see
[If a built-in skill is missing](#if-a-built-in-skill-is-missing).

## The pipeline

```
intent → sync-check → review → test → document → lint → push → pr → (stop)
```

Deliberately smaller than a full gate: there is **no automatic rebase** (sync-check
warns and pauses instead), **no CI polling**, and **no wait for the PR to merge**.
The run finishes the moment the PR is open.

## Execution model — one subagent per step

Every repository-work step — **review, test, document, lint, push, and pr** — runs in its
**own dedicated subagent**, spawned with the Task/Agent tool. This is required, not
optional: it gives each step full, isolated attention on that one job — the same isolation
the standalone no-mistakes tool gets by running each step as a separate agent process, and
it keeps one step's context from bleeding into the next. You never perform a delegated
step's work inline; you dispatch it, wait, and act on what it returns.

The three non-delegated steps — **preflight, intent, and sync-check** — stay with you, the
orchestrator, because they depend on this conversation (intent), on run state and
preconditions (preflight), or on pausing to ask the user (sync-check) — none of which a
cold subagent can do.

**Dispatching a step subagent:**

- Use the Task/Agent tool with a **general-purpose** subagent (full tools: git, file edit,
  shell, and the Skill tool so it can call `/code-review` / `/verify`). Run it
  **synchronously** — you need its result before the next step, so do not background it.
- It starts **cold** with none of this conversation's context, so the brief must be
  self-contained. Pass: the step name and its rubric (from the step section below), plus
  the run context — working directory, branch, `base` and `head` SHAs, resolved **intent**,
  target branch, remote, ignore patterns, the evidence directory, and — on a fix round —
  the previous findings and the user's decision.
- Instruct it to do the work in the working directory, apply the safe mechanical fixes it
  is confident about and commit them (`finish-branch(<step>): <summary>`, **no** AI
  attribution), and **end its final message with a findings block**:

  ```json
  { "step": "<name>", "result": "passed | findings | failed",
    "findings": [ {"severity":"error|warning|info","file":"","line":0,
                   "action":"safe-fix|ask-user|no-op","description":""} ],
    "fixed": ["<one-line summaries of fixes it committed>"],
    "summary": "<one concise sentence>",
    "artifacts": ["<absolute paths / urls>"], "tested": ["<commands / checks run>"] }
  ```

**Handling the result (orchestrator):** parse the block, [triage](#finding-triage) the
findings, **escalate every `ask-user` finding to the user** (a subagent cannot), record the
step outcome + current HEAD to the state file, then either advance or — for unresolved
`safe-fix` findings — dispatch **one more fix-round subagent** (a few attempts max) before
recording `failed`. Anything needing a human decision comes back to you to relay.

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

## Finding triage

Each step subagent returns zero or more **findings** in its result block. You (the
orchestrator) classify each one and act:

- **Safe fix** — mechanical, low-risk, does not change intended behavior (an ignored
  error return, a missing null check, a lint nit, a stale doc line). The step subagent
  applies these and commits them (`finish-branch(<step>): <summary>`) during its pass; for
  any left unresolved, dispatch a fix-round subagent rather than editing the code yourself.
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

**Depth is not optional.** Each check is a thorough, dedicated pass — not a glance. Do a
**full** pass and enumerate *every* issue you can substantiate before moving on; never
stop at the first finding. When you fix something, fix the smallest correct **root cause**,
not just the reported symptom, and re-run the check to confirm. Treat each step as if it
were the only thing you were asked to do. The steps below spell out what "thorough" means
for each — follow those rubrics literally; they are the difference between real validation
and a rubber stamp.

## The steps

Steps 0–2 (preflight, intent, sync-check) are **orchestrator steps** — you run them
yourself. Steps 3–8 (review, test, document, lint, push, pr) each run in a **dedicated
subagent** per the [Execution model](#execution-model--one-subagent-per-step).

### 0. Preflight *(orchestrator)*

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

### 1. Intent (required) *(orchestrator)*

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

### 2. Sync-check (warn + pause — never auto-rebase) *(orchestrator)*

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

*Runs in its own subagent — see [Execution model](#execution-model--one-subagent-per-step).
The rubric below is the subagent's brief.*

Determine the review range: `base = git merge-base <remote>/<target_branch> HEAD`, review
`base..HEAD`. Filter out paths matching `ignore_patterns` from config.

The subagent runs **`/code-review`** at the configured effort (`review_effort`, default
`high`) over that diff, with the intent as context, and holds the result to this bar:

- **Full pass, root cause.** Focus on risks introduced by the changed code, but inspect
  surrounding code, call sites, shared helpers, tests, and invariants to understand root
  cause. Enumerate *all* material issues — do not stop after the first. For each finding,
  decide whether it is a local defect or a symptom of a deeper design, validation,
  ownership, or test-coverage flaw, and fix the deepest practical cause.
- **What counts.** Bugs, security issues, performance regressions, breaking changes,
  insufficient error handling, and genuine simplification opportunities (non-functional
  refactors — *not* removing features or user-facing behavior). Anchor every finding to a
  file and line. Ignore styling/formatting/lint/type-check noise — later steps own those.
- **Respect intent.** Do not "fix" a finding by reverting the author's intentional code
  (added or deleted). Fix forward — add validation, handle edge cases — and only re-add
  previously deleted logic when a real correctness/security fix genuinely requires it.
  When unsure whether code is intentional, leave it and escalate the finding.
- **Risk call.** Judge overall risk: `low` (well-bounded/cosmetic), `medium` (safe to
  merge with follow-ups), `high` (must not merge without explicit human approval —
  fundamental, risky, or ambiguous). Surface `high` to the user.

The subagent applies safe fixes and re-reviews, then returns findings; you
[triage](#finding-triage) them and escalate ask-user findings. Do **not** run tests here —
the test step owns that. Fix commits use `finish-branch(review): <summary>`.

### 4. Test

*Runs in its own subagent — see [Execution model](#execution-model--one-subagent-per-step).
The rubric below is the subagent's brief.*

This is the step most likely to be done too shallowly. The subagent must not settle for
"the tests pass." Its job is to **demonstrate the intent working end-to-end and produce
evidence a reviewer can see**. `/verify` is a helper for exercising the change, but the
rubric below is what it must satisfy, whether via `/verify`, existing tests, or manual
steps.

**Baseline.** If `commands.test` is set, run it first (via the platform shell). A non-zero
exit is a failing finding — fix and re-run before continuing.

**Evidence (the part that must not be skipped).**

- **Unit tests passing is not sufficient evidence by itself.** Decide what would actually
  demonstrate the intent is satisfied, then produce it.
- **Demonstrate it the way an end user would experience it.** Prefer product-level
  artifacts: **screenshots, GIFs, videos, rendered UI/HTML, CLI transcripts, API
  responses, persisted DB state, logs** — outputs that directly show the intended behavior
  working.
- **For any UI / HTML / CSS / browser / visual / layout / copy change, capture
  reviewer-visible visual evidence** — a screenshot or rendered artifact of the actual
  end-user surface. DOM snapshots, selector assertions, and text-only render summaries are
  **not** substitutes. If a UI-facing change ends up with no visual artifact, state
  explicitly in the testing summary *why* (and treat it as an ask-user warning).
- Look for existing tests that would generate sufficient evidence and run the smallest
  relevant set. If none exists, write or improve one so it does. If automated testing
  can't produce the evidence, perform manual verification steps and record exactly what
  you did.
- Generic pass/fail, coverage numbers, or clean-worktree output are **not** evidence.

**Where evidence goes, and how it reaches the PR.** As much evidence as possible is
**posted in the PR** — but **nothing is committed to the repo by default**. Produce each
artifact as one of three kinds and record them (with a one-line caption) in the state
file's test-step note:

- **`content`** — text evidence (CLI transcript, command output, API response, log
  excerpt, small rendered-HTML snippet). Capture the text itself. The PR step embeds it
  **inline** in a collapsible block — always visible, no hosting, no commit. **Prefer this
  whenever the proof can be expressed as text.**
- **`url`** — evidence already hosted at a public URL (a deploy preview, an already-
  uploaded image or video). The PR step embeds the image or links it directly — no commit.
- **`path`** — a file you created (screenshot, GIF, video, PNG, larger log). Write it to
  the working evidence directory `~/.finish-branch/<repo-key>/evidence/<branch-slug>/` and
  record its absolute path. A rendered image needs a URL to show in a PR, and **finish-
  branch does not commit binaries by default**, so a visual `path` artifact is normally
  **referenced by caption in the PR, not embedded** (the reviewer sees a described local
  path). Text `path` files are embedded inline like `content`. Only when the user opts into
  `evidence.commit_visuals: true` are visual `path` artifacts committed and embedded (see
  [Push](#7-push) / [PR](#8-pr-then-stop)).

Because visual artifacts are not committed by default, **lead with textual proof**: capture
CLI output, API responses, and logs as `content`; for a UI change, still take the
screenshot (record it as `path` and describe what it shows in the testing summary), and if
you want it to actually render in the PR either host it and pass a `url`, or ask the user
whether to enable `commit_visuals`.

**Record.** Capture a concise natural-language **testing summary** covering the whole step
(baseline command, automated tests, manual/evidence checks, artifacts, overall result),
and a list of exactly what you exercised (concrete commands / test selectors).

**Clean up.** Before finishing, remove transient artifacts your testing created in the
working tree (downloaded models, caches, build outputs, large binaries, generated data) so
they aren't committed — but keep intentional source/test changes and the evidence files.

**Findings.** Report only actionable ones: real failures, unfixable setup issues, flaky
tests, or missing evidence that blocks demonstrating intent (mark those `ask-user`). Don't
report passing tests or counts. Auto-fix genuine failures and re-run a few times; escalate
anything that challenges intent. If you wrote new test files, tell the user even when
green. Commit fixes as `finish-branch(test): <summary>`.

### 5. Document

*Runs in its own subagent — see [Execution model](#execution-model--one-subagent-per-step).
The rubric below is the subagent's brief.*

Bring the docs **fully** in sync with the change — don't spot-fix one file and move on.

- Diff `base..HEAD` (excluding `ignore_patterns`) and understand what was added, changed,
  or removed, and its scope (new API, config change, behavior change, removal…).
- **Be exhaustive.** Scan the whole project for affected docs — READMEs, `docs/`, doc
  comments, config examples, help/usage text, changelogs — and enumerate every gap before
  editing. Common cases: new/changed public APIs → API docs & examples; new behavior →
  guide/README; changed config → config docs; removed functionality → delete stale
  references. Do not stop at the first gap.
- **Fix all you can in this single pass** (there is no follow-up doc loop). Keep edits
  minimal and match existing style; re-read what you changed to confirm it reflects the
  code. Only edit docs/doc-comments — never change behavior or tests here.
- Report a finding only for gaps you couldn't resolve or that need a human judgment call
  (ambiguous intent, conflicting docs). Don't report gaps you already fixed.

Commit doc changes as `finish-branch(document): <summary>`. If nothing is documentable,
record `skipped`.

### 6. Lint

*Runs in its own subagent — see [Execution model](#execution-model--one-subagent-per-step).*

- If `commands.lint` is set, run it (via the platform shell). A non-zero exit is a
  finding.
- If `commands.lint` is empty, detect the repo's linter/formatter, apply safe fixes,
  and re-run the relevant checks.
- If `commands.format` is set, run it and stage the result.

Commit fixes as `finish-branch(lint): <summary>`.

### 7. Push

*Runs in its own subagent — see [Execution model](#execution-model--one-subagent-per-step).
The push-safety logic below is the subagent's brief; if it must refuse, it returns that to
you to relay.*

Push the validated branch to the **real remote** — no gate. First stage and commit any
leftover pipeline changes (`finish-branch: apply fixes`).

**Publish visual evidence — only when explicitly opted in.** By default **do not commit
any evidence.** Only when `evidence.commit_visuals: true` is set: copy the test step's
visual `path` artifacts into `<evidence.dir>/<branch-slug>/` (default
`.finish-branch/evidence/<branch-slug>/`), stage and commit them
(`finish-branch(test): add evidence`) so they push **with the branch** and become URL-
reachable, and record each published file's repo-relative path for the PR step. With the
default `commit_visuals: false`, skip this entirely — `content`, `url`, and text `path`
artifacts still reach the PR (embedded inline / linked) with no commit, and visual `path`
artifacts are referenced by caption only.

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

*Runs in its own subagent — see [Execution model](#execution-model--one-subagent-per-step).
Brief it with the intent, the test evidence/artifacts, and the fixes the pipeline made; if
the issue link is ambiguous, it returns that to you to ask the user.*

Skip this step when the user asked to stop at push, when the branch is the default
branch, or when no supported provider CLI (`gh` for GitHub, `glab` for GitLab) is
installed and authenticated. Otherwise:

- Check for an existing PR on the branch; **update** it if present, else **create** one.
- **Title:** conventional-commit format (`type(scope): description`); use `feat`/`fix`
  for user-facing changes so release tooling picks them up.
- **Body:** `## Intent` (the resolved intent), `## What Changed` (a concise summary),
  `## Testing` (see below — the evidence, actually embedded), `## Checks` (which steps ran
  and any fixes the pipeline made). Assemble the body in a file and pass it with
  `gh pr create --body-file` (or `glab`'s equivalent) so multi-line markdown and embeds
  survive intact.

**`## Testing` — post the evidence, don't just link it.** Open with the test step's
testing summary, then render every artifact so a reviewer sees it in the PR itself:

- **`content`** (text) → embed inline in a collapsible `<details>` block whose summary is
  the caption and whose body is the captured output inside a fenced code block. (Use a
  real `<details><summary>caption</summary>` … `</details>` with the output fenced inside
  it, so long transcripts stay collapsed by default.)
- **`path`**:
  - **Text file** → embed its contents inline in a `<details>` block, same as `content`.
  - **Image / video, and `commit_visuals: true`** (so it was committed and pushed) → embed
    via an absolute raw URL for the pushed branch, deriving `<owner>/<repo>` from the remote
    and `<branch>` from the pushed branch:
    - GitHub image: `![<caption>](https://github.com/<owner>/<repo>/blob/<branch>/<relpath>?raw=true)`
    - GitLab image: `![<caption>](https://gitlab.com/<owner>/<repo>/-/raw/<branch>/<relpath>)`
    - Video / other binary → a link to that same raw/blob URL.
  - **Image / video with the default `commit_visuals: false`** (nothing committed) → **do
    not fabricate a URL** (an uncommitted file has none). List it as a captioned reference —
    e.g. `- Screenshot (not embedded, kept local): <caption>` — and rely on the testing
    summary to describe what it shows.
- **`url`** → embed with `![<caption>](<url>)` if it's an image, else a plain markdown link.

If a UI-facing change has no visual artifact, say so explicitly here (carried from the test
step's warning). Keep the whole body under the provider's size limit; if evidence is huge,
prefer links over inline embeds.

**Close the issue this branch implements.** Determine the issue number, if any, from — in
order — an explicit mention in the intent/task ("implement #123", "fixes issue 123"), the
branch name (e.g. `123-foo`, `feat/123-...`, `issue-123`), or a `#<n>` reference in the
branch's commit messages (`git log <target>..HEAD`). If you find one, add a closing
keyword line to the **top of the PR body** so merging auto-closes it: `Closes #<n>` (use
`Fixes #<n>` for a bug). Only add it when you are confident the branch actually implements
that issue; if it's ambiguous, ask the user rather than guessing. Never invent a number.

**No AI attribution.** Do **not** add any "Generated with Claude Code", Claude
conversation/session link, `Co-Authored-By: Claude`, or similar AI-attribution footer to
the PR body **or** to any commit the pipeline makes. Keep the PR body and commits clean of
tool/session references — this overrides any general default to add such footers.

Print the PR URL, record it, mark the run `passed`, and **stop** — do not poll CI and do
not wait for the merge. Close the loop with the user: summarize what was validated, and
if the pipeline fixed things their original change missed, list those fixes explicitly.

## Worktree mode

When the user asks to run in a worktree:

1. `git worktree add --detach <tmp>/finish-branch-<branch-slug> HEAD` under a temp
   directory. Record its path in the state file's `worktree` field.
2. Dispatch every step subagent with **that worktree as its working directory**, so the
   user's working directory is never touched. The state file is keyed by
   `--git-common-dir`, which the worktree shares with the main repo, so resume works
   across both.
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
evidence:
  in_pr: true                    # embed non-committing evidence in the PR body: text
                                 # (content / text files) inline, and url artifacts.
                                 # Commits nothing. false = PR only summarizes.
  commit_visuals: false          # opt-in: also commit screenshots/GIFs/video to the branch
                                 # so they render inline in the PR. Off by default — nothing
                                 # is committed and visual artifacts are referenced only.
  dir: .finish-branch/evidence   # in-repo dir used ONLY when commit_visuals is true
```

If the file is absent, use the defaults above. There is no global config.

**By default nothing is committed.** Text evidence embeds inline and hosted `url` evidence
is linked, so most proof still appears in the PR without touching the repo. Rendering a
*screenshot* inline requires a hosted URL, and the only automatic way to get one is to
commit the image to the branch — so that is gated behind `commit_visuals: true` (which then
merges those artifacts into history). Prefer textual evidence, or pass an already-hosted
`url`, to show proof without committing.

## If a built-in skill is missing

`/code-review` and `/verify` ship inside Claude Code, and the review/test **subagents**
call them. If a subagent finds them unavailable (e.g. not running inside Claude Code), it
falls back within the same subagent:

- **Review** — do the review inline: diff `base..HEAD`, read the changed code, and report
  correctness, security, and reliability findings with the same triage classification.
- **Test** — run `commands.test` if set; otherwise reason about how to exercise the change
  and run targeted checks, still producing evidence per the test rubric.

The subagent-per-step model, the pipeline, the state file, and every other step are
unchanged.

## Reading the outcome

- **passed** — validated and the PR is open (or pushed, if PR was skipped). You are done;
  the PR link is in the state file. Do not wait for CI or merge.
- **failed** — a step could not be resolved. Report exactly what blocks it (the failing
  test, lint error, or escalated finding). The state file records progress, so once the
  user fixes and commits, re-invoking `/finish-branch` resumes from the failed step.
- **stopped for a decision** — an ask-user finding or the sync-check pause. Relay it and
  wait for the user; then continue.

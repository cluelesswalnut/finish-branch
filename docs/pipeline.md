# Pipeline reference

The full behavior lives in [`../SKILL.md`](../SKILL.md); this is a per-step reference you
can skim. The pipeline is a fixed sequence:

```
intent → sync-check → review → test → document → lint → push → pr → (stop)
```

It runs **in place on your current branch** (or an optional worktree) and pushes to your
**real remote** — no gate repo, no proxy remote, no daemon. It stops the moment the PR is
open: no CI polling, no merge wait.

## Execution model

The main agent is the **orchestrator**: it owns the state file, resume, intent, and every
user decision. Each repository-work step — **review, test, document, lint, push, pr** —
runs in its **own dedicated subagent** (spawned synchronously via the Task/Agent tool), so
every step gets full, isolated attention on one job. This mirrors how the standalone
no-mistakes tool runs each step as a separate agent process, and it's what keeps the
checks deep rather than surface-level. Preflight, intent, and sync-check stay with the
orchestrator because they need conversation context or a human decision a cold subagent
can't provide. A subagent returns a structured findings block; the orchestrator triages,
escalates `ask-user` findings, updates state, and dispatches fix-round subagents as needed.

## Findings and how they're handled

Every check produces zero or more findings, each classified as:

| Class | Meaning | Action |
|---|---|---|
| **safe fix** | mechanical, low-risk, doesn't change intended behavior | fixed automatically, step re-runs |
| **ask-user** | challenges your intent or changes product behavior | paused and escalated to you verbatim |
| **no-op** | informational | noted, no action |

Fix commits use the message format `finish-branch(<step>): <summary>` (e.g.
`finish-branch(lint): remove unused import`). A step that can't resolve a real problem
within a few attempts is recorded `failed` and stops the pipeline.

## Steps

| # | Step | What it does | Can it pause? |
|---|---|---|---|
| 0 | **Preflight** | Verify committed + on a feature branch; load config; set up worktree if requested; load/resume state. | on precondition failure |
| 1 | **Intent** | Resolve what you set out to do: explicit arg → this session → propose-from-evidence → ask. | if it must ask |
| 2 | **Sync-check** | Fetch the target; if the branch is behind, **warn and pause** for your decision. Never auto-rebases. | when behind |
| 3 | **Review** | `/code-review` (default `high`) over `base..HEAD`; triage findings. | on ask-user findings |
| 4 | **Test** | Run `commands.test`, then produce **reviewer-visible evidence** the intent works (screenshots/GIFs/rendered HTML for UI, CLI transcripts/API responses/logs otherwise). Unit tests passing is not sufficient by itself. | on ask-user / missing-evidence |
| 5 | **Document** | Update docs/doc-comments the change implies; report unresolved gaps. | on unresolved gaps |
| 6 | **Lint** | Run `commands.lint` (or detect); apply safe fixes; run `commands.format`. | on ask-user findings |
| 7 | **Push** | Push to the real remote with a data-loss guard (refuse to clobber un-incorporated remote commits; `--force-with-lease` only for known rewrites). | never (fails closed) |
| 8 | **PR** | Create/update the PR with a generated body that **embeds the testing evidence** (text inline, hosted `url` images embedded; visual files committed only if opted in, else referenced), add `Closes #<n>` for the issue the branch implements, print the URL, **stop**. No AI-attribution footer. Skipped on default branch, "stop at push", or no provider CLI. | never |

## Testing evidence in the PR

The test step produces evidence in three forms, and it is posted in the PR **without
committing anything by default** (the same default the standalone no-mistakes tool uses):

- **`content`** (CLI transcripts, logs, API responses) — embedded inline in collapsible
  blocks; no hosting, no commit.
- **`url`** (already-hosted previews/videos/images) — embedded or linked directly; no commit.
- **`path`** (screenshots, GIFs, videos) — a rendered image needs a hosted URL, which an
  uncommitted file doesn't have, so by default these are **referenced by caption, not
  embedded**, and the testing summary describes them. Setting `evidence.commit_visuals:
  true` opts in to committing them to `evidence.dir` on the branch so they render inline —
  at the cost of those artifacts merging into history.

Why not just upload the image to GitHub? There is no CLI/API to attach an arbitrary image
to a PR without hosting it somewhere; committing to the branch is the only automatic route,
so it's opt-in. Prefer textual evidence, or pass a hosted `url`, to show proof commit-free.

## Depth

Each check is a thorough, dedicated pass, not a glance: a full review that enumerates every
substantiable issue and fixes root causes; a test step that must produce reviewer-visible
evidence the intent works; an exhaustive doc sync. `SKILL.md` carries the full per-step
rubric — the same bar the upstream tool enforces through its agent prompts.

## What's different from upstream no-mistakes

Dropped on purpose:

- **No automatic rebase** — replaced by the warn-and-pause sync-check.
- **No CI polling / merge wait** — the run ends when the PR is open.
- **No gate repo, proxy remote, `post-receive` hook, daemon, SQLite, IPC, or TUI** — it's
  a pure skill driven by the agent, with a JSON state file for resume.
- **No cross-agent transcript mining** — intent comes from the argument, this session,
  evidence, or by asking you.

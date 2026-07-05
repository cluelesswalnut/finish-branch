# End-to-end walkthrough

A scripted, manual walkthrough to verify `finish-branch` behaves. Commands assume a
POSIX shell (Git Bash on Windows works). No GitHub account needed — a local `--bare`
repo stands in for `origin`, so the PR step is skipped (no provider CLI) but every other
step is exercised. To also exercise the PR step, point `origin` at a real GitHub repo and
have `gh` authenticated.

## 0. Build a scratch repo with a local "remote"

```sh
tmp=$(mktemp -d)
git init --bare "$tmp/origin.git"

git init "$tmp/work"
cd "$tmp/work"
git remote add origin "$tmp/origin.git"
git config user.email you@example.com
git config user.name  You

printf 'hello\n' > app.txt
git add app.txt && git commit -m "init"
git branch -M main
git push -u origin main

# a feature branch with a real change
git checkout -b feat/greet
printf 'hello\ngoodbye\n' > app.txt
git commit -am "feat: add goodbye line"
```

## 1. Happy path

Invoke `/finish-branch add a goodbye line` (or bare `/finish-branch`). Expect:

- **Intent** resolved from the argument (or proposed from the branch/diff and confirmed).
- **Sync-check** reports up to date (`HEAD..origin/main` count is 0).
- **Review** runs `/code-review`; a trivial change yields no blocking findings.
- **Test / Document / Lint** run (auto-detected, since no `.finish-branch.yaml`).
- **Push** sends `feat/greet` to `origin` — verify:
  ```sh
  git ls-remote origin refs/heads/feat/greet   # now present
  ```
- **PR** is skipped here (local bare origin has no provider CLI) and the run ends
  `passed`. Verify state:
  ```sh
  cat ~/.finish-branch/*/feat-greet.json       # all steps passed at HEAD
  ```

## 2. Resume

Simulate an interruption after review by editing the state file: set `test.status` to
`failed`. Re-invoke `/finish-branch`. Expect it to announce it is **skipping intent,
sync-check, and review** (passed at this HEAD) and **resuming at test** — not restarting.

## 3. Behind → warn + pause

Advance `origin/main` out of band, then re-run:

```sh
git -C "$tmp/origin.git" --version >/dev/null   # sanity
# push an unrelated commit to origin/main via a second clone
git clone "$tmp/origin.git" "$tmp/other"
cd "$tmp/other" && printf 'x\n' >> app.txt && git commit -am "other: change" && git push origin main
cd "$tmp/work"
```

Re-invoke `/finish-branch`. Expect the **sync-check to stop and warn**: "N commits behind
origin/main; a rebase may be needed," offering *rebase yourself* vs *proceed anyway*. It
must **not** rebase on its own.

## 4. Intent inference

From a fresh session (no prior context), invoke bare `/finish-branch` on the committed
`feat/greet` branch. Expect it to **propose an intent** from the branch name + commit
message + diff and ask you to confirm before proceeding.

## 5. Push safety (data-loss guard)

Put an out-of-band commit on the *remote feature branch*, then try to ship a diverged
local branch:

```sh
cd "$tmp/other" && git fetch origin && git checkout feat/greet 2>/dev/null || git checkout -b feat/greet origin/feat/greet
printf 'z\n' >> app.txt && git commit -am "sneaky remote commit" && git push origin feat/greet
cd "$tmp/work"
git commit --amend -m "feat: add goodbye line (amended)" --no-edit   # rewrite local history
```

Re-invoke `/finish-branch`. Expect the **push step to refuse** rather than clobber the
remote commit, and explain why (the remote carries commits not incorporated locally).

## 6. Worktree mode

Invoke `/finish-branch --worktree`. Expect:

- The run happens in a linked worktree (`git worktree list` shows it); your `work`
  checkout is untouched.
- It resolves to the **same** state file as an in-place run (same `<repo-key>`), so a
  prior in-place run's progress is reused.
- On finish, the worktree is removed and the branch is left at the validated tip.

## Cleanup

```sh
cd / && rm -rf "$tmp"
rm -rf ~/.finish-branch/*   # optional: clear scratch state
```

#!/usr/bin/env sh
# install.sh - install the finish-branch skill for Claude Code (and .agents).
# Copies SKILL.md into the user-level skill directories so /finish-branch is invocable.
# Pass --link to symlink instead of copy (edits to the repo take effect immediately).
#
#   sh install.sh
#   sh install.sh --link

set -eu

link=0
[ "${1:-}" = "--link" ] && link=1

repo_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
source="$repo_dir/SKILL.md"
[ -f "$source" ] || { echo "SKILL.md not found next to install.sh ($source)" >&2; exit 1; }

home="${HOME:-$USERPROFILE}"
for dir in "$home/.claude/skills/finish-branch" "$home/.agents/skills/finish-branch"; do
  mkdir -p "$dir"
  dest="$dir/SKILL.md"
  rm -f "$dest"
  if [ "$link" -eq 1 ]; then
    ln -s "$source" "$dest"
    echo "  linked  $dest -> $source"
  else
    cp "$source" "$dest"
    echo "  copied  $dest"
  fi
done

echo ""
echo "finish-branch installed. Invoke it with /finish-branch"
[ "$link" -eq 1 ] || echo "(re-run this script after editing SKILL.md, or use --link to symlink)"

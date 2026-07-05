# install.ps1 - install the finish-branch skill for Claude Code (and .agents).
# Copies SKILL.md into the user-level skill directories so /finish-branch is invocable.
# Pass -Link to symlink instead of copy (edits to the repo take effect immediately;
# requires Developer Mode or an elevated shell on Windows).
#
#   powershell -ExecutionPolicy Bypass -File .\install.ps1
#   powershell -ExecutionPolicy Bypass -File .\install.ps1 -Link

param([switch]$Link)

$ErrorActionPreference = 'Stop'

$repoDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$source  = Join-Path $repoDir 'SKILL.md'
if (-not (Test-Path $source)) { throw "SKILL.md not found next to install.ps1 ($source)" }

$targets = @(
  (Join-Path $HOME '.claude\skills\finish-branch'),
  (Join-Path $HOME '.agents\skills\finish-branch')
)

foreach ($dir in $targets) {
  New-Item -ItemType Directory -Force -Path $dir | Out-Null
  $dest = Join-Path $dir 'SKILL.md'
  if (Test-Path $dest) { Remove-Item $dest -Force }
  if ($Link) {
    New-Item -ItemType SymbolicLink -Path $dest -Target $source | Out-Null
    Write-Host "  linked  $dest -> $source"
  } else {
    Copy-Item $source $dest -Force
    Write-Host "  copied  $dest"
  }
}

Write-Host ""
Write-Host "finish-branch installed. Invoke it with /finish-branch"
if (-not $Link) { Write-Host "(re-run this script after editing SKILL.md, or use -Link to symlink)" }

#!/usr/bin/env bash
# Notes of a Linux/Windows-only GitHub Release (release.yml, "only: desktop"):
#
#   scripts/desktop-release-notes.sh 2.0.2
#
# Who it is for, then the version's CHANGELOG.md section. The first line
# matters beyond GitHub: sideloaded Android apps up to 2.0.1 announce any
# newer release, and show the first lines of these notes.
set -euo pipefail
cd "$(dirname "$0")/.."
echo "Solo per Linux e Windows: su telefono, tablet e TV non c'è nulla da aggiornare."
echo
awk -v v="$1" '
  /^## \[/ { on = index($0, "## [" v "]") == 1; next }
  on
' CHANGELOG.md

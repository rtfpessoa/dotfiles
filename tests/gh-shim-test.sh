#!/usr/bin/env bash
#
# gh-shim-test.sh — link_gh_shim exposes only the wmux GitHub CLI shim
# through its one-entry PATH directory, and removes the link otherwise.
# Offline: fixture HOME.

set -euo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$TEST_DIR/.." && pwd)"
FIXTURE_DIR="$(mktemp -d)"
trap 'rm -rf "$FIXTURE_DIR"' EXIT

export HOME="$FIXTURE_DIR/home"
mkdir -p "$HOME/.local/bin"

# shellcheck source=lib.sh
source "$REPO_DIR/lib.sh"

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

# No shim: nothing is linked.
link_gh_shim
[ ! -e "$GH_SHIM_DIR/gh" ] || fail "should not link without a shim"

# A wmux shim is linked, and the directory holds nothing else.
printf '#!/usr/bin/env bash\n# wmux-managed-github-cli-shim/v1\necho shim\n' >"$HOME/.local/bin/gh"
chmod +x "$HOME/.local/bin/gh"
link_gh_shim
[ "$(readlink "$GH_SHIM_DIR/gh")" = "$HOME/.local/bin/gh" ] || fail "should link the wmux shim"
[ "$(ls "$GH_SHIM_DIR")" = gh ] || fail "the shim directory must hold only gh"
link_gh_shim
[ "$(readlink "$GH_SHIM_DIR/gh")" = "$HOME/.local/bin/gh" ] || fail "relinking must be idempotent"

# A non-wmux gh in ~/.local/bin is never promoted, and a stale link goes.
printf '#!/bin/sh\necho other\n' >"$HOME/.local/bin/gh"
link_gh_shim
[ ! -e "$GH_SHIM_DIR/gh" ] && [ ! -L "$GH_SHIM_DIR/gh" ] || fail "should drop the link for a non-wmux gh"

# .path.darwin adds the shim directory last, so it is searched first.
add_path() { PATH="$1:$PATH"; }
PATH=/usr/bin:/bin HOMEBREW_PREFIX=/opt/homebrew
# shellcheck source=common-sh/.path.darwin
source "$REPO_DIR/common-sh/.path.darwin"
[ "${PATH%%:*}" = "$HOME/.local/share/dotfiles/gh-shim" ] || fail "the gh shim directory must lead PATH"

printf 'PASS: gh shim directory\n'

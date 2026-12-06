#!/usr/bin/env bash
#
# machine-profile-test.sh — the machine profile marker and personal git
# overrides, the hook passthrough directory, and the ~/.ssh unfold.
# Offline: fixture HOME and fixture checkouts, git isolated from the
# machine's global config.

set -euo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$TEST_DIR/.." && pwd)"
FIXTURE_DIR="$(mktemp -d)"
trap 'rm -rf "$FIXTURE_DIR"' EXIT

export HOME="$FIXTURE_DIR/home"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME"

# shellcheck source=lib.sh
source "$REPO_DIR/lib.sh"

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

machine_get() {
  git config --file "$HOME/.gitconfig.machine" --get "$1" 2>/dev/null || true
}

# --- profile marker -----------------------------------------------------------

if setup_machine_profile laptop 2>/dev/null; then
  fail "should reject an unknown profile"
fi
[ ! -e "$DOTFILES_PROFILE_FILE" ] || fail "should not write the marker for an unknown profile"

setup_machine_profile work
[ "$(cat "$DOTFILES_PROFILE_FILE")" = "work" ] || fail "should record the work profile"
[ ! -e "$HOME/.gitconfig.machine" ] || fail "should leave git overrides alone on work machines"

setup_machine_profile personal
setup_machine_profile personal
[ "$(cat "$DOTFILES_PROFILE_FILE")" = "personal" ] || fail "should record the personal profile"
[ "$(machine_get user.signingKey)" = "$PERSONAL_SIGNING_KEY" ] \
  || fail "should set the personal signing key"
[ "$(machine_get core.hooksPath)" = "$PERSONAL_HOOKS_PATH" ] \
  || fail "should point hooksPath at the passthrough directory"
[ "$(git config --file "$HOME/.gitconfig.machine" --get-all core.hooksPath | wc -l)" -eq 1 ] \
  || fail "should stay idempotent across reruns"

grep -qF "${PERSONAL_SIGNING_KEY#key::}" "$REPO_DIR/git/.config/git/allowed_signers" \
  || fail "allowed_signers should list the personal signing key"

# --- the personal override wins over the tracked root -------------------------

root_fixture="$FIXTURE_DIR/root.gitconfig"
printf '[core]\nhooksPath = /missing/maat\n[user]\nsigningKey = tracked\n[include]\npath = %s\n' \
  "$HOME/.gitconfig.machine" >"$root_fixture"
[ "$(git config --file "$root_fixture" --includes --get core.hooksPath)" = "$PERSONAL_HOOKS_PATH" ] \
  || fail "the machine layer should override the tracked hooksPath"
[ "$(git config --file "$root_fixture" --includes --get user.signingKey)" = "$PERSONAL_SIGNING_KEY" ] \
  || fail "the machine layer should override the tracked signing key"

# --- hook passthrough ----------------------------------------------------------

passthrough="$REPO_DIR/git/.config/git/hooks-passthrough"
repo="$FIXTURE_DIR/repo"
git init -q "$repo"
git -C "$repo" config core.hooksPath "$passthrough"
git -C "$repo" config user.name Test
git -C "$repo" config user.email test@example.com
git -C "$repo" config commit.gpgsign false

git -C "$repo" commit -q --allow-empty -m "no repository hook" \
  || fail "should allow commits when the repository has no hook"

printf '#!/bin/sh\necho ran >"%s/pre-commit-ran"\n' "$FIXTURE_DIR" >"$repo/.git/hooks/pre-commit"
chmod +x "$repo/.git/hooks/pre-commit"
git -C "$repo" commit -q --allow-empty -m "forwarded hook"
[ -f "$FIXTURE_DIR/pre-commit-ran" ] || fail "should forward pre-commit to the repository hook"

printf '#!/bin/sh\nexit 1\n' >"$repo/.git/hooks/pre-commit"
if git -C "$repo" commit -q --allow-empty -m "rejected" 2>/dev/null; then
  fail "should propagate a failing repository hook"
fi

worktree="$FIXTURE_DIR/worktree"
git -C "$repo" worktree add -q "$worktree"
if git -C "$worktree" commit -q --allow-empty -m "worktree" 2>/dev/null; then
  fail "should run the common-dir hook from a linked worktree"
fi

# --- ~/.ssh unfold -------------------------------------------------------------

checkout="$FIXTURE_DIR/dotfiles"
mkdir -p "$checkout/apps/.ssh/1Password"
printf 'Host *\n' >"$checkout/apps/.ssh/config"
printf 'generated\n' >"$checkout/apps/.ssh/1Password/config"
printf 'host key\n' >"$checkout/apps/.ssh/known_hosts"
git init -q "$checkout"
git -C "$checkout" add apps/.ssh/config
ln -s "$checkout/apps/.ssh" "$HOME/.ssh"

SCRIPT_DIR="$checkout" prepare_ssh_dir
[ -d "$HOME/.ssh" ] && [ ! -L "$HOME/.ssh" ] || fail "should replace the folded link with a directory"
[ "$(stat -f %Lp "$HOME/.ssh" 2>/dev/null || stat -c %a "$HOME/.ssh")" = "700" ] \
  || fail "should create ~/.ssh private"
[ -f "$HOME/.ssh/1Password/config" ] || fail "should move untracked 1Password config out of the checkout"
[ -f "$HOME/.ssh/known_hosts" ] || fail "should move known_hosts out of the checkout"
[ ! -e "$checkout/apps/.ssh/known_hosts" ] || fail "should leave no machine state in the checkout"
[ -f "$checkout/apps/.ssh/config" ] || fail "should keep tracked files in the checkout"
[ ! -e "$HOME/.ssh/config" ] || fail "should leave tracked files for stow to link"

SCRIPT_DIR="$checkout" prepare_ssh_dir || fail "should be idempotent on an unfolded directory"

foreign="$FIXTURE_DIR/foreign-ssh"
mkdir -p "$foreign"
rm -rf "$HOME/.ssh"
ln -s "$foreign" "$HOME/.ssh"
SCRIPT_DIR="$checkout" prepare_ssh_dir
[ -L "$HOME/.ssh" ] || fail "should never replace a ~/.ssh link it does not own"

echo "machine-profile-test: OK"

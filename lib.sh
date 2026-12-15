#!/usr/bin/env bash
#
# lib.sh — Shared functions for bootstrap.sh and install.sh
#
# Source this file from your installer scripts:
#   SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
#   source "$SCRIPT_DIR/lib.sh"
#

# --------------------------------------------------------------------------
# Logging helpers
# --------------------------------------------------------------------------
info() { printf '\033[1;34m[info]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[warn]\033[0m %s\n' "$*"; }
error() { printf '\033[1;31m[error]\033[0m %s\n' "$*" >&2; }

CODE_FACTORY_DIR="$HOME/.code-factory"
CODE_FACTORY_REPO="https://github.com/rtfpessoa/code-factory.git"
CODE_FACTORY_SSH_REPO="git@github.com:rtfpessoa/code-factory.git"
CODE_FACTORY_HTTPS_PREFIX="https://github.com/rtfpessoa/"
# Datadog workspace gh tokens can read the internal mirror but not the
# personal repository. Their histories can diverge between syncs.
CODE_FACTORY_MIRROR_REPO="https://github.com/ddoghq-sandbox/code-factory.git"
CODE_FACTORY_MIRROR_HTTPS_PREFIX="https://github.com/ddoghq-sandbox/"

# --------------------------------------------------------------------------
# Git config helpers
# --------------------------------------------------------------------------
remove_git_config_section_if_present() {
  local config_file="$1"
  local section="$2"
  local escaped_section="${section//./\\.}"
  local status

  if git config --file "$config_file" --get-regexp "^${escaped_section}\\.[^.]+$" >/dev/null; then
    git config --file "$config_file" --remove-section "$section"
  else
    status=$?
    if [ "$status" -eq 1 ]; then
      return 0
    fi
    return "$status"
  fi
}

# --------------------------------------------------------------------------
# Stow dotfiles
# --------------------------------------------------------------------------

# Older Stow runs folded ~/.config/git into the checkout. wmux writes its
# XDG config through that link, putting the workspace identity at risk
# whenever the wrapper cleans the checkout. Unfold only our own link.
prepare_workspace_git_config() {
  local target="$HOME/.config/git"
  local source="$SCRIPT_DIR/git/.config/git"

  if [ -L "$target" ] && [ "$target" -ef "$source" ]; then
    if [ -e "$source/config.lock" ] || [ -L "$source/config.lock" ]; then
      error "Git config is locked at $target/config.lock; retry after the writer finishes"
      return 1
    fi
    if [ -L "$source/config" ] || { [ -e "$source/config" ] && [ ! -f "$source/config" ]; }; then
      error "Expected a regular Git config at $target/config; leaving the layout unchanged"
      return 1
    fi
    rm "$target" || return
    mkdir -m 700 "$target" || return
    if [ -f "$source/config" ]; then
      # Never overwrite a new config that a platform writer may have
      # created after unfolding the directory.
      mv -n "$source/config" "$target/config" || return
      if [ -e "$source/config" ] || [ -L "$source/config" ]; then
        error "Both $source/config and $target/config exist; reconcile before retrying"
        return 1
      fi
    fi
  fi

  mkdir -p "$target"
}

# Older Stow runs folded ~/.ssh into the checkout, so files that ssh,
# 1Password and agents create there (agent sockets, ControlMaster sockets,
# known_hosts, 1Password/config) landed in the working tree. Replace our own
# link with a private directory and move those machine-local entries out;
# Stow then links only the tracked files into it.
prepare_ssh_dir() {
  local target="$HOME/.ssh"
  local source="$SCRIPT_DIR/apps/.ssh"
  local entry name

  if [ -L "$target" ] && [ "$target" -ef "$source" ]; then
    rm "$target" || return
    mkdir -m 700 "$target" || return
    for entry in "$source"/* "$source"/.[!.]*; do
      [ -e "$entry" ] || [ -L "$entry" ] || continue
      name="$(basename "$entry")"
      if git -C "$SCRIPT_DIR" ls-files --error-unmatch "apps/.ssh/$name" >/dev/null 2>&1; then
        continue
      fi
      mv -n "$entry" "$target/$name" || return
    done
  fi

  mkdir -p -m 700 "$target"
}

# Workspace tooling appends PATH and login setup to these entrypoints. Give
# it a local file; keep managed logic in the checkout so updates remain live.
install_shell_entry() {
  local src="$SCRIPT_DIR/$1/$2" dest="$HOME/$2" line tmp
  printf -v line 'source %q' "$src"
  if [ -L "$dest" ]; then
    if [ ! "$dest" -ef "$src" ]; then
      echo "Refusing to replace unrelated symlink: $dest" >&2
      return 1
    fi
  elif [ -f "$dest" ]; then
    if awk -v line="$line" '$0 == line {found=1} END {exit !found}' "$dest"; then
      return 0
    fi
  elif [ -e "$dest" ]; then
    return 1
  fi
  tmp="$(mktemp "$dest.tmp.XXXXXX")" || return
  if [ -f "$dest" ] && [ ! -L "$dest" ]; then
    cp -p "$dest" "$tmp" || return
  fi
  printf '\n# dotfiles: shell entry\n%s\n' "$line" >> "$tmp" || return
  mv -f "$tmp" "$dest"
}

# Usage: install_dotfiles dir1 dir2 dir3 ...
# If no arguments, stows all directories.
install_dotfiles() {
  local stow_dirs=("$@")
  if [ ${#stow_dirs[@]} -eq 0 ]; then
    stow_dirs=("apps" "bash" "common-sh" "fish" "git" "nvim" "oh-my-posh" "vim" "zsh")
  fi

  for stow_dir in "${stow_dirs[@]}"; do
    # Workspaces: the platform owns ~/.gitconfig ("Managed by workspaces"), so
    # setup_core_dotfiles sets STOW_IGNORE_GITCONFIG and the git package must
    # never link over it. The aliases and settings reach those machines through
    # the user-layer include chain instead (~/.gitconfig.portable).
    if [ "$stow_dir" = "apps" ]; then
      prepare_ssh_dir || return
    fi
    if [ "$stow_dir" = "git" ] && [ -n "${STOW_IGNORE_GITCONFIG:-}" ]; then
      prepare_workspace_git_config || return
      stow -R --no-folding --ignore='^\.gitconfig$' --ignore='^\.config/git/config(\.lock)?$' \
        -d "$SCRIPT_DIR" -t "$HOME" "$stow_dir" || return
    else
      # Preserve machine-owned wrappers only if they already include our file.
      local ignore=()
      if [[ "${STOW_LOCAL_SHELL:-}" == 1 && ( "$stow_dir" == bash || "$stow_dir" == zsh ) ]]; then
        ignore+=('--ignore=^\.(bash_profile|bashrc|zshrc)$')
      fi
      if [[ "$stow_dir" == git && -f "$HOME/.gitconfig" && ! -L "$HOME/.gitconfig" ]] &&
         git config --file "$HOME/.gitconfig" --get-all include.path |
           awk -v src="$SCRIPT_DIR/git/.gitconfig" '$0 == src || $0 == "~/dotfiles/git/.gitconfig" {found=1} END {exit !found}'; then
        ignore+=('--ignore=^\.gitconfig$')
      elif [[ "$stow_dir" == apps && -f "$HOME/.ssh/config" && ! -L "$HOME/.ssh/config" ]] &&
           awk -v src="$SCRIPT_DIR/apps/.ssh/config" 'tolower($1) == "include" && ($2 == src || $2 == "~/dotfiles/apps/.ssh/config") {found=1} END {exit !found}' "$HOME/.ssh/config"; then
        ignore+=('--ignore=^\.ssh/config$')
      fi
      stow -R ${ignore[@]+"${ignore[@]}"} -d "$SCRIPT_DIR" -t "$HOME" "$stow_dir" || return
    fi
  done
  if [ "$(uname -s)" = Darwin ]; then
    link_gh_shim
  fi
}

# macOS: the wmux GitHub CLI shim (~/.local/bin/gh) picks the Datadog gh
# account for DataDog and ddoghq repositories, but .path.darwin puts
# Homebrew's gh ahead of ~/.local/bin. Expose only the shim through a
# one-entry directory that .path.darwin adds last, so it is searched first;
# moving all of ~/.local/bin ahead would also shadow dogbrew and mise tools.
GH_SHIM_DIR="$HOME/.local/share/dotfiles/gh-shim"
link_gh_shim() {
  local shim="$HOME/.local/bin/gh"
  if [ -x "$shim" ] && [[ "$(head -n 3 "$shim" 2>/dev/null)" == *wmux-managed-github-cli-shim* ]]; then
    mkdir -p "$GH_SHIM_DIR" && ln -sfn "$shim" "$GH_SHIM_DIR/gh"
  else
    rm -f "$GH_SHIM_DIR/gh"
  fi
}

# --------------------------------------------------------------------------
# Machine profile
# --------------------------------------------------------------------------
# "work" machines have Datadog access (dogbrew, AppGate, ddoghq repos, the
# Datadog 1Password signing key). "personal" machines have none of it. The
# marker is read by code-factory's init.sh; with no marker both repos keep
# the work behavior, so existing work machines need no migration.
DOTFILES_PROFILE_FILE="$HOME/.config/dotfiles/profile"
GITCONFIG_MACHINE="$HOME/.gitconfig.machine"
# 1Password "Personal M1" key, registered on GitHub as a signing key.
PERSONAL_SIGNING_KEY="key::ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIA7FSEjkmab1HoKCSxvKtsooTqTe5JDJ8bfFuw6I8lNe"
# core.hooksPath that older personal-machine setups wrote to
# ~/.gitconfig.machine; setup_machine_profile removes it.
# shellcheck disable=SC2088
LEGACY_PERSONAL_HOOKS_PATH="~/.config/git/hooks-passthrough"

guess_machine_profile() {
  if command -v dogbrew >/dev/null 2>&1; then
    printf 'work\n'
  else
    printf 'personal\n'
  fi
}

# Usage: setup_machine_profile work|personal
# Personal machines override the tracked signing key in ~/.gitconfig.machine,
# which the tracked ~/.gitconfig includes last.
setup_machine_profile() {
  local profile="$1"

  case "$profile" in
    work|personal) ;;
    *)
      error "Unknown machine profile '$profile' (expected work or personal)"
      return 1
      ;;
  esac

  mkdir -p "$(dirname "$DOTFILES_PROFILE_FILE")" || return
  printf '%s\n' "$profile" >"$DOTFILES_PROFILE_FILE" || return

  [ "$profile" = "personal" ] || return 0
  git config --file "$GITCONFIG_MACHINE" user.signingKey "$PERSONAL_SIGNING_KEY" || return
  # Drop the hook passthrough path older setups wrote; its directory is gone.
  git config --file "$GITCONFIG_MACHINE" --fixed-value --unset-all \
    core.hooksPath "$LEGACY_PERSONAL_HOOKS_PATH" 2>/dev/null || true
}

# --------------------------------------------------------------------------
# Vim/Neovim plugin setup
# --------------------------------------------------------------------------
setup_vim() {
  if command -v vim &>/dev/null; then
    vim -es '+PlugInstall --sync' +qa </dev/null 2>/dev/null || true
  fi

  if command -v nvim &>/dev/null; then
    nvim --headless '+Lazy! sync' +qa 2>/dev/null || true
  fi
}

# --------------------------------------------------------------------------
# Font installation
# --------------------------------------------------------------------------
install_font() {
  local dest_dir="$1"
  local font_src="$SCRIPT_DIR/fonts/FiraCode-Retina.ttf"
  if [ -f "$font_src" ]; then
    mkdir -p "$dest_dir"
    cp -f "$font_src" "$dest_dir/FiraCode-Retina.ttf"
  fi
}

setup_fonts() {
  case "$(uname -s)" in
    Darwin)
      install_font ~/Library/Fonts
      ;;
    *)
      install_font ~/.local/share/fonts/
      if command -v fc-cache &>/dev/null; then
        fc-cache -f 2>/dev/null || true
      fi
      ;;
  esac
}

# --------------------------------------------------------------------------
# AI coding configs (code-factory)
# --------------------------------------------------------------------------
code_factory_git_https() {
  # Isolate from the machine's global and system config: the global
  # gitconfig rewrites https://github.com/ to git@github.com:, which turns
  # this HTTPS fallback into an SSH attempt that detached installs (no
  # agent) cannot serve — and that bootstrap-time workspaces may not have
  # materialized keys for yet (same rationale as the workspaces dotfiles
  # layer's dotfiles_git helper).
  # The isolation also drops the credential helper `gh auth setup-git`
  # writes, so hand gh's helper to git explicitly: this branch is only
  # reachable after `gh auth token` produced a token, and without the
  # helper that token would never reach the HTTPS request. Datadog
  # workspace gh tokens are scoped per repository, so the helper also needs
  # the repository path (useHttpPath, as the platform's ~/.gitconfig sets).
  GIT_CONFIG_GLOBAL=/dev/null \
  GIT_CONFIG_NOSYSTEM=1 \
  GIT_TERMINAL_PROMPT=0 \
    git -c "url.${CODE_FACTORY_HTTPS_PREFIX}.insteadOf=${CODE_FACTORY_HTTPS_PREFIX}" \
        -c "url.${CODE_FACTORY_MIRROR_HTTPS_PREFIX}.insteadOf=${CODE_FACTORY_MIRROR_HTTPS_PREFIX}" \
        -c credential.helper= \
        -c "credential.https://github.com.helper=!gh auth git-credential" \
        -c credential.https://github.com.useHttpPath=true "$@"
}

bounded() {
  # bounded <seconds> <command...> — cap a probe's runtime when the
  # coreutils timeout binary is available (a half-dead forwarded agent or
  # a blackholed connection must not hang the deferred worker).
  local seconds="$1"
  shift
  if command -v timeout >/dev/null 2>&1; then
    timeout "$seconds" "$@"
  else
    "$@"
  fi
}

code_factory_git_ssh() {
  GIT_TERMINAL_PROMPT=0 \
  GIT_SSH_COMMAND="${GIT_SSH_COMMAND:-ssh} -o BatchMode=yes -o ConnectTimeout=15" \
    git "$@"
}

# Agent socket candidates for detached runs, deduped. The deferred worker's
# own SSH_AUTH_SOCK is empty or stale at provision time (no connection has
# forwarded an agent yet); the workspaces ssh-agent-fixer symlink
# ~/.ssh/ssh_auth_sock is re-pointed at the newest agent socket on every SSH
# connection, so it is the path that keeps working across connections.
code_factory_agent_sockets() {
  local sock seen=""
  for sock in "${SSH_AUTH_SOCK:-}" "$HOME/.ssh/ssh_auth_sock"; do
    [ -n "$sock" ] || continue
    [ -e "$sock" ] || continue
    case ":$seen:" in
      *":$sock:"*) continue ;;
    esac
    seen="$seen:$sock"
    printf '%s\n' "$sock"
  done
}

# True when the candidate socket lists at least one key: gate the network
# probe so the wait loop stays off github.com while nothing is forwarded.
# Conservative when ssh-add is missing (candidate is skipped).
code_factory_socket_lists_keys() {
  SSH_AUTH_SOCK="$1" bounded 10 ssh-add -l >/dev/null 2>&1
}

# Bounded network probe against the repo over SSH for one agent socket.
code_factory_ssh_probe() {
  SSH_AUTH_SOCK="$1" \
  GIT_TERMINAL_PROMPT=0 \
  GIT_SSH_COMMAND="ssh -o BatchMode=yes -o ConnectTimeout=15" \
    bounded 30 git -C "$3" ls-remote "$2" HEAD >/dev/null 2>&1
}

# Sets CODE_FACTORY_SSH_SOCK to the working agent socket on success. Must
# be called without a subshell (a `$(...)` capture would drop the global —
# today's transport picker had exactly that bug) so the chosen socket can
# be exported to the clone and to init.sh, which fetches ddoghq repos over
# SSH itself.
code_factory_ssh_available() {
  local repo="$1" dir="$2" sock

  CODE_FACTORY_SSH_SOCK=""

  if [ "$(uname -s)" != "Linux" ]; then
    # macOS bootstrap path: keep the historical check. The agent may be
    # reachable only through ssh_config IdentityAgent (1Password), and
    # $SSH_AUTH_SOCK may point at a proxy socket that ssh-add -l
    # semantics do not describe; do not gate on ssh-add here.
    [ -n "${SSH_AUTH_SOCK:-}" ] || return 1
    CODE_FACTORY_SSH_SOCK="$SSH_AUTH_SOCK"
    if code_factory_git_ssh -C "$dir" ls-remote "$repo" HEAD >/dev/null 2>&1; then
      return 0
    fi
    CODE_FACTORY_SSH_SOCK=""
    return 1
  fi

  while IFS= read -r sock; do
    code_factory_socket_lists_keys "$sock" || continue
    if code_factory_ssh_probe "$sock" "$repo" "$dir"; then
      CODE_FACTORY_SSH_SOCK="$sock"
      return 0
    fi
  done < <(code_factory_agent_sockets)

  return 1
}

# HTTPS is only attempted when gh holds a token locally (cheap, no network)
# AND the config-isolated ls-remote proves the credential works. The token
# gate keeps unauthenticated requests off github.com's rate limits.
# Sets CODE_FACTORY_HTTPS_URL to the first candidate the token can read.
# Like the SSH check, call without a subshell so the global survives.
code_factory_https_available() {
  local dir="$1" url
  shift

  CODE_FACTORY_HTTPS_URL=""
  command -v gh >/dev/null 2>&1 || return 1
  [ -n "$(gh auth token 2>/dev/null)" ] || return 1
  for url in "$@"; do
    # Bounded like the SSH probe: a stalled HTTPS connection must not hang
    # the deferred worker while it holds the install lock. bounded wraps the
    # raw git invocation directly (timeout cannot exec the shell function
    # above); the flags mirror code_factory_git_https.
    if GIT_CONFIG_GLOBAL=/dev/null \
      GIT_CONFIG_NOSYSTEM=1 \
      GIT_TERMINAL_PROMPT=0 \
      bounded 30 git -C "$dir" \
        -c "url.${CODE_FACTORY_HTTPS_PREFIX}.insteadOf=${CODE_FACTORY_HTTPS_PREFIX}" \
        -c "url.${CODE_FACTORY_MIRROR_HTTPS_PREFIX}.insteadOf=${CODE_FACTORY_MIRROR_HTTPS_PREFIX}" \
        -c credential.helper= \
        -c "credential.https://github.com.helper=!gh auth git-credential" \
        -c credential.https://github.com.useHttpPath=true \
        ls-remote "$url" HEAD >/dev/null 2>&1; then
      CODE_FACTORY_HTTPS_URL="$url"
      return 0
    fi
  done
  return 1
}

# Sets CODE_FACTORY_TRANSPORT (ssh|https|none) plus, for ssh, the
# CODE_FACTORY_SSH_SOCK global and, for https, CODE_FACTORY_HTTPS_URL. No
# subshell capture: callers read the globals directly.
select_code_factory_transport() {
  local ssh_url="$1" dir="$2"
  shift 2
  CODE_FACTORY_TRANSPORT="none"
  if code_factory_ssh_available "$ssh_url" "$dir"; then
    CODE_FACTORY_TRANSPORT="ssh"
    return 0
  fi
  if code_factory_https_available "$dir" "$@"; then
    CODE_FACTORY_TRANSPORT="https"
    return 0
  fi
  return 1
}

# Any live agent socket listing keys (Linux): drives the probe backoff when
# an agent is present but cannot read the repo (key not authorized), so a
# stuck agent does not generate a probe storm.
code_factory_any_agent_lists_keys() {
  local sock
  [ "$(uname -s)" = "Linux" ] || return 1
  while IFS= read -r sock; do
    code_factory_socket_lists_keys "$sock" && return 0
  done < <(code_factory_agent_sockets)
  return 1
}

code_factory_checkout_is_valid() {
  [ -e "$CODE_FACTORY_DIR/.git" ] || return 1
  git -C "$CODE_FACTORY_DIR" rev-parse HEAD >/dev/null 2>&1
}

code_factory_access_error() {
  local operation="$1"
  local transport="$2"

  error "Unable to ${operation} code-factory over ${transport}. See the Git error above."
  # A successful probe followed by a failed pull may be a Git history or
  # worktree problem, not an authentication problem.
  [ "$operation" != "update" ] || return 0
  error "GitHub authentication must be available non-interactively."
  if [ "$transport" = "ssh" ]; then
    error "Provide a working SSH agent/key for git@github.com or configure HTTPS Git credentials."
  else
    error "Configure HTTPS Git credentials, for example with: gh auth login && gh auth setup-git"
  fi
}

code_factory_wait_timeout_error() {
  error "Timed out after ${1}s waiting for GitHub authentication (SSH agent or gh login)."
  error "Connect with agent forwarding (or run gh auth login), then retry with: dotfiles-retry"
  error "On Datadog workspaces the platform equivalent is: workspaces dotfiles sync"
}

# Wait/poll knobs. The default wait is 0 (fail fast): every foreground and
# interactive caller — including the macOS bootstrap — keeps today's
# behavior; only the detached deferred worker opts into waiting by setting
# CODE_FACTORY_AUTH_WAIT_SECONDS itself.
code_factory_auth_wait_seconds() {
  local value="${CODE_FACTORY_AUTH_WAIT_SECONDS:-0}"
  if ! [[ "$value" =~ ^[0-9]+$ ]]; then
    # stderr: this function's stdout is captured by the wait loop, and a
    # warning riding along on stdout poisons the integer comparison.
    warn "invalid CODE_FACTORY_AUTH_WAIT_SECONDS='${CODE_FACTORY_AUTH_WAIT_SECONDS}'; using 0" >&2
    value=0
  fi
  # 10#: a leading zero (08) is decimal, not octal — the wait loop's
  # arithmetic would otherwise abort on "value too great for base".
  printf '%s\n' "$((10#$value))"
}


code_factory_auth_poll_seconds() {
  local value="${CODE_FACTORY_AUTH_POLL_SECONDS:-10}"
  if ! [[ "$value" =~ ^[0-9]+$ ]] || [ "$value" -lt 1 ]; then
    warn "invalid CODE_FACTORY_AUTH_POLL_SECONDS='${CODE_FACTORY_AUTH_POLL_SECONDS}'; using 10" >&2
    value=10
  fi
  printf '%s\n' "$((10#$value))"
}

# Clone or update the checkout over the selected transport. On a failed
# clone the partial target is removed so a later attempt starts clean —
# only reached when the directory did not exist before this run (a
# pre-existing incomplete directory fails closed in install_code_factory
# before the loop, and a valid checkout is never deleted).
run_code_factory_checkout() {
  local transport="$1" ssh_url="$2"

  if [ -d "$CODE_FACTORY_DIR" ]; then
    info "Updating code-factory over $transport..."
    # Pull the origin repository by explicit URL so the selected transport
    # does not require changing the stored origin.
    if [ "$transport" = "ssh" ]; then
      SSH_AUTH_SOCK="$CODE_FACTORY_SSH_SOCK" \
        code_factory_git_ssh -C "$CODE_FACTORY_DIR" \
          pull --ff-only "$ssh_url" main
    else
      code_factory_git_https -C "$CODE_FACTORY_DIR" \
        pull --ff-only "$CODE_FACTORY_HTTPS_URL" main
    fi
  else
    info "Cloning code-factory over $transport..."
    if [ "$transport" = "ssh" ]; then
      SSH_AUTH_SOCK="$CODE_FACTORY_SSH_SOCK" \
        code_factory_git_ssh clone "$ssh_url" "$CODE_FACTORY_DIR" \
        || { rm -rf "$CODE_FACTORY_DIR"; return 1; }
    else
      code_factory_git_https clone "$CODE_FACTORY_HTTPS_URL" "$CODE_FACTORY_DIR" \
        || { rm -rf "$CODE_FACTORY_DIR"; return 1; }
    fi
  fi
}

# Layer extension point: the fixed path below is the only seam from the
# generic repo to machine-specific setup. The workspaces dotfiles layer
# installs a script there to pin the wmux signing include onto the fresh
# ~/.code-factory checkout. Depends only on the checkout, so it runs right
# after clone/pull — before init.sh and regardless of init.sh's fate.
run_code_factory_post_install_hook() {
  local hook="$HOME/.config/dotfiles/code-factory-post-install.sh"

  if [ -x "$hook" ]; then
    info "Running code-factory post-install hook..."
    if ! bash "$hook" </dev/null; then
      warn "code-factory post-install hook failed; continuing"
    fi
  fi
}

install_code_factory() {
  local wait_seconds poll_seconds waited effective_poll useless_probes
  local operation="clone" probe_dir="." origin_url repo_path
  local ssh_url="$CODE_FACTORY_SSH_REPO"
  local https_urls=("$CODE_FACTORY_REPO" "$CODE_FACTORY_MIRROR_REPO")

  if [ -e "$CODE_FACTORY_DIR" ]; then
    if ! code_factory_checkout_is_valid; then
      error "code-factory directory is not a complete Git checkout: $CODE_FACTORY_DIR"
      error "Remove the incomplete directory and rerun the installer."
      return 1
    fi
    operation="update"
    # Read the same repo-local Git config (including URL rewrites) in both
    # the transport probes and the pull.
    probe_dir="$CODE_FACTORY_DIR"

    # Pin the repository before probing credentials. A mirror checkout
    # must not switch to the personal repository when SSH becomes usable.
    # Read the stored URL, not the result of an insteadOf rewrite. Use
    # NUL delimiters so a second, empty value still counts as an origin.
    {
      if ! IFS= read -r -d '' origin_url || IFS= read -r -d '' _; then
        origin_url=""
      fi
    } < <(git -C "$CODE_FACTORY_DIR" config --local --null --get-all remote.origin.url)
    case "$origin_url" in
      https://github.com/*)
        repo_path="${origin_url#https://github.com/}"
        ssh_url=""
        ;;
      git@github.com:*|git@ddoghq.github.com:*)
        repo_path="${origin_url#*:}"
        ssh_url="$origin_url"
        ;;
      ssh://git@github.com/*|ssh://git@ddoghq.github.com/*)
        repo_path="${origin_url#ssh://git@*/}"
        ssh_url="$origin_url"
        ;;
      *) repo_path="" ;;
    esac
    case "${repo_path%.git}" in
      rtfpessoa/code-factory) https_urls=("$CODE_FACTORY_REPO") ;;
      ddoghq-sandbox/code-factory) https_urls=("$CODE_FACTORY_MIRROR_REPO") ;;
      *)
        error "Unable to update code-factory: expected a single origin for the personal repository or the Datadog mirror."
        return 1
        ;;
    esac
    ssh_url="${ssh_url:-git@github.com:${repo_path%.git}.git}"
  fi

  wait_seconds="$(code_factory_auth_wait_seconds)"
  poll_seconds="$(code_factory_auth_poll_seconds)"
  waited=0
  useless_probes=0

  while :; do
    select_code_factory_transport "$ssh_url" "$probe_dir" "${https_urls[@]}"

    if [ "$CODE_FACTORY_TRANSPORT" != "none" ]; then
      if run_code_factory_checkout "$CODE_FACTORY_TRANSPORT" "$ssh_url"; then
        run_code_factory_post_install_hook
        info "Running code-factory init..."
        # init.sh runs once, never retried: its failures are not auth
        # failures (a broken build would otherwise rebuild for the whole
        # wait budget). Its exit status propagates unchanged.
        SSH_AUTH_SOCK="$CODE_FACTORY_SSH_SOCK" \
          bash "$CODE_FACTORY_DIR/init.sh" </dev/null
        return $?
      fi

      # Report a failed pull as a Git error even after opt-in retries.
      if [ "$wait_seconds" -eq 0 ] ||
         { [ "$operation" = "update" ] && [ "$waited" -ge "$wait_seconds" ]; }; then
        code_factory_access_error "$operation" "$CODE_FACTORY_TRANSPORT"
        return 1
      fi
      warn "code-factory fetch failed; retrying while the authentication budget lasts"
    else
      if [ "$wait_seconds" -eq 0 ]; then
        error "Unable to ${operation} code-factory: no authenticated transport is available."
        error "GitHub authentication must be available non-interactively."
        error "Provide a working SSH agent/key for git@github.com, or configure HTTPS credentials with: gh auth login && gh auth setup-git"
        return 1
      fi
      if [ "$waited" -eq 0 ]; then
        info "No GitHub authentication available yet (no SSH agent, no gh token)"
        info "Waiting up to ${wait_seconds}s for authentication (agent forwarding or gh login)..."
      fi
    fi

    if [ "$waited" -ge "$wait_seconds" ]; then
      code_factory_wait_timeout_error "$wait_seconds"
      return 1
    fi

    # Backoff: when an agent lists keys but still cannot read the repo
    # (unauthorized key), stretch the poll instead of probing every round.
    effective_poll="$poll_seconds"
    if [ "$CODE_FACTORY_TRANSPORT" = "none" ] \
       && code_factory_any_agent_lists_keys; then
      useless_probes=$((useless_probes + 1))
      effective_poll=$((poll_seconds * useless_probes))
      [ "$effective_poll" -gt 60 ] && effective_poll=60
    else
      useless_probes=0
    fi

    sleep "$effective_poll"
    waited=$((waited + effective_poll))

    if [ "$waited" -ge 60 ] && [ $((waited % 60)) -lt "$effective_poll" ]; then
      info "Still waiting for GitHub authentication (${waited}s/${wait_seconds}s)..."
    fi
  done
}

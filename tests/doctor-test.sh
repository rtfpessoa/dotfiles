#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
SCRIPT_DIR="$PWD"
export HOME
HOME=$(mktemp -d)
trap 'rm -rf "$HOME"' EXIT
source ./lib.sh
mkdir -p "$HOME/.ssh" "$HOME/.local/state/dotfiles"
printf '[include]\n  path = %s/git/.gitconfig\n' "$PWD" > "$HOME/.gitconfig"
printf 'Include %s/apps/.ssh/config\n' "$PWD" > "$HOME/.ssh/config"
install_dotfiles git apps
[[ ! -L "$HOME/.gitconfig" && ! -L "$HOME/.ssh/config" ]]
for entry in .bash_profile .bashrc; do install_shell_entry bash "$entry"; done
install_shell_entry zsh .zshrc
printf '{"state":"succeeded"}\n' > "$HOME/.local/state/dotfiles/install.status"
python3 -B - <<'PY'
import doctor
assert all(status == 'LOCAL' for status, _ in doctor.mac_checks())
assert all(status == 'OK' for status, _ in doctor.workspace_checks())
assert doctor.main() == 0
PY
printf '# unrelated\n' > "$HOME/.gitconfig"
if install_dotfiles git 2>/dev/null; then
  echo 'FAIL: unrelated git config must still conflict' >&2
  exit 1
fi
[[ ! -L "$HOME/.gitconfig" ]]
[[ ! -e apps/.config/herdr/config.toml ]]
echo 'PASS: wrappers, doctor and genuine conflicts'

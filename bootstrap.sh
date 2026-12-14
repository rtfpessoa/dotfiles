#!/usr/bin/env bash

cd "$(dirname "${BASH_SOURCE}")"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib.sh"

function install_brew() {
	/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
	/bin/bash ./brew.sh
}

function install_mise() {
	/bin/bash ./mise.sh
}

function setup_git() {
	local name="${1:-$(git config user.name)}"
	local email="${2:-$(git config user.email)}"

	if [[ -n "$name" && -n "$email" && -f ~/.gitconfig.extras ]]; then
		return 0
	fi

	read -r -p 'Name: ' name
	read -r -p 'Email: ' email

	cat >~/.gitconfig.extras <<-EOF
	[user]

	    name = "$name"
	    email = "$email"
	EOF
}

function setup_vscode() {
	cat ./apps/Library/Application\ Support/Code/User/extensions.json | jq -r .recommendations[] | xargs -L 1 code --force --install-extension
}

function set_computer_name() {
	local name=""
	read -r -p "Computer name: " name
	if [ -z "$name" ]; then
		return 0
	fi

	sudo scutil --set ComputerName "${name}"
	sudo scutil --set HostName "${name}"
	sudo scutil --set LocalHostName "${name}"
	sudo defaults write /Library/Preferences/SystemConfiguration/com.apple.smb.server NetBIOSName -string "${name}"
}

function choose_machine_profile() {
	local current=""
	[ -f "$DOTFILES_PROFILE_FILE" ] && current="$(cat "$DOTFILES_PROFILE_FILE")"
	local default="${current:-$(guess_machine_profile)}"
	local profile=""
	read -r -p "Machine profile, work or personal? ($default) " profile
	setup_machine_profile "${profile:-$default}"
}

function install_macos_defaults() {
	/bin/bash ./macos.sh
}

function bootstrap() {
	local name
	name="$(git config user.name)"
	local email
	email="$(git config user.email)"

	read -r -p "Update repository? (y/N) " REPLY
	[[ "$REPLY" =~ ^[Yy]$ ]] && git pull origin main
	read -r -p "Install homebrew and packages? (Y/n) " REPLY
	[[ ! "$REPLY" =~ ^[Nn]$ ]] && install_brew
	read -r -p "Install mise and packages? (Y/n) " REPLY
	if [[ ! "$REPLY" =~ ^[Nn]$ ]]
	then
		read -r -p "Install ALL mise packages? (y/N) " REPLY
		[[ "$REPLY" =~ ^[Yy]$ ]] && export INSTALL_ALL=true
		install_mise
	fi
	read -r -p "Install vscode plugins? (Y/n) " REPLY
	[[ ! "$REPLY" =~ ^[Nn]$ ]] && setup_vscode
	read -r -p "Copy dotfiles into $HOME? (Y/n) " REPLY
	if [[ ! "$REPLY" =~ ^[Nn]$ ]]; then
		# Rex: pre-create a real ~/.config/rex so stow links init.lua
		# per-file instead of folding the whole config dir
		# into the repo - a folded dir would put any machine-local Rex files
		# inside the repo working tree, like the fish case in install.sh.
		mkdir -p "$HOME/.config/rex"
		install_dotfiles
		setup_git "$name" "$email"
	fi
	choose_machine_profile
	read -r -p "Install vim plugins? (Y/n) " REPLY
	[[ ! "$REPLY" =~ ^[Nn]$ ]] && setup_vim
	read -r -p "Install AI coding configs (code-factory)? (Y/n) " REPLY
	if [[ ! "$REPLY" =~ ^[Nn]$ ]]; then
		# Never pull into a developer checkout from bootstrap.
		if [[ -e "$HOME/dev/code-factory/.git" && -f "$HOME/dev/code-factory/init.sh" ]]; then
			echo "Using existing ~/dev/code-factory without updating it"
			bash "$HOME/dev/code-factory/init.sh"
		else
			install_code_factory
		fi
	fi
	read -r -p "Set computer name? (Y/n) " REPLY
	[[ ! "$REPLY" =~ ^[Nn]$ ]] && set_computer_name
	read -r -p "Install fonts? (Y/n) " REPLY
	[[ ! "$REPLY" =~ ^[Nn]$ ]] && setup_fonts
	read -r -p "Install MacOS defaults? (Y/n) " REPLY
	[[ ! "$REPLY" =~ ^[Nn]$ ]] && install_macos_defaults
}

if [ "$1" != "--force" ] && [ "$1" != "-f" ]; then
	read -r -p "This may overwrite existing files in your home directory and install software. Are you sure? (y/N) " REPLY
	echo ""
	if [[ ! "$REPLY" =~ ^[Yy]$ ]]; then
		exit 0
	fi
fi

bootstrap

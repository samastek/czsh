#!/bin/bash

SCRIPT_DIR="${SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"

INSTALL_START_TIME=$(date +%s)

COPY_HISTORY_FLAG=false
ENABLE_VIM_MODE=false
ENABLE_NEOVIM=false
UPGRADE_TOOLS=false
UNINSTALL_FLAG=false

# shellcheck source=../../config.conf
source "$SCRIPT_DIR/config.conf"

FZF_REPO="https://github.com/junegunn/fzf.git"

PLUGIN_DEFINITIONS=(
	"fzf-tab:https://github.com/Aloxaf/fzf-tab.git"
	"zsh-syntax-highlighting:https://github.com/zsh-users/zsh-syntax-highlighting.git"
	"zsh-autosuggestions:https://github.com/zsh-users/zsh-autosuggestions.git"
	"zsh-completions:https://github.com/zsh-users/zsh-completions.git"
)

PREREQUISITE_SPECS=()

declare -a MISSING_PACKAGES=()
declare -a CZSH_INSTALL_FEATURES=()

configure_install_paths() {
	CZSH_HOME="$HOME/.config/czsh"
	CZSH_USER_ZSHRC_DIR="$CZSH_HOME/zshrc"
	CZSH_BIN_DIR="$CZSH_HOME/bin"
	CZSH_CACHE_DIR="$HOME/.cache/zsh"
	CZSH_RUNTIME_FEATURES_TARGET_DIR="$CZSH_HOME/features/runtime"
	CZSH_POST_FEATURES_TARGET_DIR="$CZSH_HOME/features/post"
	CZSH_STATE_DIR="$CZSH_HOME/state"
	CZSH_PLUGIN_PATH="$CZSH_HOME/plugins"
	FZF_INSTALLATION_PATH="$CZSH_HOME/fzf"

	export CZSH_HOME
	export CZSH_USER_ZSHRC_DIR
	export CZSH_BIN_DIR
	export CZSH_CACHE_DIR
	export CZSH_RUNTIME_FEATURES_TARGET_DIR
	export CZSH_POST_FEATURES_TARGET_DIR
	export CZSH_STATE_DIR
	export CZSH_PLUGIN_PATH
	export FZF_INSTALLATION_PATH
}

show_install_help() {
	cat <<'EOF'
Usage: ./install.sh [options]

Options:
  -h, --help         Show this help message and exit
  -c, --cp-hist      Copy existing shell history into CZSH
  -v, --vim-mode     Enable vim mode for shell editing
      --neovim       Install or update Neovim
      --upgrade      Reinstall tools at the versions pinned in config.conf
      --uninstall    Remove managed loaders/links and restore backups

Examples:
  ./install.sh
  ./install.sh --cp-hist --vim-mode
  ./install.sh --neovim
  ./install.sh --upgrade
  ./install.sh --uninstall
EOF
}

parse_args() {
	for arg in "$@"; do
		case "$arg" in
		--help|-h)
			show_install_help
			exit 0
			;;
		--cp-hist|-c)
			COPY_HISTORY_FLAG=true
			;;
		--vim-mode|-v)
			ENABLE_VIM_MODE=true
			;;
		--neovim)
			ENABLE_NEOVIM=true
			;;
		--upgrade)
			UPGRADE_TOOLS=true
			;;
		--uninstall)
			UNINSTALL_FLAG=true
			;;
		*)
			echo "Unknown option: $arg" >&2
			show_install_help >&2
			exit 1
			;;
		esac
	done
}

load_prerequisite_specs() {
	local manifest=""
	local line=""
	PREREQUISITE_SPECS=()

	if [[ "$CZSH_PACKAGE_MANAGER" == "apt" ]]; then
		manifest="$SCRIPT_DIR/packages/apt.txt"
	fi

	if [[ -n "$manifest" && -r "$manifest" ]]; then
		while IFS= read -r line || [[ -n "$line" ]]; do
			[[ -z "$line" || "$line" == \#* ]] && continue
			PREREQUISITE_SPECS+=("$line")
		done <"$manifest"
		return
	fi

	PREREQUISITE_SPECS=(
		"zsh:zsh"
		"git:git"
		"bat|batcat:bat"
		"curl:curl"
		"jq:jq"
		"fc-cache:fontconfig"
		"python3:python3"
		"fd|fdfind:fd"
		"rg:ripgrep"
		"direnv:direnv"
		"tmux:tmux"
		"unzip:unzip"
		"hyperfine:hyperfine"
		"shellcheck:shellcheck"
		"meld:meld"
	)

	if [[ "$CZSH_PACKAGE_MANAGER" == "brew" ]]; then
		PREREQUISITE_SPECS+=(
			"eza:eza"
			"zoxide:zoxide"
			"delta:git-delta"
			"yazi:yazi"
			"btop:btop"
			"dust:dust"
			"glow:glow"
			"sops:sops"
		)
	fi
}

register_install_feature() {
	CZSH_INSTALL_FEATURES+=("$1")
}

load_install_feature_scripts() {
	local script

	for script in "$SCRIPT_DIR"/features/install/*.sh; do
		[ -f "$script" ] || continue
		source "$script"
	done
}

run_install_features() {
	local feature

	for feature in "${CZSH_INSTALL_FEATURES[@]}"; do
		"$feature"
	done
}

ensure_directories() {
	local path

	for path in "$@"; do
		mkdir -p "$path"
	done
}

install_binary() {
	local source_path="$1"
	local target_path="$2"
	local target_dir

	target_dir="$(dirname "$target_path")"
	ensure_directories "$target_dir"
	install -m 0755 "$source_path" "$target_path"
}

download_github_release_asset() {
	local repo="$1"
	local asset_name="$2"
	local destination_path="$3"
	local tag_name="${4:-}"
	local download_url=""

	if [[ -z "$tag_name" ]]; then
		logWarning "Refusing an unpinned GitHub release download for $repo"
		return 1
	fi

	download_url="https://github.com/$repo/releases/download/$tag_name/$asset_name"
	curl -fsSL "$download_url" -o "$destination_path" 2>/dev/null
}

install_github_release_binary() {
	local repo="$1"
	local asset_name="$2"
	local target_path="$3"
	local tag_name="${4:-}"
	local archive_path="$HOME/.cache/$asset_name"
	local status=0

	ensure_directories "$HOME/.cache"

	if ! download_github_release_asset "$repo" "$asset_name" "$archive_path" "$tag_name"; then
		return 1
	fi

	if ! install_binary "$archive_path" "$target_path"; then
		status=1
	fi

	rm -f "$archive_path"
	return "$status"
}

install_github_tarball_binary() {
	local repo="$1"
	local asset_name="$2"
	local binary_name="$3"
	local target_path="$4"
	local tag_name="${5:-}"
	local archive_path="$HOME/.cache/$asset_name"
	local extract_dir=""
	local source_path=""
	local status=0

	ensure_directories "$HOME/.cache"
	extract_dir="$(mktemp -d "${TMPDIR:-/tmp}/czsh.XXXXXX")" || return 1

	if ! download_github_release_asset "$repo" "$asset_name" "$archive_path" "$tag_name"; then
		rm -rf "$extract_dir"
		return 1
	fi

	if ! tar -xzf "$archive_path" -C "$extract_dir" >/dev/null 2>&1; then
		rm -f "$archive_path"
		rm -rf "$extract_dir"
		return 1
	fi

	source_path="$(find "$extract_dir" -type f -name "$binary_name" | head -n 1)"
	if [[ -z "$source_path" ]]; then
		rm -f "$archive_path"
		rm -rf "$extract_dir"
		return 1
	fi

	if ! install_binary "$source_path" "$target_path"; then
		status=1
	fi

	rm -f "$archive_path"
	rm -rf "$extract_dir"
	return "$status"
}

append_unique_package() {
	local package="$1"
	local existing

	for existing in "${MISSING_PACKAGES[@]}"; do
		if [[ "$existing" == "$package" ]]; then
			return 0
		fi
	done

	MISSING_PACKAGES+=("$package")
}

has_any_command() {
	local command_group="$1"
	local command_name

	IFS='|' read -r -a command_names <<<"$command_group"
	for command_name in "${command_names[@]}"; do
		if command -v "$command_name" >/dev/null 2>&1; then
			return 0
		fi
	done

	return 1
}

detect_missing_packages() {
	local specs=("${PREREQUISITE_SPECS[@]}")
	local spec command_spec package_name

	MISSING_PACKAGES=()

	for spec in "${specs[@]}"; do
		command_spec="${spec%%:*}"
		package_name="${spec#*:}"

		if ! has_any_command "$command_spec"; then
			append_unique_package "$package_name"
		fi
	done
}

perform_system_update() {
	print_section "System Update" "$ZAPP" "$BLUE"

	if [[ -z "$CZSH_PACKAGE_MANAGER" ]]; then
		logWarning "No supported package manager detected. Skipping package index update."
		echo
		return 0
	fi

	logProgress "Updating package metadata for $CZSH_PACKAGE_MANAGER..."
	if package_manager_update >/dev/null 2>&1; then
		logSuccess "System updated successfully"
	else
		logWarning "System update failed, continuing with installation"
	fi
	echo
}

install_missing_packages() {
	local package_count=0
	local total_packages=${#MISSING_PACKAGES[@]}
	local package

	if [ "$total_packages" -eq 0 ]; then
		logSuccess "All required packages are already installed!"
		return 0
	fi

	print_section "Package Installation" "$PACKAGE" "$YELLOW"
	logWarning "Missing packages detected: ${MISSING_PACKAGES[*]}"

	perform_system_update

	for package in "${MISSING_PACKAGES[@]}"; do
		((package_count++))
		logStepProgress "$package_count" "$total_packages" "Installing $package"
		if package_manager_install "$package" >/dev/null 2>&1; then
			logInstalled "$package"
		else
			logErrorWithSuggestion "Failed to install $package" "Install it manually using your system package manager and re-run install.sh"
			exit 1
		fi
		echo
	done
}

backup_existing_zshrc_config() {
	print_section "Configuration Backup" "$FOLDER" "$YELLOW"
	if [ -f "$HOME/.zshrc" ]; then
		local backup_file
		if grep -q '/.config/czsh/czshrc.zsh' "$HOME/.zshrc" 2>/dev/null; then
			logInfo "Existing .zshrc is already managed by CZSH; no new backup needed"
			echo
			return 0
		fi
		backup_file="$HOME/.zshrc-backup-$(date +"%Y-%m-%d-%H%M%S")"
		if mv "$HOME/.zshrc" "$backup_file"; then
			record_backup_path zshrc "$backup_file"
			logSuccess "Backed up existing .zshrc to $(basename "$backup_file")"
		else
			logWarning "Failed to backup existing .zshrc"
		fi
	else
		logInfo "No existing .zshrc found, skipping backup"
	fi
	echo
}

recover_unmerged_checkout() {
	local repo_path="$1"
	local checkout_name="$2"
	local recovery_dir=""
	local conflicted_path=""

	if [[ -z "$(git -C "$repo_path" diff --name-only --diff-filter=U 2>/dev/null)" ]]; then
		return 0
	fi

	recovery_dir="$CZSH_STATE_DIR/recovery/${checkout_name}-$(date +"%Y-%m-%d-%H%M%S")"
	ensure_directories "$recovery_dir/files"
	git -C "$repo_path" status --short >"$recovery_dir/status.txt" 2>/dev/null || true
	git -C "$repo_path" diff >"$recovery_dir/working-tree.diff" 2>/dev/null || true
	git -C "$repo_path" diff --cached >"$recovery_dir/index.diff" 2>/dev/null || true

	while IFS= read -r conflicted_path; do
		[[ -n "$conflicted_path" && -f "$repo_path/$conflicted_path" ]] || continue
		ensure_directories "$recovery_dir/files/$(dirname "$conflicted_path")"
		cp -p "$repo_path/$conflicted_path" "$recovery_dir/files/$conflicted_path"
	done < <(git -C "$repo_path" diff --name-only --diff-filter=U)

	if git -C "$repo_path" reset --hard HEAD >/dev/null 2>&1; then
		logWarning "Recovered an interrupted $checkout_name merge; conflicting files were saved to $recovery_dir"
		return 0
	fi

	logWarning "Could not recover the interrupted $checkout_name merge; backup saved to $recovery_dir"
	return 1
}

# Earlier CZSH versions loaded Oh My Zsh from $CZSH_HOME/oh-my-zsh. Give a
# directory moved from ~/.oh-my-zsh back to its owner, keep any personal custom
# plugins, then remove the managed checkout.
retire_ohmyzsh() {
	local old_dir="$CZSH_HOME/oh-my-zsh"
	local original="" plugin=""

	[[ -d "$old_dir" ]] || return 0

	if [[ -r "$CZSH_STATE_DIR/ohmyzsh-moved" ]]; then
		original="$(<"$CZSH_STATE_DIR/ohmyzsh-moved")"
		if [[ -n "$original" && ! -e "$original" ]] && mv "$old_dir" "$original"; then
			rm -f "$CZSH_STATE_DIR/ohmyzsh-moved"
			logInfo "Oh My Zsh is no longer used; restored your copy to $original"
			return 0
		fi
	fi

	ensure_directories "$CZSH_PLUGIN_PATH"
	for plugin in "$old_dir"/custom/plugins/*; do
		[[ -d "$plugin" && "$(basename "$plugin")" != example ]] || continue
		[[ -e "$CZSH_PLUGIN_PATH/$(basename "$plugin")" ]] || mv "$plugin" "$CZSH_PLUGIN_PATH/"
	done
	rm -rf "$old_dir"
	logInfo "Removed Oh My Zsh; plugins now live in $CZSH_PLUGIN_PATH"
}

sync_runtime_features() {
	ensure_directories "$CZSH_RUNTIME_FEATURES_TARGET_DIR" "$CZSH_POST_FEATURES_TARGET_DIR"

	# These directories contain only installer-managed modules. Prune retired
	# modules before copying so a renamed or removed loader cannot remain active
	# forever and source stale plugins from an earlier CZSH layout.
	find "$CZSH_RUNTIME_FEATURES_TARGET_DIR" -mindepth 1 -maxdepth 1 \
		-type f -name '*.zsh' -delete
	find "$CZSH_POST_FEATURES_TARGET_DIR" -mindepth 1 -maxdepth 1 \
		-type f -name '*.zsh' -delete

	cp -R "$SCRIPT_DIR/features/runtime/." "$CZSH_RUNTIME_FEATURES_TARGET_DIR/"
	cp -R "$SCRIPT_DIR/features/post/." "$CZSH_POST_FEATURES_TARGET_DIR/"
}

record_backup_path() {
	local name="$1"
	local path="$2"

	ensure_directories "$CZSH_STATE_DIR"
	printf '%s\n' "$path" >"$CZSH_STATE_DIR/${name}.backup"
}

# Drop the Oh My Zsh loader line from a kept .zshrc. Writing through the
# existing file keeps a symlinked .zshrc pointing at the same target.
migrate_zshrc_without_ohmyzsh() {
	local updated=""
	local loader='^[[:space:]]*source[[:space:]]+"?\$ZSH/oh-my-zsh\.sh"?[[:space:]]*$'

	grep -qE "$loader" "$HOME/.zshrc" || return 0
	updated="$(grep -vE -e "$loader" -e '^# Now source oh-my-zsh\.sh' "$HOME/.zshrc")" || return 0
	printf '%s\n' "$updated" >"$HOME/.zshrc"
	logInfo "Removed the Oh My Zsh loader from ~/.zshrc"
}

# ~/.zshenv is the only file every zsh reads: terminals, `zsh -c`, and scripts.
enable_word_splitting() {
	local zshenv="$HOME/.zshenv"

	if grep -qF '# czsh:word-split' "$zshenv" 2>/dev/null; then
		return 0
	fi
	# The leading newline protects a last line that has no line ending.
	cat >>"$zshenv" <<'EOF'

setopt SH_WORD_SPLIT # czsh:word-split
EOF
	logSuccess "Enabled Bash-style word splitting in ~/.zshenv"
}

disable_word_splitting() {
	local zshenv="$HOME/.zshenv"
	local kept=""

	grep -qF '# czsh:word-split' "$zshenv" 2>/dev/null || return 0
	kept="$(sed '/# czsh:word-split$/d' "$zshenv")" || return 1
	# Write in place so a symlinked ~/.zshenv stays a symlink.
	printf '%s\n' "$kept" >"$zshenv"
	logSuccess "Removed the word splitting setting from ~/.zshenv"
}

copy_base_configuration_files() {
	local helper=""

	print_section "Configuration Files" "$GEAR" "$BLUE"
	logProgress "Copying configuration files and feature modules..."

	if [[ -f "$HOME/.zshrc" ]] && grep -q '/.config/czsh/czshrc.zsh' "$HOME/.zshrc"; then
		logInfo "Keeping existing CZSH .zshrc and third-party additions"
		migrate_zshrc_without_ohmyzsh
	else
		cp -f "$SCRIPT_DIR/.zshrc" "$HOME/.zshrc"
	fi
	cp -f "$SCRIPT_DIR/czshrc.zsh" "$CZSH_HOME/czshrc.zsh"
	sync_runtime_features
	enable_word_splitting
	for helper in "$SCRIPT_DIR"/bin/*; do
		[[ -f "$helper" ]] || continue
		install_binary "$helper" "$CZSH_BIN_DIR/$(basename "$helper")"
	done

	ensure_directories "$CZSH_USER_ZSHRC_DIR" "$CZSH_CACHE_DIR" "$CZSH_BIN_DIR" "$CZSH_FONT_DIR" "$CZSH_STATE_DIR"

	if ! "$CZSH_BIN_DIR/czsh-sync-theme"; then
		logWarning "Failed to generate one or more themed application configs"
	fi

	if compgen -G "$HOME/.zcompdump*" >/dev/null 2>&1; then
		logProgress "Moving zsh completion cache files..."
		command mv -f "$HOME/.zcompdump"* "$CZSH_CACHE_DIR/"
		logSuccess "Moved completion cache files to $CZSH_CACHE_DIR"
	fi

	logSuccess "Configuration files copied successfully"
	echo
}

restore_backup_path() {
	local target="$1"
	local state_name="$2"
	local fallback="$3"
	local backup=""

	if [[ -r "$CZSH_STATE_DIR/${state_name}.backup" ]]; then
		backup="$(<"$CZSH_STATE_DIR/${state_name}.backup")"
	elif [[ -e "$fallback" ]]; then
		backup="$fallback"
	fi

	if [[ -n "$backup" && -e "$backup" && ! -e "$target" ]]; then
		mv "$backup" "$target"
		logSuccess "Restored $target from $backup"
	fi
}

uninstall_czsh() {
	local managed_tmux="$CZSH_HOME/tmux/tmux.conf"
	local editor_bridge="$CZSH_HOME/editor/czsh-tmux-navigator.vim"
	local latest_zshrc_backup=""
	local original_ohmyzsh=""
	local target=""

	print_section "Uninstall CZSH" "$FOLDER" "$YELLOW"

	if [[ -f "$HOME/.zshrc" ]] && grep -q '/.config/czsh/czshrc.zsh' "$HOME/.zshrc" 2>/dev/null; then
		rm -f "$HOME/.zshrc"
		logSuccess "Removed the managed ~/.zshrc loader"
	fi

	disable_word_splitting

	if [[ ! -r "$CZSH_STATE_DIR/zshrc.backup" ]]; then
		latest_zshrc_backup="$(find "$HOME" -maxdepth 1 -type f -name '.zshrc-backup-*' -print 2>/dev/null | sort -r | head -n 1)"
		[[ -n "$latest_zshrc_backup" ]] && record_backup_path zshrc "$latest_zshrc_backup"
	fi
	restore_backup_path "$HOME/.zshrc" zshrc ""
	if [[ -f "$HOME/.fzf.zsh" ]] && grep -q '/.config/czsh/fzf/' "$HOME/.fzf.zsh" 2>/dev/null; then
		rm -f "$HOME/.fzf.zsh"
		logSuccess "Removed the managed FZF shell loader"
	fi

	for target in "$HOME/.tmux.conf" "$HOME/.config/tmux/tmux.conf"; do
		if [[ -L "$target" && "$(readlink "$target")" == "$managed_tmux" ]]; then
			rm -f "$target"
			logSuccess "Removed managed symlink $target"
		fi
	done
	for target in \
		"$HOME/.vim/plugin/czsh-tmux-navigator.vim" \
		"$HOME/.config/nvim/plugin/czsh-tmux-navigator.vim"; do
		if [[ -L "$target" && "$(readlink "$target")" == "$editor_bridge" ]]; then
			rm -f "$target"
			logSuccess "Removed managed editor symlink $target"
		fi
	done
	restore_backup_path "$HOME/.tmux.conf" tmux "$HOME/.tmux.conf.bak"
	restore_backup_path "$HOME/.config/tmux/tmux.conf" xdg-tmux "$HOME/.config/tmux/tmux.conf.bak"

	if [[ -r "$CZSH_STATE_DIR/ohmyzsh-moved" ]]; then
		original_ohmyzsh="$(<"$CZSH_STATE_DIR/ohmyzsh-moved")"
		if [[ -d "$CZSH_HOME/oh-my-zsh" && ! -e "$original_ohmyzsh" ]]; then
			mv "$CZSH_HOME/oh-my-zsh" "$original_ohmyzsh"
			logSuccess "Restored the original Oh My Zsh directory to $original_ohmyzsh"
		fi
	fi

	# Personal overrides and Marker data are deliberately retained.
	rm -rf \
		"${CZSH_HOME:?}/bin" \
		"${CZSH_HOME:?}/features" \
		"${CZSH_HOME:?}/editor" \
		"${CZSH_HOME:?}/fzf" \
		"${CZSH_HOME:?}/tmux" \
		"${CZSH_HOME:?}/lazygit"
	for target in "${PLUGIN_DEFINITIONS[@]}"; do
		rm -rf "${CZSH_PLUGIN_PATH:?}/${target%%:*}"
	done
	if [[ -z "$original_ohmyzsh" ]]; then
		rm -rf "${CZSH_HOME:?}/oh-my-zsh"
	fi
	rm -f "$CZSH_HOME/czshrc.zsh" "${XDG_CONFIG_HOME:-$HOME/.config}/bat/themes/CZSH.tmTheme"

	logSuccess "CZSH runtime files were removed"
	if [[ -d "$CZSH_USER_ZSHRC_DIR" ]]; then
		logNote "Personal overrides were kept in $CZSH_USER_ZSHRC_DIR"
	fi
	logInfo "Package-manager tools and ~/.local/bin tools were left installed for safe reuse."
}

finish_installation() {
	local end_time

	end_time=$(date +%s)

	print_header "Installation Complete!" "$GREEN" "$BG_GREEN"
	logSuccess "CZSH installation completed successfully."
	print_installation_summary "$INSTALL_START_TIME" "$end_time"

	printf "${GREEN}${BOLD}Installation finished. Open a new terminal session to start using CZSH.${RESET}\n"
}

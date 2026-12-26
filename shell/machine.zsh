# Interactive shell setup for this Mac. Sourced by ~/.zshrc.

# --- interactive terminal tooling ------------------------------------------------
# bat · eza · git-delta · zoxide, installed 2026-10-01. None of these are needed by Sjel
# or by pi — pi's own grep/find wrap ripgrep and fd directly and never shell out to a
# pager. They replace the BSD read/ls/diff binaries for *interactive* use only, which is
# why they live here and not in capabilities/shell/init.zsh: which pager and which
# colours is taste about this Mac, not a statement about how Sjel runs on any machine.
#
# Every block is `command -v`-guarded, so a host without one loses that alias rather than
# printing an error on every shell start.
#
# Pi's bundled fd and rg take precedence when ~/.pi/agent/bin comes first on PATH.
# The Homebrew copies remain available to shells and scripts outside that PATH.

# bat — replaces `cat` for reading files
export BAT_THEME="Catppuccin Mocha"
alias cat='bat --style=plain --paging=never'          # same shape as cat, colours added
alias catn='bat --style=numbers --paging=never'       # ...when you want line numbers
if command -v bat >/dev/null 2>&1; then
  export MANPAGER="sh -c 'col -bx | bat -l man -p'"   # colourised man pages
  export BAT_PAGER="less -RF"                         # quit-if-one-screen, keep colour
fi

# eza — replaces `ls`. `--icons` needs a Nerd Font, which is why ~/.config/ghostty/config
# sets font-family = "Hack Nerd Font"; remove the flag there if the terminal is ever reset
# to a plain mono face, or every row renders as tofu. eza is the maintained fork of exa,
# which was archived in 2021.
if command -v eza >/dev/null 2>&1; then
  alias ls='eza  --icons=auto --group-directories-first'
  alias ll='eza -l  --icons=auto --group-directories-first --git --time-style=long-iso'
  alias la='eza -la --icons=auto --group-directories-first --git --time-style=long-iso'
  alias lt='eza  --tree --level=2 --icons=auto --group-directories-first'
  alias ltt='eza --tree --level=4 --icons=auto --group-directories-first'
fi

# zoxide — a cd that learns. `z <fragment>` jumps to the best-matching frecent directory,
# `zi` picks from a list. Adds exactly z / zi / zoxide; `cd` is deliberately untouched.
command -v zoxide >/dev/null 2>&1 && eval "$(zoxide init zsh)"

# fzf — Ctrl-R history search, Ctrl-T file picking, **<Tab> completion, and the selector
# zoxide's `zi` uses when it is present. --zsh is fzf's own integration script.
command -v fzf >/dev/null 2>&1 && eval "$(fzf --zsh)"

# atuin — Ctrl-R history search in a local SQLite database, installed 2026-12-15. Loaded after
# fzf so it takes Ctrl-R; fzf keeps Ctrl-T and **<Tab>. The up arrow stays zsh's own.
# ~/.config/atuin/config.toml sets auto_sync = false: no account, history stays on this Mac.
command -v atuin >/dev/null 2>&1 && eval "$(atuin init zsh --disable-up-arrow)"

# --- environment for interactive work ----------------------------------------------------
# GitHub MCP plugin (Claude Code): the token comes from the gh keyring, never from a file.
if command -v gh >/dev/null 2>&1; then
  export GITHUB_PERSONAL_ACCESS_TOKEN="$(gh auth token 2>/dev/null)"
fi

# One shared Rust target dir keeps target/ out of project trees; reclaim it in one place.
# Cargo locks the dir, so builds in two repos run one after the other.
# For a long build that should stay cool, run `taskpolicy -b cargo …` (background QoS).
export CARGO_TARGET_DIR="$HOME/.cargo-target"

alias vault='cd "${SJEL_VAULT:-$HOME/Library/Mobile Documents/iCloud~md~obsidian/Documents/Vault}"'

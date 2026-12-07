# Powerlevel10k instant prompt belongs before code that may produce output.
typeset -i _zshrc_terminal=0
[[ -t 0 && -t 1 ]] && _zshrc_terminal=1
if (( _zshrc_terminal )) &&
   [[ -r "$HOME/github/powerlevel10k/powerlevel10k.zsh-theme" &&
      -r "${XDG_CACHE_HOME:-$HOME/.cache}/p10k-instant-prompt-${(%):-%n}.zsh" ]]; then
  source "${XDG_CACHE_HOME:-$HOME/.cache}/p10k-instant-prompt-${(%):-%n}.zsh"
fi

export NO_AT_BRIDGE=1
setopt extended_glob combining_chars


################ 
my-backward-delete-word () {
    local WORDCHARS='~!#$%^&*(){}[]<>?+;'
    WORDCHARS=${WORDCHARS//\/[&.;]}
    zle backward-delete-word
 }
zle -N my-backward-delete-word
bindkey    '\e^?' my-backward-delete-word
bindkey '^H' backward-kill-word     # Ctrl+Backspace
#################################3
bindkey "^[[1;5C" forward-word
bindkey "^[[1;5D" backward-word
#
bindkey "^A" vi-beginning-of-line
bindkey "^E" vi-end-of-line
bindkey "^[[A" up-line-or-beginning-search
bindkey "^[[B" down-line-or-beginning-search
# Skip forward/back a word with opt-arrow
bindkey "\e[1;3D" backward-word     # ⌥←
bindkey "\e[1;3C" forward-word      # ⌥→
bindkey "^[[1;9D" beginning-of-line # cmd+←
bindkey "^[[1;9C" end-of-line       # cmd+→
#
bindkey '^K' kill-line
#
autoload -Uz up-line-or-beginning-search down-line-or-beginning-search compinit
() {
  local dump=${ZDOTDIR:-$HOME}/.zcompdump
  # compinit can reuse an unchanged dump without updating its timestamp.
  if [[ -s $dump && -z ${dump}(#qN.mh+24) ]]; then
    compinit -C -d "$dump"
  elif compinit -d "$dump" && [[ -s $dump ]]; then
    command touch -m -- "$dump"
  fi
}
zle -N up-line-or-beginning-search
zle -N down-line-or-beginning-search
##
#PS1="%B%{$fg[red]%}[%{$fg[yellow]%}%n%{$fg[green]%}@%{$fg[blue]%}%M %{$fg[magenta]%}%~%{$fg[red]%}]%{$reset_color%}   $%b "
# ── Shell options ─────────────────────────
setopt autocd
setopt interactive_comments

# History in cache directory:
HISTSIZE=10000000
SAVEHIST=10000000
HISTFILE=~/.zsh_history
setopt HIST_IGNORE_ALL_DUPS HIST_REDUCE_BLANKS HIST_IGNORE_SPACE SHARE_HISTORY

#PATH
#export CHAFA_FORMAT=sixel
#export TERM=foot
export EDITOR=nvim
typeset -U path PATH
path+=("$HOME/.npm-global/bin" /sbin /usr/sbin /usr/local/sbin "$HOME/.local/bin" "$HOME/.cargo/bin" "$HOME/go/bin")
export PATH
export XDG_SESSION_TYPE=wayland
export SDL_VIDEODRIVER=wayland
export QT_QPA_PLATFORM=wayland

#alias
alias backup-keys='sudo rsync -rv --delete --exclude="S.gpg-agent*" --exclude="S.keyboxd*" ~/.gnupg ~/.password-store /run/media/$USER/External/'
alias nightmode='gammastep -m wayland -P -O 4500'
alias cp='\rsync -av --progress'
alias mv='\rsync -av --progress --remove-source-files'
alias cat='bat'
alias z='zathura'
alias sudo='doas'
alias tree='eza --tree --icons --sort=newest --color=always'
alias u='topgrade'
alias i='doas pacman -S '
alias r='doas pacman -Rnscu '
alias ls='eza --icons --color=always --group-directories-first --sort=newest'
alias l='eza -al --icons --color=always --group-directories-first --sort=newest'
alias sxiv='nsxiv'
alias 00='doas poweroff'
alias 01='doas reboot'
alias x='dbus-run-session mango'
alias ip='ip --color=auto'
alias df='df -h'
alias free='free -h'
alias rec='LIBVA_DRIVER_NAME=iHD wl-screenrec -m 60 --codec avc --low-power=off --no-damage -b "20 MB" -f ~/Videos/rec.mp4'
alias rsync='rsync -av --progress'
# run a command in a focused tab of the persistent herdr session
# opens herdr first when the server isn't running, falls back to direct only inside herdr or on failure
open-in-herdr() {
  local label="$1"; shift
  if [[ -n "$HERDR_ENV" ]]; then
    command "$@"
    return
  fi
  if ! herdr status --json 2>/dev/null | jq -e '.server.running == true' >/dev/null 2>&1; then
    # open herdr (server) first, then continue into the tab path
    herdr server >/dev/null 2>&1 &!
    local i
    for i in {1..20}; do
      herdr status --json 2>/dev/null | jq -e '.server.running == true' >/dev/null 2>&1 && break
      sleep 0.25
    done
  fi
  local pane
  pane=$(herdr tab create --label "$label" --cwd "$PWD" --focus 2>/dev/null | jq -r '.result.root_pane.pane_id // empty' 2>/dev/null)
  if [[ -z "$pane" ]]; then
    command "$@"
    return
  fi
  herdr pane run "$pane" "$@"
  exec herdr
}
alias yt='yt-x'
opencode() { open-in-herdr opencode opencode "$@" }
wp-tui() { open-in-herdr wp-tui wp-tui "$@" }
alias ytd='yt-dlp  -f "bestvideo[height<=1080]+bestaudio/best[height<=1080]" --audio-quality 0'
alias ytdm='yt-dlp -f "bestaudio[ext=m4a]","bestaudio[ext=webm]" -x '
alias v='nvim'
alias fzf='fzf --preview "bat --color=always {}"'


# --- ripgrep replaces grep (same engine, grep-like vs rich output) ---
alias rg='rg --pretty --smart-case'
alias grep='rg --smart-case --no-heading --color=auto'

command -v colordiff >/dev/null && alias diff='colordiff'

# --- colors for man / less / everything (native, no grc, no systemd) ---
export CLICOLOR=1
export GCC_COLORS='error=01;31:warning=01;35:note=01;36:caret=01;32:locus=01:quote=01'
# less with colors (less >= 581 supports --use-color)
export LESS='-R -M -i -j10 --use-color -Dd+r -Du+b -DS+ky -DP+kg -DE+ky -DW+ky'
export MANPAGER='less -R --use-color -Dd+r -Du+b'
export MANROFFOPT='-c'
# keep man + bat in sync (bat config uses base16, follows terminal)
export BAT_THEME='base16'
alias dmesg='dmesg --color=always'

# --- fd (better find) ---
command -v fdfind >/dev/null && alias fd='fdfind'

#eval
if (( $+commands[zoxide] )); then
  eval "$(zoxide init --cmd cd zsh)"
fi
if (( $+commands[tv] )); then
  eval "$(tv init zsh)"
fi
#variables
unsetopt BEEP
[[ -r ~/.zsh/zsh-autosuggestions/zsh-autosuggestions.zsh ]] && \
  source ~/.zsh/zsh-autosuggestions/zsh-autosuggestions.zsh
[[ -r ~/github/somewhere/fzf-tab.plugin.zsh ]] && \
  source ~/github/somewhere/fzf-tab.plugin.zsh
[[ -r $HOME/.local/bin/env ]] && . "$HOME/.local/bin/env"
## [Completion]
## Completion scripts setup. Remove the following line to uninstall
## [/Completion]
# Start tmux automatically if it's not already running
# # Only run in interactive shells
 #if [[ $- == *i* ]]; then
     #if command -v tmux &> /dev/null && [ -z "$TMUX" ]; then
         #tmux attach-session -t default || tmux new-session -s default
   #fi
#fi
###############

#### ------------------------------


#yazi
function y() {
	local tmp="$(mktemp -t "yazi-cwd.XXXXXX")" cwd
	yazi "$@" --cwd-file="$tmp"
	if cwd="$(command cat -- "$tmp")" && [ -n "$cwd" ] && [ "$cwd" != "$PWD" ]; then
		builtin cd -- "$cwd"
	fi
	rm -f -- "$tmp"
}

# nvm (lazy-loaded only if installed; ~/.nvm missing right now so this is a no-op)
export NVM_DIR="$HOME/.nvm"
if [[ -s "$NVM_DIR/nvm.sh" ]]; then
  nvm() { unset -f nvm node npm npx 2>/dev/null; source "$NVM_DIR/nvm.sh"; nvm "$@" }
  node() { unset -f nvm node npm npx 2>/dev/null; source "$NVM_DIR/nvm.sh"; node "$@" }
  npm() { unset -f nvm node npm npx 2>/dev/null; source "$NVM_DIR/nvm.sh"; npm "$@" }
  npx() { unset -f nvm node npm npx 2>/dev/null; source "$NVM_DIR/nvm.sh"; npx "$@" }
fi
export PNPM_HOME="$HOME/.local/share/pnpm"
path=("$PNPM_HOME/bin" "$PNPM_HOME" "${path[@]}")

# opencode
export PATH=/home/karasu/.opencode/bin:$PATH

# Load the prompt layout and icons before initializing the theme.
if (( _zshrc_terminal )) && [[ -r "$HOME/github/powerlevel10k/powerlevel10k.zsh-theme" ]]; then
  [[ ! -r ~/.p10k.zsh ]] || source ~/.p10k.zsh
  source "$HOME/github/powerlevel10k/powerlevel10k.zsh-theme"
else
  PROMPT='%F{cyan}%~%f %(?.%F{magenta}.%F{red})❯%f '
fi

[[ ! -r "$HOME/.atuin/bin/env" ]] || source "$HOME/.atuin/bin/env"
if (( $+commands[atuin] )); then
  eval "$(atuin init zsh)"
fi

# restore normal up-arrow history (skip atuin's up-arrow takeover)
bindkey '^[[A' up-line-or-beginning-search
bindkey '^[OA' up-line-or-beginning-search

# kill ctrl+down / ctrl+pagedown completely (no-op widget)
__nop() { : }
zle -N __nop
bindkey '^[[1;5B' __nop    # ctrl+down
bindkey '\eO5B'   __nop    # ctrl+down (application cursor mode)
bindkey '^[[6;5~' __nop    # ctrl+pagedown
bindkey '\e[6^'   __nop    # ctrl+pagedown (rxvt)

# convert a single video to best-quality a www live wallpaper
alias mp4towall='~/.local/bin/mp4towall'

# Let the terminal animate the cursor while ZLE is editing a command.
if (( _zshrc_terminal )) && [[ ${ZSH_CURSOR_ANIMATION:-1} != 0 ]]; then
  case $TERM in
    xterm*|foot*|screen*|tmux*|kitty*|alacritty*|wezterm*|rxvt*)
      autoload -Uz add-zle-hook-widget
      _zshrc_edit_cursor() {
        case $KEYMAP in
          vicmd|visual) printf '\e[1 q' ;;
          *)            printf '\e[5 q' ;;
        esac
      }
      _zshrc_reset_cursor() { printf '\e[0 q' }
      add-zle-hook-widget line-init _zshrc_edit_cursor
      add-zle-hook-widget keymap-select _zshrc_edit_cursor
      add-zle-hook-widget line-finish _zshrc_reset_cursor
      ;;
  esac
fi
unset _zshrc_terminal

if [[ -r ~/github/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh ]]; then
  source ~/github/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh
fi


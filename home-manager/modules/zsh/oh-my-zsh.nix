# What the shell keeps from oh-my-zsh without loading the framework: its git
# and tmux plugins, sourced from nixpkgs' copy so their aliases follow upstream,
# and the lib defaults that change everyday behaviour. Goes where oh-my-zsh
# was loaded: after compinit (the plugins call compdef), before fzf-tab and
# zsh-vi-mode (which keeps the viins/vicmd keys it doesn't bind itself).
{
  pkgs,
  isDarwin,
}: let
  omz = "${pkgs.oh-my-zsh}/share/oh-my-zsh";
  # As lib/theme-and-appearance.zsh: dircolors' database where it is on PATH
  # (NixOS), its fallback elsewhere. lsd and the completion menu read it.
  lsColors =
    if isDarwin
    then pkgs.writeText "ls-colors.zsh" "export LS_COLORS='di=1;36:ln=35:so=32:pi=33:ex=31:bd=34;46:cd=34;43:su=30;41:sg=30;46:tw=30;42:ow=30;43'"
    else pkgs.runCommand "ls-colors.zsh" {} "${pkgs.coreutils}/bin/dircolors -b > $out";
in
  # bash
  ''
    # Completion: menu, case-insensitive and partial-word matching
    zmodload -i zsh/complist
    WORDCHARS=""
    setopt complete_in_word always_to_end no_flow_control
    zstyle ':completion:*:*:*:*:*' menu select
    bindkey -M menuselect '^o' accept-and-infer-next-history
    zstyle ':completion:*' matcher-list 'm:{[:lower:][:upper:]}={[:upper:][:lower:]}' 'r:|=*' 'l:|=* r:|=*'
    zstyle ':completion:*' special-dirs true
    zstyle ':completion:*:cd:*' tag-order local-directories directory-stack path-directories
    zstyle ':completion:*:*:*:*:processes' command "ps -u $USERNAME -o pid,user,comm -w -w"
    zstyle ':completion:*:*:kill:*:processes' list-colors '=(#b) #([0-9]#) ([0-9a-z-]#)*=01;34=0=01'
    zstyle ':completion:*' use-cache yes
    zstyle ':completion:*' cache-path "''${XDG_CACHE_HOME:-$HOME/.cache}/zsh"
    [[ -n $LS_COLORS ]] || source ${lsColors}
    zstyle ':completion:*' list-colors "''${(s.:.)LS_COLORS}"

    # Keys: arrows search history by the typed prefix, Shift+Tab goes back in
    # the menu, Ctrl+arrows/Delete move and delete by word
    autoload -Uz up-line-or-beginning-search down-line-or-beginning-search
    zle -N up-line-or-beginning-search
    zle -N down-line-or-beginning-search
    for keymap in viins vicmd; do
      bindkey -M $keymap '^[[A' up-line-or-beginning-search
      bindkey -M $keymap '^[OA' up-line-or-beginning-search
      bindkey -M $keymap '^[[B' down-line-or-beginning-search
      bindkey -M $keymap '^[OB' down-line-or-beginning-search
      bindkey -M $keymap '^[[5~' up-line-or-history
      bindkey -M $keymap '^[[6~' down-line-or-history
      bindkey -M $keymap '^[OH' beginning-of-line
      bindkey -M $keymap '^[OF' end-of-line
      bindkey -M $keymap '^[[1;5C' forward-word
      bindkey -M $keymap '^[[1;5D' backward-word
      bindkey -M $keymap '^[[3;5~' kill-word
      bindkey -M $keymap '^[[Z' reverse-menu-complete
    done
    unset keymap
    bindkey -M vicmd '^?' backward-delete-char
    bindkey -M vicmd '^[[3~' delete-char

    # Directories, as lib/directories.zsh: `..` alone goes up (auto_cd), and
    # the global dot aliases expand anywhere, so `...` or `cd ....` work too
    setopt auto_cd
    alias -g ...='../..'
    alias -g ....='../../..'
    alias -g .....='../../../..'
    alias -g ......='../../../../..'

    # History: size, sharing and dedup come from programs.zsh.history
    setopt hist_verify
    history() { builtin fc -l "''${@:-1}"; }

    # Misc: comments on the command line, URLs quoted as typed or pasted,
    # coloured grep, less showing colours
    setopt interactive_comments
    autoload -Uz bracketed-paste-magic url-quote-magic
    zle -N bracketed-paste bracketed-paste-magic
    zle -N self-insert url-quote-magic
    export LESS="''${LESS:--R}"
    alias grep='grep --color=auto --exclude-dir={.bzr,CVS,.git,.hg,.svn,.idea,.tox,.venv,venv}'
    alias egrep='grep -E'
    alias fgrep='grep -F'

    # git plugin. lib/git.zsh has git_current_branch, lib/clipboard.zsh the
    # clipcopy behind gbcopy; the synchronous git prompt functions add no hook
    zstyle ':omz:alpha:lib:git' async-prompt no
    () {
      source ${omz}/lib/git.zsh
      source ${omz}/lib/clipboard.zsh
      source ${omz}/plugins/git/git.plugin.zsh
    }

    # tmux plugin: aliases, and attach to or start tmux except over SSH
    if [[ -n $SSH_CONNECTION || -n $SSH_CLIENT || -n $SSH_TTY ]]; then
      ZSH_TMUX_AUTOSTART=false
    else
      ZSH_TMUX_AUTOSTART=true
    fi
    source ${omz}/plugins/tmux/tmux.plugin.zsh
  ''

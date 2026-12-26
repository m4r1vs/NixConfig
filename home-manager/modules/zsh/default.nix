{
  host,
  lib,
  config,
  pkgs,
  ...
}:
with lib; let
  cfg = config.programs.configured.zsh;
  inherit (host) isDarwin;
  hasHeyComputer = config.programs.configured.hey-computer.enable or false;
  heyComputer =
    if hasHeyComputer
    then lib.getExe config.programs.hey-computer.package
    else null;
in {
  options.programs.configured.zsh = {
    enable = mkEnableOption "Z-Shell";
  };
  config = mkIf cfg.enable {
    # Not only for interactive zsh, so GUI apps and user services see them too
    home.sessionVariables = {
      LANG =
        if isDarwin
        then "en_US.UTF-8"
        else "en_DK.UTF-8";
      LANGUAGE =
        if isDarwin
        then "en_US.UTF-8"
        else "en_DK.UTF-8";
      LC_MONETARY = "de_DE.UTF-8";
      NIXPKGS_ALLOW_UNFREE = "1";
    };
    programs.zsh = {
      enable = true;
      package = pkgs.zsh;
      enableCompletion = true;
      # Own dump file: /etc/zshrc runs compinit first with a shorter fpath, and
      # sharing ~/.zcompdump with it would rebuild the dump on every start.
      # oh-my-zsh's completions cache stays on fpath: dev shells installed
      # completions (_dev) there.
      completionInit = ''
        fpath=(''${XDG_CACHE_HOME:-$HOME/.cache}/oh-my-zsh/completions $fpath)
        [[ -d ''${XDG_CACHE_HOME:-$HOME/.cache}/zsh ]] || mkdir -p ''${XDG_CACHE_HOME:-$HOME/.cache}/zsh
        autoload -U compinit && compinit -d "''${XDG_CACHE_HOME:-$HOME/.cache}/zsh/zcompdump-$ZSH_VERSION"
      '';
      autosuggestion.enable = true;
      syntaxHighlighting.enable = true;
      history = {
        append = true;
        size = 50000;
      };
      shellAliases = {
        cclaude = mkIf config.programs.configured.claude-code.enable "CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=1 claude";
        hud = mkIf config.programs.configured.hunk.enable "hunk diff --watch";
        la = "${lib.getExe pkgs.lsd} -la";
        lg = mkIf config.programs.configured.lazygit.enable "${lib.getExe pkgs.lazygit}";
        ls = "${lib.getExe pkgs.lsd}";
        lsg = mkIf host.isDev "ls-git";
        present = mkIf host.isGraphical "${lib.getExe pkgs.zathura} --mode=presentation";
        stty = mkIf isDarwin "/bin/stty"; # Fix for prompt error on macos
        tree = "${lib.getExe pkgs.lsd} --tree";
        vi = "nvim";
        vim = "nvim";
      };
      initContent = mkMerge [
        # Static `brew shellenv` output (saves a fork per shell); runs before
        # compinit so Homebrew completions are picked up too
        (mkIf isDarwin (mkOrder 550 ''
          export HOMEBREW_PREFIX=/opt/homebrew HOMEBREW_CELLAR=/opt/homebrew/Cellar HOMEBREW_REPOSITORY=/opt/homebrew
          path=(/opt/homebrew/bin /opt/homebrew/sbin $path)
          fpath=(/opt/homebrew/share/zsh/site-functions $fpath)
          export INFOPATH="/opt/homebrew/share/info:''${INFOPATH:-}"
        ''))
        (mkOrder 800 (import ./oh-my-zsh.nix {inherit pkgs isDarwin;}))
        (import ./init.nix {inherit lib pkgs host hasHeyComputer heyComputer;})
      ];
      plugins = [
        {
          name = "fzf-tab";
          src = "${pkgs.zsh-fzf-tab}/share/fzf-tab";
        }
        {
          name = "zsh-vi-mode";
          src = "${pkgs.zsh-vi-mode}/share/zsh-vi-mode";
        }
      ];
    };
  };
}

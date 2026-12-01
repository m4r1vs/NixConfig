{
  pkgs,
  scripts,
  host,
  lib,
  config,
  systemArgs,
  ...
}: let
  hasHeyComputer =
    (!host.isDarwin)
    && (config.home-manager.users.${systemArgs.username}.programs.configured.hey-computer.enable or false);
in {
  rofi-launch =
    pkgs.writeShellScript "rofi-launch"
    # bash
    ''
      export PATH="${pkgs.rofi}/bin:/usr/bin:$PATH"
      case "$1" in
        ssh)
          ${pkgs.rofi}/bin/rofi -show ssh -theme-str "entry{placeholder:\"SSH into a Remote...\";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 42;}window{padding: 38% 42%;}"
          ;;
        search)
          ${pkgs.rofi}/bin/rofi -theme-str "entry {placeholder: \"Launch a Program...\";padding: 10 10 0 4;}" -combi-modi search:${scripts.rofi-search},drun -show combi -drun-display-format "{name} [<span weight='regular' size='small'> {generic}</span>]"
          ;;
        emoji)
          ${
        if host.isDarwin
        then ''${pkgs.rofimoji}/bin/rofimoji --selector-args="-theme-str \"listview{dynamic:true;columns:12;layout:vertical;flow:horizontal;reverse:false;lines:8;}element-text{enabled:false;}element-icon{size:50px;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 24;}\"" --use-icons --clipboarder pbcopy --skin-tone neutral --selector rofi --max-recent 0 --action copy''
        else ''${pkgs.rofimoji}/bin/rofimoji --selector-args="-theme-str \"listview{dynamic:true;columns:12;layout:vertical;flow:horizontal;reverse:false;lines:8;}element-text{enabled:false;}element-icon{size:50px;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 24;}\"" --use-icons --typer wtype --clipboarder wl-copy --skin-tone neutral --selector rofi --max-recent 0 --action clipboard''
      }
          ;;
        calc)
          ${pkgs.rofi}/bin/rofi -modi calculator:${scripts.rofi-calculator} -show calculator -theme-str "entry {placeholder:\"Ask a Question...\";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 42;}"
          ;;
        wallpaper)
          ${scripts.rofi-wallpaper}
          ;;
        power)
          ${pkgs.rofi}/bin/rofi -show power-menu -modi power-menu:${scripts.rofi-power-menu} -theme-str "entry {placeholder:\"Power Menu...\";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 42;}window{padding: 38% 44%;}"
          ;;
        ${lib.optionalString (!host.isDarwin) ''
        bluetooth)
          ${scripts.rofi-bluetooth}
          ;;
        buds)
          ${scripts.rofi-galaxy-buds}
          ;;
        cliphist)
          ${scripts.rofi-cliphist}
          ;;
        powermode)
          ${scripts.rofi-powermode}
          ;;
        nightlight)
          ${scripts.rofi-nightlight}
          ;;
        lights)
          ${pkgs.rofi}/bin/rofi -modi lights:${scripts.rofi-lights} -show lights -theme-str "entry {placeholder:\"Select a room...\";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 50;}window{padding: 32% 36%;}"
          ;;
        wifi)
          ${scripts.rofi-wifi}
          ;;
      ''}
        ${lib.optionalString hasHeyComputer ''
        ask)
          HEY_COMPUTER_REPLY_TO="''${2:-''${HEY_COMPUTER_REPLY_TO:-}}" ${pkgs.rofi}/bin/rofi -modi ask:${scripts.rofi-ask} -show ask -theme-str "entry {placeholder:\"Ask Computer...\";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 42;}"
          ;;
        history | tasks)
          ${pkgs.rofi}/bin/rofi -i -kb-custom-1 "Alt+r" -kb-custom-2 "Alt+c" -kb-custom-3 "Alt+x" -kb-custom-4 "Alt+m" -modi history:${scripts.rofi-hey-computer-history} -show history -theme-str "entry {placeholder:\"Ask Computer History...\";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 42;}window{padding: 24% 22%;}"
          ;;
        schedules)
          ${pkgs.rofi}/bin/rofi -i -kb-custom-1 "Alt+r" -kb-custom-2 "Alt+p" -kb-custom-3 "Alt+x" -kb-custom-4 "Alt+m" -modi schedules:${scripts.rofi-hey-computer-schedules} -show schedules -theme-str "entry {placeholder:\"Scheduled Actions...\";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 42;}window{padding: 24% 22%;}"
          ;;
      ''}
        obsidian)
          ${pkgs.rofi}/bin/rofi -modi obsidian:${scripts.rofi-obsidian} -show obsidian -theme-str "entry {placeholder:\"Open Obsidian Note...\";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 42;}"
          ;;
        gitlab)
          ${pkgs.rofi}/bin/rofi -modi gitlab:${scripts.rofi-gitlab-search} -show gitlab -theme-str "entry {placeholder:\"Search GitLab MRs...\";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 42;}"
          ;;
        ocr)
          ${scripts.ocr-screenshot}
          ;;
        translate)
          ${scripts.rofi-translate}
          ;;
        *)
          echo "Usage: $0 {ssh|search|emoji|calc|wallpaper|power|bluetooth|buds|cliphist|powermode|nightlight|lights|obsidian|gitlab|ocr|wifi|translate|ask|history|tasks|schedules}"
          exit 1
          ;;
      esac
    '';
}

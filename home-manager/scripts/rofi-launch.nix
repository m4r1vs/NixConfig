{
  pkgs,
  scripts,
  helpers,
  host,
  lib,
  config,
  systemArgs,
  ...
}: let
  hcCopy = helpers.heyComputerCopy;
  hmCfg = config.home-manager.users.${systemArgs.username};
  hasHeyComputer = hmCfg.programs.configured.hey-computer.enable or false;
  hasRemarkable =
    hmCfg.programs.configured.remarkable.enable or false;
  hasBrowserIntegration =
    hmCfg.programs.configured.browser-integration.enable or false;
  # Join with newlines: rofi's .rasi lexer matches double-quoted strings greedily
  # on a single line, so two quoted strings on one line swallow everything between them.
  emojiThemeStr = lib.concatStringsSep "\n" [
    ''window { fullscreen: true; padding: 0px; orientation: vertical; children: [ dummy-top, center-row, dummy-bottom ]; }''
    ''dummy-top, dummy-bottom, dummy-left, dummy-right { expand: true; background-color: transparent; }''
    ''center-row { orientation: horizontal; expand: false; background-color: transparent; children: [ dummy-left, mainbox, dummy-right ]; }''
    ''mainbox { expand: false; width: 680px; padding: 0px; children: [ inputbar, listview ]; }''
    ''inputbar { padding: 10px 14px; margin: 0px; children: [ entry ]; }''
    ''entry { padding: 0px; margin: 0px; }''
    ''icon-current-entry { enabled: false; }''
    ''listview { dynamic: false; columns: 10; lines: 7; layout: vertical; flow: horizontal; reverse: false; fixed-columns: true; fixed-lines: true; spacing: 4px; padding: 8px 10px 10px 10px; border: 0px; }''
    ''element { orientation: vertical; padding: 6px; margin: 0px; }''
    ''element-icon { enabled: false; }''
    ''element-text { enabled: true; font: "Apple Color Emoji 26"; horizontal-align: 0.5; vertical-align: 0.5; padding: 0px; margin: 0px; }''
  ];
  # How a menu looks
  look = theme: " -theme-str ${lib.escapeShellArg theme}";
in
  # Only macOS, whose rofi is DarwinShims. On Linux scripts.menu opens every menu
  lib.optionalAttrs host.isDarwin {
    rofi-launch = helpers.mkScript {
      name = "rofi-launch";
      text =
        # bash
        ''
          export PATH="${pkgs.rofi}/bin:/usr/bin:$PATH"
          case "''${1:-}" in
            ssh)
              exec ${scripts.rofi-ssh}
              ;;
            search)
              ${pkgs.rofi}/bin/rofi -theme-str "entry {placeholder: \"Launch a Program...\";padding: 10 10 0 4;}" -combi-modi drun -show combi -drun-display-format "{name} [<span weight='regular' size='small'> {generic}</span>]"
              ;;
            emoji)
              # Not --action clipboard, which puts the old text back before it is pasted
              emoji_args=${lib.escapeShellArg "-theme-str '${emojiThemeStr}'"}
              picked=$(${pkgs.rofimoji}/bin/rofimoji \
                --selector-args="$emoji_args" \
                --hidden-descriptions \
                --action print \
                --prompt "" \
                --skin-tone neutral \
                --selector rofi \
                --max-recent 0 || true)
              if [ -n "$picked" ]; then
                printf '%s' "$picked" | ${helpers.clipboard.copy} >/dev/null 2>&1
                ${scripts.paste-string} || true
              fi
              ;;
            calc)
              ${pkgs.rofi}/bin/rofi -modi calculator:${scripts.rofi-calculator} -show calculator${look "entry {placeholder:\"Ask a Question...\";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 42;}"}
              ;;
            wallpaper)
              ${scripts.rofi-wallpaper}
              ;;
            power)
              ${pkgs.rofi}/bin/rofi -show power-menu -modi power-menu:${scripts.rofi-power-menu}${look "entry {placeholder:\"Power Menu...\";}inputbar{padding: 0 0 0 42;}mainbox{padding: 38% 44%;}"}
              ;;
            cliphist)
              ${pkgs.rofi}/bin/rofi -show cliphist -i -theme-str "entry {placeholder:\"Search your Clipboard...\";}"
              ;;
            lights)
              ${pkgs.rofi}/bin/rofi -modi lights:${scripts.rofi-lights} -show lights${look "entry {placeholder:\"Select a room...\";}inputbar{padding: 0 0 0 50;}mainbox{padding: 32% 36%;}"}
              ;;
            menubar)
              ${pkgs.rofi}/bin/rofi -show menubar -i -theme-str "entry {placeholder:\"Search Menu Bar...\";}"
              ;;
            ${lib.optionalString hasRemarkable ''
            remarkable)
              ${scripts.rofi-remarkable}
              ;;
          ''}
            ${lib.optionalString hasHeyComputer ''
            history | tasks)
              ${pkgs.rofi}/bin/rofi -i -kb-custom-1 "Alt+r" -kb-custom-2 "Alt+c" -kb-custom-3 "Alt+x" -kb-custom-4 "Alt+m" -kb-custom-5 "Alt+i" -modi history:${scripts.rofi-hey-computer-history} -show history${look "entry {placeholder:\"${hcCopy.searchConversationsPlaceholder}\";}inputbar{padding: 0 0 0 42;}mainbox{padding: 24% 22%;}"}
              ;;
            schedules)
              exec ${helpers.heyComputerViewer} --schedules
              ;;
            projects)
              exec ${helpers.heyComputerViewer} --projects
              ;;
          ''}
            ${lib.optionalString hasBrowserIntegration ''
            pins | pinned-tabs)
              exec ${scripts.rofi-pinned-tabs}
              ;;
          ''}
            obsidian)
              ${pkgs.rofi}/bin/rofi -modi obsidian:${scripts.rofi-obsidian} -show obsidian${look "entry {placeholder:\"Open Obsidian Note...\";}element-icon{enabled:false;}icon-current-entry{enabled:false;}inputbar{padding: 0 0 0 42;}"}
              ;;
            gitlab)
              ${pkgs.rofi}/bin/rofi -modi gitlab:${scripts.rofi-gitlab-search} -show gitlab${look "entry {placeholder:\"Search GitLab MRs...\";}inputbar{padding: 0 0 0 42;}"}
              ;;
            ocr)
              ${scripts.ocr-screenshot}
              ;;
            translate)
              ${scripts.rofi-translate}
              ;;
            *)
              echo "Usage: $0 {ssh|search|emoji|calc|wallpaper|power|bluetooth|buds|cliphist|powermode|nightlight|lights|pins|pinned-tabs|obsidian|gitlab|ocr|wifi|airdrop|remarkable|translate|history|tasks|schedules|projects|coding-history|coding}"
              exit 1
              ;;
          esac
        '';
    };
  }

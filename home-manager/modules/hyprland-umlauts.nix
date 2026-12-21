# The umlautBinds level of the Hyprland module as XKB options (umlauts:keys,
# umlauts:fn_switch), which hyprland.nix adds to kb_options.
# The characters live in the keymap itself instead of being typed by a tool:
# wtype's virtual keyboard swaps the keymap for every key and Hyprland merges
# the modifiers held on the real keyboard into its keys, so apps saw CTRL+ö.
# libxkbcommon reads ~/.config/xkb before the system files; the rules file
# adds the options on top of the system rules.
{
  lib,
  config,
  ...
}: let
  cfg = config.programs.configured.hyprland;
in {
  config = lib.mkIf (cfg.enable && cfg.umlautBinds) {
    xdg.configFile = {
      "xkb/rules/evdev".text = ''
        ! include %S/evdev

        ! option = types
          umlauts:keys = +umlauts(keys)

        ! option = symbols
          umlauts:keys = +umlauts(keys)
          umlauts:fn_switch = +umlauts(fn_switch)
      '';
      # Arrows keep Shift for selecting (Shift+AltGr+h is Shift+Left)
      "xkb/types/umlauts".text = ''
        partial xkb_types "keys" {
            virtual_modifiers LevelThree;
            type "UMLAUTS_ARROW" {
                modifiers = Shift + Lock + LevelThree;
                map[None] = Level1;
                map[Shift] = Level2;
                map[Lock] = Level2;
                map[LevelThree] = Level3;
                map[Shift+LevelThree] = Level3;
                map[Lock+LevelThree] = Level3;
                map[Shift+Lock+LevelThree] = Level3;
                preserve[Shift+LevelThree] = Shift;
                preserve[Shift+Lock+LevelThree] = Shift;
                level_name[Level1] = "Base";
                level_name[Level2] = "Shift";
                level_name[Level3] = "Arrow";
            };
        };
      '';
      "xkb/symbols/umlauts".text = ''
        partial alphanumeric_keys
        xkb_symbols "keys" {
            key <AC10> { type[Group1] = "FOUR_LEVEL", [ semicolon,   colon,      odiaeresis, Odiaeresis ] };
            key <AC11> { type[Group1] = "FOUR_LEVEL", [ apostrophe,  quotedbl,   adiaeresis, Adiaeresis ] };
            key <AD11> { type[Group1] = "FOUR_LEVEL", [ bracketleft, braceleft,  udiaeresis, Udiaeresis ] };
            key <AE11> { type[Group1] = "FOUR_LEVEL", [ minus,       underscore, ssharp,     U1E9E      ] };
            key <AE05> { type[Group1] = "FOUR_LEVEL", [ 5, percent, EuroSign, EuroSign ] };
            key <AC03> { type[Group1] = "FOUR_LEVEL_SEMIALPHABETIC", [ d, D, emdash, emdash ] };
            key <AC04> { type[Group1] = "FOUR_LEVEL_SEMIALPHABETIC", [ f, F, grave,  grave  ] };
            key <AC06> { type[Group1] = "UMLAUTS_ARROW", [ h, H, Left  ] };
            key <AC07> { type[Group1] = "UMLAUTS_ARROW", [ j, J, Down  ] };
            key <AC08> { type[Group1] = "UMLAUTS_ARROW", [ k, K, Up    ] };
            key <AC09> { type[Group1] = "UMLAUTS_ARROW", [ l, L, Right ] };
        };

        // Fn as a second AltGr, on laptops that report it (evdev KEY_FN)
        partial modifier_keys
        xkb_symbols "fn_switch" {
            key <I472> { type[Group1] = "ONE_LEVEL", [ ISO_Level3_Shift ] };
            modifier_map Mod5 { <I472> };
        };
      '';
    };
  };
}

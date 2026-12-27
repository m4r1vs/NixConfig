{
  helpers,
  lib,
  pkgs,
  systemArgs,
  ...
}: let
  dark = systemArgs.theme.backgroundColor;
  light = systemArgs.theme.backgroundColorLight;

  # PERCENT of the way from one color to the other, #rrggbb
  mix = from: to: percent:
    "#"
    + lib.concatMapStrings (start: let
      channel = color: lib.fromHexString (lib.substring start 2 color);
    in
      lib.toLower (lib.fixedWidthString 2 "0" (lib.toHexString ((channel from * (100 - percent) + channel to * percent) / 100))))
    [1 3 5];

  /*
  The neutral roles are not from the wallpaper but our own background, as in
  Waybar, swaync and hyprlock. The other steps lie between it and the one of the
  other mode.
  */
  neutral = background: foreground: let
    step = mix background foreground;
  in rec {
    inherit background;
    surface = background;
    surface-dim = background;
    surface-container-lowest = background;
    surface-container-low = step 4;
    surface-container = step 6;
    surface-container-high = step 10;
    surface-container-highest = step 15;
    surface-bright = step 20;
    surface-variant = step 20;
    outline-variant = step 25;
    outline = step 55;
    on-surface-variant = step 78;
    on-surface = step 94;
    on-background = on-surface;
    inverse-surface = on-surface;
    inverse-on-surface = background;
  };
  neutrals =
    lib.concatStrings
    (lib.mapAttrsToList (mode: lib.concatMapAttrsStringSep "" (role: color: "${mode} ${role} ${color}\n")) {
      dark = neutral dark light;
      light = neutral light dark;
    });
in {
  /*
  Writes the Material 3 colors and shapes for dark and light mode, from the two
  colors of the wallpaper in ~/.theme/palette.json and the background of our
  theme: those of the rofi views (rofi/views.nix) to ~/.theme/rofi/m3, where
  `current` links to the active mode, those of the bar (modules/waybar/style.nix)
  to ~/.theme/waybar, those of the notifications (modules/swaync/style.nix) to
  ~/.theme/swaync, and those of the lock screen (modules/hyprlock) to
  ~/.theme/hyprlock (with `current` linking to the active mode and 3x PNGs
  rasterized via resvg).
  */
  material-theme = helpers.mkScript {
    name = "material-theme";
    runtimeInputs = with pkgs; [coreutils gnused jq matugen resvg];
    text = ''
      theme_dir="$HOME/.theme"

      seed() {
        jq -er --arg key "$1" '.[$key] | select(test("^#[0-9a-fA-F]{6}$"))' "$HOME/.theme/palette.json"
      }
      primary=$(seed primary_hex)
      secondary=$(seed secondary_hex)

      # Material gives every seed the same saturation, so gray would turn blue
      scheme() {
        local r=$((16#''${1:1:2})) g=$((16#''${1:3:2})) b=$((16#''${1:5:2})) max min
        max=$((r > g ? r : g)) min=$((r < g ? r : g))
        max=$((max > b ? max : b)) min=$((min < b ? min : b))
        if [ $((max - min)) -lt 12 ]; then
          printf 'scheme-monochrome'
        else
          printf 'scheme-tonal-spot'
        fi
      }
      roles() {
        local type
        type=$(scheme "$1")
        # The fixed accent of a gray seed is almost black, that of secondary is not
        matugen color hex "$1" --type "$type" --json hex --dry-run --quiet | jq --arg type "$type" '
          if $type == "scheme-monochrome" then .colors.primary_fixed_dim = .colors.secondary_fixed_dim else . end'
      }

      # Lines of `mode role color`, with - for _, which rofi does not allow in names.
      # The second color takes the place of tertiary. A role that comes twice has
      # the last color
      colors=$(jq -rn --argjson one "$(roles "$primary")" --argjson two "$(roles "$secondary")" '
        ("dark", "light") as $mode
        | ($one.colors | to_entries[] | select(.key | test("tertiary") | not)
            | "\($mode) \(.key | gsub("_"; "-")) \(.value[$mode].color)"),
          ("primary", "on_primary", "primary_container", "on_primary_container", "primary_fixed_dim"
            | "\($mode) \(sub("primary"; "tertiary") | gsub("_"; "-")) \($two.colors[.][$mode].color)")')
      declare -A palette
      while read -r mode role color; do
        palette[$mode $role]=$color
      done < <(printf '%s\n${neutrals}' "$colors")

      # write_theme DIRECTORY SHAPES FILE: moves FILE, with the colors from stdin,
      # and the shapes in the colors of $mode to DIRECTORY
      write_theme() {
        local new shape
        mkdir -p "$1"
        new=$(mktemp -d "$1/.new.XXXXXX")
        cat >"$new/$3"
        for shape in "$2"/*.svg; do
          sed "''${fill[@]}" "$shape" >"$new/$(basename "$shape")"
        done
        mv -f "$new"/* "$1/"
        rmdir "$new"
      }

      # write_hyprlock_theme DIRECTORY SHAPES: writes colors.conf, palette.json,
      # and 3x PNGs rasterized from SHAPES via resvg
      write_hyprlock_theme() {
        local new shape name svg_tmp
        mkdir -p "$1"
        new=$(mktemp -d "$1/.new.XXXXXX")
        printf '%s' "$hyprlock_conf" >"$new/colors.conf"
        printf '%s\n' "$hyprlock_json" >"$new/palette.json"
        for shape in "$2"/*.svg; do
          name=$(basename "$shape" .svg)
          svg_tmp="$new/$name.svg"
          sed "''${fill[@]}" "$shape" >"$svg_tmp"
          resvg --zoom 3 "$svg_tmp" "$new/$name.png" >/dev/null 2>&1
          rm -f "$svg_tmp"
        done
        mv -f "$new"/* "$1/"
        rmdir "$new"
      }

      for mode in dark light; do
        fill=() rasi="" css="" hyprlock_conf="" hyprlock_pairs=()
        for key in "''${!palette[@]}"; do
          [ "''${key% *}" = "$mode" ] || continue
          role=''${key#* } color=''${palette[$key]}
          hex=''${color#\#}
          u_role=''${role//-/_}
          fill+=(-e "s/@$role@/$color/g")
          rasi+="  $role: $color;"$'\n'
          css+="@define-color $role $color;"$'\n'
          hyprlock_conf+="\$$u_role = rgb($hex)"$'\n'
          hyprlock_conf+="\$hex_$u_role = ##$hex"$'\n'
          hyprlock_pairs+=("$role" "$color")
        done
        if [ "$mode" = dark ]; then
          hyprlock_conf+="\$clock_color = rgb(''${palette[dark primary-fixed]#\#})"$'\n'
          hyprlock_conf+="\$clock_shadow_color = rgb(000000)"$'\n'
          hyprlock_conf+="\$clock_shadow_size = 4"$'\n'
          hyprlock_conf+="\$clock_shadow_passes = 3"$'\n'
          hyprlock_conf+="\$clock_shadow_boost = 0.58"$'\n'
        else
          hyprlock_conf+="\$clock_color = rgb(''${palette[light on-primary-container]#\#})"$'\n'
          hyprlock_conf+="\$clock_shadow_color = rgb(''${palette[light surface]#\#})"$'\n'
          hyprlock_conf+="\$clock_shadow_size = 6"$'\n'
          hyprlock_conf+="\$clock_shadow_passes = 4"$'\n'
          hyprlock_conf+="\$clock_shadow_boost = 1.35"$'\n'
        fi
        hyprlock_json=$(printf '%s\n' "''${hyprlock_pairs[@]}" | jq -Rn '
          reduce inputs as $k ({}; .[$k] = input)')
        for shape in ${helpers.rofiShapes}/*.svg; do
          name=$(basename "$shape" .svg)
          rasi+="  $name: url(\"$theme_dir/rofi/m3/$mode/$name.svg\", both);"$'\n'
        done
        printf '* {\n%s}\n' "$rasi" | write_theme "$theme_dir/rofi/m3/$mode" ${helpers.rofiShapes} colors.rasi
        printf '%s' "$css" | write_theme "$theme_dir/waybar/$mode" ${helpers.waybarShapes} colors.css
        printf '%s' "$css" | write_theme "$theme_dir/swaync/$mode" ${helpers.swayncShapes} colors.css
        write_hyprlock_theme "$theme_dir/hyprlock/$mode" ${helpers.hyprlockShapes}
      done

      mode=$(cat "$HOME/.theme/mode" 2>/dev/null || true)
      [ "$mode" = light ] || mode=dark
      ln -sfn "$mode" "$theme_dir/rofi/m3/current"
      ln -sfn "$mode" "$theme_dir/hyprlock/current"
    '';
  };
}

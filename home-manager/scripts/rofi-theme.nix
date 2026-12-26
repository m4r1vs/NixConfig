{
  helpers,
  pkgs,
  ...
}: {
  /*
  Writes the Material 3 colors and shapes of the rofi views (rofi/views.nix)
  for dark and light mode to ~/.theme/rofi/m3, from the two colors of the
  wallpaper in ~/.theme/palette.json. `current` links to the active mode.
  */
  rofi-theme = helpers.mkScript {
    name = "rofi-theme";
    runtimeInputs = with pkgs; [coreutils gnused jq matugen];
    text = ''
      theme_dir="$HOME/.theme/rofi/m3"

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
        matugen color hex "$1" --type "$(scheme "$1")" --json hex --dry-run --quiet
      }

      # Lines of `mode role color`, with - for _, which rofi does not allow in names.
      # The second color takes the place of tertiary
      colors=$(jq -rn --argjson one "$(roles "$primary")" --argjson two "$(roles "$secondary")" '
        ("dark", "light") as $mode
        | ($one.colors | to_entries[] | select(.key | test("tertiary") | not)
            | "\($mode) \(.key | gsub("_"; "-")) \(.value[$mode].color)"),
          ("primary", "on_primary", "primary_container", "on_primary_container"
            | "\($mode) \(sub("primary"; "tertiary") | gsub("_"; "-")) \($two.colors[.][$mode].color)")')

      for mode in dark light; do
        mkdir -p "$theme_dir/$mode"
        new=$(mktemp -d "$theme_dir/.$mode.XXXXXX")
        fill=()
        {
          printf '* {\n'
          while read -r of role color; do
            [ "$of" = "$mode" ] || continue
            printf '  %s: %s;\n' "$role" "$color"
            fill+=(-e "s/@$role@/$color/g")
          done <<<"$colors"
          for shape in ${helpers.rofiShapes}/*.svg; do
            name=$(basename "$shape" .svg)
            printf '  %s: url("%s", both);\n' "$name" "$theme_dir/$mode/$name.svg"
          done
          printf '}\n'
        } >"$new/colors.rasi"
        for shape in ${helpers.rofiShapes}/*.svg; do
          sed "''${fill[@]}" "$shape" >"$new/$(basename "$shape")"
        done
        mv -f "$new"/* "$theme_dir/$mode/"
        rmdir "$new"
      done

      mode=$(cat "$HOME/.theme/mode" 2>/dev/null || true)
      [ "$mode" = light ] || mode=dark
      ln -sfn "$mode" "$theme_dir/current"
    '';
  };
}

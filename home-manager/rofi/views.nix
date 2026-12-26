/*
The rofi views in the style of Material 3 Expressive. Search and results are two
surfaces that float on the desktop.

Every file in ./views holds the views of one script, as described at `defaults`,
and gets the looks in styles.nix, pkgs and lib.
A script opens one with

  ${helpers.rofiView "power"}
  rofi "''${rofi_view[@]}" …

and a script mode opens or changes to one, in place, with this before its rows:

  ${helpers.rofiLayout "power-confirm"}

Colors and shapes come from ~/.theme/rofi/m3/current, which `scripts.rofi-theme`
writes for each wallpaper: every role of Material as `@primary-container`, and
every image as `@<name>`. The images are ./shapes/*.svg and those that shapes.py
draws; `@role@` in them is replaced by the color. All sizes are logical pixels.

What to know about rofi here (ours is patched, see pkgs/rofi.nix):
- It has no shadows, and Hyprland draws none for layers, so they are images
  from shapes.py. Adding them up from nested boxes looks the same, but rofi lays
  out every box and all its parents again for each typed key.
- A double-quoted string has to be the only one on its line.
- On Wayland it does not know the size of the monitor, so `@media` with a width
  or height is random. `rofiView` chooses the number of rows instead.
- A state (selected, active, urgent) can change colors, images and corners, but
  no sizes or fonts. Rows alternate between `normal` and `alternate`, so style
  `element normal.active, element alternate.active`.
- A list with columns needs `flow: horizontal` and `fixed-columns`, which are
  set here, and a background image covers the margin of its widget as well.
*/
{
  pkgs,
  lib,
}: let
  gap = 12;
  # The largest radius
  corner = 44;

  # How far the shadows reach, in pixels
  grow = {
    search = {
      top = 20;
      side = 40;
      bottom = 60;
    };
    # None at the top, where it would fall on the search field
    results = {
      top = 0;
      side = 40;
      bottom = 60;
    };
  };
  growList = g: [g.top g.side g.bottom];

  px = lib.concatMapStringsSep " " (n: "${toString n}px");
  # Whether it is a box around something or an empty one, this is its height
  height = n: "padding: ${toString (n / 2)}px 0px;";

  shadowSpec = v: {
    opacity = 0.32;
    inherit corner;
    search = {
      size = [(v.width - 2 * v.searchMargin) v.searchHeight];
      radii = v.searchRadii;
      grow = growList grow.search;
    };
    results = {
      inherit (v) radii;
      grow = growList grow.results;
    };
  };

  /*
  The shadow of the results: corners, and edges that repeat to any size. It lies
  below the panel, as a sibling with the same width and a negative spacing.
  */
  shadowFrame = name: let
    image = piece: scale: ''background-image: url("${rofiShapes}/shadows/${name}/${piece}.svg", ${scale});'';
    column = "expand: false; width: ${toString (corner + grow.results.side)}px;";
  in ''
    frame, frame-top, frame-middle, frame-bottom { spacing: 0px; }
    frame { expand: false; orientation: vertical; children: [ frame-top, frame-middle, frame-bottom ]; }
    frame-top { expand: false; orientation: horizontal; children: [ top-left, top, top-right ]; }
    frame-middle { orientation: horizontal; children: [ left, middle, right ]; }
    frame-bottom { expand: false; orientation: horizontal; children: [ bottom-left, bottom, bottom-right ]; }
    top-left { ${column} ${height corner} ${image "top-left" "both"} }
    top-right { ${column} ${height corner} ${image "top-right" "both"} }
    left { ${column} ${image "left" "width"} }
    right { ${column} ${image "right" "width"} }
    bottom-left { ${column} ${height (corner + grow.results.bottom)} ${image "bottom-left" "both"} }
    bottom { ${image "bottom" "height"} }
    bottom-right { ${column} ${height (corner + grow.results.bottom)} ${image "bottom-right" "both"} }
  '';

  defaults = {
    # Of both surfaces. searchMargin makes the search field narrower
    width = 760;
    searchMargin = 0;
    searchHeight = 88;
    searchRadii = [44 44 44 44];
    # Role of the search field: <role>-container with <role> for its icon. "off"
    # is gray, for what is turned off or not there
    role = "primary";
    glyph = "󰍉";
    placeholder = "Search…";
    # On the right of the search field: the number of matches, or the text of
    # `-p` or the script's `prompt`
    count = true;
    status = false;

    # Name of the view that decides where the search field is, so it does not move
    # when a script mode changes from that view to this one
    place = null;

    # The results. Without a panel there is only the search field
    panel = true;
    radii = [44 44 44 44];
    padding = [12 12 12 12];
    # Height of the line for `-mesg` above the list
    message = 0;
    columns = 1;
    rows = 7;
    rowHeight = 72;
    spacing = 4;
    # Where a hint goes: on the right, or below the text
    hintBelow = false;
    # Rows as high as their text, at least rowHeight. `rows` still limits the
    # height of the list
    variable = false;

    # More theme, after everything else
    rasi = "";
  };

  view = name: v: let
    bar =
      if v.role == "off"
      then {
        surface = "surface-container-highest";
        text = "on-surface";
        icon = "outline";
        onIcon = "surface";
      }
      else {
        surface = "${v.role}-container";
        text = "on-${v.role}-container";
        icon = v.role;
        onIcon = "on-${v.role}";
      };
  in
    pkgs.writeText "rofi-${name}.rasi" ''
      @import "~/.theme/rofi/m3/current/colors.rasi"

      * {
        font: "SFProDisplay Nerd Font Semi-Bold 15";
        background-color: transparent;
        text-color: @on-surface;
      }

      /* Anchored at the top, so the search field stays when the list shrinks.
         The scripts set the offset for the monitor */
      window {
        transparency: "real";
        location: north;
        anchor: north;
        y-offset: 12%;
        width: ${toString (v.width + 2 * grow.results.side)}px;
        border: 0px;
        children: [ mainbox ];
      }

      /* The shadow of the search field continues below the results */
      mainbox {
        orientation: vertical;
        spacing: ${toString (gap - grow.search.bottom)}px;
        children: [ search${lib.optionalString v.panel ", results"} ];
      }
      search {
        expand: false;
        orientation: vertical;
        /* Not a margin of the shadow, as rofi would add that to the image */
        padding: 0px ${toString v.searchMargin}px;
        children: [ search-shadow ];
      }
      search-shadow {
        orientation: vertical;
        padding: ${px (growList grow.search)};
        background-image: url("${rofiShapes}/shadows/${name}/search.svg", both);
        children: [ inputbar ];
      }
      results {
        ${lib.optionalString (v.message == 0) "hide-empty: true;"}
        orientation: horizontal;
        spacing: -${toString (v.width + 2 * grow.results.side)}px;
        children: [ frame, surface ];
      }
      frame, surface {
        width: ${toString (v.width + 2 * grow.results.side)}px;
      }
      surface {
        expand: false;
        orientation: vertical;
        padding: ${px (growList grow.results)};
        children: [ panel ];
      }
      ${shadowFrame name}

      inputbar {
        expand: false;
        padding: 12px 36px 12px 12px;
        spacing: 20px;
        border-radius: ${px v.searchRadii};
        background-color: @${bar.surface};
        children: [ textbox-icon, entry${lib.optionalString v.status ", prompt"}${lib.optionalString v.count ", num-filtered-rows"} ];
      }

      textbox-icon {
        expand: false;
        width: 64px;
        padding: 14px 0px;
        border-radius: 32px;
        background-color: @${bar.icon};
        text-color: @${bar.onIcon};
        horizontal-align: 0.5;
        vertical-align: 0.5;
        font: "SFProDisplay Nerd Font 21";
        content: "${v.glyph}";
      }

      entry {
        vertical-align: 0.5;
        cursor-width: 0px;
        text-color: @${bar.text};
        placeholder-color: @${bar.text};
        font: "SFProDisplay Nerd Font Semi-Bold 21";
        password-mask: "•";
        placeholder: "${v.placeholder}";
      }

      num-filtered-rows, prompt {
        expand: false;
        vertical-align: 0.5;
        max-width: ${toString (v.width / 2)}px;
        text-color: @${bar.text};
        font: "SFProDisplay Nerd Font Medium 13.5";
      }

      panel {
        padding: ${px v.padding};
        border-radius: ${px v.radii};
        background-color: @surface;
        children: [ ${lib.optionalString (v.message > 0) "message, "}listview ];
      }

      message {
        expand: false;
        padding: ${toString ((v.message - 24) / 2)}px 24px;
      }
      textbox {
        text-color: @on-surface-variant;
        font: "SFProDisplay Nerd Font Medium 13";
      }

      listview {
        columns: ${toString v.columns};
        lines: ${toString v.rows};
        spacing: ${toString v.spacing}px;
        element-height: ${toString v.rowHeight}px;
        variable-height: ${lib.boolToString v.variable};
        flow: horizontal;
        dynamic: true;
        fixed-height: false;
        fixed-columns: true;
        cycle: false;
        border-radius: 32px;
      }

      scrollbar {
        handle-width: 6px;
        handle-color: @outline;
        handle-rounded-corners: true;
      }

      /* A row: glyph, text and a hint on the right, see helpers.rofiRows */
      element {
        padding: 0px 28px 0px 14px;
        spacing: 18px;
        border-radius: 8px;
        background-color: @surface-container;
        children: [ element-glyph, ${
        if v.hintBelow
        then "lines"
        else "element-text, element-hint"
      } ];
      }
      element normal.active, element alternate.active {
        background-color: @tertiary-container;
        text-color: @on-tertiary-container;
      }
      element normal.urgent, element alternate.urgent {
        background-color: @secondary-container;
        text-color: @on-secondary-container;
      }
      element selected.normal, element selected.urgent {
        border-radius: 36px;
        background-color: @primary;
        text-color: @on-primary;
      }
      element selected.active {
        border-radius: 36px;
        background-color: @tertiary;
        text-color: @on-tertiary;
      }

      element-text {
        text-color: inherit;
        vertical-align: 0.5;
        highlight: none;
      }
      element-hint {
        text-color: inherit;
        vertical-align: 0.5;
        font: "SFProDisplay Nerd Font 12";
      }
      ${
        if v.hintBelow
        then "lines { text-color: inherit; orientation: vertical; spacing: 1px; content-align: 0.5; children: [ element-text, element-hint ]; } element-text { expand: false; }"
        else "element-hint { max-width: ${toString (v.width / v.columns / 2)}px; }"
      }

      /* Centered in the row, as a circle of 52px */
      element-glyph {
        width: 52px;
        margin: ${toString ((v.rowHeight - 52) / 2)}px 0px;
        border-radius: 26px;
        horizontal-align: 0.5;
        vertical-align: 0.5;
        font: "SFProDisplay Nerd Font 20";
        background-color: @secondary-container;
        text-color: @on-secondary-container;
      }
      element-glyph normal.active, element-glyph alternate.active {
        background-color: @surface;
        text-color: @tertiary;
      }
      element-glyph normal.urgent, element-glyph alternate.urgent {
        background-color: @surface;
        text-color: @secondary;
      }
      element-glyph selected.normal, element-glyph selected.urgent {
        border-radius: 16px;
        background-color: @on-primary;
        text-color: @primary;
      }
      element-glyph selected.active {
        border-radius: 16px;
        background-color: @on-tertiary;
        text-color: @tertiary;
      }

      ${v.rasi}
    '';

  # The views of all scripts, by name
  views = let
    files = lib.filterAttrs (file: _: lib.hasSuffix ".nix" file) (builtins.readDir ./views);
    all = lib.mapAttrsToList (file: _: import (./views + "/${file}") (import ./styles.nix // {inherit pkgs lib;})) files;
  in
    lib.mapAttrs (_: v: defaults // v) (lib.foldl' lib.attrsets.unionOfDisjoint {} all);

  rofiShapes =
    pkgs.runCommand "rofi-shapes" {}
    ''
      ${pkgs.writers.writePython3 "rofi-shapes" {} (builtins.readFile ./shapes.py)} $out ${
        lib.escapeShellArg (builtins.toJSON (lib.mapAttrs (_: shadowSpec) views))
      }
      cp ${./shapes}/*.svg $out
    '';

  /*
  Bash that sets the variable rofi_fit to the part of the theme that depends on
  the monitor: as many rows as fit, up to `rows`, and the position.
  */
  fit = name: let
    v = views.${name};
    # Search field, gap and what is around the list
    fixed = v:
      v.searchHeight
      + (
        if v.panel
        then gap + lib.elemAt v.padding 0 + lib.elemAt v.padding 2 + v.message - v.spacing
        else 0
      );
    row = v: v.rowHeight + v.spacing;
    # Bash that sets VARIABLE to the number of rows of a view that fit
    lines = variable: v:
      if v.panel
      then ''
        # 100 for the shadow and some air
        ${variable}=$(((rofi_height - 100 - ${toString (fixed v)}) / ${toString (row v)}))
        ${variable}=$((${variable} > ${toString v.rows} ? ${toString v.rows} : ${variable} < 1 ? 1 : ${variable}))
      ''
      else "${variable}=0";
    place =
      if v.place == null
      then v
      else views.${v.place};
  in
    # bash
    ''
      rofi_height=$(${pkgs.hyprland}/bin/hyprctl monitors -j 2>/dev/null | ${pkgs.jq}/bin/jq -r '
        (map(select(.focused)) + .)[0]
        | (if .transform % 2 == 1 then .width else .height end) / .scale | floor' 2>/dev/null || true)
      [[ "$rofi_height" =~ ^[0-9]+$ ]] || rofi_height=1080
      ${lines "rofi_place" place}
      rofi_top=$(((rofi_height - ${toString (fixed place)} - rofi_place * ${toString (row place)}) / 2 - ${toString grow.search.top}))
      ${lines "rofi_lines" v}
      rofi_fit="window { y-offset: ''${rofi_top}px; }"
      [ "$rofi_lines" -eq 0 ] || rofi_fit+=" listview { lines: $rofi_lines;${lib.optionalString v.variable " max-height: $((rofi_lines * ${toString (row v)} - ${toString v.spacing}))px;"} }"
    '';
in rec {
  # helpers.rofiViews.<name> is the path of the theme
  rofiViews = lib.mapAttrs view views;

  # Bash that sets the array rofi_view to the arguments that open a view
  rofiView = name:
  # bash
  ''
    ${fit name}
    rofi_view=(-theme ${rofiViews.${name}} -theme-str "$rofi_fit")
  '';

  /*
  A script that prints the arguments that open the view named by its argument, a
  line for each. For a program that is not bash
  */
  rofiViewArgs = names:
    pkgs.writeShellScript "rofi-view-args" ''
      case "$1" in
      ${lib.concatMapStrings (name: ''
          ${name})
            ${rofiView name}
            ;;
        '')
        names}
        *) exit 1 ;;
      esac
      printf '%s\n' "''${rofi_view[@]}"
    '';

  /*
  Bash for a script mode that is already open, before its rows: changes to
  another view in place.
  */
  rofiLayout = name:
  # bash
  ''
    ${fit name}
    printf '\000layout\037@theme "%s" %s\n' ${rofiViews.${name}} "$rofi_fit"
  '';

  inherit rofiShapes;
}

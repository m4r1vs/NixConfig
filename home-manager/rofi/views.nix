/*
The rofi views in the style of Material 3 Expressive: one theme file per view,
for `rofi -theme`. Search and results are two surfaces that float on the
desktop. Passed to the scripts as `helpers.rofiViews`.

Colors and shapes come from ~/.theme/rofi/m3/current, which `scripts.rofi-theme`
writes for each wallpaper. All sizes are logical pixels.

What to know about rofi here:
- It has no shadows, and Hyprland draws none for layers, so they are images
  from shapes.py. Adding them up from nested boxes looks the same, but rofi lays
  out every box and all its parents again for each typed key.
- A double-quoted string has to be the only one on its line.
- On Wayland it does not know the size of the monitor, so `@media` with a width
  or height is random. `rofiView` chooses the number of rows instead.
- A state (selected, active) can change colors, images and corners, but no
  sizes or fonts.
*/
{
  pkgs,
  lib,
}: let
  gap = 12;
  searchHeight = 88;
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
      size = [(v.width - 2 * (v.searchMargin or 0)) searchHeight];
      radii = [44 44 44 44];
      grow = growList grow.search;
    };
    results = {
      radii = v.radii or [44 44 44 44];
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

  view = {
    name,
    width,
    # Of the results
    radii ? [44 44 44 44],
    # Space between the edge of the results and the list
    padding,
    # Role of the search field: <role>_container with <role> for its icon
    role,
    placeholder,
    searchMargin ? 0,
    list,
  }:
    pkgs.writeText "rofi-${name}.rasi" ''
      @import "~/.theme/rofi/m3/current/colors.rasi"

      * {
        font: "SFProDisplay Nerd Font Semi-Bold 15";
        background-color: transparent;
        text-color: @on-surface;
      }

      /* Anchored at the top, so the search field stays when the list shrinks */
      window {
        transparency: "real";
        location: north;
        anchor: north;
        width: ${toString (width + 2 * grow.results.side)}px;
        border: 0px;
        children: [ mainbox ];
      }

      /* The shadow of the search field continues below the results */
      mainbox {
        orientation: vertical;
        spacing: ${toString (gap - grow.search.bottom)}px;
        children: [ search, results ];
      }
      search {
        expand: false;
        orientation: vertical;
        /* Not a margin of the shadow, as rofi would add that to the image */
        padding: 0px ${toString searchMargin}px;
        children: [ search-shadow ];
      }
      search-shadow {
        orientation: vertical;
        padding: ${px (growList grow.search)};
        background-image: url("${rofiShapes}/shadows/${name}/search.svg", both);
        children: [ inputbar ];
      }
      results {
        orientation: horizontal;
        spacing: -${toString (width + 2 * grow.results.side)}px;
        children: [ frame, surface ];
      }
      frame, surface {
        width: ${toString (width + 2 * grow.results.side)}px;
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
        border-radius: 44px;
        background-color: @${role}-container;
        children: [ textbox-icon, entry, num-filtered-rows ];
      }

      textbox-icon {
        expand: false;
        width: 64px;
        padding: 14px 0px;
        border-radius: 32px;
        background-color: @${role};
        text-color: @on-${role};
        horizontal-align: 0.5;
        vertical-align: 0.5;
        font: "SFProDisplay Nerd Font 21";
        content: "󰍉";
      }

      entry {
        vertical-align: 0.5;
        cursor-width: 0px;
        text-color: @on-${role}-container;
        placeholder-color: @on-${role}-container;
        font: "SFProDisplay Nerd Font Semi-Bold 21";
        placeholder: "${placeholder}";
      }

      num-filtered-rows {
        expand: false;
        vertical-align: 0.5;
        text-color: @on-${role}-container;
        font: "SFProDisplay Nerd Font Medium 13.5";
      }

      panel {
        padding: ${px padding};
        border-radius: ${px radii};
        background-color: @surface;
        children: [ listview ];
      }

      listview {
        flow: horizontal;
        dynamic: true;
        fixed-height: false;
        fixed-columns: true;
        cycle: false;
      }

      scrollbar {
        handle-width: 6px;
        handle-color: @outline;
        handle-rounded-corners: true;
      }

      element-text {
        text-color: inherit;
        vertical-align: 0.5;
        highlight: none;
      }

      ${list}
    '';

  views = {
    launcher = {
      rows = 7;
      rowHeight = 72;
      spacing = 4;
      width = 760;
      padding = [12 12 12 12];
      role = "primary";
      placeholder = "Launch a Program…";
      list = ''
        listview {
          columns: 1;
          spacing: 4px;
          border-radius: 32px;
        }
        element {
          padding: 10px 28px 10px 14px;
          spacing: 18px;
          border-radius: 8px;
          background-color: @surface-container;
        }
        element selected {
          border-radius: 36px;
          background-color: @primary;
          text-color: @on-primary;
        }
        element-icon {
          size: 32px;
          padding: 10px;
          border-radius: 26px;
          background-color: @secondary-container;
        }
        element-icon selected {
          border-radius: 16px;
          background-color: @on-primary;
        }
      '';
    };

    emoji = {
      rows = 7;
      rowHeight = 76;
      spacing = 4;
      width = 842;
      padding = [18 16 18 20];
      radii = [44 44 44 12];
      role = "tertiary";
      placeholder = "Find an Emoji…";
      list = ''
        listview {
          columns: 10;
          spacing: 4px;
          scrollbar: true;
        }
        element {
          padding: 9px 0px;
          border-radius: 16px;
          children: [ element-text ];
        }
        element selected {
          border-radius: 38px 38px 38px 8px;
          background-color: @tertiary;
        }
        element-text {
          horizontal-align: 0.5;
          font: "Apple Color Emoji 36";
        }
      '';
    };

    wallpaper = {
      rows = 3;
      rowHeight = 234;
      spacing = 8;
      width = 1114;
      padding = [20 14 14 20];
      role = "secondary";
      placeholder = "Find a Wallpaper…";
      searchMargin = 237;
      list = ''
        listview {
          columns: 3;
          spacing: 8px;
          scrollbar: true;
        }
        element {
          orientation: vertical;
          padding: 6px;
          border-radius: 54px 22px 54px 22px;
          text-color: @on-surface-variant;
          children: [ photo, element-text ];
        }
        element alternate {
          border-radius: 22px 54px 22px 54px;
        }
        element normal.active, element alternate.active {
          background-color: @tertiary-container;
          text-color: @on-tertiary-container;
        }
        element selected.normal {
          border-radius: 0px;
          text-color: @primary;
        }
        element selected.active {
          border-radius: 0px;
          text-color: @tertiary;
        }

        /* On top of the photo is a box that shows the cookie once selected */
        photo {
          expand: false;
          orientation: vertical;
          spacing: -190px;
          children: [ picture, cookie ];
        }
        cookie {
          expand: false;
          padding: 95px 0px;
        }
        cookie selected.normal {
          background-image: @photo;
        }
        cookie selected.active {
          background-image: @photo-active;
        }

        /* An icon is square, so this cuts the empty space above and below */
        picture {
          expand: false;
          orientation: horizontal;
          padding: -74px 0px;
          border-radius: 48px 16px 48px 16px;
          children: [ element-icon ];
        }
        picture alternate {
          border-radius: 16px 48px 16px 48px;
        }
        picture selected {
          border-radius: 0px;
        }
        element-icon {
          size: 338px;
        }
        element-text {
          padding: 5px 0px;
          horizontal-align: 0.5;
          font: "SFProDisplay Nerd Font Medium 13";
        }
      '';
    };
  };
  rofiShapes =
    pkgs.runCommand "rofi-shapes" {}
    "${pkgs.writers.writePython3 "rofi-shapes" {} (builtins.readFile ./shapes.py)} $out ${
      lib.escapeShellArg (builtins.toJSON (lib.mapAttrs (_: shadowSpec) views))
    }";
in rec {
  # helpers.rofiViews.<name> is the path of the theme
  rofiViews = lib.mapAttrs (name: v:
    view ({inherit name;} // removeAttrs v ["rows" "rowHeight" "spacing"]))
  views;

  /*
  Bash that sets the array `rofi_view` to the arguments that open the view
  `name`, with as many rows as the focused monitor has space for.
  */
  rofiView = name: let
    v = views.${name};
    # Search field, gap and the padding of the results
    fixed = searchHeight + gap + lib.elemAt v.padding 0 + lib.elemAt v.padding 2 - v.spacing;
    row = v.rowHeight + v.spacing;
  in
    # bash
    ''
      rofi_height=$(${pkgs.hyprland}/bin/hyprctl monitors -j 2>/dev/null | ${pkgs.jq}/bin/jq -r '
        (map(select(.focused)) + .)[0]
        | (if .transform % 2 == 1 then .width else .height end) / .scale | floor' 2>/dev/null || true)
      [[ "$rofi_height" =~ ^[0-9]+$ ]] || rofi_height=1080
      # 100 for the shadow and some air
      rofi_lines=$(((rofi_height - 100 - ${toString fixed}) / ${toString row}))
      rofi_lines=$((rofi_lines > ${toString v.rows} ? ${toString v.rows} : rofi_lines < 1 ? 1 : rofi_lines))
      rofi_top=$(((rofi_height - ${toString fixed} - rofi_lines * ${toString row}) / 2 - ${toString grow.search.top}))
      rofi_view=(
        -theme ${rofiViews.${name}}
        -theme-str "listview { lines: $rofi_lines; } window { y-offset: ''${rofi_top}px; }"
      )
    '';

  inherit rofiShapes;
}

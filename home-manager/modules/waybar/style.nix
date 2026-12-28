/*
The bar in the style of Material 3 Expressive, as the rofi views: panels in our
background float above the wallpaper, and what is on or needs attention gets a
color or a shape.

`dir` has the colors, every role of Material as `@primary-container`, and the
images that shapes.py draws. `scripts.material-theme` writes both for each
wallpaper and mode. All sizes are logical pixels.

What to know about GTK 3 here:
- `background` also resets the repeat and position of an image, and one that is
  repeated shows as a pattern while it grows.
- Modules hide themselves when they are empty, and `:first-child` skips them. A
  custom module has one more box around its label than the others, so selectors
  for the ends of a group have to allow both.
- Only rounded corners are possible, so a panel of another shape is an image with
  its shadow. The middle of a `border-image` always stays empty: its top and
  bottom half have to meet, and a plain background hides the joints.
*/
{
  lib,
  dir,
  mode,
}: let
  pill = 30;
  # Below the panels, for their shadow
  gap = 4;
  # How far windows may come closer than their own gap
  overlap = 2;
  padding = 3;
  segment = pill - 2 * padding;

  px = n: "${toString n}px";
  image = name: size: ''background: transparent url("${dir}/${name}.svg") center / ${px size} ${px size} no-repeat;'';

  # Selectors for `ids`, with something behind each
  each = ids: suffix: lib.concatMapStringsSep ", " (id: "#${id}${suffix}") ids;
  panels = ["os-logo" "media-and-volume" "workspaces-and-privacy" "misc" "agenda" "tray-and-battery"];
  connected = ["misc" "agenda" "media-and-volume"];
  roundLeft = ["media-and-volume"];
  roundRight = ["media-and-volume" "misc"];
  segments = ["cpu" "memory" "disk" "custom-coolant" "pulseaudio" "custom-media" "custom-weather" "custom-gcal" "battery"];
  buttons = ["custom-netbird" "bluetooth" "custom-powermode" "custom-notifications" "custom-caffeinate" "custom-gamemode"];

  # What panels have of their shadow left and right in an image, see shapes.py
  shadow = 3;

  # Shapes have a margin in their image, so they are a little larger
  shape = segment + 2;
  workspace = name: ''
    #workspaces button.ws-${name} {
      padding: 0;
      ${image "workspace-${name}" 15}
    }
    #workspaces button.ws-${name}:not(.active):not(.urgent) label {
      font-size: 0;
    }
    #workspaces button.ws-${name}:hover {
      ${image "workspace-${name}-hover" 17}
    }
    /* Round corners would cut off those of the shape */
    #workspaces button.ws-${name}.active,
    #workspaces button.ws-${name}.urgent {
      border-radius: 0;
    }
    #workspaces button.ws-${name}.active {
      ${image "workspace-${name}-active" shape}
    }
    #workspaces button.ws-${name}.urgent {
      ${image "workspace-${name}-urgent" shape}
    }
  '';
in {
  height = pill + gap;
  margin-top = -overlap;

  css = ''
    @import url("${dir}/colors.css");

    * {
      min-width: 0;
      min-height: 0;
      margin: 0;
      padding: 0;
      border: none;
      border-radius: 0;
      box-shadow: none;
      text-shadow: none;
      font-family: "SFProDisplay Nerd Font";
      font-feature-settings: "tnum";
      font-size: 12px;
      font-weight: 600;
    }

    window#waybar {
      background: transparent;
      color: @on-surface;
    }

    /* --- Panels --- */
    ${each (panels ++ ["window"]) ""} {
      margin: 0 3px ${px gap} 3px;
      padding: ${px padding} 0;
      border-radius: ${px (pill / 2)};
      background: @surface;
      box-shadow: 0 1px 2px alpha(black, 0.35), 0 1px 4px alpha(black, 0.25);
    }
    /* Not as padding, so there is nothing left of a group without modules */
    ${each panels " > widget:first-child .module"} {
      margin-left: ${px padding};
    }
    ${each panels " > widget:last-child .module"} {
      margin-right: ${px padding};
    }
    /* Each has a shape of its own: a cookie, a pill for the media and the
       workspaces, a tab for the window, and scallops at the end of the bar */
    #os-logo {
      margin: 0 0 0 ${px (8 - shadow)};
      padding: ${px padding} ${px shadow} ${px (padding + gap)} ${px shadow};
      border-radius: 0;
      box-shadow: none;
      background: transparent url("${dir}/panel-cookie-${
      if mode == "light"
      then "primary-container"
      else "surface"
    }.svg") center / ${px (pill + 2 * shadow)} ${px (pill + gap)} no-repeat;
    }
    #window {
      border-radius: ${px (pill / 2)} ${px (pill / 2)} 4px 4px;
    }
    #misc {
      border-radius: 9px ${px (pill / 2)} ${px (pill / 2)} 9px;
    }
    #agenda {
      border-radius: 9px;
    }
    #tray-and-battery {
      margin: 0 ${px (8 - shadow)} 0 0;
      padding: ${px (padding - 1)} 0;
      border: solid transparent;
      border-width: 1px 8px ${px (gap + 1)} ${px shadow};
      border-radius: 18px 17px 17px 18px;
      box-shadow: none;
      background: @surface;
      background-clip: padding-box;
      border-image: url("${dir}/panel-scalloped.svg") 64 92 72 92 stretch;
      border-image-width: 16px 23px 18px 23px;
    }

    /* --- Segments: nearly square, and as round as the panel at its ends --- */
    ${each segments ""} {
      min-height: ${px segment};
      padding: 0 8px;
      border-radius: 6px;
      background: @surface-container;
      color: @on-surface;
      transition: background-color 200ms ease, border-radius 300ms cubic-bezier(0.34, 1.4, 0.64, 1);
    }
    ${each connected " > widget:not(:first-child) .module"} {
      margin-left: 2px;
    }
    ${each roundLeft " > widget:first-child .module"} {
      border-top-left-radius: ${px (segment / 2)};
      border-bottom-left-radius: ${px (segment / 2)};
    }
    ${each roundRight " > widget:last-child .module"} {
      border-top-right-radius: ${px (segment / 2)};
      border-bottom-right-radius: ${px (segment / 2)};
    }
    ${each segments ":hover"} {
      border-radius: ${px (segment / 2)};
      background: @surface-container-highest;
    }

    /* --- Round buttons --- */
    ${each buttons ""} {
      min-width: ${px segment};
      min-height: ${px segment};
      border-radius: ${px (segment / 2)};
      color: @on-surface;
    }
    ${each buttons ":hover"} {
      background: @surface-container-highest;
    }

    /* --- Computer --- */
    #custom-hey-computer,
    #custom-os-logo {
      min-width: ${px segment};
      min-height: ${px segment};
      ${image "cookie-primary" 19}
      color: @on-primary;
      font-size: 10px;
    }
    /* A shape for each state, larger as only these have an icon */
    #custom-hey-computer.thinking {
      ${image "cookie-tertiary" 23}
      color: @on-tertiary;
    }
    #custom-hey-computer.speaking {
      ${image "flower-tertiary" 23}
      color: @on-tertiary;
    }
    #custom-hey-computer.needs-attention {
      ${image "burst-error" 23}
      color: @on-error;
    }

    /* --- Window title, a panel of its own that is gone without a window --- */
    #window {
      min-height: ${px segment};
      padding: ${px padding} 12px ${px padding} 9px;
    }
    window#waybar.empty #window {
      margin: 0;
      padding: 0;
      background: transparent;
      box-shadow: none;
      font-size: 0;
    }
    window#waybar.empty #window label {
      font-size: 0;
    }

    /* --- Media --- */
    #custom-media {
      padding: 0 6px;
      font-weight: 500;
    }
    #custom-media.playing {
      background: @secondary-container;
      color: @on-secondary-container;
    }
    #pulseaudio.muted {
      color: @outline;
    }
    ${lib.optionalString (mode == "light") ''
      /* The left side is colorful, with one background for the whole panel */
      #media-and-volume {
        background: @primary-container;
      }
      #custom-media,
      #custom-media.playing,
      #pulseaudio {
        background: transparent;
        color: @on-primary-container;
      }
      #pulseaudio.muted {
        color: alpha(@on-primary-container, 0.55);
      }
      #custom-media:hover,
      #pulseaudio:hover {
        background: alpha(@on-primary-container, 0.1);
      }
    ''}

    /* --- Workspaces: a shape for each, which grows and shows the number on the
       current one. A name that is not a number has no shape and always shows --- */
    #workspaces button {
      min-width: 18px;
      min-height: ${px segment};
      padding: 0 7px;
      background: transparent;
      color: @on-surface-variant;
    }
    #workspaces button label {
      color: inherit;
      font-weight: 700;
    }
    #workspaces button:hover {
      color: @primary;
    }
    #workspaces button.active,
    #workspaces button.urgent {
      min-width: ${px shape};
      transition: background-size 380ms cubic-bezier(0.34, 1.7, 0.5, 1), min-width 300ms cubic-bezier(0.34, 1.5, 0.6, 1), margin 300ms cubic-bezier(0.34, 1.5, 0.6, 1);
    }
    #workspaces button.active {
      border-radius: ${px (segment / 2)};
      background: @primary;
      color: @on-primary;
    }
    #workspaces button.urgent {
      border-radius: ${px (segment / 2)};
      background: @tertiary;
      color: @on-tertiary;
    }
    ${lib.concatMapStrings workspace (lib.genList toString 10)}
    /* Workspaces 1 (top-right corner), 2 (top-right & bottom-left), and 3
       (bottom corners) extend past the concentric inner circle of the 15px
       pill ends. Give them breathing room only when active/urgent right
       against a curved end of #workspaces-and-privacy, leaving the default
       setup (1 first with others after it, 4–9/0 last) unchanged. */
    #workspaces-and-privacy > widget:first-child #workspaces button.ws-2.active:first-child,
    #workspaces-and-privacy > widget:first-child #workspaces button.ws-2.urgent:first-child {
      margin-left: 4px;
    }
    #workspaces-and-privacy > widget:last-child #workspaces button.ws-1.active:last-child,
    #workspaces-and-privacy > widget:last-child #workspaces button.ws-1.urgent:last-child,
    #workspaces-and-privacy > widget:last-child #workspaces button.ws-2.active:last-child,
    #workspaces-and-privacy > widget:last-child #workspaces button.ws-2.urgent:last-child {
      margin-right: 4px;
    }
    #workspaces-and-privacy > widget:first-child #workspaces button.ws-3.active:first-child,
    #workspaces-and-privacy > widget:first-child #workspaces button.ws-3.urgent:first-child {
      margin-left: 3px;
    }
    #workspaces-and-privacy > widget:last-child #workspaces button.ws-3.active:last-child,
    #workspaces-and-privacy > widget:last-child #workspaces button.ws-3.urgent:last-child {
      margin-right: 3px;
    }
    /* By eye, as the triangle is lower at its sides */
    #workspaces button.ws-3.active label,
    #workspaces button.ws-3.urgent label {
      padding-top: 2px;
    }

    /* --- Camera, microphone and screen are in use --- */
    #privacy,
    #custom-webcam {
      min-height: ${px segment};
      margin-left: 3px;
      padding: 0 7px;
      border-radius: ${px (segment / 2)};
      background: @error-container;
      color: @on-error-container;
    }
    #privacy-item {
      margin: 0 2px;
    }

    /* --- Machine --- */
    #memory.c,
    #custom-coolant.critical {
      background: @error-container;
      color: @on-error-container;
    }
    #custom-caffeinate.active,
    #custom-gamemode.active {
      ${image "cookie-tertiary" segment}
      color: @on-tertiary;
    }
    /* Icons are centered by their box, which looks wrong for some: the cup has a
       handle and a saucer. Moves them by half a pixel in the same size */
    #custom-hey-computer.speaking,
    #custom-caffeinate.active,
    #custom-gamemode.active {
      min-width: ${px (segment - 1)};
      padding-left: 1px;
    }
    #custom-hey-computer.speaking,
    #custom-caffeinate.active {
      min-height: ${px (segment - 1)};
      padding-top: 1px;
    }

    /* --- Agenda --- */
    #custom-weather {
      padding: 0 8px 0 6px;
    }
    #custom-gcal {
      padding: 0 7px 0 6px;
      background: @secondary-container;
      color: @on-secondary-container;
      font-weight: 500;
    }

    /* --- Status --- */
    #tray {
      padding: 0 5px;
    }
    #battery {
      border-radius: ${px (segment / 2)};
    }
    #battery.warning {
      background: @tertiary-container;
      color: @on-tertiary-container;
    }
    #battery.critical {
      background: @error;
      color: @on-error;
    }
    #battery.charging,
    #battery.plugged {
      background: @secondary-container;
      color: @on-secondary-container;
    }
    #bluetooth.off,
    #bluetooth.disabled,
    #custom-notifications.dnd-none,
    #custom-notifications.dnd-notification {
      color: @outline;
    }
    #clock {
      padding: 0 4px;
    }

    /* --- Popups --- */
    tooltip {
      border-radius: 16px;
      background: @surface;
    }
    tooltip label {
      padding: 4px 6px;
      color: @on-surface;
      font-family: "JetBrainsMono Nerd Font Propo";
      font-weight: 500;
    }
    #tray menu {
      padding: 6px;
      border-radius: 16px;
      background: @surface;
      color: @on-surface;
    }
    #tray menu menuitem {
      padding: 5px 10px;
      border-radius: 10px;
    }
    #tray menu menuitem:hover {
      background: @primary;
      color: @on-primary;
    }
    #tray menu separator {
      min-height: 1px;
      margin: 4px 8px;
      background: @outline-variant;
    }
  '';
}
